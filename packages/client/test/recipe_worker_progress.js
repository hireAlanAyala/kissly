// The recipe "Show that a worker is running", in a real browser: headless
// Chromium (chromium.js) against `tiger-web dev` with its real sidecar.
//
//   node packages/client/test/recipe_worker_progress.js ready <base url>
//   node packages/client/test/recipe_worker_progress.js failed <base url>
//
// `ready` is the app of site/docs/recipes/show-a-worker-is-running.md as
// it is (examples/recipes/worker-progress): the bar while the worker runs
// and what it made, on two open pages and on one loaded again; and two
// clicks at once. `failed` is the same app when its worker throws.
//
// Run by `zig build test-project`
// (src/project_tests_recipe_worker_progress.zig). No browser: the run
// fails, naming where it looked.
import { launch } from './chromium.js'

const [which, base] = process.argv.slice(2)
if (process.argv.length !== 4 || !['ready', 'failed'].includes(which)) {
  console.error('usage: node packages/client/test/recipe_worker_progress.js ready|failed <base url>')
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
const click = `document.querySelector('button').click()`
// Gone if the page is loaded again.
const mark = `window.not_reloaded = true`
const marked = `window.not_reloaded === true`

async function open(path, page = { cdp, js }) {
  await page.cdp('Page.navigate', { url: base + path })
  await shows(`${path} is loaded`, `location.pathname + ' ' + document.readyState`, `${path} complete`, page.js)
  await page.js(mark)
}

async function isReady() {
  // Two clicks at once: one worker, which the test counts.
  await open('/reports/' + 'a'.repeat(32))
  await shows('no report yet: two empty places', seen, empty)
  check('and the button', await js(`document.querySelector('button').innerText`), 'Make the report')
  await js(`{ const button = document.querySelector('button'); button.click(); button.click() }`)
  await shows('two clicks at once: the bar', seen, [note, '', true])
  await shows('and the report is ready', seen, [note, 'Your report is ready.', false])

  const path = '/reports/' + 'b'.repeat(32)
  const other = await newPage()
  await open(path)
  await open(path, other)
  await shows('another report: two empty places', seen, empty)
  await shows('and on a second page', seen, empty, other.js)
  await js(click)
  await shows('one click: the bar, and what it says', seen, [note, '', true])
  await shows('the bar on the second page, which asked for nothing', seen, ['', '', true], other.js)
  await open(path)
  await shows('loaded again while the worker runs: the bar', seen, ['', '', true])
  await shows('the worker is done: the report', seen, ['', 'Your report is ready.', false])
  await shows('and on the second page', seen, ['', 'Your report is ready.', false], other.js)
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
