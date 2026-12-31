// A page one part of which follows the database, in a real browser: headless
// Chromium (chromium.js) against the app with its real sidecar.
//
//   node packages/client/test/one_part_page.js closing <base url> <database>
//   node packages/client/test/one_part_page.js follow <base url> <database> <file>
//
// The app of docs/guide/update-one-part.md (examples/one-part), on an empty
// database. `closing`: the part is there at the first load, what one person
// does is crossed out on the other's page and not on a page loaded anew, a
// hidden tab follows, the page has no timer, a fifth tab has no place until
// another is closed, and a first call that fails is not made again. `follow`:
// the same app with the page's code that asks again
// (src/testdata/one_part_follow.js); then two pages are open, `file` is
// written, and whoever waits for it starts the server again and removes it.
//
// Run by `zig build test-project` (src/project_tests_one_part.zig). No
// browser: the run fails, naming where it looked.
import fs from 'node:fs'
import { DatabaseSync } from 'node:sqlite'
import { launch } from './chromium.js'

const [part, base, database, file] = process.argv.slice(2)
if (process.argv.length !== { closing: 5, follow: 6 }[part]) {
  console.error('usage: node packages/client/test/one_part_page.js closing <base url> <database>\n' +
    '       node packages/client/test/one_part_page.js follow <base url> <database> <file>')
  process.exit(2)
}
const { browser, cdp, js, logs, newPage, preload, close } = await launch()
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
async function shows(name, expression, expected, on = js, wait_ms = 12000) {
  let actual
  for (let t = 0; t < wait_ms; t += 25) {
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
// A page counts the calls of its part that it sends.
const count = `window.asked = 0
  const real = window.fetch
  window.fetch = (...given) => { if (String(given[0]).includes('/tasks?')) window.asked++; return real(...given) }`
const not_updated = 'This page is not receiving live updates.'
const says = (text) => `document.body.innerText.includes(${JSON.stringify(text)})`

// A write that no page makes.
function write(sql, ...values) {
  const connection = new DatabaseSync(database)
  connection.exec('PRAGMA busy_timeout = 5000')
  connection.prepare(sql).run(...values)
  connection.close()
}

async function start(lines) {
  await cdp('Page.navigate', { url: base + '/' })
  await shows('/ is loaded', `location.pathname + ' ' + document.readyState`, '/ complete')
  await js(`document.getElementById('lines').focus()`)
  await cdp('Input.insertText', { text: lines.join('\n') })
  await js(`document.querySelector('form button').click()`)
  await shows('the list has a page of its own, with its tasks', tasks, lines.map((line) => line + ' Done'))
  return js('location.href')
}

// A page whose first call fails: its part finds a row that no page may hold
// (a control character in its name), done after the page is made, so that
// the page's own query leaves it out.
async function first_call_fails(tab, url) {
  const list = url.split('/').at(-1)
  write(`INSERT INTO tasks (id, list_id, place, name, done_at) VALUES (?1, ?2, 29, 'bad' || char(1), ?3)`,
    'b'.repeat(32), list, Date.now() + 3600 * 1000)
  await tab.cdp('Page.navigate', { url })
  await shows('its first call fails, and the page says so', says('This could not be done'), true, tab.js)
  write('DELETE FROM tasks WHERE id = ?1', 'b'.repeat(32))
}

async function closing() {
  await preload(count)
  const url = await start(['Take out the bins', 'Wipe the tables', 'Lock the door'])
  const other = await newPage()
  await other.cdp('Page.navigate', { url })
  await shows('a coworker has it open', `${tasks}.length`, 3, other.js)
  await js(`window.last = document.querySelector('#tasks li:last-child')`)
  await other.js(done('bins'))
  await shows('what they do is said on their page', message, 'Take out the bins: done.', other.js)
  const crossed = ['crossed out: Take out the bins', 'Wipe the tables Done', 'Lock the door Done']
  await shows('and crossed out there', tasks, crossed, other.js)
  await shows('and on the first page, which nobody touched', tasks, crossed)
  check('where the message is not', await js(message), '')
  check('and the other rows are the elements they were',
    await js(`window.last === document.querySelector('#tasks li:last-child')`), true)

  const fresh = await newPage()
  await fresh.preload(count)
  await fresh.cdp('Page.navigate', { url })
  const left = ['Wipe the tables Done', 'Lock the door Done']
  await shows('a page opened now has only what is left', tasks, left, fresh.js)
  await shows('and follows', 'window.asked', 1, fresh.js)
  await sleep(500)
  check('whose first answer adds nothing', await fresh.js(tasks), left)

  // A tab behind another, as a person has it.
  await cdp('Emulation.setFocusEmulationEnabled', { enabled: false })
  await fresh.cdp('Page.bringToFront')
  await shows('the first tab is hidden', 'document.visibilityState', 'hidden')
  await other.js(done('tables'))
  await shows('a hidden tab follows too', `${tasks}[1]`, 'crossed out: Wipe the tables')
  // The timer this page once had asked every two seconds.
  await sleep(2500)
  check('no page asked more than once: there is no timer',
    [await js('window.asked'), await fresh.js('window.asked')], [1, 1])

  const fourth = await newPage()
  await fourth.cdp('Page.navigate', { url })
  await shows('a fourth tab', tasks, ['Lock the door Done'], fourth.js)
  write(`UPDATE tasks SET name = 'Lock the back door' WHERE name = 'Lock the door'`)
  await shows('follows', tasks, ['Lock the back door Done'], fourth.js)
  const fifth = await newPage()
  await fifth.cdp('Page.navigate', { url })
  await shows('a fifth has no place, and says so', says(not_updated), true, fifth.js, 30000)
  await fifth.js(done('door'))
  await shows('its button works', message, 'Lock the back door: done.', fifth.js)
  await shows('the other tabs show it', `document.getElementById('all-done')?.innerText`, 'All done.')
  check('and its own list does not', await fifth.js(tasks), ['Lock the back door Done'])
  // Not answered: the page's connection ends with it.
  fourth.closePage()
  // The longest wait the guide gives, and some.
  await shows('when another is closed it follows', `document.getElementById('all-done')?.innerText`,
    'All done.', fifth.js, 80000)
  check('and says no more that it does not', await fifth.js(says(not_updated)), false)
  fifth.closePage()
  await sleep(200)
  check('nothing in the console', logs, [])

  const failed = await newPage()
  await failed.preload(count)
  await first_call_fails(failed, url)
  await sleep(7000)
  check('and does not call again', await failed.js('window.asked'), 1)
}

async function follow() {
  const url = await start(['Take out the bins', 'Lock the door'])
  const other = await newPage()
  await first_call_fails(other, url)
  await js(done('bins'))
  const crossed = ['crossed out: Take out the bins', 'Lock the door Done']
  await shows('a page that asks again follows', tasks, crossed, other.js)

  fs.writeFileSync(file, 'open\n')
  // The other server listens before the file is gone: two minutes at most.
  for (let t = 0; t < 120000 && fs.existsSync(file); t += 100) await sleep(100)
  check('another server has taken the place of the one the pages came from', fs.existsSync(file), false)
  await js(done('door'))
  await shows('one page', `document.getElementById('all-done')?.innerText`, 'All done.', js, 80000)
  await shows('and the other follow by themselves', `document.getElementById('all-done')?.innerText`,
    'All done.', other.js, 80000)
}

try {
  if (part === 'closing') await closing()
  else await follow()
} catch (error) {
  results.push({ name: 'the run', pass: false })
  console.log(`FAIL  the run stopped: ${error.stack ?? error}`)
}
await close()
const failed = results.filter((r) => !r.pass)
console.log(`${results.length} checks: ${results.length - failed.length} passed, ${failed.length} failed`)
process.exit(failed.length === 0 && results.length > 0 ? 0 : 1)
