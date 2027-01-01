// The engine in a real browser: headless Chromium over the DevTools
// protocol (chromium.js), headless Firefox over WebDriver BiDi
// (firefox.js) or WebKitGTK over its inspector's socket (webkit.js), the
// engine as the one file bundle.js makes from the stand-in's table, against
// the stand-in server (stand_in/server.js). The browser asked for is not
// there: the run fails, naming where it looked.
//
//   node packages/client/test/browser_test.js [--browser=chromium|firefox|webkit] [sections]
//
// sections: a comma-separated subset of A to L; all when none is given.
//   A  a live action whose render is a whole document
//   B  rule 2: what a stream draws, nothing else touches
//   C  rule 3: calls of one read action answered out of order
//   D  the items of an answer, in a document and in an event
//   E  a cut response, no reply, and the browser's own resend
//   F  the failure notice, an address no route takes, another build
//   G  a stream's reopening, its sum, heartbeats, and its replacement
//   H  the back/forward cache
//   J  timings on 1,020 elements
//   K  a form: a signals script's functions, a submit, bound attributes
//   L  names in markup that shadow a form's and a document's own properties
//   M  a call's promise always settles
//   N  an id is one path segment; a query value arrives as it was given
//   O  two live actions, one drawing inside the other's element
//   P  a stream that is silent, refused again and again, told a wait out
//      of range, or unreadable: closed, opened again more slowly, and said
//   Q  small things: a form whose handler an answer took away, a binding
//      that assigns, items no SDK writes, a script an answer removes, an
//      answer whose items meet
//   R  handlers: plain and awaiting, the window's events on <body>, an
//      image's load and error before the first fill
//   S  a `{{ }}` where a browser keeps no text
//   T  a marker is the build's only where the build wrote it
//   U  events dispatched at an element before the engine has seen it: a
//      frame's load as the parser, a handler or an answer inserts it, a
//      focus at once
//   Y  files: `pack` in a call's data, and an upload that goes wrong
//   V  an answer's pieces in the order written, and one that fails
//   X  what each answer says was done, and a call the page does not catch
//   AA `kissly dev`'s repaint: a page drawn again after a save, the
//      question one tab asks for all, and what is never sent
//   I  the policy over every page above, and the console
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import zlib from 'node:zlib'
import { bundle } from '../bundle.js'
import { devVersion, standIn, hostile, policy } from './stand_in/server.js'
import { noticeItems } from './stand_in/wire.js'
import * as itemsPage from './stand_in/pages/items.js'
import { pageMake, pageSeal } from './sdk.js'
import * as chromium from './chromium.js'
import * as firefox from './firefox.js'
import * as webkit from './webkit.js'
import { shadowed, pure } from './shadow_lint.js'

const launchers = { chromium, firefox, webkit }
const given = process.argv.slice(2)
const browserArgument = given.find((a) => a.startsWith('--browser='))
const browserName = browserArgument === undefined ? 'chromium' : browserArgument.slice('--browser='.length)
if (!Object.hasOwn(launchers, browserName)) {
  console.log(`--browser=${browserName}: not one of ${Object.keys(launchers).join(', ')}`)
  process.exit(2)
}
const sectionsArgument = given.find((a) => !a.startsWith('--'))
const sections = sectionsArgument === undefined ? null : new Set(sectionsArgument.split(','))
const scratch = fs.mkdtempSync(path.join(os.tmpdir(), 'engine-engine-'))
const engineFile = path.join(scratch, 'kissly.js')
fs.writeFileSync(engineFile, bundle(path.join(import.meta.dirname, 'stand_in', 'project.generated.js')))
const { server, control } = standIn(engineFile)
const ctl = control.ctl
await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve))
const base = `http://127.0.0.1:${server.address().port}`
const { name, browser, js, logs, close, navigate, back, type, preload, newPage, notRestored: bfcacheNotUsed } = await launchers[browserName].launch({ pages: 8 })
console.log(`browser: ${name}, ${browser}`)

const results = []
let section = ''
function check(name, actual, expected) {
  const pass = JSON.stringify(actual) === JSON.stringify(expected)
  results.push({ section, name, pass })
  console.log(`${pass ? 'pass' : 'FAIL'}  ${section} ${name}${pass ? '' : `\n      expected ${JSON.stringify(expected)}\n      actual   ${JSON.stringify(actual)}`}`)
}
const note = (name, value) => console.log(`note  ${section} ${name}: ${JSON.stringify(value)}`)
const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms))
// Every wait ends by the clock, not by how often it asked: a browser may
// take long to answer, or never do (socket.js). The error says what was
// waited for and why the last question failed, if it did. The slowest wait
// is under two seconds with eight browsers on two cores.
const untilMs = 20000
async function until(expression, what = expression, ms = untilMs, page = { js, logs }) {
  const start = performance.now()
  let failed
  do {
    failed = ''
    try { if (await page.js(expression)) return } catch (error) { failed = `; the last question failed: ${error.message}` }
    await sleep(15)
  } while (performance.now() - start < ms)
  // What a page that waits for its images looks like: an event that never
  // came is told from one that came and was not seen.
  const state = await page.js(`JSON.stringify({ address: location.pathname, readyState: document.readyState, started: window.kissly?.ready === true, dispatched: window.__marked,
    images: [...document.querySelectorAll('img')].slice(0, 8).map((image) => ({ id: image.id, complete: image.complete, width: image.naturalWidth })) })`).catch((error) => error.message)
  throw new Error(`timed out waiting for ${what}${failed}\nthe page: ${state}\n${page.logs.slice(-8).join('\n')}`)
}
async function untilServer(fn, what, ms = untilMs) {
  const start = performance.now()
  do { if (fn()) return; await sleep(15) } while (performance.now() - start < ms)
  throw new Error(`timed out waiting for ${what}`)
}

// Before any script of a page: the policy's violations, and pageshow.
// A tab is shown or hidden as a test says, whichever of the browser's tabs
// is in front (WebKit's first is not).
const shownAs = `Object.defineProperty(Document.prototype, 'hidden', { configurable: true, get: () => window.__hidden === true });`
await preload(`
  ${shownAs}
  window.__violations = [];
  document.addEventListener('securitypolicyviolation', (e) => window.__violations.push({ directive: e.effectiveDirective, blocked: e.blockedURI, sample: e.sample }), true);
  window.__shows = [];
  addEventListener('pageshow', (e) => window.__shows.push(e.persisted));
  window.__promises = {};
  window.__marked = [];
  for (const type of ['load', 'error', 'focus']) document.addEventListener(type, (e) => { if (e.target instanceof Element && e.target.hasAttribute('data-k-h-' + type)) window.__marked.push(type + ':' + e.target.id) }, true);
`)

const violations = []
const consoleErrors = []
// Pages a section loads to see the engine fail: their errors are its checks'.
const expectedErrors = new Set()
// The engine's reports of a bug of its own, over every page of the run.
const engineReports = []
async function harvest(where) {
  const found = await js('window.__violations ? window.__violations.slice() : []').catch(() => [])
  engineReports.push(...(await js(`window.kissly && kissly.debug ? kissly.debug.record.reports.filter((r) => r.kind.startsWith('engine:')).map((r) => r.kind) : []`).catch(() => [])).map((kind) => ({ where, kind })))
  const expected = expectedErrors.has(where)
  if (!expected) violations.push(...found.map((v) => ({ where, ...v })))
  for (const line of logs.splice(0)) {
    if (/kissly \(development\)/.test(line) || expected) continue
    if (/error|EXCEPTION|violat/i.test(line)) consoleErrors.push({ where, line })
  }
}
let current = null
// The wait before a stream that ended is opened again: the server gives
// none at a stream's opening, so the engine's own (a second), shortened
// on each page opened here when a section sets it.
let streamRetryMs = null
async function open(url) {
  if (current !== null) await harvest(current)
  current = section + ' ' + url
  await js('window.__old = true').catch(() => {})
  await navigate(base + url)
  await until('!window.__old && document.readyState !== "loading" && (!document.querySelector("script[src^=\'/engine-\']") || (window.kissly && kissly.ready))', `page ${url}`)
  // The engine waits a second at least before a stream is opened again
  // (the least the server says); the checks wait less (section P checks
  // the range).
  await js(`if (window.kissly && kissly.debug) kissly.debug.options.retryMinMs = ${streamRetryMs ?? 20}`)
}
let promises = 0
async function start(expression) {
  const n = ++promises
  await js(`(() => { const n = ${n}; window.__promises[n] = 'pending'; try { (${expression}).then(() => { window.__promises[n] = 'resolved' }, (e) => { window.__promises[n] = 'rejected: ' + e.name + (Object.keys(e).sort().join() === 'name,nothingChanged' ? '' : ' WITH ' + Object.keys(e)) + ' ' + e.nothingChanged + ': ' + e.message }) } catch (e) { window.__promises[n] = 'threw:' + e.name + ':' + e.message } })()`)
  return n
}
const promise = (n) => js(`window.__promises[${n}]`)
// How a call that was not confirmed is told: `why`, in the engine's words.
const unknown = (name, why) => `rejected: NotConfirmed false: action.${name}: ${why}; whether it was done is not known`
const unchanged = (name) => `rejected: NotConfirmed true: action.${name}: it was not done; nothing was changed`
async function settle(n, ms) { await until(`window.__promises[${n}] !== 'pending'`, `promise ${n}`, ms); return promise(n) }
const text = (selector) => js(`document.querySelector(${JSON.stringify(selector)})?.textContent ?? null`)
const record = 'kissly.debug.record'
const decisions = () => js(`${record}.decisions.length`)
// The answer decided on, and all of it done: the page's own timer runs after
// the task that applies it. Firefox answers a question inside that task, where
// the page reads its places with a request it waits for (`placesAsk` in
// src/repaint.js), and what the answer makes the page say is not said yet.
async function nextDecision(before) {
  await until(`${record}.decisions.length > ${before}`, 'a decision')
  return js(`new Promise((resolve) => setTimeout(() => resolve(${record}.decisions[${before}])))`)
}
const reports = () => js(`${record}.reports.map((r) => r.kind + ': ' + (typeof r.detail === 'string' ? r.detail : JSON.stringify(r.detail)))`)
const streamOpens = (op) => ctl.log.filter((l) => l.kind === 'stream-open' && (op === undefined || l.op === op)).length
const runs = (s) => sections === null || sections.has(s)
// An id as a path carries one: 32 hex digits. The stand-in's rows have short ones.
const ID = (n) => String(n).padStart(32, '0')
// A page whose markup shadows `document.readyState` and the rest is read
// past the shadows, as the engine reads it (src/dom.js).
const past = {
  byId: (id) => `Document.prototype.getElementById.call(document, ${JSON.stringify(id)})`,
  text: (id) => `Object.getOwnPropertyDescriptor(Node.prototype, 'textContent').get.call(${past.byId(id)})`,
  attribute: (id, name) => `Element.prototype.getAttribute.call(${past.byId(id)}, ${JSON.stringify(name)})`,
  title: `Object.getOwnPropertyDescriptor(Document.prototype, 'title').get.call(document)`,
}
// Where the browsers differ in something the design names
// (docs/plans/client-travel.md, sections 5 and 6), measured:
//   sends             how many times in all a request is sent when each
//                     connection closes before any byte of a reply, a POST
//                     too. Chromium sends it once more, and only when it went
//                     out on a connection kept from an earlier request;
//                     Firefox up to 10 times (network.http.request.max-attempts);
//                     WebKitGTK never again.
//   cachedWithStream  whether a page with a stream open goes into the
//                     back/forward cache. Chromium takes it (the engine
//                     closes the stream at pagehide); Firefox decides before
//                     pagehide and does not take a page with a request open.
const differs = {
  chromium: { sends: 2, cachedWithStream: true },
  firefox: { sends: 10, cachedWithStream: false },
  webkit: { sends: 1, cachedWithStream: true },
}[name]
// How a browser's console says a response this run cut on purpose:
// Chromium's words, then WebKitGTK's. Firefox says nothing.
const networkError = /^log\.error: Failed to load resource: (net::ERR_(INCOMPLETE_CHUNKED_ENCODING|CONTENT_LENGTH_MISMATCH|EMPTY_RESPONSE|CONNECTION_RESET|CONNECTION_CLOSED)|Connection terminated unexpectedly)$/

// The whole run, whatever it waits for: it takes a minute or two, and three
// on a slow machine. Not `unref`: a run with nothing left to do and no end
// is ended by it too.
const runMs = Number(process.env.CLIENT_RUN_MS ?? 600000)
const runTimer = setTimeout(async () => {
  console.log(`FAIL  ${section} the run did not end within ${runMs} ms; the last check was: ${results.at(-1)?.name ?? 'none'}`)
  // The browser is stopped if it can be.
  await Promise.race([close(), sleep(10000)])
  process.exit(1)
}, runMs)

try {
  if (runs('A')) await sectionA()
  if (runs('B')) await sectionB()
  if (runs('C')) await sectionC()
  if (runs('D')) await sectionD()
  if (runs('E')) await sectionE()
  if (runs('F')) await sectionF()
  if (runs('G')) await sectionG()
  if (runs('H')) await sectionH()
  if (runs('J')) await sectionJ()
  if (runs('K')) await sectionK()
  if (runs('L')) await sectionL()
  if (runs('M')) await sectionM()
  if (runs('N')) await sectionN()
  if (runs('O')) await sectionO()
  if (runs('P')) await sectionP()
  if (runs('Q')) await sectionQ()
  if (runs('R')) await sectionR()
  if (runs('S')) await sectionS()
  if (runs('T')) await sectionT()
  if (runs('U')) await sectionU()
  if (runs('V')) await sectionV()
  if (runs('W')) await sectionW()
  if (runs('X')) await sectionX()
  if (runs('Y')) await sectionY()
  if (runs('Z')) await sectionZ()
  if (runs('AA')) await sectionAA()
  if (runs('I')) await sectionI()
} catch (error) {
  results.push({ section, name: 'the run', pass: false })
  console.log(`FAIL  ${section} the run stopped: ${error.stack ?? error}`)
}
await close()
clearTimeout(runTimer)
server.close()
const engine = fs.readFileSync(engineFile)
fs.rmSync(scratch, { recursive: true, force: true })
console.log(`\nengine (the stand-in's table): ${engine.length} bytes, ${zlib.gzipSync(engine, { level: 9 }).length} gzipped`)
const failed = results.filter((r) => !r.pass)
const bySection = {}
for (const r of results) { bySection[r.section] ??= [0, 0]; bySection[r.section][r.pass ? 0 : 1]++ }
console.log(`per section (passed, failed): ${JSON.stringify(bySection)}`)
console.log(`${results.length} checks: ${results.length - failed.length} passed, ${failed.length} failed`)
process.exit(failed.length === 0 && results.length > 0 ? 0 : 1)

async function sectionA() {
  section = 'A'
  control.reset(); streamRetryMs = 100; ctl.heartbeatMs = 300
  await open('/board')
  await untilServer(() => control.streams().some((s) => s.op === 'get_board'), 'the board stream')
  await until(`${record}.decisions.some((d) => d.reason.startsWith('the same sum'))`, 'the first event')
  check('the first event after the navigation is skipped by its sum (it repeats the document)', await js(`${record}.decisions.map((d) => d.reason)`), ['the same sum as the last event of this stream'])
  check('the document\'s js item ran once', await js('window.__liveRuns'), [1])
  // What a person does to the page.
  await js(`document.getElementById('more').open = true; document.getElementById('more2').open = true; document.getElementById('scroller').scrollTop = 200`)
  await js(`document.getElementById('memo').focus()`); await type('memo text')
  await js(`document.getElementById('draft').focus()`); await type('drafted')
  await js(`document.getElementById('plain').focus()`); await type('typed text')
  await js(`document.getElementById('plain').setSelectionRange(3, 5)`)
  const before = await decisions()
  control.commit(['board'], (db) => { db.board.version++; db.board.cards.push({ id: 'c2', text: 'Second card' }) })
  const decision = await nextDecision(before)
  check('a live whole-document event is applied', [decision.via, decision.apply, decision.actions], ['stream', true, ['apply']])
  await until(`document.getElementById('count').textContent === '2 cards'`, 'the new board')
  const kept = await js(`(() => { const a = document.activeElement; return {
    focus: a.id, selection: [a.selectionStart, a.selectionEnd], plain: document.getElementById('plain').value,
    memo: document.getElementById('memo').value, draft: document.getElementById('draft').value, draftSignal: kissly.debug.value('draft'),
    scroll: document.getElementById('scroller').scrollTop, cards: document.querySelectorAll('#cards li').length,
    h1: document.getElementById('title').textContent, bodyVersion: document.body.dataset.version } })()`)
  check('focus, the selection, typed text (plain input, bound input, textarea) and scroll are kept', kept,
    { focus: 'plain', selection: [3, 5], plain: 'typed text', memo: 'memo text', draft: 'drafted', draftSignal: 'drafted', scroll: 200, cards: 2, h1: 'Board 2', bodyVersion: '2' })
  check('the js item of the live render ran once more (a new answer)', await js('window.__liveRuns'), [1, 2])
  check('a <details> the person opened is closed by the event (the copied swap copies the server\'s attributes; for the guide)', await js(`document.getElementById('more').open`), false)
  check('a <details data-preserve-attr="open"> (the swap\'s own escape) stays open', await js(`document.getElementById('more2').open`), true)
  const head = await js(`({ title: document.title, link: document.querySelector('link[rel=stylesheet]').getAttribute('href'), style: getComputedStyle(document.body).getPropertyValue('--style-version').trim(), headScripts: document.querySelectorAll('head script').length })`)
  check('a whole document sets the title and leaves the rest of <head> (the stylesheet stays the first document\'s)', head, { title: 'Board (2)', link: '/style-1.css', style: '1', headScripts: 1 })
  check('the engine\'s own failure place survives the whole-document event', await js(`document.querySelectorAll('#engine-failure').length`), 1)
  // A second tab of the same profile on the same address. Firefox holds a
  // second request of an address until the first has ended, unless the
  // request says cache 'no-store', as the engine's do.
  const boards = () => control.streams().filter((s) => s.op === 'get_board').length
  const tab = await newPage()
  await tab.navigate(base + '/board')
  await untilServer(() => boards() === 2, 'the second tab\'s stream', 5000).catch(() => {})
  check('a second tab of the same live page has a stream of its own while the first\'s is open', boards(), 2)
  await tab.navigate('about:blank')
  await untilServer(() => boards() === 1, 'the second tab gone', 5000).catch(() => {})
}

async function sectionB() {
  section = 'B'
  control.reset(); streamRetryMs = 100; ctl.heartbeatMs = 300
  await open('/shop')
  check('before any stream, the inventory is the page\'s', await js(`document.getElementById('inventory').dataset.drawnBy`), 'page')
  let n = await start(`kissly.action.get_inventory(null, { filter: '' })`)
  check('a call of a live action opens its stream; its promise resolves at the first event', await settle(n), 'resolved')
  check('the stream\'s first event drew the inventory', await js(`document.getElementById('inventory').dataset.drawnBy ?? null`), null)
  check('what a stream drew is known by id in the engine\'s state, not marked on the element',
    [await js(`kissly.debug.state().owner`), await js(`[...document.getElementById('inventory').attributes].map((a) => a.name)`)],
    [{ inventory: 'get_inventory' }, ['id', 'data-filter', 'data-version']])
  for (const first of ['write', 'event', 'write', 'event']) {
    control.hold((i) => i.kind === 'call' && i.op === 'buy', { once: true })
    control.hold((i) => i.kind === 'event' && i.op === 'get_inventory', { once: true })
    const id = first === 'write' ? '1' : '2'
    const b0 = await decisions()
    n = await start(`kissly.action.buy('${ID(id)}', {})`)
    await control.waitHeld((i) => (i.kind === 'call' && i.op === 'buy') || (i.kind === 'event' && i.op === 'get_inventory'), 2)
    const [call] = control.held((i) => i.kind === 'call' && i.op === 'buy')
    const [event] = control.held((i) => i.kind === 'event')
    const ordered = first === 'write' ? [call, event] : [event, call]
    control.release(ordered[0]); await nextDecision(b0)
    control.release(ordered[1]); await nextDecision(b0 + 1)
    await settle(n)
    const want = ctl.db.inventory.items.find((x) => x.id === id).qty
    const got = await js(`({ qty: document.getElementById('qty-${id}').textContent, buyMarkup: document.querySelectorAll('[data-drawn-by=buy]').length, note: document.getElementById('buy-note').textContent, message: document.getElementById('shop-message').textContent })`)
    check(`buy(${id}), the ${first} answered first: the page is the newest state; the write's markup inside the live part is not applied; its markup beside it and its signal are`, got,
      { qty: String(want), buyMarkup: 0, note: `Bought ${id === '1' ? 'apple' : 'banana'}: ${want} left`, message: `Bought ${id === '1' ? 'apple' : 'banana'}` })
  }
  check('development says each markup it did not apply', (await reports()).filter((r) => r.startsWith('markup not applied (skip-drawn)')).length, 4)
  n = await start(`kissly.action.restock(null, {})`)
  await settle(n)
  await until(`document.getElementById('qty-1').textContent === '5'`, 'the restock event')
  check('a call\'s markup for the element a stream drew is not applied; the stream\'s event shows the change', [await js(`document.querySelectorAll('[data-drawn-by=restock]').length`), await text('#shop-message')], [0, 'Restocked'])
  n = await start(`kissly.action.restyle_shop(null, { keep: false })`)
  await settle(n)
  check('a call\'s markup for an element that holds the live part, with no place for it: not applied', [await js(`document.getElementById('shop-main').className`), await js(`!!document.getElementById('inventory')`)], ['v1', true])
  n = await start(`kissly.action.restyle_shop(null, { keep: true })`)
  await settle(n)
  check('a call\'s markup for an element that holds the live part, with a place for it: not applied either', await js(`({ cls: document.getElementById('shop-main').className, h: document.getElementById('shop-h').textContent, rows: document.querySelectorAll('#inventory li').length, stale: document.getElementById('inventory').textContent.includes('stale') })`), { cls: 'v1', h: 'Shop', rows: 3, stale: false })
  n = await start(`kissly.action.get_inventory(null, { filter: 'an' })`)
  await settle(n)
  check('a filter call replaces the stream; the filtered rows are drawn; the element stays the action\'s', [await js(`[...document.querySelectorAll('#inventory li')].map((l) => l.id)`), await js(`kissly.debug.state().owner`)], [['item-2'], { inventory: 'get_inventory' }])
  n = await start(`kissly.action.buy('${ID(2)}', {})`)
  await settle(n)
  await until(`document.getElementById('qty-2').textContent === '${ctl.db.inventory.items[1].qty}'`, 'the filtered stream\'s event')
  check('after the replacement a write\'s markup inside the live part is still not applied', await js(`document.querySelectorAll('[data-drawn-by=buy]').length`), 0)
}

async function sectionC() {
  section = 'C'
  control.reset()
  await open('/shop')
  const words = ['a', 'ab', 'abc']
  for (const permutation of [[0, 1, 2], [0, 2, 1], [1, 0, 2], [1, 2, 0], [2, 0, 1], [2, 1, 0]]) {
    const rule = control.hold((i) => i.kind === 'call' && i.op === 'search')
    const js0 = await js('(window.__searchJs || []).length')
    const signals0 = await js(`${record}.effects.filter((e) => e[0] === 'signals').length`)
    const started = []
    for (const q of words) started.push(await start(`kissly.action.search(null, { q: '${q}' })`))
    await control.waitHeld((i) => i.op === 'search', 3)
    const held = control.held((i) => i.op === 'search').sort((x, y) => x.info.order - y.info.order)
    control.unhold(rule)
    let b0 = await decisions()
    for (const k of permutation) { control.release(held[k]); await nextDecision(b0); b0++ }
    const states = []
    for (const n of started) states.push(await settle(n))
    const expected = []
    let newest = -1
    for (const k of permutation) if (k > newest) { expected.push(words[k]); newest = k }
    const got = await js(`({ q: document.getElementById('results').dataset.q, resultsFor: kissly.debug.value('resultsFor'), shown: document.getElementById('results-for').textContent,
      js: window.__searchJs.slice(${js0}), signals: ${record}.effects.filter((e) => e[0] === 'signals').slice(${signals0}).map((e) => e[1].resultsFor) })`)
    check(`answers in the order ${permutation.map((k) => words[k]).join(', ')}: the page is abc's; only answers not older than one applied ran their signals and js; every promise resolved`,
      { ...got, states }, { q: 'abc', resultsFor: 'abc', shown: 'abc', js: expected, signals: expected, states: ['resolved', 'resolved', 'resolved'] })
  }
  // One read action with another id, drawing the same element.
  const rule = control.hold((i) => i.kind === 'call' && i.op === 'select_item')
  const first = await start(`kissly.action.select_item('${ID(1)}', {})`)
  const second = await start(`kissly.action.select_item('${ID(2)}', {})`)
  await control.waitHeld((i) => i.op === 'select_item', 2)
  const [held1, held2] = control.held((i) => i.op === 'select_item').sort((x, y) => x.info.order - y.info.order)
  control.unhold(rule)
  control.release(held2); await settle(second)
  control.release(held1); await settle(first)
  check('rule 3 is by action, not by id: select 1 then 2, answered 2 then 1: the detail shows item 2, the one chosen last', await text('#detail'), 'Item 2')
  // A live filter typed quickly: each call replaces the stream.
  const rule2 = control.hold((i) => i.kind === 'first' && i.op === 'get_inventory')
  const filters = []
  for (const filter of ['a', 'an', 'ana']) filters.push(await start(`kissly.action.get_inventory(null, { filter: '${filter}' })`))
  // A request aborted before the browser sent it never reaches the server
  // (Firefox, where a fetch leaves the page's process later than in
  // Chromium): the last call's is the one that must be there.
  await untilServer(() => ctl.log.some((l) => l.kind === 'stream-open' && l.url === '/inventory?filter=ana'), 'the last filter\'s stream')
  await control.waitHeld((i) => i.kind === 'first' && i.op === 'get_inventory')
  control.unhold(rule2)
  for (const entry of control.held((i) => i.kind === 'first').reverse()) control.release(entry)
  const states = []
  for (const n of filters) states.push(await settle(n))
  check('a live filter typed quickly (a, an, ana): each call replaces the stream; the page is the last one\'s; every promise resolves (a replaced one with no answer)', [await js(`document.getElementById('inventory').dataset.filter`), states], ['ana', ['resolved', 'resolved', 'resolved']])
}

async function sectionD() {
  section = 'D'
  control.reset()
  await open('/items?shape=fragments&n=1')
  check('a document: [html(A), js(B), html(C), signals(D)]: B sees C and D\'s old value; then D', [await js('window.__order'), await js(`kissly.debug.value('d')`)], [[['C1', 'before']], 'after1'])
  let n = await start(`kissly.action.get_items(null, { shape: 'fragments', n: '2' })`)
  await settle(n)
  check('the same list as an event, in the order written: B sees C as it was before C\'s piece, and D\'s value from before; then D', [await js('window.__order'), await js(`kissly.debug.value('d')`)], [[['C1', 'before'], ['C1', 'after1']], 'after2'])
  await open('/items?shape=split&n=1')
  check('a document split over two html items is refused (by the SDK, naming the render): the server\'s failure document, no engine on it',
    await js(`({ title: document.title, failure: document.body.dataset.frameworkFailure, engine: document.querySelectorAll('script').length, reference: /^Reference: [0-9a-f]{32}$/.test(document.querySelector('p:last-of-type').textContent) })`),
    { title: 'This could not be done', failure: 'failed', engine: 0, reference: true })
  await open('/items?shape=fragments&n=1')
  n = await start(`kissly.action.get_items(null, { shape: 'split', n: '3' })`)
  await settle(n)
  check('the same list asked for by a call: the failure notice', await js(`document.getElementById('engine-failure').textContent.includes('Trying again will not help.')`), true)
  await open('/items?shape=edges&n=1')
  check('a document: adjacent items, an empty item, a trailing newline, CR LF in a textarea', await js(`({ x1: document.getElementById('x1').textContent, x2: document.getElementById('x2').textContent, x3: document.getElementById('x3').textContent, x4: document.getElementById('x4').value })`), { x1: '1-1', x2: '2-1', x3: 't1', x4: 'a1\nb\nc' })
  check('the answer script: a js value holding </script>, <!--, quotes and 30 KB arrives exact; a raw U+2028 from another SDK too', await js(`[window.__edge[0] === ${JSON.stringify(hostile)}, window.__edge[0].length, window.__edge[1] === 'raw\\u2028and\\u2029']`), [true, hostile.length, true])
  n = await start(`kissly.action.get_items(null, { shape: 'edges', n: '2' })`)
  await settle(n)
  const sentPage = pageMake()
  itemsPage.render({ status: 'ok', id: null, prefetched: { shape: 'edges', n: '2', hostile } }, sentPage)
  const sent = pageSeal(sentPage)
  const want = sent.map((item) => ({ kind: item.kind, text: item.kind === 'html' ? item.text.replace(/\r\n?/g, '\n') : item.text }))
  check('the event: the engine reads back every item with its boundary (adjacent, empty, a trailing newline; CR LF and CR as LF)', await js(`${record}.answers.at(-1).items`), want)
  check('the event applied: adjacent items each replaced their element; the textarea follows the copied swap', await js(`({ x1: document.getElementById('x1').textContent, x2: document.getElementById('x2').textContent, x3: document.getElementById('x3').textContent, x4: document.getElementById('x4').value })`), { x1: '1-2', x2: '2-2', x3: 't2', x4: 'a2\nb\nc' })
  check('the event\'s js values arrive exact', await js(`[window.__edge[2] === ${JSON.stringify(hostile)}, window.__edge[3] === 'raw\\u2028and\\u2029']`), [true, true])
  check('the empty item has no element and is not reported', (await reports()).filter((r) => r.includes('skip')).length, 0)
  // An answer is applied whole or not at all: its signals scripts are
  // checked against the page's before any of its markup is in place.
  await open('/items?shape=fragments&n=1')
  const whole = async (shape) => {
    const before = await decisions()
    const m = await start(`kissly.action.get_items(null, { shape: '${shape}', n: '7' })`)
    const settled = await settle(m)
    const decision = await nextDecision(before)
    return [settled, decision.apply, decision.reason, await text('#a span'), await text('#c'), await js(`kissly.debug.value('d')`), await js(`document.querySelectorAll('script[data-k-s]').length`)]
  }
  const stays = (reason) => ['resolved', false, 'refused whole: ' + reason, 'A1', 'C1', 'after1', 1]
  check('an answer that brings a signals script the page has: refused whole, nothing of it applied', await whole('script-twice'), stays('the signals script 1 is on this page twice'))
  check('... a second declaration of a live signal\'s name', await whole('name-twice'), stays('the signal "d" is declared twice on this page'))
  check('... a signals script the build never wrote', await whole('unknown'), stays('a signals script the build never wrote: data-k-s="99"'))
  check('... a list of first values that is not as long as the table says', await whole('count'), stays('the signals script 5 takes 2 first values from the server'))
  check('... a list that is not JSON (nothing but JSON.parse reads it)', await whole('not-json'), stays('the first values of the signals script 5 are not JSON'))
  check('... a first value that is not a boolean, a number or a string', await whole('not-a-value'), stays('the first value of "body" is not a boolean, a finite number or a string'))
  check('an answer whose later item replaces what its earlier item brought has the script once: applied', (await whole('replaced-in-answer')).slice(1), [true, 'applied', 'A1', '["n2","y"]inner7', 'replaced7', 2])
  check('... and its signals have the values of the item that first brought the script: the page is read after each piece, and a live signal is changed only by a signals piece', await js(`[kissly.debug.value('noteId'), kissly.debug.value('body')]`), ['n1', 'x'])
}

async function sectionE() {
  section = 'E'
  control.reset(); streamRetryMs = 100
  await open('/shop')
  control.hold((i) => i.op === 'search', { once: true })
  let n = await start(`kissly.action.search(null, { q: 'ab' })`)
  await control.waitHeld((i) => i.op === 'search')
  control.release(control.held((i) => i.op === 'search')[0], { cut: true })
  check('closed mid-way (a body with no length: its end to the browser): nothing applied; the promise rejects, not known', [await settle(n), await js(`document.getElementById('results').children.length`), await js(`kissly.debug.value('resultsFor')`)], [unknown('search', 'the response ended before its answer was whole (part of it came)'), 0, ''])
  control.hold((i) => i.op === 'search', { once: true })
  n = await start(`kissly.action.search(null, { q: 'ab' })`)
  await control.waitHeld((i) => i.op === 'search')
  control.release(control.held((i) => i.op === 'search')[0], { cut: true, reset: true })
  check('reset mid-way (a proxy, the network): nothing applied; the promise rejects, not known', [await settle(n), await js(`document.getElementById('results').children.length`), await js(`kissly.debug.value('resultsFor')`)], [unknown('search', 'the response was cut before its answer was whole (part of it came)'), 0, ''])
  const calls = (op) => ctl.log.filter((l) => l.kind === 'call' && l.op === op).length
  let c0 = calls('search')
  // The browser sends a request again by itself only on a connection it
  // reused: a call's answer closes its connection (as the server's does),
  // so one idle connection is made first, as a document or a file leaves.
  const idleConnection = () => js(`fetch('/style-0.css', { cache: 'no-store' }).then((r) => r.text())`)
  await idleConnection()
  control.hold((i) => i.op === 'search', { once: true, drop: true })
  n = await start(`kissly.action.search(null, { q: 'ab' })`)
  if (differs.sends > 1) {
    check('closed before any byte of a reply, once: the browser sends the GET again by itself, and the engine sees an answer (section 6)', [await settle(n), calls('search') - c0], ['resolved', 2])
    c0 = calls('board_add')
    const cards0 = ctl.db.board.cards.length
    await idleConnection()
    control.hold((i) => i.op === 'board_add', { once: true, drop: true })
    n = await start(`kissly.action.board_add(null, { text: 'once' })`)
    check('... a POST too: the write runs twice, which only the action\'s own rows can tell (section 6)', [await settle(n), calls('board_add') - c0, ctl.db.board.cards.length - cards0], ['resolved', 2, 2])
  } else {
    check('closed before any byte of a reply, once: this browser does not send the GET again: not known', [await settle(n), calls('search') - c0], [unknown('search', 'the connection failed'), 1])
    c0 = calls('board_add')
    const cards0 = ctl.db.board.cards.length
    await idleConnection()
    control.hold((i) => i.op === 'board_add', { once: true, drop: true })
    n = await start(`kissly.action.board_add(null, { text: 'once' })`)
    check('... nor a POST: the write ran once, and the page is not told whether it did', [await settle(n), calls('board_add') - c0, ctl.db.board.cards.length - cards0], [unknown('board_add', 'the connection failed'), 1, 1])
  }
  c0 = calls('search')
  await idleConnection()
  control.hold((i) => i.op === 'search', { times: differs.sends, drop: true })
  n = await start(`kissly.action.search(null, { q: 'ab' })`)
  check(`closed before any byte ${differs.sends} times (every resend of this browser too): not known, after ${differs.sends} requests`, [await settle(n), calls('search') - c0], [unknown('search', 'the connection failed'), differs.sends])
  await js('kissly.debug.options.replyBeginMs = 300')
  control.hold((i) => i.op === 'search', { once: true, early: true })
  n = await start(`kissly.action.search(null, { q: 'abc' })`)
  await control.waitHeld((i) => i.op === 'search')
  await sleep(700)
  check('a response that began (its headers and the first line of its event) is waited for past the time to begin (30 s, here 300 ms)', await promise(n), 'pending')
  control.release(control.held((i) => i.op === 'search')[0])
  check('... and applied when it comes', [await settle(n), await text('#results-for')], ['resolved', 'abc'])
  control.hold((i) => i.op === 'search', { once: true })
  n = await start(`kissly.action.search(null, { q: 'b' })`)
  await control.waitHeld((i) => i.op === 'search')
  check('no response begun within the time: not known', await settle(n, 3000), unknown('search', 'no response began within 300 ms'))
  const b0 = await decisions()
  control.release(control.held((i) => i.op === 'search')[0])
  await sleep(200)
  check('... and its answer, sent later, is never applied (the engine aborted the request)', [await decisions() - b0, await text('#results-for')], [0, 'abc'])
  await js('kissly.debug.options.replyBeginMs = 30000')
  control.hold((i) => i.op === 'search', { once: true })
  n = await start(`kissly.action.search(null, { q: 'ba' })`)
  await control.waitHeld((i) => i.op === 'search')
  control.release(control.held((i) => i.op === 'search')[0], { cutAfterEvent: true })
  check('a whole event, then the connection cut: applied and resolved (at the blank line, not at the end)', [await settle(n), await text('#results-for')], ['resolved', 'ba'])
  // The cut connection is gone before the next request is made: sent on
  // it, the browser would send that request a second time (section 6), and
  // the second would be answered whole.
  await sleep(150)
  control.hold((i) => i.op === 'search', { once: true })
  n = await start(`kissly.action.search(null, { q: 'bab' })`)
  await control.waitHeld((i) => i.op === 'search')
  const left = control.held((i) => i.op === 'search')[0]
  control.release(left, { open: true })
  check('a whole event on a response the server then leaves open: applied and resolved at the blank line, the response still open (one request, not ended)',
    [await settle(n, 2000).catch(() => 'pending'), await text('#results-for'), ctl.log.filter((l) => l.url === '/search?q=bab').length, left.ended()], ['resolved', 'bab', 1, false])
  left.end()
  n = await start(`kissly.action.get_inventory(null, { filter: '' })`)
  await settle(n)
  control.hold((i) => i.kind === 'event' && i.op === 'get_inventory', { once: true })
  const opens = streamOpens()
  const b1 = await decisions()
  n = await start(`kissly.action.buy('${ID(3)}', {})`)
  await settle(n)
  await control.waitHeld((i) => i.kind === 'event')
  control.release(control.held((i) => i.kind === 'event')[0], { cut: true })
  await untilServer(() => streamOpens() > opens, 'the reopened stream')
  await until(`document.getElementById('qty-3').textContent === '4'`, 'the newest inventory')
  check('a live event cut mid-way applies nothing; the stream is opened again and its first event shows the newest state', await js(`${record}.decisions.slice(${b1}).map((d) => d.via + ':' + d.reason)`), ['call:applied', 'stream:applied'])
}

async function sectionF() {
  section = 'F'
  control.reset(); streamRetryMs = 100
  await open('/shop')
  let n = await start(`kissly.action.fail(null, {})`); await settle(n)
  n = await start(`kissly.action.fail(null, {})`)
  check('a failure\'s promise rejects: nothing was changed', await settle(n), unchanged('fail'))
  check('two failures in a row leave one notice, the second, at the end of <body>', await js(`({ count: document.querySelectorAll('#engine-failure').length, text: document.getElementById('engine-failure').textContent, last: document.body.lastElementChild.id })`), { count: 1, text: `This could not be done Nothing was changed. Trying again will not help. Reference: ${ctl.references.toString(16).padStart(32, '0')}`, last: 'engine-failure' })
  n = await start(`kissly.action.gone(null, {})`)
  check('an address no route takes: "This could not be done", rejected', [await settle(n), await text('#engine-failure')], [unchanged('gone'), 'This could not be done Nothing was changed.'])
  await open('/own-failure')
  n = await start(`kissly.action.fail(null, {})`); await settle(n)
  check('a page with its own #engine-failure gets the notice there', await js(`({ count: document.querySelectorAll('#engine-failure').length, after: document.getElementById('engine-failure').previousElementSibling.id, text: document.getElementById('engine-failure').textContent.includes('Trying again will not help.') })`), { count: 1, after: 'top', text: true })
  await open('/board')
  await untilServer(() => control.streams().some((s) => s.op === 'get_board'), 'the board stream')
  n = await start(`kissly.action.fail(null, {})`); await settle(n)
  const b0 = await decisions()
  control.commit(['board'], (db) => { db.board.version++; db.board.cards.push({ id: 'c9', text: 'x' }) })
  await nextDecision(b0)
  check('a stream\'s whole-document event does not delete the engine\'s notice', await js(`({ count: document.querySelectorAll('#engine-failure').length, text: document.getElementById('engine-failure').textContent.includes('Trying again will not help.') })`), { count: 1, text: true })
  check('a write\'s notice is applied on a live whole-document page (no stream draws #engine-failure)', await js(`${record}.decisions.filter((d) => d.op === 'fail').map((d) => d.actions)`), [['apply']])
  const requests = () => ctl.log.filter((l) => l.kind === 'stream-request').length
  let r0 = requests()
  ctl.build = 'f'.repeat(32)
  n = await start(`kissly.action.board_add(null, { text: 'late' })`)
  check('a page of another build: its call is not run, the out-of-date notice, rejected', [await settle(n), await text('#engine-failure'), ctl.db.board.cards.some((c) => c.text === 'late')], [unchanged('board_add'), 'This page is out of date. Nothing was changed. Reload to continue.', false])
  control.kill()
  await sleep(500)
  check('... and its stream is not opened again', requests() - r0, 0)
  ctl.build = ctl.engineBuild
  await open('/board')
  await untilServer(() => control.streams().some((s) => s.op === 'get_board'), 'the board stream')
  ctl.build = 'e'.repeat(32)
  control.kill()
  await until(`document.getElementById('engine-failure').textContent.includes('out of date')`, 'the out-of-date notice on the stream')
  r0 = requests()
  await sleep(500)
  check('a deploy under a live page: the reopening gets the notice, and nothing opens again', requests() - r0, 0)
  ctl.build = ctl.engineBuild
}

async function sectionG() {
  section = 'G'
  control.reset(); streamRetryMs = 50; ctl.heartbeatMs = 200
  await open('/board')
  await untilServer(() => control.streams().some((s) => s.op === 'get_board'), 'the board stream')
  await harvest(current)
  const errors0 = consoleErrors.length
  for (let k = 0; k < 10; k++) {
    const opened = streamOpens('get_board')
    control.kill()
    await untilServer(() => streamOpens('get_board') > opened && control.streams().length > 0, 'a reopening')
    await until(`${record}.decisions.length >= ${k + 2}`, 'its first event')
  }
  check('the stream ended by the server 10 times: opened again 10 times; the live render\'s js ran once (the document\'s), not at each reopening', [streamOpens('get_board'), await js('window.__liveRuns')], [11, [1]])
  check('every first event after a reopening was skipped by its sum', await js(`${record}.decisions.map((d) => d.reason)`), Array(11).fill('the same sum as the last event of this stream'))
  await harvest(current)
  check('a stream the server ends with the terminating chunk logs no error in the browser', consoleErrors.slice(errors0).map((e) => e.line), [])
  check('development says nothing of the first events skipped by their sum: the design\'s course, not a fault', (await reports()).filter((r) => r.startsWith('answer ignored')), [])
  const later = 'the same sum as the previous event of this stream instance (a server sends no unchanged re-render)'
  const repeated = await decisions()
  control.repeat((stream) => stream.route.op === 'get_board')
  await until(`${record}.decisions.length > ${repeated}`, 'the repeated event')
  check('an event the server sends twice in one stream is skipped, and development says so', [await js(`${record}.decisions.slice(${repeated}).map((d) => d.reason)`), (await reports()).filter((r) => r.startsWith('answer ignored'))],
    [[later], [`answer ignored: ${later}`]])
  control.commit(['board'], (db) => { db.board.version++ })
  await until(`window.__liveRuns.length === 2`, 'the new answer\'s js')
  for (let k = 0; k < 3; k++) { const opened = streamOpens(); control.kill(); await untilServer(() => streamOpens() > opened, 'a reopening'); await sleep(100) }
  check('a new answer runs its js once; three more reopenings run nothing', await js('window.__liveRuns'), [1, 2])
  const heartbeats = await decisions()
  await sleep(500)
  check('heartbeats apply nothing', await decisions(), heartbeats)
  await open('/shop')
  let n = await start(`kissly.action.get_inventory(null, { filter: '' })`); await settle(n)
  n = await start(`kissly.action.get_inventory(null, { filter: 'an' })`); await settle(n)
  const l0 = ctl.log.length
  control.kill()
  await untilServer(() => ctl.log.slice(l0).some((l) => l.kind === 'stream-open'), 'the reopening')
  check('after a replacement by a filter call, the reopening asks the filtered request, with order 0', ctl.log.slice(l0).filter((l) => l.kind === 'stream-request').map((l) => [l.url, l.order]), [['/inventory?filter=an', 0]])
  check('the server holds one stream for the key', control.streams().map((s) => s.url), ['/inventory?filter=an'])
  await sleep(200)
  check('the live part\'s js ran once per distinct answer ("" first, then "an"); the reopening ran nothing', await js('window.__invRuns'), ['1:', '1:an'])
  ctl.keepReplacedUntilReleased = true
  control.hold((i) => i.kind === 'event' && i.op === 'get_inventory', { once: true })
  control.commit(['inventory'], (db) => { db.inventory.items[1].qty = 41; db.inventory.version++ })
  await control.waitHeld((i) => i.kind === 'event')
  const old = control.held((i) => i.kind === 'event')[0]
  n = await start(`kissly.action.get_inventory(null, { filter: 'a' })`); await settle(n)
  const b0 = await decisions()
  control.release(old)
  await sleep(300)
  check('an event of the replaced stream, released after the replacement, is not applied', [await js(`${record}.decisions.slice(${b0}).map((d) => d.reason)`), await js(`document.getElementById('inventory').dataset.filter`)], [[], 'a'])
  ctl.keepReplacedUntilReleased = false
  // Two events in one chunk; the first's js replaces the stream, so the
  // second is of a replaced instance (rule 1).
  control.hold((i) => i.kind === 'first' && i.op === 'get_inventory', { once: true })
  n = await start(`kissly.action.get_inventory(null, { filter: 'replace' })`)
  await control.waitHeld((i) => i.kind === 'first')
  control.commit(['inventory'], (db) => { db.inventory.version++ })
  const b1 = await decisions()
  control.release(control.held((i) => i.kind === 'first')[0])
  await settle(n)
  await until(`document.getElementById('inventory').dataset.filter === 'a'`, 'the replacing stream')
  await sleep(200)
  check('two events read in one chunk, the first replacing the stream: the second is ignored, and the page is the replacing stream\'s',
    [await js(`${record}.decisions.slice(${b1}).map((d) => d.reason)`), await js(`document.getElementById('inventory').dataset.filter`)],
    [['applied', 'rule 1: an event of a replaced or closed stream', 'applied'], 'a'])
  // A refusal for room: the call waits through the retries, each the call.
  ctl.streamsPerVisitor = 0; ctl.refuseRetryMs = 100
  const l1 = ctl.log.length
  n = await start(`kissly.action.get_inventory(null, { filter: 'ban' })`)
  await untilServer(() => ctl.log.slice(l1).filter((l) => l.kind === 'stream-refused').length >= 2, 'two refusals')
  const waiting = await promise(n)
  ctl.streamsPerVisitor = 4
  check('a stream refused for room: the call\'s promise waits through the retries and resolves at its first event; every request until then carries its order',
    [waiting, await settle(n), [...new Set(ctl.log.slice(l1).filter((l) => l.kind === 'stream-request').map((l) => l.order))].map((o) => o > 0), await js(`document.getElementById('inventory').dataset.filter`)],
    ['pending', 'resolved', [true], 'ban'])
  // A live call whose first page cannot be given is a call that failed:
  // its notice, then the end of the answer. The promise rejects, the
  // call is not sent again, and no stream of its key is opened again.
  ctl.throwIn.add('get_inventory')
  const l2 = ctl.log.length
  n = await start(`kissly.action.get_inventory(null, { filter: 'thrown' })`)
  const settled = await settle(n)
  await sleep(600)
  ctl.throwIn.delete('get_inventory')
  const after = ctl.log.slice(l2)
  check('a live call that failed: rejected, its notice shown, sent once, no stream opened again',
    [settled, await js(`document.getElementById('engine-failure')?.dataset.frameworkFailure ?? null`),
      after.filter((l) => l.kind === 'stream-request').length, after.filter((l) => l.kind === 'stream-call-failed').length,
      await js(`${record}.decisions.at(-1).reason`), await js(`kissly.debug.state().streams.get_inventory?.open ?? null`)],
    [unchanged('get_inventory'), 'failed', 1, 1, 'a live call answered with the notice: no stream opened', false])
  // A stream's request answered once, as the server answers one over
  // HTTP/1.0: the `retry` beside its event is the wait before the engine
  // asks again. The engine's own wait is 50 ms here; the server says 600.
  control.reset(); ctl.pollRetryMs = 600
  await open('/board')
  const polled = () => ctl.log.filter((l) => l.kind === 'stream-polled')
  await untilServer(() => polled().length >= 1, 'the first poll')
  await sleep(350)
  const early = polled().length
  control.commit(['board'], (db) => { db.board.version++ })
  await untilServer(() => polled().length >= 3, 'the third poll', 5000)
  const gaps = polled().slice(0, 3).map((l, k, all) => (k === 0 ? null : l.at - all[k - 1].at >= 550)).slice(1)
  await until(`window.__liveRuns.length === 2`, 'the poll\'s new answer')
  check('a stream answered once with a retry beside its event (HTTP/1.0): the engine asks again after the server\'s wait, not its own; each answer is applied as a stream\'s event; no stream is held',
    [early, gaps, await js('window.__liveRuns'), control.streams().length, [...new Set(polled().map((l) => l.order))]],
    [1, [true, true], [1, 2], 0, [0]])
  ctl.pollRetryMs = null
}

async function sectionH() {
  section = 'H'
  control.reset(); streamRetryMs = 100; ctl.heartbeatMs = 300
  await open('/board')
  await untilServer(() => control.streams().some((s) => s.op === 'get_board'), 'the board stream')
  const opened = streamOpens()
  await js('window.__mark = 1')
  await navigate(base + '/own-failure')
  await until(`window.__mark === undefined && location.pathname === '/own-failure' && window.kissly && kissly.ready`, 'away')
  await sleep(300)
  const reasons0 = bfcacheNotUsed.length
  await back()
  await until(`location.pathname !== '/own-failure' && document.readyState === 'complete'`, 'back')
  await sleep(400)
  const restored = (await js('window.__mark === 1')) && (await js('window.__shows.at(-1)')) === true
  check(differs.cachedWithStream
    ? 'a live page (its stream closed by the engine as it went) enters the back/forward cache and is restored'
    : 'a live page with its stream open is not taken into this browser\'s back/forward cache (decided before pagehide): going back loads it again',
  { restored, reasons: bfcacheNotUsed.slice(reasons0) }, { restored: differs.cachedWithStream, reasons: [] })
  await untilServer(() => control.streams().some((s) => s.op === 'get_board'), 'the reopened stream')
  check('its stream was closed when it went in and opened again when it came back', [ctl.log.some((l) => l.kind === 'stream-close' && l.why === 'client'), streamOpens() - opened], [true, 1])
  await sleep(200)
  check('the reopened stream\'s first event repeats nothing', await js(`${record}.decisions.at(-1).reason`), 'the same sum as the last event of this stream')
  // Between two openings no request is open: every browser caches the page,
  // and the engine opens the stream when it comes back, not at the timer.
  ctl.retryMs = 60000
  await open('/board')
  await untilServer(() => control.streams().some((s) => s.op === 'get_board'), 'the board stream')
  await until(`${record}.decisions.length >= 1`, 'its first event')
  ctl.retryMs = 100
  control.kill()
  await sleep(300)
  const opened2 = streamOpens()
  await js('window.__mark = 2')
  await navigate(base + '/own-failure')
  await until(`window.__mark === undefined && location.pathname === '/own-failure' && window.kissly && kissly.ready`, 'away')
  await sleep(300)
  await back()
  await until(`location.pathname !== '/own-failure' && document.readyState === 'complete'`, 'back')
  await untilServer(() => streamOpens() > opened2, 'the stream opened at the return')
  check('a live page left between two openings of its stream is restored from the cache in every browser, and its stream opened when it comes back',
    [await js('window.__mark === 2'), await js('window.__shows.at(-1)'), streamOpens() - opened2], [true, true, 1])
}

async function sectionJ() {
  section = 'J'
  control.reset()
  await open('/big')
  check('the page holds 1,020 elements in its grid', await js(`document.querySelectorAll('#grid *').length`), 1020)
  for (let k = 1; k <= 20; k++) { const n = await start(`kissly.action.refresh_grid(null, { n: ${k} })`); await settle(n) }
  const callMs = await js(`${record}.applyMs.slice(-20)`)
  check('20 calls applied', await js(`document.getElementById('grid').dataset.n`), '20')
  await open('/live-big')
  await untilServer(() => control.streams().some((s) => s.op === 'get_live_big'), 'the stream')
  await js(`document.getElementById('typed').focus()`); await type('kept')
  for (let k = 1; k <= 20; k++) {
    const b0 = await decisions()
    control.commit(['big'], (db) => { db.big.version++ })
    await nextDecision(b0)
  }
  const liveMs = await js(`${record}.applyMs.slice(-20)`)
  check('20 live whole-document events applied; typed text kept', [await js(`document.getElementById('grid').dataset.n`), await js(`document.getElementById('typed').value`)], ['20', 'kept'])
  const median = (xs) => { const sorted = [...xs].sort((a, b) => a - b); return +((sorted[9] + sorted[10]) / 2).toFixed(2) }
  note('applying a call\'s answer (a 1,020-element #grid), ms', { median: median(callMs), max: +Math.max(...callMs).toFixed(2) })
  note('applying a live whole-document event (1,020 elements), ms', { median: median(liveMs), max: +Math.max(...liveMs).toFixed(2) })
}

async function sectionK() {
  section = 'K'
  control.reset()
  await open('/note')
  const page = () => js(`({ body: document.getElementById('body').value, left: document.getElementById('left').textContent,
    disabled: document.getElementById('save').disabled, href: document.getElementById('view').getAttribute('href'),
    message: document.getElementById('note-message').textContent, sending: kissly.debug.value('sending') })`)
  check('the first fill: a textarea from its signal, a function of a signals script, a true-or-false attribute, an attribute of text and an expression', await page(),
    { body: 'first', left: '15', disabled: false, href: '/n/n1/view', message: '', sending: false })
  await js(`(() => { const box = document.getElementById('body'); box.focus(); box.setSelectionRange(box.value.length, box.value.length) })()`)
  await type(' draft')
  check('typing assigns the signal in the handler and redraws what reads it at once', await page(),
    { body: 'first draft', left: '9', disabled: false, href: '/n/n1/view', message: '', sending: false })
  control.hold((i) => i.op === 'save_note', { once: true })
  const location0 = await js('location.href')
  await js(`document.getElementById('save').click()`)
  await control.waitHeld((i) => i.op === 'save_note')
  check('the submit runs the script\'s function, which calls the action; while it is in flight the button is disabled; the browser\'s own submit is stopped', [await js(`kissly.debug.value('sending')`), await js(`document.getElementById('save').disabled`), await js('location.href')], [true, true, location0])
  control.release(control.held((i) => i.op === 'save_note')[0])
  await until(`document.getElementById('note-message').textContent !== ''`, 'the saved message')
  await until(`kissly.debug.value('sending') === false`, 'the end of the save')
  check('the write\'s render sets signals: the message and an empty body; the textarea\'s value follows; after await, sending is false and the empty body disables the button', await page(),
    { body: '', left: '20', disabled: true, href: '/n/n1/view', message: 'Saved: first draft', sending: false })
  check('the server received the body the signal held', ctl.db.notes, ['first draft'])
}

async function sectionR() {
  section = 'R'
  control.reset()
  // The document's end is held back until the browser has dispatched both
  // images' events: the engine fills the page at the document's end, so
  // they come before it. Sent whole, Firefox dispatches them after it.
  ctl.documentUntil = '<button id="plain"'
  const opening = open('/events')
  opening.catch(() => {})
  await until(`location.pathname === '/events' && window.__marked.includes('load:ok') && window.__marked.includes('error:bad')`, 'the browser\'s dispatch of the images\' load and error')
  check('the images\' events are dispatched, and the page is not filled yet', await js(`[document.readyState, window.kissly.ready]`), ['loading', false])
  ctl.documentRest()
  await opening
  const seen = async () => (await text('#seen')).trim().split(' ').filter((x) => x !== '').sort()
  // The page's preload counts what the browser dispatches, before the
  // engine: a wait that times out is the browser's, and a mark missing
  // below is the engine's.
  await until(`document.getElementById('seen').textContent.split(' ').some((mark) => mark.startsWith('load:'))`, 'the window\'s load')
  check('an image\'s load and another\'s error from before the first fill ran their handlers after it, and <body>\'s load ran for the window\'s, `this` the window',
    await seen(), ['img-error:bad', 'img-load:ok', 'load:true'])
  await js(`window.dispatchEvent(new Event('resize'))`)
  await js(`location.hash = 'here'`)
  await until(`document.getElementById('seen').textContent.includes('hashchange:')`, 'the hash change')
  check('<body>\'s resize and hashchange are the window\'s', (await seen()).filter((x) => /^(resize|hashchange)/.test(x)), ['hashchange:true', 'resize:true'])
  const windows = await js('kissly.debug.windowEvents()')
  const named = ['afterprint', 'beforeprint', 'beforeunload', 'blur', 'error', 'focus', 'hashchange', 'languagechange', 'load', 'message', 'offline', 'online', 'pagehide', 'pageshow', 'popstate', 'resize', 'scroll', 'storage', 'unhandledrejection', 'unload']
  check('which events of <body> are the window\'s is asked of the browser: every one HTML names that this browser has, and no event of an element', [named.filter((x) => !windows.includes(x)), ['click', 'input', 'keydown', 'submit', 'change'].filter((x) => windows.includes(x))], [[], []])
  check('asking left no handler on the window', await js(`(() => { const set = []; for (const name in window) if (name.startsWith('on') && window[name] !== null) set.push(name); return set })()`), [])
  check('the body element itself listens for none of them', await js(`(() => { const before = document.getElementById('seen').textContent; document.body.dispatchEvent(new Event('resize')); return document.getElementById('seen').textContent === before })()`), true)
  const errors0 = await js(`${record}.errors.length`)
  await js(`document.getElementById('plain').click()`)
  check('a plain handler that throws is reported once, what it did before stays', [await js(`${record}.errors.slice(${errors0})`), (await seen()).includes('plain')], [['plain threw'], true])
  await js(`document.getElementById('later').click()`)
  await until(`${record}.errors.length > ${errors0 + 1}`, 'the awaiting handler\'s failure')
  check('a handler that awaits and then throws is reported the same way', [await js(`${record}.errors.slice(${errors0 + 1})`), (await seen()).includes('later')], [['later threw'], true])
  check('development says both on the page, at the place the build gave the handler', (await reports()).filter((r) => r.startsWith('a handler threw')), ['a handler threw (at pages/form.js:50:20): Error: plain threw', 'a handler threw: Error: later threw'])
  await js(`document.getElementById('plain').click()`)
  check('... the same words once, whatever the clicks', (await reports()).filter((r) => r.startsWith('a handler threw')).length, 2)
  await js(`void Promise.reject(new Error('left alone'))`)
  await until(`document.getElementById('engine-development').textContent.includes('left alone')`, 'the report of a promise nobody waits for')
  check('a promise that nobody waits for is said too', (await reports()).at(-1), 'a promise that nobody waits for failed (`await` it, or catch it): Error: left alone')
  const location0 = await js('location.href')
  await js(`document.getElementById('stay').click()`)
  await sleep(100)
  check('a plain handler\'s `return false` stops the link', [await js('location.href'), (await seen()).includes('stay')], [location0, true])
  // The failures above are the test's own.
  for (let i = logs.length - 1; i >= 0; i--) if (/a handler threw|left alone/.test(logs[i])) logs.splice(i, 1)
}

async function sectionS() {
  section = 'S'
  control.reset()
  await open('/table')
  const kept = await js(`({ tbody: document.querySelector('#rows tbody').firstChild.nodeType, before: document.getElementById('rows').previousSibling.data.trim() })`)
  check('the parser moved the text of a {{ }} written straight in a table\'s body out of the table, and left its markers', kept, { tbody: 8, before: 'first' })
  const told = (await reports()).filter((r) => r.startsWith('a {{ }} where a browser keeps no text'))
  check('in development the engine says so, naming the {{ }} and the element, for the table\'s body and the select; not for a cell, an option or a paragraph',
    told.map((r) => r.slice(r.lastIndexOf(': ') + 2)).sort(), ['{{ }} 20 in <select>', '{{ }} 20 in <tbody>'])
}

async function sectionT() {
  section = 'T'
  control.reset()
  await open('/markers')
  // The events are the test's: the images load nothing. Firefox once
  // dispatched the error of one of two broken images and never the
  // other's (2026-12-31). The browser's own are section R's. The one that
  // has a handler comes last: another's would have run before it.
  await until('kissly.ready', 'the engine')
  await js(`for (const [id, type] of [['other-handler', 'error'], ['other-event', 'load'], ['own', 'error']]) document.getElementById(id).dispatchEvent(new Event(type))`)
  await js(`document.getElementById('other-element').click()`)
  await until(`document.getElementById('seen').textContent.includes('img-error:own')`, 'the image\'s own handler')
  const seen = (await text('#seen')).trim().split(' ').filter((x) => x !== '').sort()
  check('a handler runs for a marker on the element and event the build wrote it for, and for no other: not another handler\'s marker on an image that fails, not the image\'s handler for another event, not a link\'s handler on a button',
    seen, ['img-error:own'])
  check('a bound attribute\'s marker on another element binds nothing; a text marker naming an attribute\'s part is left as written; two markers for one attribute bind neither',
    await js(`({ own: document.getElementById('own-attribute').title, other: document.getElementById('other-attribute').title, text: document.getElementById('part-as-text').textContent, href: document.getElementById('twice-two').getAttribute('href') })`),
    { own: 'seen: img-error:own ', other: 'as written', text: 'as written', href: '/as-written' })
  const told = (await reports()).map((r) => r.slice(0, r.indexOf(': ')))
  check('in development each is said',
    ['a handler\'s marker on another element or event than the build wrote it for (nothing runs)', 'a bound attribute\'s marker on another element than the build wrote it for (nothing bound)', 'a {{ }}\'s marker where the build did not write it (left as the server wrote it)', 'two markers bind one attribute of an element (neither bound)'].filter((kind) => !told.includes(kind)), [])
  const before = (await reports()).length
  const n = await start(`kissly.action.get_markers(null, { part: '1' })`)
  await settle(n)
  const missing = (await reports()).slice(before).filter((r) => r.startsWith('a marker the server sent is not in the page'))
  check('in development a marker the server sent and the browser dropped (a <caption> outside a table, the content of a <template>) is reported, naming its piece; one that arrived is not',
    missing.map((r) => r.slice(r.lastIndexOf(': ') + 2)).sort(),
    ['the bound attribute 11', 'the handler onclick 25 (pages/form.js:50:20)', 'the {{ }} 20 (pages/form.js:53:14)'])
  await js(`document.getElementById('part-ok').click()`)
  check('the marker that arrived runs its handler', (await text('#seen')).includes('plain'), true)
  for (let i = logs.length - 1; i >= 0; i--) if (/a handler threw/.test(logs[i])) logs.splice(i, 1)
}

async function openPast(url) {
  if (current !== null) await harvest(current)
  current = section + ' ' + url
  await js('window.__old = true').catch(() => {})
  await navigate(base + url)
  const start = performance.now()
  while (performance.now() - start < 4000) {
    try { if (await js(`!window.__old && typeof window.kissly === 'object' && kissly.ready === true`)) return true } catch {}
    await sleep(15)
  }
  return false
}

async function sectionL() {
  section = 'L'
  control.reset()
  await open('/shop')
  // Every property a form and a document have, in this browser.
  const names = await js(`(() => { const of = (start) => { const names = new Set(); for (let p = start; p !== null; p = Object.getPrototypeOf(p)) for (const n of Object.getOwnPropertyNames(p)) names.add(n); return [...names].sort() }
    return { form: of(HTMLFormElement.prototype), document: of(Object.getPrototypeOf(document)) } })()`)
  note('properties a form\'s controls can shadow, and a document\'s named elements', [names.form.length, names.document.length])
  ctl.db.clobber.form = names.form
  ctl.db.clobber.document = names.document
  const started = await openPast('/clobber')
  check('a page whose form has a control named for every property of a form, and an image named for every property of a document: the engine starts',
    [started, started && await js(`[${past.text('cf-v')}, ${past.byId('engine-error')} === null]`)], [true, ['old', true]])
  let n = await start(`kissly.action.clobber_swap(null, {})`)
  check('... an answer\'s markup for that form is applied, its bound attribute and its text redrawn',
    [await settle(n), await js(`[${past.text('cf-v')}, ${past.attribute('cf', 'class')}, ${past.text('c-message')}]`), await js(`${record}.decisions.at(-1).actions`)],
    ['resolved', ['new', 'm-swapped', 'swapped'], ['apply']])
  const location0 = await js('location.href')
  await js(`HTMLElement.prototype.click.call(${past.byId('cf-go')})`)
  await sleep(200)
  check('... its submit handler runs, and the browser\'s own submit is stopped', [await js(`kissly.debug.value('q')`), await js('location.href')], ['submitted', location0])
  n = await start(`kissly.action.clobber_document(null, {})`)
  check('... a whole document carrying the same names is applied: its body and its title',
    [await settle(n), await js(`[${past.text('cf-v')}, ${past.title}]`)], ['resolved', ['doc', 'Clobber doc']])
  check('... and nothing failed on the way', await js(`${record}.errors`), [])
  // Rule 2 through a form: the stream's element is a form holding a control
  // named `id`, or holds one.
  for (const shape of ['div', 'form']) {
    control.reset()
    await open(`/clobber?shape=${shape}`)
    n = await start(`kissly.action.get_clobber_live(null, { shape: '${shape}' })`); await settle(n)
    control.hold((i) => i.kind === 'call' && i.op === 'clobber_write', { once: true })
    n = await start(`kissly.action.clobber_write(null, {})`)
    await control.waitHeld((i) => i.op === 'clobber_write')
    control.commit(['clobber'], (db) => { db.clobber.qty--; db.clobber.version++ })
    await until(`document.getElementById('lqty').textContent === '3'`, 'the stream\'s newest')
    control.release(control.held((i) => i.op === 'clobber_write')[0])
    await settle(n)
    check(`rule 2 where the live part ${shape === 'form' ? 'is a form' : 'holds a form'} with a control named "id": an older write's markup, answered after the stream's newer event, is not applied`,
      [await text('#lqty'), await js(`${record}.decisions.at(-1).actions`)], ['3', ['skip-drawn']])
  }
  control.reset()
  const rooted = await openPast('/clobber?root=kissly')
  check('<html id="kissly"> (the window\'s name for it is `kissly`): the engine still starts', [rooted, rooted && await js(`[typeof kissly.action, ${past.text('cf-v')}]`)], [true, ['object', 'old']])
  // The sources: no read of such a property but through src/dom.js.
  const source = path.join(import.meta.dirname, '..', 'src')
  const found = []
  for (const file of ['engine.js', 'repaint.js', 'vendor/morph.js', 'dom.js']) {
    const text = fs.readFileSync(path.join(source, file), 'utf8')
    for (const { line, receiver, property } of shadowed(text, [...names.form, ...names.document])) found.push(`${file}:${line} ${receiver}.${property}`)
  }
  check('the engine\'s sources read no property a form or a document has, but through src/dom.js or from an object of the engine\'s own (shadow_lint.js)', found, [])
  const others = fs.readdirSync(source).filter((file) => file.endsWith('.js') && !['engine.js', 'repaint.js', 'dom.js'].includes(file))
  check('... and its other modules name no part of the DOM at all', others.map((file) => [file, pure(fs.readFileSync(path.join(source, file), 'utf8'))]),
    [['arrival.js', null], ['pack.js', null], ['wire.js', null]])
  check('... and the lint finds one that is planted', shadowed('const a = 1 // x.id\nif (form.id === `${top.name}`) e.parentElement?.closest("x.id")\n', names.form).map((f) => `${f.line} ${f.receiver}.${f.property}`),
    ['2 form.id', '2 top.name', '2 e.parentElement', '2 parentElement.closest'])
}

async function sectionM() {
  section = 'M'
  control.reset(); streamRetryMs = 100
  await open('/shop')
  await js('kissly.debug.options.replyBeginMs = 400')
  // Headers and no byte of a body: Chromium gives the response at once,
  // Firefox gives a chunked one's at its first byte. The engine's clock
  // runs to the first byte in both.
  control.hold((i) => i.op === 'search', { once: true, headersOnly: true })
  let n = await start(`kissly.action.search(null, { q: 'a' })`)
  await control.waitHeld((i) => i.op === 'search')
  check('headers and no byte of a body within the time to begin: not known, in every browser', await settle(n, 3000).catch(() => 'pending'), unknown('search', 'no response began within 400 ms'))
  control.release(control.held((i) => i.op === 'search')[0])
  // A live call whose response began and whose first event does not come.
  control.hold((i) => i.kind === 'first' && i.op === 'get_inventory', { once: true })
  let l0 = ctl.log.length
  n = await start(`kissly.action.get_inventory(null, { filter: 'slow' })`)
  await control.waitHeld((i) => i.kind === 'first')
  // The stream's headers and a heartbeat, ahead of its first event.
  control.raw((s) => s.route.op === 'get_inventory', ':\n\n')
  // Past the time to begin even where a page that is not in front has its
  // timers held to a second (Firefox, after section A's second tab).
  await sleep(1800)
  check('a live call whose stream began (a heartbeat) and has not answered is waited for past the time to begin', await promise(n), 'pending')
  control.kill()
  control.release(control.held((i) => i.kind === 'first')[0])
  check('... and when that response ends without the answer, its time being up, the call has no reply', await settle(n, 3000).catch(() => 'pending'), unknown('get_inventory', 'no answer within 400 ms'))
  await until(`document.getElementById('inventory').dataset.filter === 'slow'`, 'the stream, opened again')
  check('... while its stream goes on as the page\'s: opened again with order 0, and drawn', ctl.log.slice(l0).filter((l) => l.kind === 'stream-request').map((l) => l.order > 0), [true, false])
  // A stream refused past the call's time.
  ctl.streamsPerVisitor = 0; ctl.refuseRetryMs = 100
  l0 = ctl.log.length
  n = await start(`kissly.action.get_inventory(null, { filter: 'ban' })`)
  check('a live call refused for room past its time to begin: not known', await settle(n, 3000).catch(() => 'pending'), unknown('get_inventory', 'no response began within 400 ms'))
  ctl.streamsPerVisitor = 4
  await until(`document.getElementById('inventory').dataset.filter === 'ban'`, 'the stream, given room')
  // The page goes into the back/forward cache with a live call just made.
  await js(`dispatchEvent(new PageTransitionEvent('pagehide', { persisted: true }))`)
  l0 = ctl.log.length
  n = await start(`kissly.action.get_inventory(null, { filter: 'che' })`)
  check('a live call made as the page is put away (nothing is opened there): not known when its time is up, not a promise left for good', [await settle(n, 3000).catch(() => 'pending'), ctl.log.slice(l0).filter((l) => l.kind === 'stream-request').length], [unknown('get_inventory', 'no response began within 400 ms'), 0])
  await js(`dispatchEvent(new PageTransitionEvent('pageshow', { persisted: true }))`)
  await until(`document.getElementById('inventory').dataset.filter === 'che'`, 'the stream at the return')
  check('... and its stream is opened when the page comes back, as the page\'s', ctl.log.slice(l0).filter((l) => l.kind === 'stream-request').map((l) => l.order), [0])
  // Another build: the open stream is closed by the engine, a call riding
  // on one is told so, and a live call made after it still settles.
  await js('kissly.debug.options.replyBeginMs = 30000')
  control.hold((i) => i.kind === 'first' && i.op === 'get_inventory', { once: true })
  const riding = await start(`kissly.action.get_inventory(null, { filter: 'a' })`)
  await control.waitHeld((i) => i.kind === 'first')
  l0 = ctl.log.length
  ctl.build = 'f'.repeat(32)
  n = await start(`kissly.action.restock(null, {})`)
  check('an answer of another build: the call it answers rejects, and a live call riding on a stream with it, which nobody answered', [await settle(n), await settle(riding, 2000).catch(() => 'pending')], [unchanged('restock'), unknown('get_inventory', 'the page is out of date')])
  await untilServer(() => ctl.log.slice(l0).some((l) => l.kind === 'stream-close'), 'the stream\'s close', 2000).catch(() => {})
  check('... and the engine closes the stream it had open', ctl.log.slice(l0).filter((l) => l.kind === 'stream-close').map((l) => l.why), ['client'])
  l0 = ctl.log.length
  n = await start(`kissly.action.get_inventory(null, { filter: 'b' })`)
  check('a live call made after the page learnt it is out of date goes as any call, opens no stream, and rejects with the notice',
    [await settle(n, 2000).catch(() => 'pending'), ctl.log.slice(l0).map((l) => l.kind), await text('#engine-failure')],
    [unchanged('get_inventory'), ['call'], 'This page is out of date. Nothing was changed. Reload to continue.'])
  ctl.build = ctl.engineBuild
  // An answer the engine cannot apply: under a policy that lets no string
  // become markup, parsing it throws.
  expectedErrors.add('M /trusted')
  await open('/trusted')
  const trusted = await js(`(() => { try { document.createElement('template').innerHTML = '<b></b>'; return false } catch { return true } })()`)
  note('this browser enforces require-trusted-types-for', trusted)
  n = await start(`kissly.action.search(null, { q: 'a' })`)
  check('a call whose answer cannot be applied still settles', await settle(n, 2000).catch(() => 'pending'), 'resolved')
  n = await start(`kissly.action.get_inventory(null, { filter: '' })`)
  check('... and a live call whose first event cannot be applied', await settle(n, 2000).catch(() => 'pending'), 'resolved')
  // Whether it is the framework's notice cannot be read either: its marker
  // is in the text, and says nothing until it is read off the element.
  n = await start(`kissly.action.fail(null, {})`)
  check('... a notice that cannot be read: not known', await settle(n, 2000).catch(() => 'pending'), trusted ? unknown('fail', 'its answer does not say (could not be applied)') : unchanged('fail'))
  if (trusted) check('... each said on the console', (await js(`${record}.errors`)).length, 3)
  await harvest(current)
  current = null
}

// The one fact a page is given of a call that was not confirmed, for each
// notice of the framework, by its marker; and what is said of one that the
// page does not catch.
async function sectionX() {
  section = 'X'
  control.reset(); streamRetryMs = 100
  await open('/board')
  const cards = () => ctl.db.board.cards.length
  // What a `catch` or the line after the `await` finds on the page.
  await js(`window.__then = () => document.getElementById('engine-failure')?.dataset.frameworkFailure ?? null`)
  const add = async (notice) => {
    if (notice === null) ctl.noticeFor.delete('board_add')
    else ctl.noticeFor.set('board_add', notice)
    await js(`document.getElementById('engine-failure').replaceWith(Object.assign(document.createElement('div'), { id: 'engine-failure' }))`)
    const before = cards()
    const l0 = ctl.log.length
    const n = await start(`kissly.action.board_add(null, { text: 'x' }).finally(() => { window.__found = window.__then() })`)
    const settled = await settle(n)
    await sleep(50)
    return [settled, await js('window.__found'), cards() - before, ctl.log.slice(l0).filter((l) => l.kind === 'call').length]
  }
  check('its own answer: done', await add(null), ['resolved', null, 1, 1])
  check('"nothing was changed, try again": rejected, the notice on the page before the page\'s code runs, sent once', await add('nothing_applied'), [unchanged('board_add'), 'nothing-applied', 0, 1])
  check('"this could not be done": the same', await add('failed'), [unchanged('board_add'), 'failed', 0, 1])
  check('... no route took it', await add('not_done'), [unchanged('board_add'), 'not-done', 0, 1])
  check('"saved, and the page could not be shown": it was done, so it resolves, the notice on the page', await add('saved_not_shown'), ['resolved', 'saved-not-shown', 1, 1])
  check('a marker the engine does not know, whatever its words say: not known', await add('unknown'), [unknown('board_add', 'its answer does not say (applied)'), 'of-another-time', 0, 1])
  ctl.noticeFor.clear()
  // A read that failed, its notice outrun by a later call's answer: nothing
  // is left to undo.
  await open('/shop')
  control.hold((i) => i.op === 'search', { times: 2 })
  ctl.noticeFor.set('search', 'failed')
  const first = await start(`kissly.action.search(null, { q: 'a' })`)
  await control.waitHeld((i) => i.op === 'search')
  ctl.noticeFor.clear()
  const second = await start(`kissly.action.search(null, { q: 'ab' })`)
  await control.waitHeld((i) => i.op === 'search', 2)
  const [older, newer] = control.held((i) => i.op === 'search')
  control.release(newer); await settle(second)
  control.release(older)
  check('a read answered after a later call of it: ignored, and resolved', [await settle(first), await text('#results-for'), await text('#engine-failure')], ['resolved', 'ab', ''])

  // Not caught. What the console says of these is this section's own.
  const dropSaid = () => { for (let i = logs.length - 1; i >= 0; i--) if (/action\.(fail|save_note|search)/.test(logs[i])) logs.splice(i, 1) }
  await open('/events')
  const said = (from) => logs.slice(from).filter((line) => /action\.(fail|save_note)/.test(line))
  let from = logs.length
  await js(`document.getElementById('uncaught').click()`)
  await until(`document.getElementById('engine-failure').textContent !== ''`, 'the notice')
  await sleep(200)
  check('a handler that does not catch it: the console says it once, naming the action',
    [said(from).length, said(from)[0]?.includes('action.fail: it was not done; nothing was changed')], [1, true])
  // An element as its attributes, in the order of their names, and what is in it.
  const told = `((e) => [[...e.attributes].map((a) => a.name + '=' + a.value).sort(), e.innerHTML])`
  const notices = () => js(`[...document.querySelectorAll('[data-framework-failure]')].map(${told})`)
  check('... the visitor sees the server\'s one notice, and the page says no fault of the code\'s; the line after the `await` did not run',
    [(await notices()).length, await js(`document.getElementById('engine-failure').dataset.frameworkFailure`), await js(`document.getElementById('engine-development')`), (await text('#seen')).includes('done')], [1, 'failed', null, false])
  // No answer. The notice as the browser writes it out, of the element the
  // stand-in writes in the server's look (held to the server's own bytes
  // by vectors_test.js).
  const written = (notice) => js(`(() => { const t = document.createElement('template'); t.innerHTML = ${JSON.stringify(noticeItems(notice, null)[0].text)}; return ${told}(t.content.firstElementChild) })()`)
  // Every send of it, the browser's own second one too, until `mended`.
  let rule = null
  const cut = (op) => { rule = control.hold((i) => i.op === op, { drop: true }) }
  const mended = () => { control.unhold(rule); rule = null }
  from = logs.length
  cut('fail')
  await js(`document.getElementById('uncaught').click()`)
  await until(`document.getElementById('engine-failure').textContent.startsWith('No answer')`, 'the notice of no answer')
  mended()
  await sleep(200)
  check('... with no answer: the engine\'s own notice in the server\'s place and look, and the console once',
    [await notices(), said(from).length], [[await written('no_answer')], 1])
  const l1 = ctl.log.length
  check('... a later call that succeeds leaves it: that one says nothing of whether this one was saved',
    [await settle(await start(`kissly.action.search(null, { q: 'a' })`)), await notices(), ctl.log.slice(l1).length], ['resolved', [await written('no_answer')], 1])
  cut('search')
  await js(`void kissly.action.search(null, { q: 'a' })`)
  await until(`document.getElementById('engine-failure').textContent.includes('try again')`, 'the notice of a read')
  mended()
  check('... a read saves nothing, and is told to try again', await notices(), [await written('no_answer_read')])
  dropSaid()
  await open('/events')
  cut('fail')
  await js(`kissly.action.fail(null, {}).catch((error) => { window.__caught = error.nothingChanged })`)
  await until(`window.__caught !== undefined`, 'the page\'s catch')
  mended()
  await sleep(200)
  check('... a page that catches it says what it says: no notice', [await js('window.__caught'), await notices()], [false, []])
  await js(`addEventListener('unhandledrejection', (event) => { window.__left = event.reason.name; event.preventDefault() })`)
  cut('fail')
  from = logs.length
  await js(`document.getElementById('uncaught').click()`)
  await until(`window.__left !== undefined`, 'the page\'s own listener')
  mended()
  await sleep(200)
  check('... nor for a page that answers for all its calls in one listener, a handler\'s that awaits too', [await js('window.__left'), await notices(), said(from).length], ['NotConfirmed', [], 0])
  dropSaid()
  // A function a handler calls and does not await: the browser says it.
  await open('/note')
  ctl.noticeFor.set('save_note', 'failed')
  await js(`document.querySelector('textarea').value = 'kept'; document.querySelector('textarea').dispatchEvent(new Event('input', { bubbles: true }))`)
  from = logs.length
  await js(`document.querySelector('form').requestSubmit()`)
  await until(`document.getElementById('engine-failure').textContent !== ''`, 'the notice')
  await sleep(200)
  check('a function the handler does not await: the console once, `finally` ran, what was typed stays, nothing sent again',
    [said(from).length, await js(`kissly.debug.value('sending')`), await js(`kissly.debug.value('body')`), ctl.log.filter((l) => l.op === 'save_note').length], [1, false, 'kept', 1])
  ctl.noticeFor.clear()
  dropSaid()
}

async function sectionN() {
  section = 'N'
  control.reset()
  await open('/shop')
  const l0 = ctl.log.length
  const refused = {}
  for (const id of ['..', '.', 'a/../../b', '%2e%2e', '1', '', 'G'.repeat(32), 'A'.repeat(32), ID(1) + '0', ID(1) + '/x', ID(1) + '?x=1', ID(1) + '#x'])
    refused[id] = (await settle(await start(`kissly.action.buy(${JSON.stringify(id)}, {})`))).slice(0, 15)
  refused.number = (await settle(await start(`kissly.action.buy(1, {})`))).slice(0, 15)
  check('an id that is not 32 lowercase hex digits (dashes aside) throws a TypeError before anything is sent: "..", a path, an escape, a number',
    [[...new Set(Object.values(refused))], Object.keys(refused).length, ctl.log.slice(l0).length], [['threw:TypeError'], 13, 0])
  check('... naming the action and the id', await promise(promises - 12), 'threw:TypeError:action.buy: "..": an id is 32 lowercase hexadecimal digits, with or without dashes')
  // Undefined is not none: a path with no place for an id says so.
  check('an id that is undefined throws before anything is sent, where the path takes one and where it takes none',
    [await settle(await start(`kissly.action.buy(undefined, {})`)), await settle(await start(`kissly.action.search(undefined, { q: 'a' })`)), ctl.log.slice(l0).length],
    ['threw:TypeError:action.buy: this action takes an id', 'threw:TypeError:action.search: this action takes no id; call it with null', 0])
  const dashed = '00000000-0000-0000-0000-000000000002'
  let n = await start(`kissly.action.buy('${dashed}', {})`)
  check('an id with its dashes goes as it is, one segment, and the server reads the same id', [await settle(n), ctl.log.slice(l0).map((l) => l.url), await text('#buy-note')], ['resolved', ['/buy/' + dashed], `Bought banana: ${ctl.db.inventory.items[1].qty} left`])
  const tricky = 'a&b=c#d ?/..%2F+%+\u00e9\u2028"x"\\ <y>'
  n = await start(`kissly.action.search(null, { q: ${JSON.stringify(tricky)} })`)
  check('a query value arrives at the server as it was given: &, =, #, ?, /, %, +, a space, a line separator', [await settle(n), await js(`kissly.debug.value('resultsFor')`)], ['resolved', tricky])
  n = await start(`kissly.action.search(null, { q: 'a\\ud800' })`)
  check('a query value that is not well-formed text (a lone surrogate, which a URL cannot carry) throws before anything is sent', (await settle(n)).slice(0, 15), 'threw:TypeError')
}

async function sectionO() {
  section = 'O'
  const nested = 'markup not applied (skip-nested: another live action drew there first and keeps it; this one draws nothing)'
  const page = () => js(`({ main: document.getElementById('shop-main').dataset.drawnBy ?? null, inventory: document.getElementById('inventory').dataset.drawnBy ?? null,
    version: document.getElementById('inventory').dataset.version, owner: kissly.debug.state().owner, sums: Object.fromEntries(Object.entries(kissly.debug.state().streams).map(([k, s]) => [k, s.lastSum !== null])) })`)
  // The inner one first.
  control.reset()
  await open('/shop')
  let inner = await start(`kissly.action.get_inventory(null, { filter: '' })`)
  await settle(inner)
  let outer = await start(`kissly.action.get_shop_live(null, {})`)
  check('the inner live action drew first: the outer one\'s call still resolves, its stream stays open', [await settle(outer), streamOpens('get_shop_live')], ['resolved', 1])
  check('... its markup is not applied, the element stays the inner one\'s, and its sum is not remembered',
    await page(), { main: null, inventory: null, version: '1', owner: { inventory: 'get_inventory' }, sums: { get_inventory: true, get_shop_live: false } })
  check('... and development says why', (await reports()).filter((r) => r.startsWith('markup not applied')), [nested + ': shop-main'])
  let b0 = await decisions()
  await js(`kissly.action.buy('${ID(1)}', {})`)
  await until(`document.getElementById('inventory').dataset.version === '2' && ${record}.decisions.length >= ${b0 + 3}`, 'the commit\'s events and answer')
  check('a commit: the inner stream draws its part again, the outer is refused again',
    [await page(), (await reports()).filter((r) => r.startsWith('markup not applied (skip-nested')).length],
    [{ main: null, inventory: null, version: '2', owner: { inventory: 'get_inventory' }, sums: { get_inventory: true, get_shop_live: false } }, 2])
  // The outer one first.
  control.reset()
  await open('/shop')
  outer = await start(`kissly.action.get_shop_live(null, {})`)
  await settle(outer)
  inner = await start(`kissly.action.get_inventory(null, { filter: '' })`)
  check('the outer live action drew first: it keeps its element and the inventory inside it; the inner one\'s call resolves and its markup is not applied',
    [await settle(inner), await page(), (await reports()).filter((r) => r.startsWith('markup not applied'))],
    ['resolved', { main: 'shop-live', inventory: 'shop-live', version: '1', owner: { 'shop-main': 'get_shop_live' }, sums: { get_shop_live: true, get_inventory: false } }, [nested + ': inventory']])
  b0 = await decisions()
  await js(`kissly.action.buy('${ID(1)}', {})`)
  await until(`document.getElementById('inventory').dataset.version === '2' && ${record}.decisions.length >= ${b0 + 3}`, 'the commit\'s events and answer')
  check('a commit: the outer stream draws the inventory with the rest of its element', (await page()).inventory, 'shop-live')
}

async function sectionP() {
  section = 'P'
  const notice = () => js(`[...document.querySelectorAll('#engine-failure [data-engine-notice]')].map((e) => e.textContent)`)
  const said = ['This page is not receiving live updates.']
  const waits = (from) => js(`${record}.waits.slice(${from})`)
  const waitCount = () => js(`${record}.waits.length`)
  const logged = (from, kind, why) => ctl.log.slice(from).filter((l) => l.kind === kind && (why === undefined || l.why === why)).length
  const within = (value, least, most) => value >= least && value <= most

  // Silence.
  control.reset(); streamRetryMs = 50; ctl.heartbeatMs = 100
  await open('/shop')
  await js('kissly.debug.options.silenceMs = 600')
  let n = await start(`kissly.action.get_inventory(null, { filter: '' })`)
  await settle(n)
  let l0 = ctl.log.length
  await sleep(1800)
  check('a stream the server writes heartbeats to is not silent: left open, nothing said', [logged(l0, 'stream-open'), logged(l0, 'stream-close'), await notice()], [0, 0, []])
  ctl.heartbeatMs = 100000
  l0 = ctl.log.length
  let w0 = await waitCount()
  control.kill()
  await untilServer(() => logged(l0, 'stream-close', 'client') >= 2, 'two silent streams closed by the engine', 15000)
  await until(`document.querySelector('#engine-failure [data-engine-notice]') !== null`, 'the notice')
  let w = await waits(w0)
  check('a stream that gives no byte for the silence\'s time is closed by the engine and opened again, though each opening brought its first event',
    [w.slice(0, 3).map((x) => [x.ended, x.failures]), (await reports()).some((r) => r.startsWith('a stream that gave nothing, not a heartbeat'))], [[['ended', 0], ['silent', 1], ['silent', 2]], true])
  check('... and after two silent in a row the page says it is not receiving live updates, in the failure notice\'s element', await notice(), said)
  ctl.heartbeatMs = 100
  await until(`document.querySelector('#engine-failure [data-engine-notice]') === null`, 'the notice gone', 15000)
  l0 = ctl.log.length
  await sleep(1800)
  check('... until a stream is heard from again after its event (a heartbeat): the line goes and the stream is kept', [await notice(), logged(l0, 'stream-open')], [[], 0])

  // Refused again and again, each refusal saying `retry: 0`.
  control.reset(); streamRetryMs = 50
  await open('/shop')
  await js('Object.assign(kissly.debug.options, { retryMinMs: 200, backoffMaxMs: 500 })')
  ctl.streamsPerVisitor = 0; ctl.refuseRetryMs = 0
  l0 = ctl.log.length
  w0 = await waitCount()
  n = await start(`kissly.action.get_inventory(null, { filter: 'ban' })`)
  await sleep(3000)
  w = await waits(w0)
  check('a stream refused with `retry: 0` is not asked for in a loop: the least wait, then doubled each time up to the cap, spread by a fifth',
    [within(logged(l0, 'stream-refused'), 3, 9), within(w[0].wait, 200, 240), within(w[1].wait, 320, 480), w.slice(2).every((x) => within(x.wait, 400, 600)), w.map((x) => x.failures).slice(0, 3)],
    [true, true, true, true, [1, 2, 3]])
  check('... after the second refusal the page says so, and the call still waits', [await notice(), await promise(n)], [said, 'pending'])
  const failing = await start(`kissly.action.fail(null, {})`)
  await settle(failing)
  check('... a failure\'s notice, swapped into the same element, leaves the line: both are shown',
    [await notice(), await js(`document.getElementById('engine-failure').textContent.length > ${said[0].length}`)], [said, true])
  ctl.streamsPerVisitor = 4
  check('... given room, the stream opens, the call resolves and the line goes', [await settle(n), await notice(), await js(`document.getElementById('inventory').dataset.filter`)], ['resolved', [], 'ban'])

  // A wait the server would never say.
  await js('Object.assign(kissly.debug.options, { retryMinMs: 20, retryMaxMs: 300 })')
  ctl.streamsPerVisitor = 0; ctl.refuseRetryMs = 999999999
  l0 = ctl.log.length
  w0 = await waitCount()
  control.kill()
  await untilServer(() => logged(l0, 'stream-refused') === 1, 'a refusal that says the wait', 5000)
  await until(`${record}.waits.length >= ${w0 + 2}`, 'the wait taken')
  ctl.streamsPerVisitor = 4; ctl.refuseRetryMs = 500
  await untilServer(() => logged(l0, 'stream-open') === 1, 'the stream opened again', 5000)
  check('a `retry:` of eleven days is held to the most the engine waits', (await waits(w0)).map((x) => x.wait), [20, 300])

  // An event over the size the engine reads, before any other.
  control.reset(); streamRetryMs = 50
  await open('/shop')
  await settle(await start(`kissly.action.get_inventory(null, { filter: '' })`))
  await js('kissly.debug.options.retryMinMs = 100')
  const rule = control.hold((i) => i.kind === 'first' && i.op === 'get_inventory')
  w0 = await waitCount()
  l0 = ctl.log.length
  // The signals of the engine's requests from here on. What the engine
  // does is abort its request; when the connection closes is the
  // browser's. Chromium closes that of a response aborted while it waits
  // for more of it, but keeps one aborted between two reads for up to 5
  // seconds, to use it again. The server then hears of the end by the
  // engine's next opening, which replaces the stream.
  await js(`(() => {
    const send = window.fetch
    window.__signals = []
    window.fetch = (url, init) => { window.__signals.push(init.signal); return send(url, init) }
  })()`)
  control.kill()
  for (let k = 1; k <= 2; k++) {
    await untilServer(() => logged(l0, 'stream-open') === k, `opening ${k}`, 5000)
    control.raw((s) => s.route.op === 'get_inventory', 'event: answer\ndata: ' + 'x'.repeat(140000))
    await until(`window.__signals[${k - 1}].aborted`, `the engine closing opening ${k}`, 5000)
  }
  await until(`${record}.waits.length >= ${w0 + 3}`, 'the waits')
  w = await waits(w0)
  check('a stream whose event is over the size the engine reads is closed by the engine and opened again more slowly, as one that fails',
    [w.slice(1, 3).map((x) => [x.ended, x.failures]), within(w[1].wait, 100, 120), within(w[2].wait, 160, 240), (await reports()).some((r) => r.startsWith('a stream that cannot be read'))],
    [[['unreadable', 1], ['unreadable', 2]], true, true, true])
  check('... and after two the page says so', await notice(), said)
  await untilServer(() => logged(l0, 'stream-open') === 3, 'opening 3', 5000)
  const closes = ctl.log.slice(l0).filter((l) => l.kind === 'stream-close').map((l) => l.why)
  check('... and by the third opening the server has ended the first two, by their connection\'s close or as replaced',
    [closes.length, closes[0], closes.slice(1).every((why) => why === 'client' || why === 'replaced')], [3, 'killed', true])
  control.unhold(rule)
  for (const entry of control.held((i) => i.kind === 'first')) control.release(entry)
  await until(`document.querySelector('#engine-failure [data-engine-notice]') === null`, 'the notice gone', 5000)
  check('... until an opening brings an event', await notice(), [])
}

async function sectionQ() {
  section = 'Q'
  const answer = async (which) => settle(await start(`kissly.action.edge_answer(null, { which: '${which}' })`))
  const value = (name) => js(`kissly.debug.value('${name}') ?? null`)
  control.reset()
  await open('/edge')
  check('the page: its two signals scripts read, nothing reported', [await value('extra'), await text('#extra-text'), await reports()], ['e', 'e', []])
  // A form's submit.
  await js(`window.__submits = []; addEventListener('submit', (event) => { window.__submits.push(event.defaultPrevented); event.preventDefault() })`)
  await js(`document.getElementById('ef-go').click()`)
  check('a form with a submit handler: the handler runs and the browser\'s own submit does not', [await js('window.__submits'), await value('q')], [[true], 'submitted'])
  await answer('plain-form')
  await js(`document.getElementById('ef-go').click()`)
  check('... and once an answer\'s markup has taken the handler away, the form is the browser\'s: its submit is not prevented', await js('window.__submits'), [true, false])
  // Items no SDK writes.
  let r0 = (await reports()).length
  let e0 = await js(`${record}.errors.length`)
  check('an answer whose first js item is `null`: said, and nothing after it is applied',
    [await answer('js-null'), await value('message'), (await reports()).slice(r0), (await js(`${record}.errors.length`)) - e0],
    ['resolved', '', ['piece 1 of 5 could not be applied; the pieces after it were not: a js item that is not what the server writes: null'], 1])
  r0 = (await reports()).length
  const kept = [await value('message'), await value('q')]
  check('a signals item with a value that is an object: none of its signals is set, and it is said',
    [await answer('bad-signal'), await value('message'), await value('q'), (await reports()).slice(r0)],
    ['resolved', ...kept, ['piece 1 of 1 could not be applied; the pieces after it were not: a signal value that is not a boolean, a finite number or a string: message']])
  await answer('set-q')
  for (let i = logs.length - 1; i >= 0; i--) if (/could not be applied/.test(logs[i])) logs.splice(i, 1)
  // A click made by an answer's own js.
  check('an event an answer\'s js dispatches while the answer is applied runs no handler: the step is not entered twice',
    [await answer('click-in-step'), await value('q'), await value('message')], ['resolved', 'good', 'clicked'])
  await js(`document.getElementById('eb').click()`)
  check('... the same click after the step runs it', await value('q'), 'submitted')
  // A signals script an answer removes.
  r0 = (await reports()).length
  await answer('drop-script')
  check('an answer that takes a signals script off the page takes its signals with it', [await value('extra'), await text('#extra-text')], [null, 'no script'])
  // Items of one answer that meet.
  r0 = (await reports()).length
  check('an item for an element an earlier item of the same answer removed: not applied, and said',
    [await answer('remove-then-target'), await js(`document.getElementById('child')`), (await reports()).slice(r0)],
    ['resolved', null, ['markup not applied (skip-missing: an earlier item of the answer removed it): child']])
  check('an item for an element an earlier item of the same answer brought: applied',
    [await answer('bring-then-target'), await text('#brought'), await text('#child')], ['resolved', 'second', 'old'])
  // A new id.
  const made = await js(`[genId(), genId(), kissly.genId()]`)
  check('genId() gives an id as the server reads one, 32 lowercase hexadecimal digits, another each time; it is the engine\'s kissly.genId',
    [made.map((id) => /^[0-9a-f]{32}$/.test(id) && !/^0+$/.test(id)), new Set(made).size, await js(`genId === kissly.genId`)], [[true, true, true], 3, true])
  const l0 = ctl.log.length
  await js(`document.getElementById('make').click()`)
  await until(`kissly.debug.value('message').startsWith('made ')`, 'the create\'s answer')
  const handlerId = await js('window.__made')
  check('a handler calls a create action with genId(): the request\'s path holds that id and the server reads the same',
    [/^[0-9a-f]{32}$/.test(handlerId), ctl.log.slice(l0).filter((l) => l.kind === 'call').map((l) => l.url), ctl.db.things, await value('message')],
    [true, ['/thing/create/' + handlerId], [handlerId.replace(/^0+(?=.)/, '')], 'made ' + handlerId.replace(/^0+(?=.)/, '')])
  await answer('gen-id')
  check('an answer\'s js reads it too, and it needs no crypto.randomUUID (a page on plain http has none)',
    [(await js('window.__jsIds')).map((id) => /^[0-9a-f]{32}$/.test(id)), await js(`(() => { const keep = crypto.randomUUID; try { Object.defineProperty(crypto, 'randomUUID', { value: undefined, configurable: true }); return /^[0-9a-f]{32}$/.test(genId()) } finally { Object.defineProperty(crypto, 'randomUUID', { value: keep, configurable: true }) } })()`)],
    [[true], true])
  // A binding that assigns.
  await open('/edge?assign=1')
  check('a {{ }} that assigns a signal: the signal is not set, and development says so',
    [await value('q'), await text('#e-q'), (await reports()).filter((r) => r.startsWith('a binding assigned')).length > 0], ['', '', true])
  await js(`document.getElementById('eb').click()`)
  check('... while a handler\'s assignment is drawn as ever', [await value('q'), await text('#e-q')], ['submitted', 'submitted'])
}

// Every event the browser dispatched at an element carrying a handler for
// it (the page's preload counts them, in the capture phase, before the
// engine) runs that handler once, however soon after the element's
// insertion it came. A frame fires its load inside its insertion, so the
// engine has had no turn yet: the parser's, a handler's copy's and an
// answer's swap's.
async function sectionU() {
  section = 'U'
  control.reset()
  await open('/arrivals')
  const seen = async () => (await text('#seen')).trim().split(' ').filter((x) => x !== '').sort()
  const marked = async () => (await js('window.__marked.slice()')).sort()
  await until(`window.__marked.includes('load:frame') && kissly.ready`, 'the frame\'s load')
  check('a frame the parser inserts: its load runs its handler', [await seen(), await marked()], [['load:frame'], ['load:frame']])
  await js(`document.getElementById('copy').click()`)
  const copied = await marked()
  check('a handler copies a frame and a field into the page and focuses the field: the frame\'s load came inside the insertion', copied.includes('load:frame-copy'), true)
  check('... and each event dispatched at the copies ran its handler', await seen(), copied)
  await js(`document.getElementById('bring').click()`)
  await until(`window.__marked.includes('load:frame-brought') && window.__marked.includes('load:image-brought')`, 'the brought frame\'s and image\'s load')
  check('an answer brings a frame (its load inside the swap) and an image: both handlers ran, after the answer\'s step', await seen(), await marked())
}

// An answer's pieces in the order the render wrote them
// (docs/internal/decision-render-writes-to-page.md): after a signals piece
// the page is drawn before the next piece, markup written after a js piece
// is not there when the code runs, and a piece that fails stops the rest.
async function sectionV() {
  section = 'V'
  const answer = async (which) => settle(await start(`kissly.action.edge_answer(null, { which: '${which}' })`))
  const value = (name) => js(`kissly.debug.value('${name}') ?? null`)
  const quiet = (pattern) => { for (let i = logs.length - 1; i >= 0; i--) if (pattern.test(logs[i])) logs.splice(i, 1) }
  control.reset()
  await open('/edge')
  check('[set, run, html, run, set, run]: each run sees the page the pieces before it drew, and none after it',
    [await answer('order'), await js('window.__seen')],
    ['resolved', [['one', false], ['one', true], ['two', true]]])
  let r0 = (await reports()).length
  let e0 = await js(`${record}.errors.length`)
  check('a run that throws in the middle: the pieces before it stay, none after it is applied, and it is said',
    [await answer('throw-middle'), await value('message'), await text('#e-message'), await text('#child'),
      (await reports()).slice(r0), (await js(`${record}.errors.length`)) - e0],
    ['resolved', 'before', 'before', 'old', ['piece 2 of 4 could not be applied; the pieces after it were not: Error: planted'], 1])
  r0 = (await reports()).length
  check('code the build never compiled stops the answer the same way',
    [await answer('not-compiled-middle'), await value('message'), (await reports()).slice(r0)],
    ['resolved', 'before', ['piece 2 of 3 could not be applied; the pieces after it were not: js code the build never compiled: notCompiled()']])
  r0 = (await reports()).length
  e0 = await js(`${record}.errors.length`)
  await answer('rejects')
  await until(`${record}.errors.length > ${e0}`, 'the rejection')
  check('a run whose promise rejects: not awaited, the pieces after it applied, its rejection said',
    [await value('message'), (await reports()).slice(r0)],
    ['after the promise', ["a js item's promise rejected (after the answer was applied): Error: later"]])
  quiet(/could not be applied|promise rejected/)
}

// Placement and removal (protocol 23): page.html(markup, { append |
// prepend | before | after: selector }) and page.remove(selector), each at
// its turn among the other pieces; a selector that names no element, two,
// or none a browser reads, and markup with an id the page has, stop the
// answer; rule 2 holds for them; and the build's selector check agrees with
// this browser (packages/vectors/selector_vectors.json).
async function sectionW() {
  section = 'W'
  const answer = async (which) => settle(await start(`kissly.action.edge_answer(null, { which: '${which}' })`))
  const value = (name) => js(`kissly.debug.value('${name}') ?? null`)
  const quiet = (pattern) => { for (let i = logs.length - 1; i >= 0; i--) if (pattern.test(logs[i])) logs.splice(i, 1) }
  const stops = 'piece 2 of 3 could not be applied; the pieces after it were not: '
  control.reset()
  await open('/edge')
  check('each placement and a removal, in the order written: a run between them sees the page as the pieces before it left it',
    [await answer('place-each'), await js('window.__lists')],
    ['resolved', [['one', 'two', 'a', 'b'], ['before', 'zero', 'two', 'after', 'a', 'b']]])
  for (const [which, words] of [
    ['place-none', 'append: "#nothing" matched 0 elements; it names exactly one'],
    ['place-two', 'after: ".twin" matched 2 elements; it names exactly one'],
    ['remove-none', 'remove: "#gone" matched 0 elements; it names exactly one'],
    ['place-duplicate', 'append: the markup holds an element of id "child", and the page has one; ' +
      'page.html(markup, {}) with no place replaces an element by its id'],
  ]) {
    const r0 = (await reports()).length
    check(`${which}: the answer stops there, the piece before it applied and the one after not, and it is said`,
      [await answer(which), await value('message'), (await reports()).slice(r0)], ['resolved', 'before', [stops + words]])
  }
  check('... and the duplicate was not placed', await js(`document.querySelectorAll('#child').length`), 1)
  const r1 = (await reports()).length
  const unread = [await answer('place-unread'), await value('message'), (await reports()).slice(r1)]
  check('a selector this browser does not read stops the answer the same way, in the browser\'s words',
    [unread[0], unread[1], unread[2].length, unread[2][0]?.startsWith(stops + 'append: "ul >" is no selector this browser reads (')],
    ['resolved', 'before', 1, true])
  check('an element a placement brought is there for a later piece that names it by id',
    [await answer('place-then-target'), await text('#l9')], ['resolved', 'replaced by id'])
  quiet(/could not be applied/)
  const navigation = await fetch(base + '/edge/answer?which=place-each')
  check('a navigation\'s answer that places is refused: its document is the page whole',
    (await navigation.text()).includes('<h1>This could not be done</h1>'), true)

  // Rule 2: a call's placement inside the live part, and its removal of an
  // element the stream drew, are not applied, and said; the answer goes on.
  control.reset()
  await open('/clobber?shape=div')
  await settle(await start(`kissly.action.get_clobber_live(null, { shape: 'div' })`))
  const r2 = (await reports()).length
  check('rule 2: a call does not place into, or remove from, what a stream drew; beside it, it does, and the answer goes on',
    [await answer('place-live'), await js(`document.getElementById('pl')`), await text('#lqty') !== null,
      await text('#pl2'), await value('message'), (await reports()).slice(r2)],
    ['resolved', null, true, 'beside', 'went on',
      ['placement not applied (skip-drawn): append #live-part', 'removal not applied (skip-drawn): remove #lqty']])

  // The build's check of a literal selector against this browser: what it
  // refuses, the browser refuses; what it passes, the browser reads.
  const cases = JSON.parse(fs.readFileSync(path.join(import.meta.dirname, '..', '..', 'vectors', 'selector_vectors.json'), 'utf8'))
  const verdicts = await js(`${JSON.stringify(cases)}.map((c) => { try { document.querySelectorAll(c.selector); return false } catch { return true } })`)
  check(`the build's selector check agrees with this browser on each of its ${cases.length} cases`,
    cases.filter((c, i) => c.refused !== verdicts[i]).map((c) => c.selector), [])
}

// The files of a call go first, the call after them with their names; one
// that cannot be sent leaves the call unmade.
async function sectionY() {
  section = 'Y'
  control.reset()
  await open('/board')
  const kinds = (from) => ctl.log.slice(from).map((l) => l.kind)
    .filter((kind) => kind === 'call' || kind.startsWith('pack-'))
  const file = (text, name = 'a.JPG', type = 'image/jpeg') =>
    `new File([${JSON.stringify(text)}], '${name}', { type: '${type}' })`
  const add = async (data, setup = {}) => {
    ctl.packs = { ...ctl.packs, stored: new Map(), cut: 0, lost: 0, late: 0, status: 200, refused: null, ...setup }
    const from = ctl.log.length
    const settled = await settle(await start(`kissly.action.board_add(null, ${data})`), 20000)
    return [settled, ctl.log.slice(from).filter((l) => l.kind === 'call').map((l) => l.body.text), kinds(from),
      ctl.log.slice(from).filter((l) => l.kind === 'call').map((l) => l.body)]
  }
  // Without the calls' whole bodies, which the checks of one field do not name.
  const add3 = async (data, setup) => (await add(data, setup)).slice(0, 3)
  const whole = ['pack-ask', 'pack-put', 'pack-done', 'call']
  check('a file in a call: allowed, sent, asked for its name, and then the call, which holds it',
    await add3(`{ text: pack(${file('one')}, { public: true }) }`), ['resolved', ['/engine-pack/name-of-one'], whole])
  const asked = ctl.log.findLast((l) => l.kind === 'pack-ask').body
  check('... its size, type, ending and whether anyone may see it', asked, { size: 3, type: 'image/jpeg', ending: 'jpg', public: true })
  const put = ctl.log.findLast((l) => l.kind === 'pack-put').headers
  check('... the bytes under the headers of the pass', [put['content-type'], put['content-encoding'], put['if-none-match'], put['content-length']],
    ['image/jpeg', 'identity', '*', '3'])
  const several = await add(`{ text: 'two', photo_0: pack(${file('b')}, { public: false }), photo_1: pack(${file('c')}, { public: false }) }`)
  check('several, each a field of the data: each name in its place, the call once',
    [several[0], several[3], several[2].filter((kind) => kind === 'call').length, several[2].at(-1)],
    ['resolved', [{ text: 'two', photo_0: '/engine-pack/name-of-b', photo_1: '/engine-pack/name-of-c' }], 1, 'call'])
  const twice = await add(`(() => { const p = pack(${file('d')}, { public: false }); return { text: p, again: p } })()`)
  check('one pack in two fields is one upload', [twice[0], twice[3], twice[2]],
    ['resolved', [{ text: '/engine-pack/name-of-d', again: '/engine-pack/name-of-d' }], whole])
  const eight = await add(`Object.fromEntries(['m', 'n', 'o', 'p', 'q', 'r', 's', 't'].map((text, i) => ['photo_' + i, pack(new File([text], 'a.JPG', { type: 'image/jpeg' }), { public: false })]))`)
  check('eight files in a call: each a numbered field, in the order of the data',
    [eight[0], Object.keys(eight[3][0]), Object.values(eight[3][0])],
    ['resolved', [0, 1, 2, 3, 4, 5, 6, 7].map((i) => 'photo_' + i), ['m', 'n', 'o', 'p', 'q', 'r', 's', 't'].map((text) => '/engine-pack/name-of-' + text)])
  // The fifth is asked for once one of the first four has its name.
  const asks = eight[2].flatMap((kind, i) => kind === 'pack-ask' ? [i] : [])
  check('... sent four at a time', [asks.length, asks[4] > eight[2].indexOf('pack-done'), asks[3] < eight[2].indexOf('pack-done')], [8, true, true])
  // Firefox may send a PUT again of its own accord when its connection ends
  // without an answer (a PUT twice is one). The store then has the file, and
  // refuses the second: as good. So two in a row are one here.
  const puts = ([settled, bodies, said]) =>
    [settled, bodies, said.filter((kind, i) => kind !== 'pack-put' || said[i - 1] !== kind)]
  check('an answer lost, and the file there: no second upload', puts(await add3(`{ text: pack(${file('e')}, { public: false }) }`, { lost: 1 })),
    ['resolved', ['/engine-pack/name-of-e'], whole])
  check('a file that is there late: asked again', await add3(`{ text: pack(${file('f')}, { public: false }) }`, { late: 2 }),
    ['resolved', ['/engine-pack/name-of-f'], ['pack-ask', 'pack-put', 'pack-done', 'pack-done', 'pack-done', 'call']])
  const again = await add(`{ text: pack(${file('g')}, { public: false }) }`, { cut: 1 })
  check('an upload that is cut is sent again', [again[0], again[1], again[2].filter((kind) => kind === 'pack-put').length, again[2].slice(-3)],
    ['resolved', ['/engine-pack/name-of-g'], 2, ['pack-put', 'pack-done', 'call']])
  const rejected = (why) => `rejected: NotConfirmed true: action.board_add: ${why}; nothing was changed`
  const refused = await add3(`{ text: pack(${file('h')}, { public: false }) }`, { refused: 'This file is larger than 16 MB. Choose a smaller one.' })
  check('a file the server does not take: the call is not made, and rejects, nothing changed',
    refused, [rejected('the server did not take the file (too_large)'), [], ['pack-ask']])
  const down = await add(`{ text: pack(${file('i')}, { public: false }) }`, { status: 403 })
  check('a store that refuses it, three times: the same', [down[0], down[1], down[2].includes('call'), down[2].filter((kind) => kind === 'pack-put').length],
    [rejected('the file did not reach the store: it answered 403'), [], false, 3])
  // Nobody catches it: the engine's notice, in the server's words.
  ctl.packs.refused = 'This file is larger than 16 MB. Choose a smaller one.'
  await js(`void kissly.action.board_add(null, { text: pack(${file('j')}, { public: false }) })`)
  await until(`document.getElementById('engine-failure')?.textContent`, 'the notice')
  check('... and a page that does not catch it: the engine\'s notice, in the server\'s words', [
    await text('#engine-failure'), await js(`document.getElementById('engine-failure').dataset.frameworkFailure`)],
    ['The file was not added. This file is larger than 16 MB. Choose a smaller one.', 'nothing-applied'])
  const from = ctl.log.length
  const thrownData = async (data, says) => {
    const said = await settle(await start(`kissly.action.board_add(null, ${data})`))
    return said.startsWith(`threw:TypeError:${says}`) ? 'as said' : said
  }
  const thrown = (data, says) => thrownData(`{ text: ${data} }`, says)
  const k = file('k')
  check('what pack is not given throws at the call, before anything is sent', [
    await thrown(`pack(document.createElement('input').files?.[0], {})`, 'pack: no file is given; ask first'),
    await thrown(`pack('a.jpg', {})`, 'pack: a string is not a file'),
    await thrown(`pack(${k})`, 'pack: its options are left out'),
    await thrown(`pack(${k}, {})`, 'pack: it is not said who may see the file'),
    await thrown(`pack(${k}, { private: true })`, 'pack: it has no option "private"'),
    await thrown(`pack(${k}, { public: 1 })`, 'pack: it is not said who may see the file'),
    await thrownData(`Object.fromEntries([0, 1, 2, 3, 4, 5, 6, 7, 8].map((i) => ['photo_' + i, pack(${k}, { public: false })]))`, 'action.board_add: a call takes at most 8 files'),
    kinds(from)], [...Array(7).fill('as said'), []])
  const nested = 'action.board_add: a packed file is a field of the data, not inside a list or an object in it. Give several files numbered fields: { photo_0:'
  check('a pack deeper than a field of the data throws at the call, and names the numbered form', [
    await thrown(`[pack(${k}, { public: false })]`, nested),
    await thrown(`{ deep: pack(${k}, { public: false }) }`, nested),
    // A field's pack that also stands deeper: no better.
    await thrownData(`(() => { const p = pack(${k}, { public: false }); return { text: p, more: [p] } })()`, nested),
    kinds(from)], [...Array(3).fill('as said'), []])
  check('a pack kept anywhere but in a call says so', await js(`(() => { try { return JSON.stringify(pack(${file('l')}, { public: false })) } catch (e) { return e.name } })()`), 'TypeError')
  check('it is the engine\'s kissly.pack', await js('pack === kissly.pack'), true)
  await harvest(current)
  current = null
  // Meant: the store's refusals and the call nobody caught.
  for (let i = consoleErrors.length - 1; i >= 0; i--)
    if (consoleErrors[i].where.startsWith('Y ') && /status of 403|too_large/.test(consoleErrors[i].line)) consoleErrors.splice(i, 1)
}

// In development the page says when a signal keeps a value the server has
// since replaced, and says nothing when the page may be right.
async function sectionZ() {
  section = 'Z'
  const said = async () => (await reports()).filter((r) => r.startsWith('the page shows an old value'))
  const names = async () => (await said()).map((r) => /`(\w+)`/.exec(r)[1])
  const terminal = () => ctl.log.filter((l) => l.kind === 'report').map((l) => l.text)
  const commit = async (values, table = 'stale') => {
    const before = await decisions()
    control.commit([table], (db) => { Object.assign(db.stale, values); db.stale.version++ })
    return nextDecision(before)
  }
  // The page open and its stream's first event drawn.
  const opened = async () => {
    await open('/stale')
    await until(`${record}.decisions.length === 1`, 'the first event')
  }
  control.reset(); streamRetryMs = 100
  await opened()
  check('the first event draws the page again, with another value made of chance: nothing said', [await js(`${record}.decisions[0].apply`), await text('#chance'), await said()], [true, await js(`String(kissly.debug.value('chance'))`), []])
  await commit({ same: 'same' })
  check('an update that leaves every value as it was, but chance\'s: nothing said', [await text('#version'), await said()], ['2', []])
  await commit({ back: 1200 })
  const words = 'the page shows an old value: the signal `back` (pages/stale.js:18:5) took its value from the server when the page was loaded, and an update has brought another. A signal takes the server\'s value once. Write the value itself in the markup instead of {{ }}, and let code that needs it read it from an attribute, as this.dataset.value of data-value="${...}"'
  check('an update brings another value for a signal the page shows and never set: said', [await text('#back'), await said()], ['0', [words]])
  await untilServer(() => terminal().length === 1, 'the report at the server')
  check('... in the box on the page and at the server, for its terminal, in the same words', [await js(`document.getElementById('engine-development').textContent.includes(${JSON.stringify(words)})`), terminal()], [true, [words]])
  await commit({ back: 1300 })
  check('... once a page', [await names(), terminal().length], [['back'], 1])
  // To say it, the engine asks the server where the page's code is written,
  // and waits there: the update is applied, and nothing is said yet. No
  // check may read the page then (firefox.js, `waits`); every `nothing
  // said` here would hold by luck. The answer is held, so a question that
  // is answered in the middle is, every time.
  await opened()
  ctl.placesHeld = []
  control.commit(['stale'], (db) => { db.stale.back = 1400; db.stale.version++ })
  await untilServer(() => ctl.placesHeld.length === 1, 'the question where the code is written')
  const asked = names()
  const amid = await Promise.race([asked.then(() => 'answered'), sleep(300).then(() => 'waits')])
  control.placesRelease()
  check('a question asked in the middle of the engine\'s step is answered after it', [amid, await asked], ['waits', ['back']])

  await opened()
  await commit({ back: 5 }); await commit({ back: 1300 })
  check('a value that came and went: said while the page was old', await names(), ['back'])
  await opened()
  await commit({ hidden: 2 })
  check('a signal that nothing on the page shows (a call may send it, to be refused): nothing said', await said(), [])
  await js(`document.getElementById('open').click()`)
  await js(`document.getElementById('open').click()`)
  await commit({ panel: 2 }); await commit({ panel: 1 })
  await js(`document.getElementById('open').click()`)
  check('a value that came and went while nothing showed it: nothing said', [await text('#panel'), await said()], ['1', []])
  await js(`document.getElementById('open').click()`)
  await commit({ panel: 2 })
  check('... nor one shown only in a part that is closed', await said(), [])
  await js(`document.getElementById('open').click()`)
  check('... until the part is opened, and shows the old one', [await text('#panel'), await names()], ['1', ['panel']])

  // What the page set, or may.
  await opened()
  await commit({ name: 'Bea' })
  check('a signal a field sets, before anything is typed: nothing said', [await js(`document.getElementById('name').value`), await said()], ['Ann', []])
  await js(`document.getElementById('name').focus()`); await type('X')
  await commit({ name: 'Cat' })
  check('... nor after', [(await js(`document.getElementById('name').value`)).includes('X'), await said()], [true, []])
  check('a signal an answer set with page.sig: nothing said', [await settle(await start(`kissly.action.tell(null, {})`)), await commit({ told: 'second' }).then(() => text('#told')), await said()], ['resolved', 'by an answer', []])
  await opened()
  await commit({ told: 'third' })
  check('... and said where no answer has set it', await names(), ['told'])

  // A signal of a part that one update has and another has not.
  await opened()
  await commit({ extra: 'one' })
  await commit({ extra: null })
  await commit({ extra: 'two' })
  check('a signal of a part that went and came back starts at the new value: nothing said', [await text('#extra-text'), await said()], ['extra two', []])
  await commit({ extra: 'three' })
  check('... and an old one there is said, read through a function', [await text('#extra-text'), await names()], ['extra two', ['extraSeen']])

  // A page that is not live, with a live part: each event of the part reads
  // the page's scripts again.
  ctl.db.stale.extra = null
  await open('/stale/still')
  const before = await decisions()
  await settle(await start(`kissly.action.get_stale_part(null, {})`))
  await nextDecision(before)
  await commit({ version: 90, back: 77 }, 'stale_part')
  await commit({}, 'stale_part')
  check('updates of a part that bring no other value: nothing said, of the rest of the page neither', [await js(`document.getElementById('part-text').dataset.version`), await said()], ['92', []])
  await commit({ part: 'p2' }, 'stale_part')
  check('... and one that does is said', [await text('#part-text'), await names()], ['p1', ['part']])

  // Another page and back: the page as it was left (Chromium, WebKit), or
  // loaded again (Firefox).
  ctl.db.stale.back = 1
  await opened()
  await commit({ same: 'same' })
  const back0 = await decisions()
  await open('/note')
  await back()
  await until(`location.pathname === '/stale' && window.kissly && kissly.ready && ${record}.decisions.length > (window.__shows.at(-1) ? ${back0} : 0)`, 'the page again, and its stream\'s event')
  check('back to the page, nothing written: nothing said', await said(), [])
  await commit({ back: 2 })
  check('... and an old value there is said', [await text('#back'), await names()], ['1', ['back']])
}

// `kissly dev` draws an open page again after a save (src/repaint.js). A
// check that nothing happened waits for something later that did.
async function sectionAA() {
  section = 'AA'
  const line = () => text('#engine-repaint')
  const sent = () => ctl.log.filter((l) => l.kind !== 'question').map((l) => `${l.method ?? l.kind} ${l.url}`)
  const words = (w) => until(`document.getElementById('title')?.textContent === '${w}'`, `the page to say ${w}`)
  const questions = (n) => untilServer(() => ctl.dev.held.length === n, `${n} held questions`)
  let version = 9
  const save = (change) => { Object.assign(ctl.dev.page, change); control.devSave(devVersion(1, ++version)) }
  // From a page of a shipped site: the page before it, still open, would
  // take the new server's version for a save, and load itself anew.
  const devStart = async () => {
    control.reset()
    await open('/note')
    control.devStart()
    version = 9
  }
  const openDev = async () => {
    await devStart()
    await open('/dev')
    await js('window.__mark = 1')
    await questions(1)
    ctl.log.length = 0
  }

  await openDev()
  await js(`document.getElementById('name').focus()`)
  await type('typed')
  // Firefox brings the caret into view a moment after a key, whatever was
  // scrolled since: scrolled until it stays.
  await js(`document.getElementById('text').value = 'some words'`)
  await until(`(window.scrollTo(0, 700), new Promise((resolve) => setTimeout(() => resolve(Math.round(window.scrollY) === 700), 200)))`, 'the scroll to stay')
  const typed0 = await js(`document.getElementById('name').value`)
  save({ words: 'two', count: 7 })
  await words('two')
  check('a save: the page says what a reload would, and keeps what was typed, the focus, the scroll and what its code holds',
    await js(`[document.title, document.getElementById('count').textContent, document.getElementById('name').value,
      document.activeElement.id, document.getElementById('text').value, Math.round(window.scrollY), window.__mark]`),
    ['Dev two', '7', typed0, 'name', 'some words', 700, 1])
  check('... of a page that had something typed', typed0 !== 'first', true)
  check('... by one GET of the page\'s own address, and nothing else', sent(), ['GET /dev'])
  check('... and what the page runs at its load is not run again', await js('window.__invRuns'), ['one'])
  save({ words: 'three' })
  await words('three')
  check('... and again for the next save', [sent(), await js('window.__mark')], [['GET /dev', 'GET /dev'], 1])

  // A tab that is not shown.
  await js('window.__hidden = true')
  save({ words: 'four' })
  await questions(1)
  save({ words: 'five' })
  await questions(1)
  const hidden = [sent().length, await text('#title')]
  await js(`window.__hidden = false; document.dispatchEvent(new Event('visibilitychange'))`)
  await words('five')
  check('a tab that is hidden is drawn again when it is shown, once for all the saves between', [hidden, sent().length], [[2, 'three'], 3])

  // A part a live action drew, and a write under way.
  await openDev()
  await settle(await start('kissly.action.get_inventory(null, {})'))
  const drawn = await js(`document.getElementById('inventory').outerHTML`)
  ctl.log.length = 0
  save({ words: 'two' })
  await words('two')
  check('what a live action drew stays its stream\'s', [await js(`document.getElementById('inventory').outerHTML`), drawn.includes('apple')], [drawn, true])
  control.hold((i) => i.op === 'restock', { once: true })
  const write = await start('kissly.action.restock(null, {})')
  await control.waitHeld((i) => i.op === 'restock')
  save({ words: 'three' })
  await untilServer(() => ctl.dev.held.length === 1, 'the next question')
  const during = sent()
  control.release(control.held((i) => i.op === 'restock')[0])
  await settle(write)
  await words('three')
  check('a save while an action is under way: the page is asked for after its answer', [during, sent()],
    [['GET /dev', 'call /restock'], ['GET /dev', 'call /restock', 'GET /dev']])

  // The head.
  await openDev()
  ctl.dev.sheetsHeld.add(52)
  const sheets = () => js(`[...document.querySelectorAll('head link')].map((l) => l.getAttribute('href'))`)
  const colour = () => js(`getComputedStyle(document.getElementById('title')).color`)
  save({ words: 'two', sheets: [52, 53], style: 'p { margin: 2px }' })
  await words('two')
  await untilServer(() => ctl.dev.sheets.length === 1, 'the new stylesheet to be asked for')
  check('a new stylesheet: the old one stays while the new one loads', [await sheets(), await colour()], [['/style-52.css', '/style-53.css', '/style-51.css'], 'rgb(248, 0, 0)'])
  ctl.dev.sheetsHeld.clear()
  for (const resolve of ctl.dev.sheets.splice(0)) resolve()
  await until(`document.querySelectorAll('head link').length === 2`, 'the old stylesheet to go')
  check('... and goes when it has; a <style> is drawn again, and the page was not loaded anew',
    [await sheets(), await colour(), await js(`document.querySelector('head style').textContent`), await js('window.__mark')],
    [['/style-52.css', '/style-53.css'], 'rgb(72, 0, 0)', 'p { margin: 2px }', 1])

  // What cannot be drawn.
  await openDev()
  ctl.dev.failing = true
  save({ words: 'two' })
  await until(`document.getElementById('engine-repaint') !== null`, 'the line that says so')
  check('an action that now fails: the page stays as it was, and says so in the server\'s words',
    [await line(), await text('#title'), sent()],
    ['kissly (development): repaint: This page could not be drawn again after the save: This could not be done.', 'one', ['GET /dev', 'failure undefined']])
  ctl.dev.failing = false
  save({ words: 'three' })
  await words('three')
  check('... and the next save draws it, and takes the line away', [await line(), await js('window.__mark')], [null, 1])

  // A document that answered a form the browser sent.
  await openDev()
  await js('window.__old = true')
  await js(`document.getElementById('send').click()`)
  await until('!window.__old && window.kissly && kissly.ready', 'the form\'s answer')
  await questions(1)
  ctl.log.length = 0
  for (const w of ['two', 'three']) {
    save({ words: w })
    await until(`document.getElementById('engine-repaint') !== null`, 'the line that says so')
    await questions(1)
  }
  check('a page that answered a form is never asked for again, nor loaded anew: the form is not sent twice',
    [sent(), await text('#title'), await line()],
    [[], 'one', 'kissly (development): repaint: Files were saved. This page answered a form, so it is not asked for again.'])

  // Scripts changed.
  const rebuilt = (n) => { ctl.build = String(n).repeat(32) }
  const buildFirst = ctl.build
  for (const [what, change] of [['the page\'s own code', () => rebuilt(7)], ['a script of assets/', () => { ctl.dev.page.script = 5 }]]) {
    await openDev()
    change()
    save({ words: 'two' })
    await until(`window.__mark === undefined && document.getElementById('title')?.textContent === 'two'`, 'the page loaded anew')
    check(`${what} changed, nothing typed: the page is loaded anew`, sent().every((l) => l === 'GET /dev'), true)
    ctl.build = buildFirst
    await openDev()
    await js(`document.getElementById('text').value = 'kept'`)
    change()
    save({ words: 'two' })
    await until(`document.getElementById('engine-failure')?.hasAttribute('data-framework-failure')`, 'the notice')
    check('... and with something typed, it waits and says so',
      [await text('#engine-failure'), await text('#title'), await js(`[document.getElementById('text').value, window.__mark]`)],
      ['This page is out of date. Nothing was changed. Reload to continue. What you typed is still here.', 'one', ['kept', 1]])
    ctl.build = buildFirst
  }

  // A failure page waits for the save that ends it.
  await devStart()
  ctl.dev.failing = true
  ctl.dev.version = 'none'
  await open('/dev')
  await questions(1)
  check('a page opened while nothing could draw it is the failure page', await text('h1'), 'This could not be done')
  // Held as long as the server holds one, twice, with nothing to say.
  await js('kissly.debug.options.askForMs = 0')
  for (let i = 0; i < 2; i++) { for (const answer of ctl.dev.held.splice(0)) answer(); await questions(1) }
  check('... which asks for as long as that lasts, and does not take it for a server gone', await line(), null)
  ctl.dev.failing = false
  save({ words: 'two' })
  await words('two')
  check('... and is loaded when something can', await js('typeof kissly.action'), 'object')

  // What a person has under their hands, in fields with no id.
  const opened = async (fields) => { await openDev(); save({ fields }); await until(`document.getElementById('fields').childNodes.length > 0`, 'the fields'); await questions(1) }
  const field = (name) => `document.querySelector('#fields [name=${name}]')`
  const typeIn = async (element, words) => { await js(`${element}.focus()`); await type(words) }
  // Firefox types into an element edited in place only where a caret is.
  const caretIn = (element) => js(`${element}.focus(); getSelection().selectAllChildren(${element})`)
  const holds = () => js(`[...document.querySelectorAll('#fields input, #fields textarea')].map((e) => [e.name, e.type === 'checkbox' ? e.checked : e.value])`)
  const label = (name) => `<label>${name} <input name="${name}"></label>`
  await opened(label('name') + label('mail'))
  await typeIn(field('name'), 'Ann')
  await typeIn(field('mail'), 'mine')
  save({ words: 'two', fields: label('title') + label('name') + label('mail') })
  await words('two')
  check('a field added before others with no id: what was typed stays in its own, and the focus',
    [await holds(), await js(`document.activeElement.name`), await js(`document.querySelectorAll('#fields [id]').length`)],
    [[['title', ''], ['name', 'Ann'], ['mail', 'mine']], 'mail', 0])
  await opened('<input name="a" value="1"><input type="checkbox" name="c"><textarea name="t">old</textarea><select name="s"><option>x</option><option>y</option></select>')
  await typeIn(field('a'), 'more')
  await typeIn(field('t'), 'more')
  const typedText = await js(`[${field('a')}.value, ${field('t')}.value]`)
  await js(`${field('c')}.checked = true; ${field('s')}.value = 'y'`)
  save({ words: 'two', fields: '<input name="a" value="2"><input type="checkbox" name="c"><textarea name="t">new</textarea><select name="s"><option>w</option><option>x</option><option selected>y</option></select>' })
  await words('two')
  check('... and another first value in the markup does not take its place', await js(`[${field('a')}.value, ${field('t')}.value, ${field('c')}.checked, ${field('s')}.value]`), [...typedText, true, 'y'])
  // Rows of a list have one name for all their fields, and an id of their own.
  const row = (id) => `<p id="row-${id}"><input name="amount"></p>`
  await opened(row(1) + row(2))
  await typeIn(`document.querySelector('#row-2 input')`, '7')
  save({ words: 'two', fields: row(0) + row(1) + row(2) })
  await words('two')
  check('... and a row\'s field is found by its row', await holds(), [['amount', ''], ['amount', ''], ['amount', '7']])
  const nameless = '<input><input>'
  await opened(nameless)
  await typeIn(`document.querySelector('#fields input')`, 'mine')
  save({ words: 'two', fields: '<input>' + nameless })
  await until(`document.getElementById('engine-repaint') !== null`, 'the line that says so')
  check('... and where no one can say which field it is, nothing is drawn or lost, and the page says what to do',
    [(await line()).includes('Give the field a name or an id that stays'), await text('#title'), await holds(), await js('window.__mark')], [true, 'one', [['', 'mine'], ['', '']], 1])

  await opened('<div contenteditable>first</div><p>a</p>')
  await caretIn(`document.querySelector('#fields div')`)
  await type('mine')
  const written = await text('#fields div')
  save({ words: 'two', fields: '<div contenteditable>second</div><p>b</p>' })
  await words('two')
  check('what was typed into an element that is edited in place stays, and the rest is drawn', [written !== 'first', await text('#fields div') === written, await text('#fields p'), await js(`document.querySelectorAll('[data-ignore-morph], [data-engine-visited]').length`)], [true, true, 'b', 0])

  await opened('<dialog id="dialog"><input id="inner"><b>a</b></dialog><details><summary>s</summary>x</details>')
  await js(`document.getElementById('dialog').showModal(); document.querySelector('details').open = true`)
  await typeIn(`document.getElementById('inner')`, 'mine')
  save({ words: 'two', fields: '<dialog id="dialog"><input id="inner"><b>b</b></dialog><details><summary>s</summary>y</details>' })
  await words('two')
  const dialog = () => js(`(() => { const d = document.getElementById('dialog'); return [d.open, d.matches(':modal'), document.activeElement.id, document.getElementById('inner').value, document.querySelector('#dialog b').textContent, document.querySelector('details').open, document.querySelectorAll('[data-preserve-attr]').length] })()`)
  check('an open dialog is drawn and stays open, with what was typed in it, as does a <details>', await dialog(), [true, true, 'inner', 'mine', 'b', true, 0])
  check('... and closes as before', await js(`(() => { const d = document.getElementById('dialog'); d.close(); return [d.open, d.matches(':modal')] })()`), [false, false])

  // Code changed and put back.
  await openDev()
  await js(`document.getElementById('text').value = 'kept'`)
  rebuilt(7)
  save({ words: 'two' })
  await until(`document.getElementById('engine-failure')?.hasAttribute('data-framework-failure')`, 'the notice')
  ctl.build = buildFirst
  save({ words: 'three' })
  await words('three')
  check('code changed and put back: the page is drawn, and no longer says that it is out of date', [await js(`document.getElementById('engine-failure')?.textContent ?? ''`), await js(`document.getElementById('text').value`)], ['', 'kept'])
  await opened('<input type="color"><input type="range">')
  rebuilt(7)
  save({ words: 'two' })
  await until(`window.__mark === undefined && document.getElementById('title')?.textContent === 'two'`, 'the page loaded anew')
  check('a colour and a range that nobody touched are not taken for typed: the page is loaded anew', true, true)
  ctl.build = buildFirst

  // The server gone, and back.
  await openDev()
  await js('kissly.debug.options.askForMs = 100')
  ctl.dev.gone = true
  for (const answer of ctl.dev.held.splice(0)) answer()
  await until(`document.getElementById('engine-repaint') !== null`, 'the line that says so')
  check('the server gone: the page says so', await line(), 'kissly (development): repaint: `kissly dev` is not answering.')
  ctl.dev.gone = false
  ctl.dev.version = devVersion(2, 1)
  ctl.dev.page.words = 'back'
  await js(`document.dispatchEvent(new Event('visibilitychange'))`)
  await words('back')
  check('... and when it is shown again it asks, and the line goes', [await line(), await js('window.__mark')], [null, 1])
  // The page in view all the time, and nothing touched: it goes on asking.
  const goneAgain = async (slowMs, version, w) => {
    await openDev()
    await js(`Object.assign(kissly.debug.options, { askForMs: 100, askSlowMs: ${slowMs} })`)
    ctl.dev.gone = true
    for (const answer of ctl.dev.held.splice(0)) answer()
    await until(`document.getElementById('engine-repaint') !== null`, 'the line that says so')
    Object.assign(ctl.dev, { gone: false, version })
    ctl.dev.page.words = w
  }
  await goneAgain(50, devVersion(2, 1), 'by itself')
  await words('by itself')
  check('... and with nobody touching it, it is drawn and the line goes', [await line(), await js('window.__mark')], [null, 1])
  // A tab opened then wakes the one that asks for all, however long it rests.
  await goneAgain(1e8, devVersion(2, 1), 'opened')
  const later = await newPage()
  await later.preload(shownAs)
  await later.navigate(base + '/dev')
  await words('opened')
  await questions(1)
  ctl.dev.page.words = 'saved'
  control.devSave(devVersion(2, 2)) // Of the server that was started since.
  await until(`document.getElementById('title')?.textContent === 'saved'`, 'the tab that was opened later to say saved', untilMs, later)
  check('... and a tab opened after that is drawn after the next save, as the first is', true, true)
  await later.navigate('about:blank')

  // One question for a whole browser.
  await openDev()
  const tabs = []
  for (let i = 0; i < 6; i++) {
    const tab = await newPage()
    await tab.preload(shownAs)
    await tab.navigate(base + '/dev')
    tabs.push(tab)
  }
  const untilIn = (tab, expression) => until(expression, `${expression} in tab ${tabs.indexOf(tab) + 1} of 6`, untilMs, tab)
  for (const tab of tabs) await untilIn(tab, 'window.kissly?.ready && document.readyState === "complete"')
  save({ words: 'two' })
  await words('two')
  for (const tab of tabs) await untilIn(tab, `document.getElementById('title').textContent === 'two'`)
  // Every tab has been told and drawn again; one that asked for itself
  // would have asked before it drew.
  await questions(1)
  check('seven tabs hold one question, and each is drawn again', ctl.log.filter((l) => l.kind === 'question' && l.seen === devVersion(1, 10)).length, 1)
  await open('/board')
  await questions(1)
  save({ words: 'three' })
  for (const tab of tabs) await untilIn(tab, `document.getElementById('title').textContent === 'three'`)
  await questions(1)
  check('... and when the tab that asked is gone, one other asks', ctl.log.filter((l) => l.kind === 'question' && l.seen === devVersion(1, 11)).length, 1)
  for (const tab of tabs) await tab.navigate('about:blank')
  control.reset()
}

async function sectionI() {
  section = 'I'
  control.reset()
  await open('/board')
  check('the document carries its answer in one inert script', await js(`document.querySelectorAll('script[type="engine-answer"]').length`), 1)
  check('the policy header is the design\'s', (await fetch(base + '/board')).headers.get('content-security-policy'), policy)
  check('the engine\'s address is cached for ever', (await fetch(base + await js(`document.querySelector('script[src^="/engine-"]').getAttribute('src')`))).headers.get('cache-control'), 'public, max-age=31536000, immutable')
  await harvest(current)
  current = null
  check('no policy violation anywhere in this run (loads, calls, live events, every notice, the answer script)', violations, [])
  const network = consoleErrors.filter((e) => networkError.test(e.line))
  check('no console error but the network errors of the answers this run cuts on purpose', consoleErrors.filter((e) => !network.includes(e)), [])
  note('network errors in the console over the run (each a response cut on purpose)', network.length)
  check('the engine reported no call left with nothing to settle it, on any page', engineReports, [])
}
