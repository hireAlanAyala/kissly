// The recipe "Chaining actions", in a real browser: headless
// Chromium (chromium.js) against `tiger-web dev` with its real sidecar.
//
//   node packages/client/test/recipe_chaining_actions.js ready <base url> <answers folder>
//   node packages/client/test/recipe_chaining_actions.js failed <base url> <answers folder>
//
// `ready` is the app of site/docs/recipes/chaining-actions.md as it is
// (examples/recipes/chaining-actions): the note in the list, the bar while
// it is summarized and then the summary, on two open pages and on one
// loaded again. `failed` is the same app when its worker throws.
//
// The AI service of the test answers for a note when the note's file is
// in the answers folder: each check of a page that waits is made while
// it does, however slow the machine is.
//
// Run by `zig build test-project`
// (src/project_tests_recipe_chaining_actions.zig). No browser: the run
// fails, naming where it looked.
import { writeFileSync } from 'node:fs'
import { launch } from './chromium.js'

const [which, base, answers] = process.argv.slice(2)
if (process.argv.length !== 5 || !['ready', 'failed'].includes(which)) {
  console.error('usage: node packages/client/test/recipe_chaining_actions.js ready|failed <base url> <answers folder>')
  process.exit(2)
}
const { browser, cdp, js, logs, newPage, close } = await launch()
console.log(`browser: ${browser}`)

const results = []
function check(name, actual, expected) {
  const pass = JSON.stringify(actual) === JSON.stringify(expected)
  results.push({ name, pass })
  const said = `\n      expected ${JSON.stringify(expected)}\n      actual   ${JSON.stringify(actual)}`
  console.log(`${pass ? 'pass' : 'FAIL'}  ${name}${pass ? '' : said}`)
}
const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms))
// `check`, once the page shows it, or never: a minute.
async function shows(name, expression, expected, on = js) {
  let actual
  for (let t = 0; t < 60000; t += 25) {
    try { actual = await on(expression) } catch {}
    if (JSON.stringify(actual) === JSON.stringify(expected)) break
    await sleep(25)
  }
  check(name, actual, expected)
}

// What the page says: the message, the summary, and whether there is a bar.
const seen = `(() => {
  const summary = document.getElementById('summary')
  return [document.getElementById('message').innerText, summary.innerText, summary.querySelector('progress') !== null]
})()`
const empty = ['', '', false]
const list = `[...document.querySelectorAll('#notes li')].map((li) => li.innerText)`
const save = (text) => `{
  const area = document.querySelector('textarea')
  area.value = ${JSON.stringify(text)}
  area.dispatchEvent(new Event('input', { bubbles: true }))
  document.querySelector('button').click()
}`
// The service answers for this note from now on.
const answer = (text) => writeFileSync(`${answers}/${encodeURIComponent(text)}`, '')
// Gone if the page is loaded again.
const mark = `window.not_reloaded = true`
const marked = `window.not_reloaded === true`

async function open(path, page = { cdp, js }) {
  await page.cdp('Page.navigate', { url: base + path })
  await shows(`${path} is loaded`, `location.pathname + ' ' + document.readyState`, `${path} complete`, page.js)
  await page.js(mark)
}

async function isReady() {
  const milk = 'Buy milk. The shop closes at six.'
  await open('/notes/' + 'a'.repeat(32))
  await shows('no note yet: nothing said', seen, empty)
  check('and an empty list', await js(list), [])
  await js(save(milk))
  await shows('saved: the bar', seen, ['Saved.', '', true])
  await shows('and the note in the list, while it is summarized', list, [milk])
  answer(milk)
  await shows('then the summary', seen, ['Saved.', 'In short: Buy milk.', false])
  check('the page was not loaded again', await js(marked), true)

  const call = 'Call Sam. It is about Friday.'
  const path = '/notes/' + 'b'.repeat(32)
  const other = await newPage()
  await open(path)
  await open(path, other)
  await shows('another note: nothing said', seen, empty)
  await shows('and on a second page', seen, empty, other.js)
  await js(save(call))
  await shows('saved: the bar', seen, ['Saved.', '', true])
  await shows('the newest note is first', list, [call, milk])
  await shows('the bar on the second page, which asked for nothing', seen, ['', '', true], other.js)
  await other.js(save('Something else.'))
  await shows('saved there too: the note is the one already saved', seen, ['Saved.', '', true], other.js)
  await open(path)
  await shows('loaded again while it is summarized: the bar', seen, ['', '', true])
  answer(call)
  await shows('then the summary', seen, ['', 'In short: Call Sam.', false])
  await shows('and on the second page', `document.getElementById('summary').innerText`, 'In short: Call Sam.', other.js)
  check('which was not loaded again', await other.js(marked), true)
  check('nothing in the second page\'s console', other.logs, [])
}

async function hasFailed() {
  for (const letter of ['c', 'e']) {
    const plants = `Water the plants of ${letter}.`
    await open('/notes/' + letter.repeat(32))
    await shows('no note yet: nothing said', seen, empty)
    await js(save(plants))
    await shows('saved: the bar', seen, ['Saved.', '', true])
    answer(plants)
    await shows('the worker threw: that is said', seen, ['Saved.', "Couldn't summarize.", false])
    check('the page was not loaded again', await js(marked), true)
  }
}

try {
  if (which === 'ready') await isReady()
  else await hasFailed()
  check('nothing in the console', logs, [])
} catch (error) {
  results.push({ name: 'the run', pass: false })
  console.log(`FAIL  the run stopped: ${error.stack ?? error}`)
}
await close()
const failed = results.filter((r) => !r.pass)
console.log(`${results.length} checks: ${results.length - failed.length} passed, ${failed.length} failed`)
process.exit(failed.length === 0 && results.length > 0 ? 0 : 1)
