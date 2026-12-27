// The recipe "Chaining actions", in a real browser: headless
// Chromium (chromium.js) against `tiger-web dev` with its real sidecar.
//
//   node packages/client/test/recipe_chaining_actions.js ready <base url>
//   node packages/client/test/recipe_chaining_actions.js failed <base url>
//
// `ready` is the app of site/docs/recipes/chaining-actions.md as
// it is (examples/recipes/chaining-actions): the bar while the worker runs
// and what it made, on two open pages and on one loaded again; and two
// clicks at once. `failed` is the same app when its worker throws.
//
// Run by `zig build test-project`
// (src/project_tests_recipe_chaining_actions.zig). No browser: the run
// fails, naming where it looked.
import { launch } from './chromium.js'

const [which, base] = process.argv.slice(2)
if (process.argv.length !== 4 || !['ready', 'failed'].includes(which)) {
  console.error('usage: node packages/client/test/recipe_chaining_actions.js ready|failed <base url>')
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
// `check`, once the page shows it or the time is up: the worker takes 3 s.
async function shows(name, expression, expected, on = js) {
  let actual
  for (let t = 0; t < 12000; t += 25) {
    try { actual = await on(expression) } catch {}
    if (JSON.stringify(actual) === JSON.stringify(expected)) break
    await sleep(25)
  }
  check(name, actual, expected)
}

// What the page's two places say, and whether there is a bar.
const seen = `(() => {
  const report = document.getElementById('report')
  return [document.getElementById('note').innerText, report.innerText, report.querySelector('progress') !== null]
})()`
const note = 'Started. You can leave this page.'
const empty = ['', '', false]
const count = `document.getElementById('count').innerText`
const click = `document.querySelector('button').click()`
// Each change of the button from on to off and back, as the page made it.
const watch = `{
  const button = document.querySelector('button')
  window.button_seen = []
  new MutationObserver(() => window.button_seen.push(button.disabled))
    .observe(button, { attributes: true, attributeFilter: ['disabled'] })
}`
// Gone if the page is loaded again.
const mark = `window.not_reloaded = true`
const marked = `window.not_reloaded === true`

async function open(path, page = { cdp, js }) {
  await page.cdp('Page.navigate', { url: base + path })
  await shows(`${path} is loaded`, `location.pathname + ' ' + document.readyState`, `${path} complete`, page.js)
  await page.js(mark)
}

async function isReady() {
  // Two clicks at once: the button is off at the first, so one call.
  await open('/reports/' + 'a'.repeat(32))
  await shows('no report yet: two empty places', seen, empty)
  check('and the button', await js(`document.querySelector('button').innerText`), 'Make the report')
  await js(`{ const button = document.querySelector('button'); button.click(); button.click() }`)
  await shows('two clicks at once: the bar', seen, [note, '', true])
  await shows('the page called the next action: it reads the report just made', count, 'Reports: 1')
  await shows('and the report is ready', seen, [note, 'Your report is ready.', false])

  const path = '/reports/' + 'b'.repeat(32)
  const other = await newPage()
  await open(path)
  await open(path, other)
  await shows('another report: two empty places', seen, empty)
  await shows('and on a second page', seen, empty, other.js)
  const off = `document.querySelector('button').disabled`
  check('the button is on', await js(off), false)
  await js(watch)
  await js(click)
  await shows('one click: the bar, and what it says', seen, [note, '', true])
  await shows('and the count after it', count, 'Reports: 2')
  check('the button was off until both had answered, and is on again', await js('window.button_seen'), [true, false])
  await shows('the bar on the second page, which asked for nothing', seen, ['', '', true], other.js)
  // Its own button is on: the row is what lets one worker run.
  await other.js(click)
  await shows('pressed on the second page too: it is said there', seen, [note, '', true], other.js)
  await open(path)
  await shows('loaded again while the worker runs: the bar', seen, ['', '', true])
  await shows('the worker is done: the report', seen, ['', 'Your report is ready.', false])
  await shows('and on the second page', seen, [note, 'Your report is ready.', false], other.js)
  check('which was not loaded again', await other.js(marked), true)
  check('nothing in the second page\'s console', other.logs, [])
}

async function hasFailed() {
  await open('/reports/' + 'c'.repeat(32))
  await shows('no report yet: two empty places', seen, empty)
  for (const press of ['one click', 'a second, after it failed']) {
    await js(click)
    await shows(`${press}: the bar`, seen, [note, '', true])
    await shows('the worker threw: that is said', seen, [note, 'That did not work. Try again.', false])
  }
  check('the page was not loaded again', await js(marked), true)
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
