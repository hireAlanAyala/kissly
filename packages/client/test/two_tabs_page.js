// Two tabs of one browser, in a real browser against the built server: what
// is done in one lands on what that tab shows, and the other goes on
// showing its own.
//
//   node packages/client/test/two_tabs_page.js <base url> <database> [--browser=chromium|firefox]
//
// The project is src/project_tests_two_tabs.zig's: notes, each with a page
// that stays as it was loaded (/notes/:id) and one that is live (/live/:id),
// and a live list by kind (/notes?kind=). The database is empty. Each part
// has notes of its own, called A1 and B1 in part 1:
//
//   1  A in tab 1, B in tab 2, each saves
//   2  the same, tab 2 made from tab 1 (`window.open`)
//   3  tab 1 goes from A to B and Back, tab 2 stays on B, each saves
//   4  both live, on two addresses
//   5  both live, on one address with two queries
//   6  one note in both, not live: a save from the older page
//   7  one note in both, live
//   8  both save at one moment, to two notes and to one
//
// After every save the whole table is read, not only the row that was to be
// written: a save on another row is the harm looked for, and is called
// "wrong row". A part ends at its first failure; the parts after it run.
//
// The server is reached through a proxy of this file's own, which holds two
// saves until both have come (part 8).
//
// Run by `zig build test-project` in Chromium and Firefox. Not WebKitGTK:
// it keeps our cookie only over HTTPS, and shows a live update late over
// HTTP/1.1 (docs/internal/browser-differences.md).
import http from 'node:http'
import { DatabaseSync } from 'node:sqlite'

const [base_given, database, browser_given = '--browser=chromium'] = process.argv.slice(2)
const browserName = browser_given.replace('--browser=', '')
if (![4, 5].includes(process.argv.length) || !['chromium', 'firefox'].includes(browserName)) {
  console.error('usage: node packages/client/test/two_tabs_page.js <base url> <database> [--browser=chromium|firefox]')
  process.exit(2)
}
const upstream = new URL(base_given)
const { launch } = await import(`./${browserName}.js`)

const results = []
const same = (a, b) => JSON.stringify(a) === JSON.stringify(b)
let part = 0
// A failure ends its part: what follows builds on it.
function check(name, actual, expected) {
  const pass = same(actual, expected)
  results.push({ part, pass })
  console.log(`${pass ? 'pass' : 'FAIL'}  ${part}  ${name}`)
  if (pass) return
  throw new Error(`expected ${JSON.stringify(expected)}\n      actual   ${JSON.stringify(actual)}`)
}
const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms))
// How long a state is waited for: only a failure takes this long.
const wait_ms = 15000

// --- The notes, as the database has them ---

const id_of = (name) => name[1] + name[0].toLowerCase().repeat(31)
const name_of = (id) => id[1].toUpperCase() + id[0]

function sql(text, ...values) {
  const connection = new DatabaseSync(database)
  try {
    connection.exec('PRAGMA busy_timeout = 5000')
    return connection.prepare(text).all(...values).map((row) => ({ ...row }))
  } finally { connection.close() }
}
const rows = () => sql('SELECT id, title, version FROM notes ORDER BY id')
let known = []

function notes_make() {
  const kinds = { A5: 'work', C5: 'work', B5: 'home' }
  const names = [1, 2, 3, 4, 5, 6, 7, 8].flatMap((n) => [`A${n}`, `B${n}`])
  for (const name of [...names, 'C5']) {
    sql('INSERT INTO notes (id, kind, title, version) VALUES (?1, ?2, ?3, 1)', id_of(name), kinds[name] ?? 'other', `${name}, new`)
  }
  known = rows()
}

// Of the whole table, what was written since the last look: the rows named,
// each once more, and no other.
function written(name, expected) {
  const before = known
  known = rows()
  assert_equal(known.length, before.length)
  const changed = known.filter((row, i) => !same(row, before[i]))
  for (const row of changed) {
    const on = name_of(row.id)
    if (!row.title.startsWith(on)) console.log(`wrong row: "${row.title}" is on ${on}`)
  }
  check(`${name}: in the database, that and nothing else`,
    changed.map((row) => [name_of(row.id), row.title, row.version - before.find((b) => b.id === row.id).version]),
    Object.entries(expected).map(([on, title]) => [on, title, 1]))
}
function assert_equal(actual, expected) {
  if (!same(actual, expected)) throw new Error(`${JSON.stringify(actual)} is not ${JSON.stringify(expected)}`)
}

// --- The proxy ---

// `together`: how many saves are held until all of them have come; they go
// on in the order of their notes, or in the other (`reversed`).
const proxy = { together: 0, reversed: false, held: [] }

function forward(request, response) {
  const up = http.request({ host: upstream.hostname, port: upstream.port, method: request.method,
    path: request.url, headers: request.headers, agent: false }, (from) => {
    response.writeHead(from.statusCode, from.headers)
    from.pipe(response)
    from.on('error', () => response.destroy())
  })
  up.on('error', () => response.destroy())
  // A tab that goes away ends its stream, and frees the stream's place.
  response.on('close', () => up.destroy())
  request.pipe(up)
}
function arrived(request, response) {
  const is_save = request.method === 'POST' && /^\/notes\/[0-9a-f]{32}$/.test(request.url)
  if (proxy.together === 0 || !is_save) return forward(request, response)
  proxy.held.push([request, response])
  if (proxy.held.length < proxy.together) return
  const held = proxy.held.sort(([a], [b]) => a.url < b.url ? -1 : 1)
  if (proxy.reversed) held.reverse()
  proxy.together = 0
  proxy.held = []
  for (const [one, its_response] of held) forward(one, its_response)
}
const server = http.createServer(arrived)
await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve))
// Not 127.0.0.1: a browser keeps our cookie over plain HTTP for localhost.
const base = `http://localhost:${server.address().port}`

// --- A tab ---

// An evaluation in a document that is going away may never be answered.
const ask = (tab, expression) => Promise.race([
  tab.js(expression), sleep(4000).then(() => { throw new Error(`no answer to ${expression}`) })])

// Until the tab says so; then it is checked, right or not.
async function comes(name, tab, expression, expected) {
  let actual
  for (const start = Date.now(); Date.now() - start < wait_ms; await sleep(20)) {
    try { actual = await ask(tab, expression) } catch { continue }
    if (same(actual, expected)) break
  }
  check(name, actual, expected)
}

// A page keeps every name of a note it ever showed: one that is there for a
// moment is seen too. `loaded`: the page has said which note it opened, so
// what was opened last is known.
const watch = `if (window.names === undefined) {
  window.names = new Set()
  const look = () => { for (const name of document.documentElement.outerHTML.match(/\\b[ABC][1-8]\\b/g) ?? []) names.add(name) }
  look()
  new MutationObserver(look).observe(document, { subtree: true, childList: true, characterData: true, attributes: true })
}`
const loaded = `location.pathname + location.search + ' ' + document.readyState + ' ' + (window.kissly?.ready ?? false)
  + ' ' + document.getElementById('noted')?.textContent`
async function is_at(tab, address) {
  await comes(`${address.replace(/[0-9a-f]{32}/, name_of)} is open`, tab, loaded, `${address} complete true true`)
  await ask(tab, watch)
}
async function open(tab, address) {
  await tab.navigate(base + address)
  await is_at(tab, address)
}
const names = `[...window.names].sort()`

// What a person sees: the document's title, the heading, and in each form
// the note it is of, the version it was drawn from and the field's text.
const shown = `[document.title, document.getElementById('heading').textContent,
  ...[...document.forms].map((form) => [form.dataset.note, Number(form.dataset.version), form.text.value])]`
// A note's page. `typed`: what is in its field, when that is not its title.
// Its title in the tab is the live page's to change (`tab_title`).
const note = (name, version, title, { typed = title, tab_title = title } = {}) =>
  [tab_title, title, [id_of(name), version, typed]]
const said = `document.getElementById('said').textContent`
const form_of = (name) => `document.getElementById('note-${id_of(name)}')`
const type = (tab, name, text) => ask(tab, `{ const field = ${form_of(name)}.text
  field.focus(); field.value = ${JSON.stringify(text)}; field.dispatchEvent(new InputEvent('input', { bubbles: true })) }`)
const press = (tab, name, button = 0) => ask(tab, `${form_of(name)}.querySelectorAll('button')[${button}].click()`)

// The answer has come: a press empties what was said before it. Then the
// database is read first, and what the tab was told after it.
const answered = (tab, which) => comes(`${which} is answered`, tab, `${said} !== ''`, true)
async function saved(tab, which, name, text) {
  await answered(tab, which)
  written(`"${text}"`, { [name]: text })
  check(`${which} says so`, await ask(tab, said), `Saved: ${text}`)
}
async function save(tab, which, name, text) {
  await type(tab, name, text)
  await press(tab, name)
  await saved(tab, which, name, text)
}

const opened_last = (name) => {
  const opened = sql('SELECT note_id FROM opened')
  check(`the two tabs are one visitor, who opened ${name} last`, opened.map((row) => name_of(row.note_id)), [name])
}

// --- The parts ---

// A in tab 1 and B in tab 2, both open, each at its first version.
async function side_by_side(one, two, n, live) {
  const [a, b] = [`A${n}`, `B${n}`]
  // A page that is not live keeps the title its document came with.
  const kept = (name) => live ? {} : { tab_title: `${name}, new` }
  await comes('tab 1 shows A', one, shown, note(a, 1, `${a}, new`))
  await comes('tab 2 shows B', two, shown, note(b, 1, `${b}, new`))
  opened_last(b)
  await type(two, b, `${b}, by tab 2`)
  await save(one, 'tab 1', a, `${a}, by tab 1`)
  await comes('tab 1 shows A as saved', one, shown, note(a, 2, `${a}, by tab 1`, kept(a)))
  check('tab 2 shows B, and what was typed there', await ask(two, shown), note(b, 1, `${b}, new`, { typed: `${b}, by tab 2` }))
  await press(two, b)
  await saved(two, 'tab 2', b, `${b}, by tab 2`)
  await comes('tab 2 shows B as saved', two, shown, note(b, 2, `${b}, by tab 2`, kept(b)))
  check('tab 1 shows A', await ask(one, shown), note(a, 2, `${a}, by tab 1`, kept(a)))
  await save(one, 'tab 1', a, `${a}, by tab 1 again`)
  await comes('tab 1 shows A as saved again', one, shown, note(a, 3, `${a}, by tab 1 again`, kept(a)))
  if (live) {
    // One commit that writes both: each is sent its own. It is also the
    // last a stream has to say, so nothing of the other is still coming.
    sql(`UPDATE notes SET title = substr(title, 1, 2) || ', by neither', version = version + 1 WHERE id IN (?1, ?2)`, id_of(a), id_of(b))
    written('one write of both', { [a]: `${a}, by neither`, [b]: `${b}, by neither` })
    await comes('tab 1 is sent A', one, shown, note(a, 4, `${a}, by neither`))
    await comes('tab 2 is sent B', two, shown, note(b, 3, `${b}, by neither`))
  }
  check('tab 1 never showed anything but A', await ask(one, names), [a])
  check('tab 2 never showed anything but B', await ask(two, names), [b])
}

async function two_pages({ one, two }) {
  await open(one, `/notes/${id_of('A1')}`)
  await open(two, `/notes/${id_of('B1')}`)
  await side_by_side(one, two, 1, false)
  await open(one, `/notes/${id_of('A1')}`)
  await open(two, `/notes/${id_of('B1')}`)
  check('loaded again, tab 1 shows A', await ask(one, shown), note('A1', 3, 'A1, by tab 1 again'))
  check('and tab 2 shows B', await ask(two, shown), note('B1', 2, 'B1, by tab 2'))
}

async function made_from_the_other({ one, session }) {
  const address = `/notes/${id_of('A2')}`
  await open(one, address)
  await ask(one, `sessionStorage.setItem('mark', 'of tab 1')`)
  await ask(one, `void window.open(location.href)`)
  const two = await session.openedPage()
  await is_at(two, address)
  check('tab 2 was made from tab 1: it has its opener, and a copy of its sessionStorage',
    await ask(two, `[window.opener !== null, sessionStorage.getItem('mark')]`), [true, 'of tab 1'])
  await ask(two, `void location.assign('/notes/${id_of('B2')}')`)
  await is_at(two, `/notes/${id_of('B2')}`)
  check('its opener is still there', await ask(two, `window.opener !== null`), true)
  try { await side_by_side(one, two, 2, false) } finally { two.closePage().catch(() => {}) }
}

async function on_and_back({ one, two }) {
  const [a, b] = [id_of('A3'), id_of('B3')]
  await open(one, `/notes/${a}`)
  await open(two, `/notes/${b}`)
  await ask(one, `void (window.mark = 1)`)
  await ask(one, `void location.assign('/notes/${b}')`)
  await is_at(one, `/notes/${b}`)
  await comes('tab 1 shows B', one, shown, note('B3', 1, 'B3, new'))
  one.back().catch(() => {})
  await is_at(one, `/notes/${a}`)
  console.log(`      Back gave ${await ask(one, 'window.mark === 1') ? 'the page as it was left' : 'the page loaded again'}`)
  await comes('Back: tab 1 shows A', one, shown, note('A3', 1, 'A3, new'))
  await comes('tab 2 shows B', two, shown, note('B3', 1, 'B3, new'))
  await save(one, 'tab 1', 'A3', 'A3, by tab 1')
  await save(two, 'tab 2', 'B3', 'B3, by tab 2')
  check('tab 1 shows A as saved', (await ask(one, shown))[2], [a, 2, 'A3, by tab 1'])
  check('tab 2 shows B as saved', (await ask(two, shown))[2], [b, 2, 'B3, by tab 2'])
  check('tab 1 at A never showed B', await ask(one, names), ['A3'])
  check('tab 2 never showed A', await ask(two, names), ['B3'])
}

async function two_live_pages({ one, two }) {
  await open(one, `/live/${id_of('A4')}`)
  await open(two, `/live/${id_of('B4')}`)
  await side_by_side(one, two, 4, true)
}

async function two_live_filters({ one, two }) {
  const work = (a, a_version, c, c_version) => ['work', 'work', [id_of('A5'), a_version, a], [id_of('C5'), c_version, c]]
  const home = (b, version, typed = b) => ['home', 'home', [id_of('B5'), version, typed]]
  await open(one, '/notes?kind=work')
  await open(two, '/notes?kind=home')
  await comes('tab 1 shows the notes of work', one, shown, work('A5, new', 1, 'C5, new', 1))
  await comes('tab 2 shows the note of home', two, shown, home('B5, new', 1))
  await type(two, 'B5', 'B5, by tab 2')
  await save(one, 'tab 1', 'A5', 'A5, by tab 1')
  await comes('tab 1 is drawn again with its own', one, shown, work('A5, by tab 1', 2, 'C5, new', 1))
  check('tab 2 shows its own, and what was typed there', await ask(two, shown), home('B5, new', 1, 'B5, by tab 2'))
  await press(two, 'B5')
  await saved(two, 'tab 2', 'B5', 'B5, by tab 2')
  await comes('tab 2 is drawn again with its own', two, shown, home('B5, by tab 2', 2))
  await save(one, 'tab 1', 'C5', 'C5, by tab 1')
  await comes('the other note of tab 1', one, shown, work('A5, by tab 1', 2, 'C5, by tab 1', 2))
  sql(`UPDATE notes SET title = substr(title, 1, 2) || ', by neither', version = version + 1 WHERE kind IN ('work', 'home')`)
  written('one write of all three', { A5: 'A5, by neither', B5: 'B5, by neither', C5: 'C5, by neither' })
  await comes('tab 1 is sent its own', one, shown, work('A5, by neither', 3, 'C5, by neither', 3))
  await comes('tab 2 is sent its own', two, shown, home('B5, by neither', 3))
  check('tab 1 never showed the note of home', await ask(one, names), ['A5', 'C5'])
  check('tab 2 never showed a note of work', await ask(two, names), ['B5'])
}

async function one_note({ one, two }) {
  await open(one, `/notes/${id_of('A6')}`)
  await open(two, `/notes/${id_of('A6')}`)
  await save(one, 'tab 1', 'A6', 'A6, by tab 1')
  check('tab 2 is not told: it shows the note as it was', await ask(two, shown), note('A6', 1, 'A6, new'))
  await type(two, 'A6', 'A6, by tab 2')
  await press(two, 'A6')
  await answered(two, 'tab 2')
  written('a save from the older page', {})
  check('it is refused, by the version it sends', await ask(two, said), 'Not saved, it was changed since: A6, by tab 2')
  check('and what was typed is still there', await ask(two, shown), note('A6', 1, 'A6, new', { typed: 'A6, by tab 2' }))
  await press(two, 'A6', 1)
  // An action that does not look at the version saves over the other's.
  await saved(two, 'tab 2', 'A6', 'A6, by tab 2')
  await comes('tab 2 shows what it saved', two, shown, note('A6', 3, 'A6, by tab 2', { tab_title: 'A6, new' }))
  check('tab 1 shows what it had saved, which is gone', await ask(one, shown),
    note('A6', 2, 'A6, by tab 1', { tab_title: 'A6, new' }))
}

async function one_live_note({ one, two }) {
  await open(one, `/live/${id_of('A7')}`)
  await open(two, `/live/${id_of('A7')}`)
  await type(two, 'A7', 'A7, typed in tab 2')
  await save(one, 'tab 1', 'A7', 'A7, by tab 1')
  await comes('tab 1 shows it', one, shown, note('A7', 2, 'A7, by tab 1'))
  await comes('tab 2 is sent it, over what was typed there', two, shown, note('A7', 2, 'A7, by tab 1'))
  await save(two, 'tab 2', 'A7', 'A7, by tab 2')
  await comes('tab 2 saves from the page it was sent, and shows it', two, shown, note('A7', 3, 'A7, by tab 2'))
  await comes('tab 1 is sent it', one, shown, note('A7', 3, 'A7, by tab 2'))
}

// Two saves that the server is given at one moment.
async function both_save(one, two, reversed) {
  assert_equal(proxy.held.length, 0)
  proxy.reversed = reversed
  proxy.together = 2
  for (const { tab, name, text } of [one, two]) { await type(tab, name, text); await press(tab, name) }
}

async function one_moment({ one, two }) {
  let version = 1
  for (const live of [false, true]) {
    await open(one, `/${live ? 'live' : 'notes'}/${id_of('A8')}`)
    await open(two, `/${live ? 'live' : 'notes'}/${id_of('B8')}`)
    for (const reversed of [false, true, false, true]) {
      version++
      const [a, b] = [`A8, ${version}`, `B8, ${version}`]
      await both_save({ tab: one, name: 'A8', text: a }, { tab: two, name: 'B8', text: b }, reversed)
      await answered(one, 'tab 1')
      await answered(two, 'tab 2')
      written('both at one moment', { A8: a, B8: b })
      check('each tab is told of its own', [await ask(one, said), await ask(two, said)], [`Saved: ${a}`, `Saved: ${b}`])
      await comes('tab 1 shows A', one, `${shown}.slice(1)`, note('A8', version, a).slice(1))
      await comes('tab 2 shows B', two, `${shown}.slice(1)`, note('B8', version, b).slice(1))
    }
    check('tab 1 never showed B', await ask(one, names), ['A8'])
    check('tab 2 never showed A', await ask(two, names), ['B8'])
  }
  await open(one, `/notes/${id_of('A8')}`)
  await open(two, `/notes/${id_of('A8')}`)
  await both_save({ tab: one, name: 'A8', text: 'A8, by tab 1' }, { tab: two, name: 'A8', text: 'A8, by tab 2' }, false)
  const outcome = `${said}.split(':')[0]`
  await answered(one, 'tab 1')
  await answered(two, 'tab 2')
  const outcomes = [await ask(one, outcome), await ask(two, outcome)]
  check('of two saves of one note at one moment, one is saved and one refused', [...outcomes].sort(),
    ['Not saved, it was changed since', 'Saved'])
  written('the one that was told so', { A8: outcomes[0] === 'Saved' ? 'A8, by tab 1' : 'A8, by tab 2' })
}

const parts = [two_pages, made_from_the_other, on_and_back, two_live_pages, two_live_filters, one_note, one_live_note, one_moment]
notes_make()
// A page may open a window without a click of a person's (part 2).
const session = await launch({ flags: ['--disable-popup-blocking'], preferences: { 'dom.disable_open_during_load': false } })
console.log(`browser: ${session.browser}`)
const failed = []
const start = Date.now()
try {
  const tabs = { session, one: session, two: await session.newPage() }
  for (const run of parts) {
    part++
    try { await run(tabs) } catch (error) {
      failed.push(part)
      proxy.together = 0
      console.log(`FAIL  part ${part} ends here: ${error.message}`)
    }
  }
  // Every save was asked for by one visitor: the tabs share the cookie.
  const visitors = sql('SELECT DISTINCT visitor FROM saves').length
  if (visitors !== 1) { failed.push('visitors'); console.log(`FAIL  the saves are of ${visitors} visitors, not one`) }
} finally {
  await session.close()
  server.close()
  server.closeAllConnections()
}
console.log(`${results.length} checks in ${Date.now() - start} ms`)
console.log(`parts that failed: ${failed.length === 0 ? 'none' : failed.join(' ')}`)
process.exit(failed.length === 0 && part === parts.length ? 0 : 1)
