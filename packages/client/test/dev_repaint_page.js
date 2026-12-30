// `kissly dev` draws the open pages again after each save, end to end:
// headless Chromium (chromium.js) against `dev` with its real sidecar, on a
// project whose files this saves.
//
//   node packages/client/test/dev_repaint_page.js <base url> <project>
//
// The project is the scaffold (templates/ts) with the stylesheet and the
// two pages of src/project_tests_dev_repaint.zig, which runs this and
// proves that the server was one process throughout: no save here compiles
// it. What a repaint does to a page, piece by piece and in three browsers,
// is browser_test.js, section AA; here are the parts that only the real
// thing has: the files, the build, the handlers' restart, the database.
//
// No wait is for a time: each is for what a save shows. No browser: the run
// fails, naming where it looked.
import fs from 'node:fs'
import path from 'node:path'
import { launch } from './chromium.js'

const [base, project] = process.argv.slice(2)
if (process.argv.length !== 4) {
  console.error('usage: node packages/client/test/dev_repaint_page.js <base url> <project>')
  process.exit(2)
}
const { browser, cdp, js, logs, close } = await launch()
console.log(`browser: ${browser}`)

const results = []
function check(name, actual, expected) {
  const pass = JSON.stringify(actual) === JSON.stringify(expected)
  results.push({ name, pass })
  const said = `\n      expected ${JSON.stringify(expected)}\n      actual   ${JSON.stringify(actual)}`
  console.log(`${pass ? 'pass' : 'FAIL'}  ${name}${pass ? '' : said}`)
}
const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms))
// `check`, once the page shows it or the time is up. A page that is not
// there yet (it is loading) is asked again.
async function shows(name, expression, expected) {
  const start = performance.now()
  let actual
  while (performance.now() - start < 30000) {
    try { actual = await js(expression) } catch {}
    if (JSON.stringify(actual) === JSON.stringify(expected)) break
    await sleep(10)
  }
  check(name, actual, expected)
  return Math.round(performance.now() - start)
}

const file = (name) => path.join(project, name)
const read = (name) => fs.readFileSync(file(name), 'utf8')
function save(name, before, after) {
  const text = read(name)
  if (!text.includes(before)) throw new Error(`${name} does not hold ${before}`)
  fs.writeFileSync(file(name), text.replace(before, after))
}
const heading = `document.querySelector('h1').textContent`
const items = `[...document.querySelectorAll('#items > li')].map((li) => li.textContent)`
const colour = `getComputedStyle(document.querySelector('h1')).color`
// How many times `dev` has said `text`: its output is the project's dev.log.
const said = (text) => read('dev.log').split(text).length - 1
async function until(condition, what) {
  for (let t = 0; !condition(); t += 10) {
    if (t > 30000) throw new Error(`timed out waiting for ${what}`)
    await sleep(10)
  }
}
// What the database holds, asked for by no page of the browser's.
async function itemsKept() {
  const page = await (await fetch(base + '/')).text()
  return [...page.matchAll(/<li id="item-[^>]*>([^<]*)/g)].map((match) => match[1])
}
async function typeName(text) {
  await js(`document.getElementById('name').focus()`)
  await cdp('Input.insertText', { text })
}

async function run() {
  await cdp('Page.navigate', { url: base + '/' })
  await shows('the page is open', `[${heading}, ${colour}, window.kissly?.ready]`, ['Items', 'rgb(1, 1, 1)', true])
  await typeName('Apples')
  await js(`document.querySelector('form button').click()`)
  await shows('an action added an item', items, ['Apples'])
  await typeName('half a na')
  await js('window.__mark = 1')
  const kept = `[document.getElementById('name').value, document.activeElement.id, window.__mark]`

  save('src/list_items.ts', '<h1>Items</h1>', '<h1>Things</h1>')
  const handlerMs = await shows('a handler saved: the open page says what it says now', heading, 'Things')
  check('... and keeps what was typed, the focus and what its code holds', await js(kept), ['half a na', 'name', 1])
  check('... and the action is not sent again', [await js(items), await itemsKept()], [['Apples'], ['Apples']])

  save('assets/css/site.css', 'rgb(1, 1, 1)', 'rgb(2, 2, 2)')
  const sheetMs = await shows('a stylesheet saved: the open page is drawn with it', colour, 'rgb(2, 2, 2)')
  await shows('... and the old one is gone', `document.querySelectorAll('link[rel=stylesheet]').length`, 1)
  check('... and what was typed is kept', await js(kept), ['half a na', 'name', 1])
  console.log(`from the save to the screen: a handler ${handlerMs} ms, a stylesheet ${sheetMs} ms`)

  // A page that is the answer of a form the browser sent: the server gives
  // it no answer script and no version, so it asks nothing and is not asked
  // for again. (One that has them, of an action with a GET route too, says
  // that it `posted`: browser_test.js, AA, and sim_sidecar_changes.zig.)
  const asked = `performance.getEntriesByType('resource').filter((entry) => entry.name.includes('/engine-dev?')).length`
  await cdp('Page.navigate', { url: base + '/plain' })
  await shows('a page with a form of the browser\'s own', heading, 'Plain')
  await js(`document.getElementById('send').click()`)
  await shows('its answer is a page', heading, 'Sent')
  check('... that added one item', await itemsKept(), ['By a form', 'Apples'])
  const rebuilt = said('\nrebuilt\n')
  save('src/plain_send.ts', '<h1>Sent</h1>', '<h1>Sent anew</h1>')
  await until(() => said('\nrebuilt\n') > rebuilt, 'dev to serve the save')
  check('a save: it is as it was, and the form was not sent twice',
    [await js(heading), await js(asked), await itemsKept()], ['Sent', 0, ['By a form', 'Apples']])

  // Handlers that do not load: nothing can draw a page.
  const good = read('src/list_items.ts')
  const notStarted = 'your handlers did not start'
  const before = said(notStarted)
  fs.writeFileSync(file('src/list_items.ts'), good.replace('\n', ' throw new Error("broken on purpose")\n'))
  await until(() => said(notStarted) > before, 'dev to say that the handlers did not start')
  await cdp('Page.navigate', { url: base + '/' })
  await shows('a page opened while the handlers do not load is the failure page',
    `document.body.hasAttribute('data-framework-failure')`, true)
  fs.writeFileSync(file('src/list_items.ts'), good.replace('<h1>Things</h1>', '<h1>Mended</h1>'))
  await shows('... and the save that mends them loads it', heading, 'Mended')
}

let failed = false
try { await run() } catch (error) {
  failed = true
  console.log(`FAIL  the run\n${error.stack}`)
} finally {
  await close()
}
const bad = results.filter((result) => !result.pass).length
console.log(`${results.length} checks: ${results.length - bad} passed, ${bad} failed`)
if (bad > 0 || failed) console.log(logs.slice(-20).join('\n'))
process.exit(bad > 0 || failed ? 1 : 0)
