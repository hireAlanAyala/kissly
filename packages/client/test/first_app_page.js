// The first pages a developer meets, in a real browser: headless
// Chromium (chromium.js) against `kissly dev` with its real sidecar.
//
//   node packages/client/test/first_app_page.js starter <base url>
//   node packages/client/test/first_app_page.js first-app <base url>
//   node packages/client/test/first_app_page.js first-app-empty <base url>
//   node packages/client/test/first_app_page.js first-feature <base url>
//
// `starter` is what `kissly new` writes (templates/ts, templates/zig), on an empty
// database: its form, what it says of a name it refuses, and the items it
// adds, which a second page shows when it is loaded again. `first-app` is
// the app of docs/guide/your-first-app.md (examples/first-app), on the
// database the first run left: votes, which a second page that is open
// shows too, as this page is live, and the list a page at a time
// (docs/guide/pagination.md). `first-feature` is the app of
// docs/guide/start.md (examples/first-feature), on an empty database: a
// page that is not live, and an action that sends back the count.
//
// Run by `zig build test-project` (src/project_tests_first_app.zig). No
// browser: the run fails, naming where it looked.
import { launch } from './chromium.js'

const [which, base] = process.argv.slice(2)
if (process.argv.length !== 4 || !['starter', 'first-app', 'first-app-empty', 'first-feature'].includes(which)) {
  console.error('usage: node packages/client/test/first_app_page.js starter|first-app|first-app-empty|first-feature <base url>')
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
  for (let t = 0; t < 8000; t += 25) {
    try { actual = await on(expression) } catch {}
    if (JSON.stringify(actual) === JSON.stringify(expected)) break
    await sleep(25)
  }
  check(name, actual, expected)
}

const message = `document.getElementById('message').textContent`
const rows = `[...document.querySelectorAll('#items > li')].map((li) => li.textContent.replace(/\\s+/g, ' ').trim())`
const typed = `document.getElementById('name').value`
async function add(name) {
  await js(`document.getElementById('name').focus()`)
  await cdp('Input.insertText', { text: name })
  await js(`document.querySelector('form button').click()`)
}
async function open(path) {
  await cdp('Page.navigate', { url: base + path })
  await shows(`${path} is loaded`, `location.pathname + ' ' + document.readyState`, `${path} complete`)
}

async function starter() {
  await open('/')
  check('it is empty, and says so', await js(`document.getElementById('empty').textContent`), 'No items yet.')
  const other = await newPage()
  await other.cdp('Page.navigate', { url: base + '/' })
  await shows('a second page is open', `document.getElementById('empty') !== null`, true, other.js)

  await add('')
  await shows('no name: it says what to do', message, 'Give the item a name.')
  await add('Apples')
  await shows('a name: it says so', message, 'Added Apples.')
  await shows('the item is on the page', rows, ['Apples'])
  check('the form is empty again', await js(typed), '')
  await add('Pears')
  await shows('the newest is first, and the form still works', rows, ['Pears', 'Apples'])
  check('the second page, which is not live, is sent nothing', await other.js(rows), ['No items yet.'])
  await other.cdp('Page.navigate', { url: base + '/' })
  await shows('and shows both when it is loaded again', rows, ['Pears', 'Apples'], other.js)
  await add('x'.repeat(101))
  await shows('a name too long: it says the most', message, 'A name is at most 100 characters.')
  check('and keeps what was typed', (await js(typed)).length, 101)
}

async function firstApp() {
  const vote = (name) => js(`[...document.querySelectorAll('#items > li')]
    .find((li) => li.textContent.includes('${name}')).querySelector('button').click()`)
  await open('/')
  await add('Bread')
  await shows('the newest first, with no votes', rows, ['Bread: 0 Vote', 'Pears: 0 Vote', 'Apples: 0 Vote'])
  const other = await newPage()
  await other.cdp('Page.navigate', { url: base + '/' })
  await shows('a second page is open', rows, ['Bread: 0 Vote', 'Pears: 0 Vote', 'Apples: 0 Vote'], other.js)
  await vote('Apples')
  await shows('a vote is said', message, 'You voted for Apples.')
  await shows('and counted, and the most votes come first', rows, ['Apples: 1 Vote', 'Bread: 0 Vote', 'Pears: 0 Vote'])
  await shows('and on the second page, which asked for nothing', rows, ['Apples: 1 Vote', 'Bread: 0 Vote', 'Pears: 0 Vote'], other.js)
  await vote('Apples')
  await shows('a second is refused, and said', message, 'You have already voted for Apples.')
  await shows('and not counted', rows, ['Apples: 1 Vote', 'Bread: 0 Vote', 'Pears: 0 Vote'])

  // 41 items in all: two pages of 20 and one of 1.
  for (let n = 1; n <= 38; n += 1) {
    await add(`Item ${n}`)
    await shows(`item ${n} is added`, message, `Added Item ${n}.`)
  }
  const seen = []
  const names = `[...document.querySelectorAll('li')].map((li) => li.textContent)`
  const next = `document.getElementById('next')?.getAttribute('href') ?? null`
  let path = '/browse'
  const sizes = []
  while (path !== null && sizes.length < 4) {
    await cdp('Page.navigate', { url: base + path })
    await shows('the page asked for', `location.pathname + location.search + ' ' + document.readyState`, `${path} complete`)
    const found = await js(names)
    sizes.push(found.length)
    seen.push(...found)
    path = await js(next)
  }
  check('three pages, and no link past the last', sizes, [20, 20, 1])
  const expected = Array.from({ length: 38 }, (_, i) => `Item ${38 - i}`)
  check('every item once, newest first', seen, [...expected, 'Bread', 'Pears', 'Apples'])
}

// The same app with nothing in it yet: what `starter` leaves is added first.
async function firstAppEmpty() {
  await open('/')
  for (const name of ['Apples', 'Pears']) {
    await add(name)
    await shows(`${name} is added`, message, `Added ${name}.`)
  }
  await firstApp()
}

async function firstFeature() {
  const votes = `document.getElementById('votes').textContent`
  const vote = `document.querySelector('button').click()`
  await open('/')
  await add('Milk')
  await shows('the item is a link', rows, ['Milk'])
  const path = await js(`document.querySelector('#items a').getAttribute('href')`)
  await open(path)
  check('no votes yet', await js(votes), 'Votes: 0')
  const other = await newPage()
  await other.cdp('Page.navigate', { url: base + path })
  await shows('a second page is open', votes, 'Votes: 0', other.js)

  await js(vote)
  await shows('a vote is said', message, 'Thank you.')
  check('and its count sent back, in its place', await js(votes), 'Votes: 1')
  await js(vote)
  await shows('a second is refused, and said', message, 'You have already voted for Milk.')
  check('and not counted', await js(votes), 'Votes: 1')
  check('a page that is not live is sent nothing', await other.js(votes), 'Votes: 0')
  await open(path)
  check('the count is what the database holds', await js(votes), 'Votes: 1')
}

try {
  if (which === 'starter') await starter()
  else if (which === 'first-feature') await firstFeature()
  else if (which === 'first-app-empty') await firstAppEmpty()
  else await firstApp()
  check('nothing in the console', logs.filter((line) => /error|EXCEPTION|violat/i.test(line)), [])
} catch (error) {
  results.push({ name: 'the run', pass: false })
  console.log(`FAIL  the run stopped: ${error.stack ?? error}`)
}
await close()
const failed = results.filter((r) => !r.pass)
console.log(`${results.length} checks: ${results.length - failed.length} passed, ${failed.length} failed`)
process.exit(failed.length === 0 && results.length > 0 ? 0 : 1)
