// What a call's promise says, held against the table: headless Chromium
// (chromium.js) and a project's own built server, with its real sidecar.
//
//   node packages/client/test/client_outcome_page.js <base url> <server pid>
//
// Run by `zig build test-project` (src/project_tests_client_outcome.zig),
// which builds the project, starts its server, and starts it again after
// this has killed it, by its process id, as the last thing it does.
//
// The page is that test's `/ledger`: two boxes, a button whose code
// catches (`keep`) and says in `said` which way its call went, and one
// whose code does not (`leave`). The browser reaches the server through a
// connection of this file's, which can lose an answer on its way.
// No browser: the run fails, naming where it looked.
import net from 'node:net'
import { launch } from './chromium.js'

if (process.argv.length !== 4) {
  console.error('usage: node packages/client/test/client_outcome_page.js <base url> <server pid>')
  process.exit(2)
}
const base = process.argv[2]
const serverPid = Number(process.argv[3])
if (!Number.isInteger(serverPid) || serverPid <= 1) throw new Error(`not a process id: ${process.argv[3]}`)

const results = []
function check(name, actual, expected) {
  const pass = JSON.stringify(actual) === JSON.stringify(expected)
  results.push({ name, pass })
  const said = `\n      expected ${JSON.stringify(expected)}\n      actual   ${JSON.stringify(actual)}`
  console.log(`${pass ? 'pass' : 'FAIL'}  ${name}${pass ? '' : said}`)
}
const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms))

// Every byte passed on, both ways. With `losing` set, an answer to a POST
// is cut after its first bytes, once the server has sent it: a byte came,
// so no browser sends the call again by itself.
let losing = false
let posts = 0
const link = net.createServer((browserSide) => {
  const serverSide = net.connect(Number(new URL(base).port), '127.0.0.1')
  let cut = false
  browserSide.on('data', (bytes) => {
    if (bytes.toString('latin1').startsWith('POST ')) { posts++; cut = losing }
    serverSide.write(bytes)
  })
  serverSide.on('data', (bytes) => {
    if (!cut) { browserSide.write(bytes); return }
    browserSide.end(bytes.subarray(0, 9))
    serverSide.destroy()
  })
  for (const [side, other] of [[browserSide, serverSide], [serverSide, browserSide]]) {
    side.on('error', () => {})
    side.on('close', () => { if (side === serverSide && cut) return; other.destroy() })
  }
})
await new Promise((resolve) => link.listen(0, '127.0.0.1', resolve))
const page = `http://127.0.0.1:${link.address().port}/ledger`

const { browser, cdp, js, logs, close } = await launch()
console.log(`browser: ${browser}`)
async function until(expression, what, ms = 15000) {
  for (let t = 0; t < ms; t += 25) {
    try { if (await js(expression)) return } catch {}
    await sleep(25)
  }
  throw new Error(`timed out waiting for ${what}\n${logs.slice(-8).join('\n')}`)
}
const rows = async () => Number(/>(\d+) rows</.exec(await (await fetch(base + '/ledger')).text())[1])
const open = async () => {
  await cdp('Page.navigate', { url: page })
  await until(`document.readyState === 'complete' && document.getElementById('said') !== null && document.getElementById('said').textContent === ''`, 'the page')
}
const press = (button, id, name) => js(`(() => {
  document.getElementById('id').value = '${id.repeat(32)}'
  document.getElementById('name').value = '${name}'
  document.getElementById('${button}').click()
})()`)
const settled = () => until(`!['', 'saving'].includes(document.getElementById('said').textContent)`, 'the call to end')
const shown = async () => [
  await js(`document.getElementById('said').textContent`),
  await js(`document.getElementById('last').textContent`),
  await js(`document.getElementById('engine-failure')?.dataset.frameworkFailure ?? null`),
]
// What the page says, what the server's notice says, and the rows and the
// requests the call made.
async function call(button, id, name) {
  await open()
  const before = await rows()
  const sent = posts
  await press(button, id, name)
  await settled()
  await sleep(200)
  return [...await shown(), await rows() - before, posts - sent]
}

try {
  check('a write: done, and its row is there', await call('keep', 'a', 'pear'), ['done', 'Added pear.', null, 1, 1])
  check('one the action refuses: done, its render says what', await call('keep', 'b', ''), ['done', 'Give it a name.', null, 0, 1])
  check('one the schema refuses (the id is taken): nothing was changed, and the table is as it was', await call('keep', 'a', 'plum'), ['nothing was changed', 'Nothing yet.', 'failed', 0, 1])
  check('one that was committed and whose page could not be shown: done, and its row is there', await call('keep-big', 'c', ''), ['done', 'Nothing yet.', 'saved-not-shown', 1, 1])
  losing = true
  check('one whose answer was lost on the way: not known, no notice for a page that catches it; its row is there', await call('keep', 'd', 'fig'), ['not known', 'Nothing yet.', null, 1, 1])
  check('the same, by a page that does not catch it: the engine\'s notice, and `finally` ran', await call('leave', 'e', 'lime'), ['ended', 'Nothing yet.', 'no-answer', 1, 1])
  losing = false
  const from = logs.length
  check('one that was refused, by a page that does not catch it: the server\'s notice', await call('leave', 'a', 'plum'), ['ended', 'Nothing yet.', 'failed', 0, 1])
  check('... and the console says it once, naming the action', logs.slice(from).filter((line) => line.includes('action.add_row')).map((line) => line.includes('nothing was changed')), [true])

  // A page of a real site, where the engine says nothing of its own: the
  // visitor is told, with the reference the log has, and a developer who
  // looks at the console finds the call.
  const fromBroken = logs.length
  check('one whose handler throws, by a page that does not catch it: the server\'s notice', await call('leave', 'f', 'broken'), ['ended', 'Nothing yet.', 'failed', 0, 1])
  check('... with its reference', await js(`/ Reference: [0-9a-f]{32}$/.test(document.getElementById('engine-failure').textContent)`), true)
  check('... and the console has one line, of the call', logs.slice(fromBroken).map((line) => /^EXCEPTION NotConfirmed: action\.add_row: .*nothing was changed\n/.test(line)), [true])

  await open()
  await press('keep', '9', 'slow')
  await sleep(500)
  check('one that is not answered yet: the page waits', (await shown())[0], 'saving')
  process.kill(serverPid, 'SIGKILL')
  await settled()
  check('its server killed: not known', await shown(), ['not known', 'Nothing yet.', null])
} catch (error) {
  results.push({ name: 'the run', pass: false })
  console.log(`FAIL  the run stopped: ${error.stack ?? error}`)
}
await close()
link.close()
const failed = results.filter((r) => !r.pass)
console.log(`${results.length} checks: ${results.length - failed.length} passed, ${failed.length} failed`)
process.exit(failed.length === 0 && results.length > 0 ? 0 : 1)
