// The pages of `kissly check`, in node: a window for each person's
// open page, on jsdom, running the page's own code and the engine's own
// file as the server sent them (docs/plans/page-tests.md). Used by
// `check` alone: nothing here is part of a running site.
//
// This process moves nothing by itself. `check` (src/check_pages.zig)
// writes one command a line on its standard input and reads one answer
// a line from its standard output. The page's network is `check`: a
// request the page makes is told in the answer, and its response comes
// as a later command, in the pieces and the order `check` chooses. The
// page's clock is `check`'s: a timer fires when a command moves the
// time to it, and never by the machine's clock. What is random in a
// page is drawn from the name of its person and the count of the pages
// that person opened. So the same commands give the same answers.
//
// A command (JSON, one line):
//   {do:'reset', now_ms}                     every page closed, a new test
//   {do:'open', person, url, response, now_ms}
//                                            the document a navigation got
//                                            (the whole response, base64)
//   {do:'answer', id, bytes, end}            bytes of the response to a
//                                            request (base64); `end`: the
//                                            connection closed after them
//   {do:'click', person, text, in}           press the one button or link
//   {do:'type', person, text, control, in}   type in the one field
//   {do:'look', person}                      what the person sees
//   {do:'find', person, selectors, texts, foundSizeMax}
//                                            the elements of the person's
//                                            page that each selector
//                                            matches (`page_code.mjs`)
//   {do:'find', person:null, document, pieces, selectors, texts,
//    foundSizeMax}                           the same of an answer nobody
//                                            has open: a document, or the
//                                            pieces of markup of an
//                                            update (each base64); no
//                                            script of it runs
//   {do:'valid', selectors}                  which of them are selectors
//   {do:'time', now_ms}                      the time is now this
//   {do:'close', person}
//
// Every answer says what happened since the last one:
//   requests   the requests pages made: {id, person, kind, method, url,
//              headers, body}; kind is 'script', 'call', 'stream' or 'own'
//   aborted    ids of requests their page gave up
//   leaves     navigations pages asked for: {person, url}
//   errors     what a page's code threw: {person, text}
//   reports    the engine's development reports, and what a page wrote
//              with `console.error`: {person, text}
//   lacks      what a page used that this page does not have: the test is
//              then not one of that page (`lacks.mjs`)
//   timer_ms   when the next timer of any page is due; null for none
//   result     the command's own (`page_code.mjs`), for click, type, look,
//              find and valid
import { createRequire } from 'node:module'
import path from 'node:path'
import crypto from 'node:crypto'
import fs from 'node:fs'
import readline from 'node:readline'
import { Worker } from 'node:worker_threads'
import { pageActSource } from './page_code.mjs'
import { lacksInstall, lacksOfMarkup } from './lacks.mjs'
import { headRead, bodyRead } from './response.mjs'

const require = createRequire(import.meta.url)
const jsdomMain = require.resolve('jsdom')
const jsdomRequire = createRequire(jsdomMain)

// jsdom does not navigate, and does not say where a page wants to go. Its
// one function for it is wrapped before jsdom takes it: an internal file,
// so the version is pinned (package.json) and `pages_test.mjs` holds the
// wrap to it.
const navigation = require(path.join(path.dirname(jsdomMain), 'jsdom/living/window/navigation.js'))
const { serializeURL } = jsdomRequire('whatwg-url')
const navigateOwn = navigation.navigate
const leaving = new WeakMap() // a window -> its page
navigation.navigate = (window, url, flags) => {
  const page = leaving.get(window._globalProxy) ?? leaving.get(window)
  const own = window._document._URL
  // To a place in the page that is open (`#totals`): no page is asked
  // for. To the page's own address with no such part, a browser loads the
  // page again, as for any other address.
  const within = url.fragment !== null && !flags.reloadTriggered &&
    serializeURL(own, true) === serializeURL(url, true)
  if (page === undefined || within || url.scheme === 'javascript') {
    return navigateOwn(window, url, flags)
  }
  if (page.downloads === serializeURL(url)) {
    page.lack('a link that downloads a file (`download`): pressed, and no file is kept here')
    return
  }
  page.leave(serializeURL(url))
}
const { JSDOM, VirtualConsole, requestInterceptor } = require('jsdom')

// Every page is this site's.
const origin = 'http://localhost'

// `kissly check`'s copy of the build (src/build_lock.zig, `check_copy_path`).
const placesPath = 'framework/check/build/run/page_places.json'

// The most timers that run in one command before the page is said never
// to rest: a `setTimeout(again, 0)` that asks for itself has no end, and
// a page at rest runs a handful.
const timersTurnMax = 10_000

// The rounds of node's own queue a command waits with nothing happening
// before it answers: jsdom ends a script's load and a document's in
// tasks of its own, one after another.
const quietRounds = 3
const roundsMax = 2_000

let nowMs = 0
let timerNext = 1
let requestNext = 1
let activity = 0
const people = new Map() // a person's name -> the page open
const opened = new Map() // a person's name -> how many pages they opened
const pending = new Map() // a request's id -> the request
const scripts = new Map() // a script's address -> its text: the build names it
let out = outNew()

function outNew() {
  return { requests: [], aborted: [], leaves: [], errors: [], reports: [], lacks: [] }
}

// ---- what is random ------------------------------------------------------

// Bytes drawn from a seed, SHA-256 in counter mode: the same for the same
// person's same page in every run.
function randomOf(seed) {
  let counter = 0
  let block = Buffer.alloc(0)
  const bytes = (count) => {
    const drawn = Buffer.alloc(count)
    for (let at = 0; at < count; at++) {
      if (block.length === 0) {
        block = crypto.createHash('sha256').update(`${seed} ${counter++}`).digest()
      }
      drawn[at] = block[0]
      block = block.subarray(1)
    }
    return drawn
  }
  return { bytes, unit: () => bytes(6).readUIntBE(0, 6) / 2 ** 48 }
}

// ---- the clock -----------------------------------------------------------

function clockInstall(page, window) {
  const NativeDate = window.Date
  class PageDate extends NativeDate {
    constructor(...given) {
      if (given.length === 0) super(nowMs)
      else super(...given)
    }
    static now() { return nowMs }
  }
  window.Date = PageDate
  const openedMs = nowMs
  Object.defineProperty(window.performance, 'now', { value: () => nowMs - openedMs, configurable: true })
  const set = (run, delay, given, every) => {
    // Numbered across the pages: two due at one time run in the order set.
    const id = timerNext++
    const wait = Math.max(Number(delay) || 0, every ? 1 : 0)
    page.timers.set(id, { id, at: nowMs + Math.ceil(wait), run, given, every: every ? wait : null })
    activity++
    return id
  }
  window.setTimeout = (run, delay, ...given) => set(run, delay, given, false)
  window.setInterval = (run, delay, ...given) => set(run, delay, given, true)
  window.clearTimeout = window.clearInterval = (id) => { page.timers.delete(id) }
  window.requestAnimationFrame = (run) => set(() => run(nowMs - openedMs), 0, [], false)
  window.cancelAnimationFrame = window.clearTimeout
  window.queueMicrotask = (run) => queueMicrotask(() => {
    try { run() } catch (error) { page.threw(error) }
  })
}

// The timers of every page due by now, the earliest first, one at a time.
function timersRun() {
  let ran = 0
  for (;;) {
    let next = null
    for (const page of people.values()) {
      for (const timer of page.timers.values()) {
        if (timer.at > nowMs) continue
        if (next === null || timer.at < next.timer.at ||
          (timer.at === next.timer.at && timer.id < next.timer.id)) {
          next = { page, timer }
        }
      }
    }
    if (next === null) return ran
    const { page, timer } = next
    if (timer.every === null) page.timers.delete(timer.id)
    else timer.at += timer.every
    ran++
    activity++
    page.turns++
    if (page.turns > timersTurnMax) {
      page.timers.clear()
      page.lack('timers that never rest: more than ' + timersTurnMax + ' ran with no time passing')
      continue
    }
    try {
      if (typeof timer.run === 'function') timer.run(...timer.given)
      else page.window.eval(String(timer.run))  // the page's own `eval`: its policy's
    } catch (error) { page.threw(error) }
  }
}

function timerDue() {
  let due = null
  for (const page of people.values()) {
    for (const timer of page.timers.values()) if (due === null || timer.at < due) due = timer.at
  }
  return due
}

// ---- a request and its response --------------------------------------------

function requestMake(page, kind, method, url, headers, body) {
  const id = requestNext++
  const request = { id, page, kind, buffer: Buffer.alloc(0), head: null, mode: null, left: 0,
    body: null, parts: [], resolve: null, reject: null, done: false }
  pending.set(id, request)
  page.requests.add(request)
  out.requests.push({ id, person: page.person, kind, method, url, headers,
    body: body === null ? null : Buffer.from(body).toString('base64') })
  activity++
  return request
}

function requestEnd(request) {
  request.done = true
  pending.delete(request.id)
  request.page.requests.delete(request)
}

// The page gave the request up: its window closed, or its script aborted.
function requestAbort(request, error) {
  if (request.done) return
  requestEnd(request)
  out.aborted.push(request.id)
  if (request.head === null) request.reject(error)
  else if (request.body !== null) { try { request.body.error(error) } catch {} }
}

// What a script's `fetch` gets when its connection is gone.
const networkError = () => new TypeError('Failed to fetch')

function answerGive(command) {
  const request = pending.get(command.id)
  // Given up meanwhile: `check` is told, and what was on its way is dropped.
  if (request === undefined) return
  request.buffer = Buffer.concat([request.buffer, Buffer.from(command.bytes, 'base64')])
  activity++
  if (request.head === null) {
    if (!headRead(request)) {
      if (command.end) { requestEnd(request); request.reject(networkError()) }
      return
    }
    if (request.kind !== 'script') {
      const { status, headers } = request.head
      const empty = status === 204 || status === 304
      const stream = empty ? null : new ReadableStream({ start: (body) => { request.body = body } })
      request.resolve(new Response(stream, { status, headers }))
    }
  }
  const whole = bodyRead(request, (bytes) => {
    if (bytes.length === 0) return
    activity++
    if (request.body === null) request.parts.push(bytes)
    else request.body.enqueue(new Uint8Array(bytes))
  })
  if (!whole && !command.end) return
  requestEnd(request)
  // A response cut before its length, or a chunked one with no last
  // chunk, is a failed read in a browser: a stream ends so.
  const cut = !whole && request.mode !== 'close'
  if (request.kind === 'script') {
    if (cut) request.reject(networkError())
    else request.resolve(Buffer.concat(request.parts).toString('utf8'))
  } else if (request.body !== null) {
    if (cut) request.body.error(networkError())
    else request.body.close()
  }
}

// ---- the page's policy -----------------------------------------------------

// What the response's Content-Security-Policy lets a page's scripts do.
// The server sends one with every page that has the engine
// (`script-src 'self'`): a browser then runs no script written in the
// markup, no `on...` attribute and no text as code. jsdom knows no
// policy and would run them all, so the page here is held to it: a
// handler the build did not compile does nothing in a browser, and must
// do nothing here.
function policyOf(head) {
  const policy = { inline: true, evaluate: true, lack: null }
  for (const line of head.split('\r\n')) {
    const colon = line.indexOf(':')
    if (line.slice(0, colon).trim().toLowerCase() !== 'content-security-policy') continue
    const directives = new Map()
    for (const part of line.slice(colon + 1).split(';')) {
      const [name, ...sources] = part.trim().split(/\s+/)
      if (name !== '' && !directives.has(name.toLowerCase())) directives.set(name.toLowerCase(), sources)
    }
    const sources = directives.get('script-src') ?? directives.get('default-src')
    if (sources === undefined) continue
    if (!sources.includes("'unsafe-inline'")) policy.inline = false
    if (!sources.includes("'unsafe-eval'")) policy.evaluate = false
    if (sources.some((source) => /^'(nonce|sha\d+)-/.test(source))) {
      policy.lack = 'a script policy with a nonce or a hash'
    }
  }
  return policy
}

const scriptTypes = new Set(['', 'text/javascript', 'application/javascript', 'module'])

// The scripts and handlers written in this markup that the policy
// refuses are taken out, each said once as a browser's console says it.
function inlineRefuse(page, root) {
  const said = (what) => {
    const text = `the browser refuses ${what}: the page's Content-Security-Policy lets no script written in the markup run`
    if (!page.refused.has(text)) { page.refused.add(text); out.reports.push({ person: page.person, text }) }
  }
  const elements = [...root.querySelectorAll('*')]
  if (root.nodeType === 1) elements.unshift(root)
  for (const element of elements) {
    if (element.localName === 'script' && !element.hasAttribute('src') &&
      scriptTypes.has((element.getAttribute('type') ?? '').trim().toLowerCase())) {
      said('a <script> with its code in the page')
      element.remove()
      continue
    }
    for (const name of element.getAttributeNames()) {
      if (!name.toLowerCase().startsWith('on')) continue
      said(`the attribute \`${name}\` of a <${element.localName}>`)
      element.removeAttribute(name)
    }
  }
}

// ---- a page --------------------------------------------------------------

function pageFetch(page, input, init = {}) {
  const window = page.window
  let url
  try { url = new URL(typeof input === 'string' ? input : input.url ?? String(input), window.location.href) }
  catch { return Promise.reject(new TypeError('Failed to parse URL')) }
  if (url.origin !== origin) {
    page.lack(`fetch to another site (${url.origin})`)
    return Promise.reject(networkError())
  }
  // The engine's `pack` asks here first where a file may go. The file's
  // bytes go to a store, which no test has, and no step chooses a file.
  if (url.pathname === '/engine-pack' || url.pathname.startsWith('/engine-pack/')) {
    page.lack('a file a page sends (`pack(...)`): no step of a test chooses a file')
    return Promise.reject(networkError())
  }
  const headers = init.headers instanceof Headers || Array.isArray(init.headers)
    ? [...new Headers(init.headers)] : Object.entries(init.headers ?? {}).map(([n, v]) => [n, String(v)])
  let body = null
  if (init.body !== undefined && init.body !== null) {
    if (typeof init.body === 'string') body = init.body
    else if (init.body instanceof Uint8Array) body = init.body
    else if (init.body instanceof URLSearchParams || init.body instanceof window.URLSearchParams) {
      body = init.body.toString()
      headers.push(['Content-Type', 'application/x-www-form-urlencoded;charset=UTF-8'])
    } else {
      page.lack('`fetch` with a body that is not text: a FormData, a Blob or a stream')
      return Promise.reject(networkError())
    }
  }
  const named = (name) => headers.some(([own]) => own.toLowerCase() === name)
  const kind = named('engine-stream') ? 'stream' : named('engine-request') ? 'call' : 'own'
  const signal = init.signal ?? null
  const aborted = () => new window.DOMException('The operation was aborted.', 'AbortError')
  if (signal !== null && signal.aborted) return Promise.reject(aborted())
  return new Promise((resolve, reject) => {
    const method = String(init.method ?? 'GET').toUpperCase()
    const request = requestMake(page, kind, method, url.pathname + url.search, headers, body)
    request.resolve = resolve
    request.reject = reject
    if (signal !== null) signal.addEventListener('abort', () => requestAbort(request, aborted()))
  })
}

// A form the page lets the browser send. A GET is a navigation; anything
// else is the browser's own, which this page does not have.
function formSent(page, form, submitter) {
  const window = page.window
  const method = (submitter?.getAttribute('formmethod') ?? form.getAttribute('method') ?? 'get').toLowerCase()
  if (method === 'dialog') {
    page.lack('a form that closes its <dialog> (`method="dialog"`)')
    return
  }
  if (method !== 'get') {
    page.lack(`a form the browser sends itself by ${method.toUpperCase()}`)
    return
  }
  const target = (submitter?.getAttribute('formtarget') ?? form.getAttribute('target') ?? '').toLowerCase()
  if (!targetsOwn.has(target)) {
    page.lack('a form that opens another window (`target`): sent')
    return
  }
  const query = new URLSearchParams([...new window.FormData(form, submitter ?? undefined)])
  const url = new URL(form.action, window.location.href)
  url.search = query.toString()
  page.leave(url.href)
}

// The values of `target` that name the window the page is in: no test
// has a page in a frame.
const targetsOwn = new Set(['', '_self', '_top', '_parent'])

// A press, before any listener of the page's: what a browser does with it
// that this page does not is said when it is pressed, and not for being
// in the page.
function pressSeen(page, event) {
  const pressed = event.target
  if (pressed === null || pressed.nodeType !== 1) return
  if (pressed.localName === 'input' && pressed.type === 'file') {
    page.lack('a file to choose: pressed, and no step of a test chooses a file')
    return
  }
  const link = pressed.closest('a[href], area[href]')
  if (link === null) return
  if (link.hasAttribute('download')) {
    // Said where the page would be left (`navigation.navigate`, in a
    // task of jsdom's after this one): a listener of the page's may keep
    // the press.
    page.downloads = link.href
    return
  }
  if (targetsOwn.has((link.getAttribute('target') ?? '').toLowerCase())) return
  queueMicrotask(() => {
    if (!event.defaultPrevented) page.lack('a link that opens another window (`target`): pressed')
  })
}

function pageOpen(person, url, response) {
  pageClose(person)
  const count = (opened.get(person) ?? 0) + 1
  opened.set(person, count)
  const page = { person, window: null, dom: null, requests: new Set(), timers: new Map(), turns: 0,
    left: false, downloads: null, lacked: new Set(), refused: new Set(), policy: null, evaluate: null,
    random: randomOf(`${person} ${count}`) }
  page.threw = (error) => {
    const named = error && typeof error.message === 'string' && typeof error.name === 'string'
    out.errors.push({ person, text: named ? `${error.name}: ${error.message}` : String(error) })
  }
  page.lack = (name) => {
    if (page.lacked.has(name)) return
    page.lacked.add(name)
    out.lacks.push({ person, name })
  }
  page.leave = (href) => {
    if (page.left) return
    const to = new URL(href)
    if (to.origin !== origin) {
      // `mailto:` and `tel:` have no site: they are named as written.
      const where = to.origin === 'null' ? to.protocol : to.origin
      page.lack(`a link that leaves the site (${where})`)
      return
    }
    page.left = true
    out.leaves.push({ person, url: to.pathname + to.search })
    activity++
  }
  people.set(person, page)

  const raw = Buffer.from(response, 'base64')
  const headEnd = raw.indexOf('\r\n\r\n')
  const head = raw.subarray(0, Math.max(headEnd, 0)).toString('latin1')
  let html = raw.subarray(headEnd < 0 ? raw.length : headEnd + 4).toString('utf8')
  if (!/\r\ncontent-type: text\/html/i.test(head)) {
    html = `<pre>${html.replaceAll('&', '&amp;').replaceAll('<', '&lt;')}</pre>`
  }
  page.policy = policyOf(head)
  if (page.policy.lack !== null) page.lack(page.policy.lack)
  if (!page.policy.inline) {
    // Parsed once with no script run, and written again without them: the
    // same parser reads the same tree from it.
    const plain = new JSDOM(html)
    inlineRefuse(page, plain.window.document)
    html = plain.serialize()
    plain.window.close()
  }

  const virtualConsole = new VirtualConsole()
  virtualConsole.on('jsdomError', (error) => {
    // What jsdom says it has not: the page used it.
    if (error.type === 'not-implemented' || /^Not implemented/.test(error.message)) {
      // A form the page lets the browser send is `formSent`'s to say.
      // And `submit()` is this file's own.
      if (/HTMLFormElement/.test(error.message)) return
      page.lack(error.message.replace(/^Not implemented: /, '').split('\n')[0])
    } else page.threw(error.cause ?? error.detail ?? error)
  })
  const reportPrefix = 'kissly (development): '
  virtualConsole.on('warn', (...said) => {
    const line = said.map(String).join(' ')
    if (line.startsWith(reportPrefix)) out.reports.push({ person, text: line.slice(reportPrefix.length) })
  })
  virtualConsole.on('error', (...said) => {
    const text = said.map((part) => (part instanceof Error ? part.message : String(part))).join(' ')
    // The engine says so what a handler of the page threw (`failed` in
    // engine.js). A line the page's own code writes is a line: it threw
    // nothing, and is shown with a failure.
    if (said[0] === 'kissly:') out.errors.push({ person, text })
    else out.reports.push({ person, text: 'console.error: ' + text })
  })

  page.dom = new JSDOM(html, {
    url: origin + url, runScripts: 'dangerously', virtualConsole,
    resources: { interceptors: [requestInterceptor((request, { element }) => {
      const asked = new URL(request.url)
      const own = asked.origin === origin && element !== null && element.localName === 'script'
      if (!own) {
        // Pictures, styles and frames are not loaded: how a page looks is
        // a browser's to test. A script from elsewhere is code that did
        // not run.
        if (element !== null && element.localName === 'script') page.lack(`a script from another site (${asked.origin})`)
        return new Response('')
      }
      const address = asked.pathname + asked.search
      const type = { headers: { 'content-type': 'text/javascript' } }
      if (scripts.has(address)) return new Response(scripts.get(address), type)
      return new Promise((resolve, reject) => {
        const asking = requestMake(page, 'script', 'GET', address, [], null)
        asking.resolve = (text) => { scripts.set(address, text); resolve(new Response(text, type)) }
        asking.reject = reject
      })
    })] },
    beforeParse(window) {
      page.window = window
      leaving.set(window, page)
      // This process's own way in, kept before the page's is closed.
      page.evaluate = window.eval
      if (!page.policy.evaluate) {
        const refuse = () => {
          throw new window.EvalError("the page's Content-Security-Policy lets no text run as code ('unsafe-eval')")
        }
        window.eval = refuse
        const OwnFunction = window.Function
        const NoFunction = function Function() { refuse() }
        NoFunction.prototype = OwnFunction.prototype
        OwnFunction.prototype.constructor = NoFunction
        window.Function = NoFunction
      }
      if (!page.policy.inline) {
        // What is put in the page later is held to the same.
        new window.MutationObserver((records) => {
          for (const record of records) {
            if (record.type === 'attributes') {
              const name = record.attributeName
              if (name.toLowerCase().startsWith('on') && record.target.hasAttribute(name)) {
                inlineRefuse(page, record.target)
              }
            } else for (const node of record.addedNodes) if (node.nodeType === 1) inlineRefuse(page, node)
          }
        }).observe(window.document, { subtree: true, childList: true, attributes: true })
      }
      clockInstall(page, window)
      // The person has the page before them. jsdom says of a page it does
      // not draw that it is hidden, and code that rests in a hidden tab
      // would never run in a test.
      Object.defineProperty(window.document, 'hidden', { value: false, configurable: true })
      Object.defineProperty(window.document, 'visibilityState', { value: 'visible', configurable: true })
      window.fetch = (input, init) => pageFetch(page, input, init)
      // Where the page's code is written (`placesAsk` in engine.js): of the
      // copy of the build that the test plays.
      window[Symbol.for('engine-places')] = () => fs.readFileSync(placesPath, 'utf8')
      window.Response = Response
      window.Headers = Headers
      window.ReadableStream = ReadableStream
      window.TextDecoderStream = TextDecoderStream
      window.structuredClone = structuredClone
      // The engine's swap asks whether a node is one: without the class
      // no live page applies its changes.
      if (window.MathMLElement === undefined) window.MathMLElement = class MathMLElement extends window.Element {}
      window.Math.random = page.random.unit
      // Bytes, whatever the array's elements are: a Uint32Array of one is four.
      const draw = (array) => {
        new Uint8Array(array.buffer, array.byteOffset, array.byteLength).set(page.random.bytes(array.byteLength))
        return array
      }
      const uuid = () => {
        const b = page.random.bytes(16)
        b[6] = (b[6] & 0x0f) | 0x40
        b[8] = (b[8] & 0x3f) | 0x80
        const h = b.toString('hex')
        return `${h.slice(0, 8)}-${h.slice(8, 12)}-${h.slice(12, 16)}-${h.slice(16, 20)}-${h.slice(20)}`
      }
      const cryptoOwn = { getRandomValues: draw, randomUUID: uuid }
      Object.defineProperty(cryptoOwn, 'subtle', { get() { page.lack('`crypto.subtle`'); return undefined } })
      Object.defineProperty(window, 'crypto', { value: cryptoOwn, configurable: true })
      // `form.submit()` sends the form with no event and no check: jsdom
      // has none. Before `lacksInstall`, which moves the form's own
      // properties behind its fields' names.
      window.HTMLFormElement.prototype.submit = function () { formSent(page, this, null) }
      lacksInstall(window, page.lack)
      window.addEventListener('unhandledrejection', () => {})
      // After every listener of the page's: one of them may keep it.
      window.addEventListener('submit', (event) => {
        queueMicrotask(() => { if (!event.defaultPrevented) formSent(page, event.target, event.submitter) })
      }, true)
      window.addEventListener('click', (event) => pressSeen(page, event), true)
    },
  })
  for (const name of lacksOfMarkup(page.window.document)) page.lack(name)
}

function pageClose(person) {
  const page = people.get(person)
  if (page === undefined) return
  people.delete(person)
  page.timers.clear()
  for (const request of [...page.requests]) requestAbort(request, networkError())
  page.window.close()
}

function pageOf(person) {
  const page = people.get(person)
  if (page === undefined) throw new Error(`pages: ${person} has no page open`)
  return page
}

function pageAct(command) {
  const page = pageOf(command.person)
  page.turns = 0
  page.downloads = null
  const result = page.evaluate.call(page.window, pageActSource(command))
  for (const name of lacksOfMarkup(page.window.document)) page.lack(name)
  return result
}

// ---- an answer nobody has open ---------------------------------------------

// A window for one question, with the answer's markup in it and none of
// its scripts run: `check` asks of it what it asks of an open page.
function answerAct(command) {
  const text = (encoded) => Buffer.from(encoded, 'base64').toString('utf8')
  const markup = command.document === undefined || command.document === null ? '' : text(command.document)
  const pieces = command.pieces === undefined || command.pieces === null ? null : command.pieces.map(text)
  // An update is a part of a page with a doctype: its ids and classes
  // are matched letter for letter (`rootsOf` in page_code.mjs).
  const dom = new JSDOM(pieces === null ? markup : '<!DOCTYPE html>', { runScripts: 'outside-only' })
  try {
    return dom.window.eval(pageActSource({ ...command, document: null, pieces, mode: 'answer' }))
  } finally {
    dom.window.close()
  }
}

// ---- the commands --------------------------------------------------------

function commandRun(command) {
  switch (command.do) {
    case 'reset':
      for (const person of [...people.keys()]) pageClose(person)
      opened.clear()
      timerNext = 1
      requestNext = 1
      nowMs = command.now_ms
      out = outNew()
      return null
    case 'open':
      nowMs = command.now_ms
      pageOpen(command.person, command.url, command.response)
      return null
    case 'answer': answerGive(command); return null
    case 'click': case 'type': case 'look': return pageAct(command)
    case 'find':
      return command.person === null ? answerAct(command) : pageAct({ ...command, mode: 'page' })
    case 'valid': return answerAct({ ...command, document: null, pieces: null })
    case 'time': nowMs = command.now_ms; return null
    case 'close': pageClose(command.person); return null
  }
  throw new Error('pages: unknown command ' + command.do)
}

// Until nothing more happens by itself: every promise run, every timer
// that is due, every task jsdom queued.
async function rest() {
  for (const page of people.values()) page.turns = 0
  let quiet = 0
  for (let round = 0; round < roundsMax && quiet < quietRounds; round++) {
    const before = activity
    timersRun()
    await new Promise((resolve) => setImmediate(resolve))
    // A document still loading waits for its scripts, which wait for `check`.
    const loading = [...people.values()].some((page) =>
      page.window.document.readyState !== 'complete' && ![...page.requests].some((r) => r.kind === 'script'))
    quiet = activity === before && !loading ? quiet + 1 : 0
  }
}

process.on('unhandledRejection', (error) => {
  out.errors.push({ person: '', text: 'a promise nobody waits for failed: ' + String(error && error.message !== undefined ? error.message : error) })
})

// This process ends when `check` does, however `check` ends. When its
// input closes it ends by itself, below; but a page's script that loops
// holds this thread, which then reads nothing, and a `check` that was
// killed meanwhile would leave it looping for ever. So another thread
// looks, twice a second, whether the process that started this one is
// still its parent, and ends the whole process when it is not.
new Worker(`
  const parent = process.ppid
  setInterval(() => {
    if (process.ppid !== parent) process.kill(process.pid, 'SIGKILL')
  }, 500)
`, { eval: true }).unref()

const lines = readline.createInterface({ input: process.stdin, crlfDelay: Infinity })
for await (const line of lines) {
  if (line === '') continue
  let answer
  try {
    const result = commandRun(JSON.parse(line))
    await rest()
    answer = { ...out, timer_ms: timerDue(), result }
  } catch (error) {
    answer = { ...out, timer_ms: null, result: null, failed: String(error && error.stack ? error.stack : error) }
  }
  out = outNew()
  process.stdout.write(JSON.stringify(answer) + '\n')
}
