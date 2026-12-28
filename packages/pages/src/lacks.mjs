// What a browser has and the page of a test in node does not: the first
// condition the page tests were approved with (docs/plans/page-tests.md).
// A page that uses one of these is not the page a person gets, so its
// test says "not tested here" and does not pass. Having one is not using
// it: a link that opens another window, or a file to choose, is said
// when it is pressed (`pressSeen` in pages.mjs), and a page that merely
// has one is tested.
//
// Three kinds, each made to say so when a page uses it:
//
//   - interfaces Chromium has by name and jsdom has not
//     (`lacks_names.json`, written by `test/lacks_generate.mjs` from the
//     two and held to both by the tests). Read from a window, each says
//     so, and is not there: `'IntersectionObserver' in window` is then
//     true where it was false, and the page that asks goes the way it
//     goes in a browser, into a call that fails and is said.
//   - what jsdom has and answers without a layout, a screen or a
//     network: sizes and places (all zero), `matchMedia`, a canvas, a
//     socket.
//   - what the page's markup asks of a browser: a picture's `onload`, a
//     frame, `popover`, `inert`, `contenteditable`, a module script
//     (jsdom runs none).
//
// Not here, because it changes no decision of a page's script: scrolling
// and focus (`scrollIntoView`, `focus`, `scrollTo`), which do nothing. How
// a page looks is said plainly as not tested (docs/guide/testing-pages.md).
import { createRequire } from 'node:module'

const names = createRequire(import.meta.url)('./lacks_names.json')

// Sizes and places: jsdom answers 0 for each, a layout it never made.
const layoutOfElement = ['clientWidth', 'clientHeight', 'clientTop', 'clientLeft', 'scrollWidth',
  'scrollHeight']
const layoutOfHTMLElement = ['offsetWidth', 'offsetHeight', 'offsetTop', 'offsetLeft', 'offsetParent']
const layoutCalls = ['getBoundingClientRect', 'getClientRects']

// What the window has here and should not answer: a network of its own,
// a box the person must close.
const windowCalls = ['matchMedia', 'open', 'print', 'getSelection']
// A box the person must answer before the page goes on. No step of a
// test answers one, so the press that asks cannot be played: said in
// these words, which are the whole of what a test can do with it.
const windowBoxes = ['alert', 'confirm', 'prompt']
const boxSays = (name) => `\`${name}()\`: a box the person must answer, and no step of a test ` +
  'answers one. A press that asks cannot be played in a page test: test what it sends with a ' +
  'request step (`ann POST ...`)'
const windowClasses = ['WebSocket', 'XMLHttpRequest', 'Image', 'Audio']

// What a document's markup asks of a browser.
const markup = [
  ['img[onload], img[onerror]', 'a picture\'s `onload` or `onerror`: no picture is loaded'],
  ['iframe, frame, object, embed', 'a frame: none is loaded'],
  ['[popover]', 'the `popover` attribute'],
  ['[inert]', 'the `inert` attribute'],
  ['[contenteditable]', 'the `contenteditable` attribute'],
  ['canvas', 'a <canvas>: nothing is drawn'],
  ['video, audio', 'a <video> or an <audio>: none plays'],
  ['script[type=module]', 'a <script type="module">: its code does not run here'],
]

function getterTrap(prototype, name, lack, says) {
  const own = Object.getOwnPropertyDescriptor(prototype, name)
  Object.defineProperty(prototype, name, {
    configurable: true,
    get() { lack(says); return own !== undefined && own.get ? own.get.call(this) : undefined },
    set(value) { lack(says); if (own !== undefined && own.set) own.set.call(this, value) },
  })
}

function callTrap(holder, name, lack, says) {
  const own = holder[name]
  Object.defineProperty(holder, name, { configurable: true, writable: true,
    value: function (...given) {
      lack(says)
      return typeof own === 'function' ? own.apply(this, given) : undefined
    } })
}

export function lacksInstall(window, lack) {
  for (const name of names.interfaces) {
    if (name in window) continue
    Object.defineProperty(window, name, { configurable: true,
      get() { lack(`\`${name}\``); return undefined },
      set(value) { Object.defineProperty(window, name, { value, writable: true, configurable: true }) } })
  }
  for (const name of layoutOfElement) getterTrap(window.Element.prototype, name, lack, `the size or place of an element (\`${name}\`)`)
  for (const name of layoutOfHTMLElement) getterTrap(window.HTMLElement.prototype, name, lack, `the size or place of an element (\`${name}\`)`)
  for (const name of layoutCalls) callTrap(window.Element.prototype, name, lack, `the size or place of an element (\`${name}\`)`)
  for (const name of windowCalls) {
    Object.defineProperty(window, name, { configurable: true, writable: true,
      value: () => { lack(`\`${name}()\``); return null } })
  }
  for (const name of windowBoxes) {
    Object.defineProperty(window, name, { configurable: true, writable: true,
      value: () => { lack(boxSays(name)); return null } })
  }
  for (const name of windowClasses) {
    Object.defineProperty(window, name, { configurable: true,
      get() { lack(`\`${name}\``); return undefined } })
  }
  for (const name of ['inert', 'popover', 'contentEditable', 'isContentEditable']) {
    getterTrap(window.HTMLElement.prototype, name, lack, `\`${name}\` of an element`)
  }
  for (const name of ['showPopover', 'hidePopover', 'togglePopover', 'animate', 'getAnimations',
    'requestFullscreen', 'setPointerCapture', 'checkVisibility']) {
    callTrap(window.Element.prototype, name, lack, `\`${name}()\` of an element`)
  }
  callTrap(window.HTMLCanvasElement.prototype, 'getContext', lack, 'a <canvas>: nothing is drawn')
  for (const name of ['play', 'pause', 'load']) callTrap(window.HTMLMediaElement.prototype, name, lack, 'a <video> or an <audio>: none plays')
  getterTrap(window.HTMLImageElement.prototype, 'onload', lack, 'a picture\'s `onload`: no picture is loaded')
  getterTrap(window.HTMLImageElement.prototype, 'onerror', lack, 'a picture\'s `onerror`: no picture is loaded')
  for (const name of ['localStorage', 'sessionStorage']) {
    Object.defineProperty(window, name, { configurable: true,
      get() { lack(`\`${name}\`: what a page keeps there is gone at the next page`); return undefined } })
  }
  for (const name of ['clipboard', 'serviceWorker', 'geolocation', 'sendBeacon']) {
    Object.defineProperty(window.navigator, name, { configurable: true,
      get() { lack(`\`navigator.${name}\``); return undefined } })
  }

  // What pages call and jsdom has not, done as far as no layout allows:
  // the trial's pages agreed with Chromium on these.
  const dialog = window.HTMLDialogElement.prototype
  dialog.show = dialog.showModal = function () { this.setAttribute('open', '') }
  dialog.close = function (value) {
    if (!this.hasAttribute('open')) return
    this.removeAttribute('open')
    if (value !== undefined) this.returnValue = String(value)
    this.dispatchEvent(new window.Event('close'))
  }
  Object.defineProperty(window.HTMLElement.prototype, 'innerText', { configurable: true,
    get() {
      const copy = this.cloneNode(true)
      for (const gone of copy.querySelectorAll('[hidden], script, style, template')) gone.remove()
      return copy.textContent.replace(/\s+/g, ' ').trim()
    },
    set(text) { this.textContent = text } })
  for (const name of ['scrollIntoView', 'scrollTo', 'scrollBy', 'scroll']) {
    window.Element.prototype[name] = function () {}
  }
  window.scrollTo = window.scrollBy = window.scroll = () => {}
  formNames(window)
}

// A form answers for its fields by their names, before its own
// properties (HTML's LegacyOverrideBuiltIns): `this.email.value` in an
// `onsubmit`. jsdom's form does not, and the request such a handler sends
// was never sent. The form interface's own properties go behind a proxy
// that asks for a field first.
function formNames(window) {
  const own = window.HTMLFormElement.prototype
  const behind = Object.create(Object.getPrototypeOf(own))
  for (const name of Reflect.ownKeys(own)) {
    if (name === 'constructor') continue
    const property = Object.getOwnPropertyDescriptor(own, name)
    if (!property.configurable) continue
    Object.defineProperty(behind, name, property)
    delete own[name]
  }
  const elements = Object.getOwnPropertyDescriptor(behind, 'elements').get
  const named = (form, name) => {
    if (typeof name !== 'string' || name === '') return null
    try { return elements.call(form).namedItem(name) } catch { return null }
  }
  Object.setPrototypeOf(own, new Proxy(behind, {
    get: (target, name, form) => named(form, name) ?? Reflect.get(target, name, form),
  }))
}

// What the document's markup asks for, now: after each step, as an answer
// may have brought it.
export function lacksOfMarkup(document) {
  const found = []
  for (const [selector, says] of markup) {
    if (document.querySelector(selector) !== null) found.push(says)
  }
  return found
}
