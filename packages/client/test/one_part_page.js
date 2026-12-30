// A page that asks again for one of its parts, in a real browser: headless
// Chromium (chromium.js) against `kissly dev` with its real sidecar.
//
//   node packages/client/test/one_part_page.js <base url>
//
// The app of docs/guide/update-one-part.md (examples/one-part), on an empty
// database: the part is there at the first load with no second request, what
// one person does is crossed out on the other's page and is not on a page
// loaded anew, and the timer asks nothing in a hidden tab or once all is
// done.
//
// Run by `zig build test-project` (src/project_tests_one_part.zig). No
// browser: the run fails, naming where it looked.
import { launch } from './chromium.js'

const [base] = process.argv.slice(2)
if (process.argv.length !== 3) {
  console.error('usage: node packages/client/test/one_part_page.js <base url>')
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
// `check`, once the page shows it or the time is up.
async function shows(name, expression, expected, on = js) {
  let actual
  for (let t = 0; t < 12000; t += 25) {
    try { actual = await on(expression) } catch {}
    if (JSON.stringify(actual) === JSON.stringify(expected)) break
    await sleep(25)
  }
  check(name, actual, expected)
}

// Each task as the page shows it: crossed out, or with its button.
const tasks = `[...document.querySelectorAll('#tasks li')].map((li) =>
  li.querySelector('s') ? 'crossed out: ' + li.innerText : li.innerText.replace(/\\s+/g, ' '))`
const message = `document.getElementById('message').innerText`
const done = (name) => `[...document.querySelectorAll('#tasks li')]
  .find((li) => li.innerText.includes(${JSON.stringify(name)})).querySelector('button').click()`
// How often this page asked for its part since it was loaded.
const asked = `performance.getEntriesByType('resource').filter((entry) => entry.name.includes('/tasks?')).length`
// Two turns of the page's timer, and some.
const two_turns_ms = 4500

async function closing() {
  await cdp('Page.navigate', { url: base + '/' })
  await shows('/ is loaded', `location.pathname + ' ' + document.readyState`, '/ complete')
  await js(`document.getElementById('lines').focus()`)
  await cdp('Input.insertText', { text: 'Take out the bins\nWipe the tables\nLock the door' })
  await js(`document.querySelector('form button').click()`)
  await shows('the list has a page of its own, with its tasks', tasks,
    ['Take out the bins Done', 'Wipe the tables Done', 'Lock the door Done'])
  check('they came with the page: it asked for nothing', await js(asked), 0)

  const url = await js('location.href')
  const other = await newPage()
  await other.cdp('Page.navigate', { url })
  await shows('a coworker has it open', `${tasks}.length`, 3, other.js)
  await js(`window.last = document.querySelector('#tasks li:last-child')`)
  await other.js(done('bins'))
  await shows('what they do is said on their page', message, 'Take out the bins: done.', other.js)
  const crossed = ['crossed out: Take out the bins', 'Wipe the tables Done', 'Lock the door Done']
  await shows('and crossed out there', tasks, crossed, other.js)
  await shows('and on the first page, which nobody touched', tasks, crossed)
  check('where the other rows are the elements they were',
    await js(`window.last === document.querySelector('#tasks li:last-child')`), true)
  const fresh = await newPage()
  await fresh.cdp('Page.navigate', { url })
  await shows('a page opened now has only what is left', tasks,
    ['Wipe the tables Done', 'Lock the door Done'], fresh.js)

  await js(`Object.defineProperty(document, 'hidden', { value: true, configurable: true })`)
  await sleep(500) // a look that was on its way
  const before = await js(asked)
  await sleep(two_turns_ms)
  check('a hidden tab asks for nothing', await js(asked) - before, 0)
  // The guide's other way: the page asks for itself, and is not loaded again.
  await js(`window.not_loaded_again = true`)
  await js(`kissly.action.show_list(location.pathname.split('/')[2], {})`)
  check('the whole page asked for again: the list as its own query reads it', await js(tasks),
    ['Wipe the tables Done', 'Lock the door Done'])
  check('and it was not loaded again', await js('window.not_loaded_again === true'), true)
  await js('delete document.hidden')
  await shows('and asks again when it is seen', `${asked} > ${before}`, true)

  await js(done('tables'))
  await shows('one more', message, 'Wipe the tables: done.')
  await js(done('door'))
  await shows('the last: all is done', `document.getElementById('all-done')?.innerText`, 'All done.')
  await shows('on the other page too', `document.getElementById('all-done')?.innerText`, 'All done.', other.js)
  await sleep(500)
  const last = await other.js(asked)
  await sleep(two_turns_ms)
  check('which then asks no more', await other.js(asked) - last, 0)
  check('nothing in the console', logs, [])
}

try {
  await closing()
} catch (error) {
  results.push({ name: 'the run', pass: false })
  console.log(`FAIL  the run stopped: ${error.stack ?? error}`)
}
await close()
const failed = results.filter((r) => !r.pass)
console.log(`${results.length} checks: ${results.length - failed.length} passed, ${failed.length} failed`)
process.exit(failed.length === 0 && results.length > 0 ? 0 : 1)
