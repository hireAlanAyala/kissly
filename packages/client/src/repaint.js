// `kissly dev` repaints the pages that are open: after a save every page
// becomes what a reload would show, and keeps what was typed, the focus and
// the scroll. In development only: the build joins this module with the
// engine only when the project's table says development, so a shipped
// site's file does not hold it (src/client_engine.zig, bundle.js).
//
// What it sends, all of it:
//   GET /engine-dev?seen=<version>   the question: is there another version?
//   GET <the page's own address>     the repaint
//   GET /engine-places               where the page's code is written, when
//                                    a piece of it has something to say
// Nothing else, ever. An action is never sent again: a document that
// answered a form is not asked for again and not reloaded (`posted`), and
// what a document's answer script would run is not run.
//
// A version is the server's word for what it draws pages with; it is only
// ever compared, and a later one is the greater. The document says the one
// it was drawn under in an element the server writes in development alone:
//   <script type="engine-dev">VERSION</script>
//   <script type="engine-dev">VERSION posted</script>   it answered a form
//   <script type="engine-dev">none</script>   nothing had drawn anything yet
// A document without that element is no development server's: nothing here
// runs.
import * as dom from './dom.js'
import { answerScriptRead } from './wire.js'
import { inside } from './engine.js'

// A question is held by the server for 25 s at most
// (`question_held_ms`, src/dte/server_changes.zig). One that gave nothing
// for 10 s more reached nobody: the network, or a server that stopped.
const questionMs = 25000 + 10000
// The server gone is asked for this often: a save that compiles the server
// takes seconds, and a quarter of one is not seen. It answers from memory.
const askAgainMs = 250
// This long, then the page says so and asks this often instead: the
// longest compile of the server seen is under a minute. It never stops
// asking: a `dev` started the next day is heard of by a tab that nobody
// touched, and by every tab that it asks for.
const askForMs = 60000
const askSlowMs = 5000
// The old stylesheet stays until the new one is loaded, or this long: one
// that never loads must not keep the old version for ever.
const sheetWaitMs = 5000
// A repaint waits for a write under way, asking this often. A write ends
// within the engine's own time limit, so the wait does.
const writeWaitMs = 50
// A document that was asked for before an action was sent may show the
// page as it was before it: asked for again, this many times.
const drawAgainMax = 5
// A form the browser sent by itself is on its way for at most the server's
// limit on a request; a reload in that time would cut it off.
const formSentMs = 10000

// Its start and its count of changes, in hex (`version`, server_changes.zig).
const versionText = /^[0-9a-f]{16}-[0-9a-f]{16}$/
const none = 'none'
const lineId = 'engine-repaint'

const { options } = inside
const wait = (ms) => new Promise((resolve) => setTimeout(resolve, ms))
const visible = () => !dom.hidden(document)

// The server's word in a document: { version, posted } or null.
function wordOf(parsed) {
  const script = [...dom.querySelectorAllOf(parsed, 'script[type="engine-dev"]')].pop()
  if (script === undefined) return null
  const [version, posted, more] = dom.textContent(script).split(' ')
  if (more !== undefined || (posted !== undefined && posted !== 'posted')) return null
  if (version !== none && !versionText.test(version)) return null
  return { version, posted: posted === 'posted' }
}

// The build a document names, or null for one with no answer script: the
// framework's failure page, another program's.
function buildOf(parsed) {
  const script = [...dom.querySelectorAllOf(parsed, 'script[type="engine-answer"]')].pop()
  if (script === undefined) return null
  try { return answerScriptRead(dom.textContent(script)).build } catch { return null }
}

const failureOf = (parsed) => dom.getAttribute(dom.body(parsed), 'data-framework-failure')
const scriptsOf = (parsed) => [...dom.querySelectorAllOf(parsed, 'script[src]')]
  .map((script) => dom.getAttribute(script, 'src')).join('\n')

// --- where the page's code is written -------------------------------------------

// The table has a number for each piece, and the places are a list of the
// server's, asked for when there is one to say. In the table they would make
// the engine's file, and so the build, another for each line that moved
// (src/client_build.zig, `where_write`). Asked for without a pause, since
// what is said is said at once.
let places = null
function placeSaid(number) {
  if (typeof number !== 'number') return null
  if (places === null) {
    places = []
    try {
      const said = JSON.parse(placesAsk())
      // Of another build the numbers are other pieces'. Before the page has
      // read its own (''), nobody could have saved.
      if (['', said.build].includes(inside.build())) places = said.places
    } catch { /* No list: no place is better than a wrong one. */ }
  }
  return places[number] ?? null
}
function placesAsk() {
  // `kissly check` runs a page with no server to ask (pages.mjs).
  const given = globalThis[Symbol.for('engine-places')]
  if (typeof given === 'function') return given()
  const request = new XMLHttpRequest()
  request.open('GET', '/engine-places', false)
  request.send()
  return request.responseText
}
inside.placeSaid = placeSaid

// --- one line on the page ----------------------------------------------------

// What a repaint has to say, one line at a time, in the development box:
// the next one takes its place, and a repaint that worked takes it away.
function say(text) {
  const old = dom.getElementById(document, lineId)
  if (text === null) { if (old !== null) dom.remove(old); return }
  if (old !== null && dom.textContent(old) === text) return
  if (old !== null) dom.remove(old)
  const line = inside.report('repaint', text)
  if (line === null) return
  dom.setAttribute(line, 'id', lineId)
  dom.setAttribute(line, 'style', 'position:fixed;bottom:0;left:0;right:0;margin:0;' +
    'z-index:2147483647;padding:0.5rem 1rem;background:#fff8e1;color:#222;' +
    'border-top:1px solid #db9;font-family:system-ui,sans-serif')
}

// --- the page's head -----------------------------------------------------------

// The stylesheets and styles of <head> the server wrote, as they are on the
// page: one that the page's own code added is not here, and is left alone.
let sheets = []
let styles = []
const sheetsOf = (parsed) => [...dom.querySelectorAllOf(parsed, 'head link[rel~="stylesheet" i]')]
const stylesOf = (parsed) => [...dom.querySelectorAllOf(parsed, 'head style')]

// The old stylesheets that wait for the new ones to load. A link on its way
// out that the next document names again stays.
const leaving = new Set()

function sheetsApply(parsed) {
  const next = []
  const loads = []
  const onPage = [...sheets, ...leaving]
  let after = null
  for (const wanted of sheetsOf(parsed)) {
    let link = onPage.find((old) => dom.isEqualNode(old, wanted) && !next.includes(old))
    if (link === undefined) {
      link = dom.importNode(document, wanted, true)
      loads.push(new Promise((resolve) => dom.addEventListener(link, 'load', resolve)))
      // Where the server has it among the others: their order decides what
      // of two rules wins.
      if (after !== null) dom.after(after, link)
      else if (onPage.length > 0) dom.before(onPage[0], link)
      else dom.append(dom.head(document), link)
    }
    leaving.delete(link)
    next.push(link)
    after = link
  }
  const gone = onPage.filter((old) => !next.includes(old))
  for (const old of gone) leaving.add(old)
  sheets = next
  const removeGone = () => {
    for (const old of gone) if (leaving.delete(old)) dom.remove(old)
  }
  if (loads.length === 0) removeGone()
  else Promise.race([Promise.all(loads), wait(sheetWaitMs)]).then(removeGone)
}

function stylesApply(parsed) {
  const wanted = stylesOf(parsed)
  wanted.forEach((style, index) => {
    if (index < styles.length) {
      if (dom.textContent(styles[index]) !== dom.textContent(style))
        dom.textContentSet(styles[index], dom.textContent(style))
      return
    }
    styles.push(dom.importNode(document, style, true))
    dom.append(dom.head(document), styles[index])
  })
  for (const old of styles.splice(wanted.length)) dom.remove(old)
}

// --- what was typed -------------------------------------------------------------

// What was typed into an element that is no control (`contenteditable`) has
// no first value to compare with: once it was, it is taken for typed.
const edited = new Set()
let formSentAt = -Infinity

// The whole of what is edited: an element inside is edited by it.
function editedAdd(element) {
  const editable = (node) => node instanceof HTMLElement && dom.isContentEditable(node)
  if (!editable(element)) return
  while (editable(dom.parentElement(element))) element = dom.parentElement(element)
  edited.add(element)
}

// What the browser shows in an input before anyone touches it: some have a
// value of their own (a colour, a range), and some correct the markup's.
function inputFirst(control) {
  const untouched = dom.createElement(document, 'input')
  for (const name of ['type', 'min', 'max', 'step', 'value']) {
    const value = dom.getAttribute(control, name)
    if (value !== null) dom.setAttribute(untouched, name, value)
  }
  return untouched.value
}

function controlTyped(control) {
  if (control instanceof HTMLSelectElement) {
    const options = [...control.options]
    // With no option marked, a list of one choice shows its first that can
    // be chosen; that is its first value.
    const marked = options.some((option) => option.defaultSelected)
    const first = marked || control.multiple ? null : options.find((option) => !option.disabled)
    return options.some((option) => option.selected !== (option.defaultSelected || option === first))
  }
  if (control instanceof HTMLTextAreaElement) return control.value !== control.defaultValue
  if (control.type === 'hidden') return false
  if (control.type === 'file') return control.files.length > 0
  if (control.type === 'checkbox' || control.type === 'radio')
    return control.checked !== control.defaultChecked
  return control.value !== inputFirst(control)
}

// Every element of the page that holds something a person put there.
function typed() {
  for (const element of edited) if (!dom.isConnected(element)) edited.delete(element)
  return [...edited,
    ...[...dom.querySelectorAllOf(document, 'input, textarea, select')].filter(controlTyped)]
}

// The element of `parsed` that is the same one as `element`, or null when
// that is not sure: what was typed is never put in another field, and never
// drawn away. The same is one of its kind with its id; with none, the only
// one with its name in the page, or in the part of it whose id both have (a
// row of a list).
function sameOf(parsed, element) {
  const tag = dom.localName(element)
  const kindOf = (other) => (other instanceof HTMLInputElement ? other.type : '')
  const nameOf = (other) => JSON.stringify([kindOf(other), dom.getAttribute(other, 'name'),
    ['checkbox', 'radio'].includes(kindOf(other)) ? dom.getAttribute(other, 'value') : null])
  const selector = edited.has(element) ? `${tag}[contenteditable]` : tag
  const allOf = (root) => [...dom.querySelectorAllOf(root, selector)]
  const [here, there] = [allOf(document), allOf(parsed)]
  const only = (keyOf) => {
    const key = keyOf(element)
    if (key === null) return null
    const same = [here, there].map((all) => all.filter((other) => keyOf(other) === key))
    return same.every((found) => found.length === 1) ? same[1][0] : null
  }
  const partOf = (other) => {
    const part = dom.parentElement(other) && dom.closest(dom.parentElement(other), '[id]')
    return part === null ? null : JSON.stringify([dom.id(part), nameOf(other)])
  }
  return only((other) => (dom.id(other) === '' ? null : JSON.stringify([dom.id(other), kindOf(other)]))) ??
    only(nameOf) ?? only(partOf)
}

// What a control holds, and how it is put back: where the new markup says
// another first value, the swap takes that one.
function heldOf(control) {
  if (control instanceof HTMLSelectElement) {
    const chosen = [...control.selectedOptions].map((option) => option.value)
    return {
      fits: (other) => chosen.every((value) => [...other.options].some((option) => option.value === value)),
      putBack() {
        for (const option of control.options) {
          const selected = chosen.includes(option.value)
          if (option.selected !== selected) option.selected = selected
        }
      },
    }
  }
  if (control instanceof HTMLInputElement && ['checkbox', 'radio'].includes(control.type)) {
    const { checked } = control
    return { fits: () => true, putBack() { if (control.checked !== checked) control.checked = checked } }
  }
  if (edited.has(control) || control.type === 'file') return { fits: () => true, putBack() {} }
  const { value, selectionStart, selectionEnd } = control
  return { fits: () => true, putBack() {
    if (control.value === value) return
    control.value = value
    if (selectionStart !== null) control.setSelectionRange(selectionStart, selectionEnd)
  } }
}

// Prepares both documents so that the swap keeps what the person put in the
// page: each element that holds something is matched with its own in
// `parsed`, by an id that both have during the swap, and a dialog or a
// `<details>` is left open or closed as it is. `exceptIn`: the parts the
// swap does not touch. -> { why } or { done }, which is called after the
// swap and leaves nothing of this on the page.
const visited = 'data-engine-visited'
const preserve = 'data-preserve-attr'
const openKept = ' open'
function keep(parsed, exceptIn) {
  const { ignoreMorph } = inside
  const pairs = []
  for (const old of typed()) {
    if (exceptIn.some((part) => dom.contains(part, old))) continue
    const same = sameOf(parsed, old)
    const held = heldOf(old)
    if (same === null || pairs.some((pair) => pair.same === same) || !held.fits(same)) {
      const name = dom.getAttribute(old, 'name') ?? dom.getAttribute(old, 'id')
      return { why: `you typed in <${dom.localName(old)}${name === null ? '' : ` ${name}`}>, and the ` +
        'new page has no field that is surely the same one. The page stays as it was, with what ' +
        'you typed. Give the field a name or an id that stays, or reload the page and type again' }
    }
    pairs.push({ old, same, held, idOld: dom.getAttribute(old, 'id'), idNew: dom.getAttribute(same, 'id') })
  }
  for (const [index, { old, same }] of pairs.entries()) {
    for (const element of [old, same]) dom.setAttribute(element, 'id', `engine-kept-${index}`)
    dom.setAttribute(same, visited, '')
    // Its content is the person's: nothing in it is drawn.
    if (edited.has(old)) for (const element of [old, same]) dom.setAttribute(element, ignoreMorph, '')
  }
  // The browser holds a modal dialog by more than its attribute: without
  // the attribute the page would be held by a dialog that nobody sees.
  for (const element of dom.querySelectorAllOf(parsed, 'dialog, details'))
    dom.setAttribute(element, preserve, (dom.getAttribute(element, preserve) ?? '') + openKept)
  return { done() {
    const set = (element, name, value) => {
      if (value === null) dom.removeAttribute(element, name)
      else dom.setAttribute(element, name, value)
    }
    for (const { old, held, idOld, idNew } of pairs) {
      // In a part that a project's own `data-ignore-morph` keeps, the swap
      // did not come by.
      set(old, 'id', dom.hasAttribute(old, visited) ? idNew : idOld)
      dom.removeAttribute(old, visited)
      if (edited.has(old)) dom.removeAttribute(old, ignoreMorph)
      held.putBack()
    }
    for (const element of dom.querySelectorAllOf(document, 'dialog, details')) {
      const kept = dom.getAttribute(element, preserve)
      if (kept !== null && kept.endsWith(openKept))
        set(element, preserve, kept.slice(0, -openKept.length) || null)
    }
  } }
}

// The page loaded again by the browser: a GET of its address, never of a
// document that answered a form (`posted` is asked before this), and never
// while something would be lost by it.
function reloadOrSay() {
  const found = typed()
  if (found.length > 0 || inside.writeOpen() || performance.now() - formSentAt < formSentMs) {
    inside.noticeShow({ marker: 'out-of-date', heading: 'This page is out of date.',
      paragraph: 'Nothing was changed. Reload to continue. What you typed is still here.' })
    return
  }
  location.reload()
}

// --- the repaint -----------------------------------------------------------------

let page = null // the page's own word
let scripts = '' // the script files of the document the page shows
let wanted = '' // the last version heard of
let settled = '' // the version the page shows, or was found unable to show
let repainting = false

// The page's own address, asked for once, as the browser's reload asks:
// credentials the same, no cache, and no header of an action's call. A
// redirect is not followed: it is another page's address.
async function documentAsk() {
  const response = await fetch(location.pathname + location.search, { method: 'GET',
    credentials: 'same-origin', cache: 'no-store', redirect: 'manual' })
  const type = response.headers.get('content-type') ?? ''
  if (!type.startsWith('text/html')) return null
  return new DOMParser().parseFromString(await response.text(), 'text/html')
}

// One document, asked for when nothing the person did is under way, and
// asked for again when something was meanwhile: it may be older than the
// answer that is on the page. -> { parsed } or { why }.
async function documentFresh() {
  for (let turn = 0; turn < drawAgainMax; turn++) {
    while (inside.writeOpen()) await wait(writeWaitMs)
    const order = inside.order()
    let parsed
    try { parsed = await documentAsk() } catch { return { why: 'no answer came' } }
    if (parsed === null) return { why: 'the address answers with no page' }
    if (inside.order() === order) return { parsed }
  }
  return { why: 'the page sends actions without a pause' }
}

// A whole document put in the place of the page's, outside an answer. What
// a stream drew stays the stream's (arrival.js, rule 2): the document holds
// that part as it was before the stream. A live page's whole body is so
// left to its stream. Returns why it was refused, or null.
function documentDraw(parsed) {
  const { ignoreMorph } = inside
  const state = inside.state()
  if (state.documentOwner !== null) return null
  const refusal = inside.declarationsRefusal([{ document: parsed, tops: [dom.body(parsed)] }],
    [{ item: 0, target: 0, action: 'apply' }])
  if (refusal !== null) return refusal
  const drawn = Object.keys(state.owner).map((id) => dom.getElementById(document, id))
    .filter((element) => element !== null && dom.getElementById(parsed, dom.id(element)) !== null)
  for (const element of drawn) {
    dom.setAttribute(element, ignoreMorph, '')
    dom.setAttribute(dom.getElementById(parsed, dom.id(element)), ignoreMorph, '')
  }
  const { why, done } = keep(parsed, drawn)
  if (why !== undefined) {
    for (const element of drawn) dom.removeAttribute(element, ignoreMorph)
    return why
  }
  inside.liveNoticeRemove()
  try {
    inside.step(() => {
      try { inside.documentApply(parsed) } finally { done() }
      inside.pageRead()
      inside.redraw()
    })
  } finally {
    for (const element of drawn) dom.removeAttribute(element, ignoreMorph)
  }
  inside.liveNotice()
  inside.unmarkedBraces(dom.body(document))
  inside.sentRead(null)
  inside.keptRun()
  return null
}

// Draws the page again until it shows the last version heard of: one at a
// time, and one more for all that was heard meanwhile. A page that is not
// shown waits until it is (`shown`).
async function repaint() {
  if (repainting) return
  repainting = true
  try {
    while (wanted !== settled && visible()) {
      const asked = wanted
      const word = await repaintOnce()
      // The document may be of a later version than the one heard of.
      if (word !== null && word.version !== none && wanted === asked) wanted = word.version
      settled = word !== null && word.version === wanted ? wanted : asked
    }
  } finally {
    repainting = false
  }
}

// -> the word of the document that came, or null.
async function repaintOnce() {
  if (page.posted) {
    say('Files were saved. This page answered a form, so it is not asked for again.')
    return null
  }
  // A failure page, or a page that never started: nothing to keep.
  if (failureOf(document) !== null || !inside.ready()) { location.reload(); return null }
  const { parsed, why } = await documentFresh()
  if (parsed === undefined) {
    say(`This page could not be drawn again after the save: ${why}.`)
    return null
  }
  const word = wordOf(parsed)
  const build = buildOf(parsed)
  if (failureOf(parsed) !== null || build === null) {
    const [heading] = dom.querySelectorAllOf(parsed, 'h1')
    say('This page could not be drawn again after the save' +
      (heading === undefined ? '.' : `: ${dom.textContent(heading)}.`))
    return word
  }
  // Code that has run cannot be taken back.
  if (build !== inside.build() || scriptsOf(parsed) !== scripts || inside.streamsEnded()) {
    reloadOrSay()
    return word
  }
  places = null // The lines may have moved.
  inside.upToDate(parsed)
  // The server's two scripts are not of the page: what they would run is
  // an answer's, and nothing is answered here.
  for (const script of dom.querySelectorAllOf(parsed,
    'script[type="engine-dev"], script[type="engine-answer"]')) dom.remove(script)
  let refusal
  try { refusal = documentDraw(parsed) } catch (error) { refusal = String(error) }
  if (refusal !== null) {
    say(`This page could not be drawn again after the save: ${refusal}.`)
    return word
  }
  sheetsApply(parsed)
  stylesApply(parsed)
  say(null)
  return word
}

function heard(version) {
  if (version === wanted) return
  wanted = version
  repaint()
}

// --- the question ------------------------------------------------------------------

// One tab of the browser asks for all of them, the one that holds this
// lock: a browser gives a server six connections in all, and the pages'
// own streams take up to four. Where there are no locks (an address that is
// not localhost, over plain http) each tab asks for itself while it is
// shown.
const lockName = 'engine-dev'
let channel = null
let asking = null // the AbortController of this tab's part in the question
let wake = null // ends the wait of the tab that asks

async function questionAsk(seen, signal) {
  const response = await fetch(`/engine-dev?seen=${seen}`, { credentials: 'omit',
    cache: 'no-store', signal: AbortSignal.any([signal, AbortSignal.timeout(options.questionMs)]) })
  const version = await response.text()
  // `none` is the answer to `none` alone: still nothing can draw a page.
  if (!versionText.test(version) && !(version === none && seen === none))
    throw new Error('not the answer of a development server')
  return version
}

// Asks until `signal` ends it. A server that is gone is asked again and
// again for a time; then it is said, and asked less often, and at once when
// a tab is shown or opened.
async function questionsAsk(signal) {
  let goneAt = null
  let said = false
  while (!signal.aborted) {
    let pauseMs = askAgainMs
    try {
      const version = await questionAsk(wanted, signal)
      goneAt = null
      if (said) { said = false; tellAll({ answering: true }) }
      if (version !== wanted) { tellAll({ version }); continue }
      // Nothing changed: the server's time to hold a question is up, or its
      // places were full and this one was given to another. Asked again
      // after a moment, so that full places are never a race for them.
    } catch {
      if (signal.aborted) return
      goneAt ??= performance.now()
      if (performance.now() - goneAt >= options.askForMs) {
        pauseMs = options.askSlowMs
        if (!said) { said = true; tellAll({ answering: false }) }
      }
    }
    await Promise.race([wait(pauseMs), new Promise((resolve) => { wake = resolve })])
    wake = null
  }
}

function tellAll(message) {
  if (channel !== null) channel.postMessage(message)
  told(message)
}

// What the tab that asks says, and what the others say to it:
//   { version }     there is this version
//   { answering }   whether the server answers
//   { have }        a tab that opened, with the version it was drawn under
//   { shown }       a tab is shown again
function told(message) {
  if (message.version !== undefined) heard(message.version)
  if (message.answering === false) say('`kissly dev` is not answering.')
  if (message.answering === true) say(null)
  // A tab of an older version missed what was told before it opened. One of
  // a newer was drawn by a server that this one has not heard yet.
  if (message.have !== undefined && asksForAll && message.have < wanted)
    tellAll({ version: wanted })
  if ((message.have !== undefined || message.shown === true) && wake !== null) wake()
}

let asksForAll = false

function questionsStart() {
  if (asking !== null) return
  asking = new AbortController()
  const { signal } = asking
  // A failure page drawn before anything could draw a page: only the
  // server knows when that has passed, so the page asks for itself.
  if (page.version === none || navigator.locks === undefined) {
    if (page.version === none || visible()) questionsAsk(signal)
    else asking = null
    return
  }
  channel = new BroadcastChannel(lockName)
  channel.onmessage = (event) => told(event.data)
  channel.postMessage({ have: wanted })
  navigator.locks.request(lockName, { signal }, async () => {
    asksForAll = true
    await questionsAsk(signal)
    asksForAll = false
  }).catch(() => {}) // Ended while it waited for the lock.
}

function questionsStop() {
  if (asking === null) return
  asking.abort()
  asking = null
  if (channel !== null) channel.close()
  channel = null
}

function shown() {
  if (navigator.locks === undefined && page.version !== none) {
    if (visible()) questionsStart()
    else questionsStop()
  }
  if (!visible()) return
  if (wake !== null) wake()
  if (channel !== null) channel.postMessage({ shown: true })
  repaint()
}

export function start() {
  page = wordOf(document)
  if (page === null) return
  wanted = page.version
  settled = page.version
  scripts = scriptsOf(document)
  sheets = sheetsOf(document)
  styles = stylesOf(document)
  dom.addEventListener(document, 'visibilitychange', shown)
  dom.addEventListener(document, 'input', (event) => editedAdd(event.target), true)
  // Asked at the window, after every listener of the page's had its say.
  addEventListener('submit', (event) => {
    if (!event.defaultPrevented) formSentAt = performance.now()
  })
  // A page in the back/forward cache asks nothing; it asks when it is back,
  // with the version it shows.
  addEventListener('pagehide', questionsStop)
  addEventListener('pageshow', (event) => { if (event.persisted) questionsStart() })
  questionsStart()
}

if (inside.first) {
  // Tests shorten the waits.
  Object.assign(options, { questionMs, askForMs, askSlowMs })
  if (dom.readyState(document) === 'loading')
    dom.addEventListener(document, 'DOMContentLoaded', start)
  else start()
}
