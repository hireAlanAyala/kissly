// What `kissly check` does inside a page: find the one button, link or
// field a step names, press it or type in it, and say what a person sees.
// One function, sent to the page as its source and called there
// (pages.mjs): it reads the page as the page's own code does, and holds
// nothing of this process.
//
// How a step names an element (docs/plans/page-tests.md, section 4): by
// the text a person reads, never by a selector. `in` narrows to the
// element with that id and what is in it. A name that matches two is
// refused with each match, and one that matches none with what the page
// has: the first is never taken.
//
// A test may also ask for the elements a CSS selector matches (`find`:
// `shows #booking "Cancelled"`, src/check_has.zig). The engine that
// answers is the page's own, `querySelectorAll`; what is added here is
// which of its elements a person does not see, each match as markup for
// `check` to read its text from, and, when nothing matches, the nearest
// thing that does.
//
// "Hidden" is HTML's own (`hidden` on the element or above it, a closed
// <dialog>, what a closed <details> holds but its summary) and the
// element's own `style`: `display: none`, which hides all it holds, and
// `visibility: hidden`, which a child may set back to `visible`. Nothing
// here knows what a rule of a style sheet hides: none is loaded.
//
// One rule says which elements a selector matches, of an open page and
// of an answer nobody has open alike (`unseen`): not a script, a style
// or a template, and not what is hidden. `<html>`, `<body>`, the head
// and what is in it are never hidden: a person does not read them, and
// a test asks of them all the same (`html.dark`, `title`).

// The most matches, and the most of what the page has, that an answer
// names: a failure shows them, and a screen holds this many.
export const namedMax = 12

// The most characters of a name in an answer.
export const nameSizeMax = 80

// The most matches of a selector that an answer describes: a failure
// shows one and says how many more there are; three tell a list of rows
// from one row.
export const briefMax = 3

// The most characters of an element's text in its description: enough
// for the words on a button or the first of a row's.
export const briefTextMax = 40

// The most parts of a selector that are taken out, one at a time, to find
// the nearest thing that matches: each is one more search of the page. A
// selector of 256 bytes a person wrote has under ten.
export const partsMax = 32

export function pageAct(command) {
  const namedMax = command.namedMax
  const nameSizeMax = command.nameSizeMax
  const briefMax = command.briefMax
  const briefTextMax = command.briefTextMax
  const partsMax = command.partsMax
  const fold = (text) => String(text).replace(/\s+/g, ' ').trim()
  const short = (text) => (text.length > nameSizeMax ? text.slice(0, nameSizeMax) + '...' : text)
  const developmentBox = 'engine-development'

  // A form's field named `children` is what `form.children` gives: a
  // form answers for its fields by their names before its own properties,
  // in a browser and here (`formNames` in lacks.mjs). So what is read of
  // a node here is never read from the node: it is looked up on its
  // prototypes, one by one, where no page's field is.
  function own(node, name) {
    for (let from = Object.getPrototypeOf(node); from !== null; from = Object.getPrototypeOf(from)) {
      const property = Object.getOwnPropertyDescriptor(from, name)
      if (property === undefined) continue
      return property.get === undefined ? property.value : property.get.call(node)
    }
    throw new Error('page_code: no ' + name)
  }
  const call = (node, name, ...given) => Reflect.apply(own(node, name), node, given)
  const nameOf = (element) => own(element, 'localName')
  const parentOf = (element) => own(element, 'parentElement')
  const childrenOf = (element) => [...own(element, 'children')]
  const has = (element, attribute) => call(element, 'hasAttribute', attribute)
  const attributeOf = (element, attribute) => call(element, 'getAttribute', attribute)
  const idOf = (element) => attributeOf(element, 'id') ?? ''

  // Gone by itself, with all it holds, whatever is above it.
  function gone(element) {
    if (has(element, 'hidden')) return true
    const style = own(element, 'style')
    if (style !== undefined && style !== null && style.display === 'none') return true
    if (idOf(element) === developmentBox) return true
    if (nameOf(element) === 'dialog' && !has(element, 'open')) return true
    const parent = parentOf(element)
    if (parent !== null && nameOf(parent) === 'details' && !has(parent, 'open')) {
      const summary = childrenOf(parent).find((child) => nameOf(child) === 'summary')
      return element !== summary
    }
    return false
  }
  // What the element's own `style` says of `visibility`: true, false, or
  // null when it says nothing and the element has what is above it has.
  function visibilityOwn(element) {
    const style = own(element, 'style')
    const value = style === undefined || style === null ? '' : style.visibility
    if (value === 'visible') return true
    if (value === 'hidden' || value === 'collapse') return false
    return null
  }
  function visibilityOf(element) {
    for (let node = element; node !== null && own(node, 'nodeType') === 1; node = parentOf(node)) {
      const said = visibilityOwn(node)
      if (said !== null) return said
    }
    return true
  }
  function hidden(element) {
    for (let node = element; node !== null && own(node, 'nodeType') === 1; node = parentOf(node)) {
      if (gone(node)) return true
    }
    return !visibilityOf(element)
  }

  // The text of an element that a person reads: its own, without what is
  // hidden in it, and a picture's `alt`.
  function textOf(element) {
    const parts = []
    const walk = (node, visible) => {
      for (const child of own(node, 'childNodes')) {
        const kind = own(child, 'nodeType')
        if (kind === 3) { if (visible) parts.push(own(child, 'data')); continue }
        if (kind !== 1 || gone(child)) continue
        const name = nameOf(child)
        if (['script', 'style', 'template', 'select', 'textarea'].includes(name)) continue
        const seen = visibilityOwn(child) ?? visible
        if (name !== 'img') walk(child, seen)
        else if (seen) parts.push(' ' + (attributeOf(child, 'alt') ?? '') + ' ')
      }
    }
    walk(element, visibilityOf(element))
    return fold(parts.join(''))
  }

  // How a failure names an element: by its id, or the nearest above it.
  function describe(element) {
    const tag = `<${nameOf(element)}>`
    if (idOf(element) !== '') return `${tag} #${idOf(element)}`
    for (let node = parentOf(element); node !== null; node = parentOf(node)) {
      if (idOf(node) !== '') return `${tag} in #${idOf(node)}`
    }
    return `${tag}, under no id`
  }

  function rootOf() {
    if (command.in === null) return { root: document }
    const root = call(document, 'getElementById', command.in)
    if (root === null) return { refused: { why: 'no_id' } }
    return { root }
  }
  const under = (root, selector) => {
    const found = [...call(root, 'querySelectorAll', selector)]
    if (own(root, 'nodeType') === 1 && call(root, 'matches', selector)) found.unshift(root)
    return found.filter((element) => !hidden(element))
  }

  // What a person can press, and what it is called: the words on it, and
  // its `aria-label`, which a screen reader says in their place. Four
  // rooms with a button "free" are told apart by the second. With neither,
  // its `title`. A press is refused when two have the name, whichever way
  // each has it.
  const pressable = 'button, a[href], input[type=submit], input[type=button], input[type=reset], ' +
    'input[type=image], summary, label, [role=button], [role=link]'
  const labelOf = (element) => fold(element.getAttribute('aria-label') ?? '')
  function pressNames(element) {
    const text = element.localName === 'input'
      ? fold(element.getAttribute('value') ?? element.getAttribute('alt') ?? '')
      : textOf(element)
    const names = [labelOf(element), text].filter((name) => name !== '')
    if (names.length > 0) return names
    return [fold(element.getAttribute('title') ?? '')]
  }

  // What a person can type in or choose from, and what it is called: its
  // label, its `aria-label`, its placeholder, its `name`.
  const typeable = 'input:not([type=hidden]):not([type=submit]):not([type=button])' +
    ':not([type=reset]):not([type=image]):not([type=checkbox]):not([type=radio])' +
    ':not([type=file]), textarea, select'
  function controlNames(element) {
    const names = [...(element.labels ?? [])].map(textOf)
    for (const attribute of ['aria-label', 'placeholder', 'name']) {
      const value = element.getAttribute(attribute)
      if (value !== null) names.push(fold(value))
    }
    return names.filter((name) => name !== '')
  }

  function one(candidates, namesOf, sought) {
    // What a step can call this one instead, of several it named.
    const labelApart = (element) => (labelOf(element) === sought ? '' : labelOf(element))
    const matches = candidates.filter((element) => namesOf(element).includes(sought))
    if (matches.length === 1) return { element: matches[0] }
    if (matches.length > 1) {
      return { refused: { why: 'several', count: matches.length,
        named: matches.slice(0, namedMax).map((element) => {
          const label = labelApart(element)
          return describe(element) + (label === '' ? '' : `, called ${short(label)}`)
        }),
        called: matches.some((element) => labelApart(element) !== '') } }
    }
    const has = []
    for (const element of candidates) {
      const name = namesOf(element)[0]
      if (name !== undefined && !has.includes(short(name))) has.push(short(name))
    }
    return { refused: { why: 'none', count: has.length, named: has.slice(0, namedMax) } }
  }

  function click() {
    const { root, refused } = rootOf()
    if (refused) return refused
    const found = one(under(root, pressable), pressNames, fold(command.text))
    if (found.refused) return found.refused
    const element = found.element
    const disabled = element.matches(':disabled')
    // As in Chromium: a button, a link with an address or a field that is
    // pressed has the focus, before its click is told.
    if (!disabled && element.matches('button, a[href], input, select, textarea')) element.focus()
    // A label's press is its field's: a person who presses "I agree"
    // ticks the box.
    element.click()
    return { why: null, disabled, element: describe(element) }
  }

  function type() {
    const { root, refused } = rootOf()
    if (refused) return refused
    const found = one(under(root, typeable), controlNames, fold(command.control))
    if (found.refused) return found.refused
    const element = found.element
    if (element.matches(':disabled') || element.hasAttribute('readonly')) {
      return { why: null, disabled: true, element: describe(element) }
    }
    const view = element.ownerDocument.defaultView
    element.focus()
    if (element.localName === 'select') {
      const sought = fold(command.text)
      const options = [...element.options]
      const option = options.find((o) => fold(o.textContent) === sought) ??
        options.find((o) => o.value === command.text)
      if (option === undefined) {
        return { why: 'no_option', count: options.length,
          named: options.slice(0, namedMax).map((o) => short(fold(o.textContent))) }
      }
      for (const other of options) other.selected = other === option
    } else {
      // A browser takes no more characters than the field's `maxlength`.
      const most = element.maxLength
      if (most >= 0 && command.text.length > most) {
        return { why: 'too_long', count: most, named: [] }
      }
      // The interface's own setter: a page's script may have given the
      // element a `value` of its own.
      const own = element.localName === 'textarea' ? view.HTMLTextAreaElement : view.HTMLInputElement
      Object.getOwnPropertyDescriptor(own.prototype, 'value').set.call(element, command.text)
    }
    element.dispatchEvent(new view.Event('input', { bubbles: true }))
    element.dispatchEvent(new view.Event('change', { bubbles: true }))
    return { why: null, disabled: false, element: describe(element), kept: element.value }
  }

  // What no person reads, whatever shows it: `check` reads no text of it.
  const unread = ['script', 'style', 'template']

  // A field of the copy holds what the page's field holds now.
  function fieldCopy(from, to) {
    if (nameOf(from) === 'input') {
      const kind = from.type
      if (kind === 'checkbox' || kind === 'radio' || kind === 'hidden' || kind === 'password' ||
        kind === 'file') to.removeAttribute('value')
      else to.setAttribute('value', from.value)
    }
    if (nameOf(from) === 'textarea') to.textContent = from.value
  }

  // What `check` reads as text of an element by itself, taken from the
  // copy of one that is there and not visible: what it holds may be.
  const said = ['alt', 'title', 'placeholder', 'aria-label', 'value']
  function quiet(copy) {
    for (const child of [...own(copy, 'childNodes')]) {
      if (own(child, 'nodeType') === 3) call(child, 'remove')
    }
    for (const attribute of said) call(copy, 'removeAttribute', attribute)
  }

  // An element as a copy with what is hidden in it taken out and each
  // field's value as it is now: `check` reads its text as it reads a
  // response's. The element itself is copied whatever hides it. Element
  // by element and not by a function that calls itself: a page may be
  // nested deeper than a stack is.
  function copyOf(element) {
    const copy = call(element, 'cloneNode', true)
    const pairs = [[element, copy, visibilityOf(element)]]
    for (let at = 0; at < pairs.length; at++) {
      const [from, to, visible] = pairs[at]
      const fromChildren = childrenOf(from)
      const toChildren = childrenOf(to)
      for (let index = 0; index < fromChildren.length; index++) {
        const child = fromChildren[index]
        pairs.push([child, toChildren[index], visibilityOwn(child) ?? visible])
      }
    }
    for (const [from, to, visible] of pairs) {
      const name = nameOf(from)
      const left = from !== element &&
        (gone(from) || unread.includes(name) || (name === 'option' && !from.selected))
      if (left) call(to, 'remove')
      else if (!visible) quiet(to)
      else fieldCopy(from, to)
    }
    return copy
  }

  // The page as markup, as a person sees it.
  function look() {
    const body = own(document, 'body')
    const title = own(document, 'title')
    if (body === null) return { why: null, html: '', title }
    return { why: null, title, html: own(copyOf(body), 'innerHTML'),
      at: location.pathname + location.search }
  }

  // ---- the elements a selector matches ----

  // Whether no selector finds the element: the one rule, of an open page
  // and of an answer nobody has open. What is in a `<template>` is in
  // no page, and the engine finds nothing there.
  const always = ['html', 'head', 'body']
  function unseen(element) {
    if (unread.includes(nameOf(element))) return true
    if (always.includes(nameOf(element)) || call(element, 'closest', 'head') !== null) return false
    return hidden(element)
  }

  // Where a selector is asked: the page, or each piece of markup of an
  // update by itself, as nothing here says where a page would put it. A
  // piece is read as a part of a page with a doctype, whatever element
  // it begins with (a `<tr>`, an `<li>`): an id and a class are then
  // matched letter for letter, as on the page it is sent to. A piece
  // that is a whole document (an action that answers a script with its
  // page) is asked as one: its `<body>` is there to be named.
  function rootsOf() {
    if (command.pieces === undefined || command.pieces === null) return [document]
    if (own(document, 'compatMode') !== 'CSS1Compat') throw new Error('page_code: no doctype')
    return command.pieces.map((piece) => {
      if (/^\s*<(!doctype|html)[\s>]/i.test(piece)) {
        return new document.defaultView.DOMParser().parseFromString(piece, 'text/html')
      }
      const holder = call(document, 'createElement', 'template')
      holder.innerHTML = piece
      return call(document, 'importNode', holder.content, true)
    })
  }

  // An element at a glance: its opening tag and the text a person reads
  // in it, each cut short.
  function brief(element) {
    let tag = `<${nameOf(element)}`
    for (const name of call(element, 'getAttributeNames')) {
      // The engine's own marks, which nobody wrote (`engine.js`).
      if (name.startsWith('data-k-')) continue
      const value = attributeOf(element, name)
      tag += value === '' ? ` ${name}` : ` ${name}="${value}"`
    }
    const text = textOf(element)
    const cut = text.length > briefTextMax ? text.slice(0, briefTextMax) + '...' : text
    return short(tag) + '>' + cut + (cut === '' ? '' : `</${nameOf(element)}>`)
  }

  // The selector's parts that name one thing of one element: a class, an
  // id, an attribute, a pseudo-class with what it holds, a name. What
  // stands between them (spaces, `>`, `,`) is no part.
  function partsOf(selector) {
    const named = (from) => {
      let end = from
      while (end < selector.length) {
        if (selector[end] === '\\') end += 2
        else if (/[\w-]/.test(selector[end]) || selector.charCodeAt(end) > 127) end += 1
        else break
      }
      return Math.min(end, selector.length)
    }
    const closed = (from, open, close) => {
      let depth = 0
      let quote = null
      for (let end = from; end < selector.length; end++) {
        const byte = selector[end]
        if (byte === '\\') { end++; continue }
        if (quote !== null) { if (byte === quote) quote = null; continue }
        if (byte === '"' || byte === "'") quote = byte
        else if (byte === open) depth++
        else if (byte === close && --depth === 0) return end + 1
      }
      return selector.length
    }
    const parts = []
    let at = 0
    while (at < selector.length && parts.length < partsMax) {
      const byte = selector[at]
      let end = at + 1
      let kind = null
      if (byte === '[') { end = closed(at, '[', ']'); kind = 'attribute' }
      else if (byte === ':') {
        end = named(selector[at + 1] === ':' ? at + 2 : at + 1)
        if (selector[end] === '(') end = closed(end, '(', ')')
        kind = 'pseudo'
      } else if (byte === '.') { end = named(at + 1); kind = 'class' }
      else if (byte === '#') { end = named(at + 1); kind = 'id' }
      else if (/[A-Za-z_\\]/.test(byte) || selector.charCodeAt(at) > 127) { end = named(at); kind = 'type' }
      if (kind !== null) parts.push({ start: at, end, kind, text: selector.slice(at, end) })
      at = Math.max(end, at + 1)
    }
    return parts
  }

  function find() {
    const roots = rootsOf()
    const all = (selector) => roots.flatMap((root) => [...call(root, 'querySelectorAll', selector)])
    // The pieces of an update, which hold a part of a page each.
    const fragments = roots.filter((root) => own(root, 'nodeType') === 11).length
    let left = command.foundSizeMax

    // The nearest thing: the selector with one part taken out, the last
    // first, that matches something a person sees. A part that leaves
    // nothing where it stood (`#rooms > :first-child`) leaves `*`.
    function near(selector, text, parts) {
      const loose = parts.filter((part) => ['pseudo', 'attribute', 'class'].includes(part.kind))
      for (const part of loose.reverse()) {
        for (const fill of ['', '*']) {
          const without = (selector.slice(0, part.start) + fill + selector.slice(part.end)).trim()
          let found
          try { found = all(without).filter((element) => !unseen(element)) } catch { continue }
          if (found.length > 0) {
            // Those that say the line's text, when some do: of four
            // buttons, the one that says "Pay" is the near one.
            const saying = text === null ? []
              : found.filter((element) => textOf(element).includes(fold(text)))
            const nearest = saying.length > 0 ? saying : found
            return { without: part.text, count: nearest.length, brief: brief(nearest[0]) }
          }
          break
        }
      }
      return null
    }

    function one(selector, text) {
      let matches
      try { matches = all(selector) } catch { return { why: 'invalid' } }
      const seen = matches.filter((element) => !unseen(element))
      const found = { why: null, count: seen.length, hidden: matches.length - seen.length,
        pieces: fragments === 0 ? null : fragments,
        markup: [], brief: seen.slice(0, briefMax).map(brief), near: null, ids: [] }
      if (text !== null) {
        for (const element of seen) {
          const markup = own(copyOf(element), 'outerHTML')
          left -= markup.length
          if (left < 0) return { why: 'too_much' }
          found.markup.push(markup)
        }
      }
      if (seen.length > 0) return found
      if (matches.length > 0) found.brief = matches.slice(0, briefMax).map(brief)
      const parts = partsOf(selector)
      found.near = near(selector, text, parts)
      for (const part of parts) {
        try {
          if (part.kind === 'id' && all(part.text).length === 0) found.ids.push(part.text)
        } catch {}
      }
      return found
    }
    // A page nested deeper than this program's stack is no fault of the
    // program: said of the selector, and the next one is answered.
    const bounded = (selector, text) => {
      try { return one(selector, text) } catch (error) {
        if (error !== null && error.name === 'RangeError') return { why: 'too_deep' }
        throw error
      }
    }
    return { why: null,
      found: command.selectors.map((selector, index) => bounded(selector, command.texts[index])) }
  }

  // Which of the selectors the engine reads: one it throws on is none.
  function valid() {
    return { why: null, valid: command.selectors.map((selector) => {
      try { call(document, 'querySelector', selector); return true } catch { return false }
    }) }
  }

  switch (command.do) {
    case 'click': return click()
    case 'type': return type()
    case 'look': return look()
    case 'find': return find()
    case 'valid': return valid()
  }
  throw new Error('page_code: unknown ' + command.do)
}

// The source that calls `pageAct` with `command`, for a page to run.
export function pageActSource(command) {
  const limits = { namedMax, nameSizeMax, briefMax, briefTextMax, partsMax }
  return `(${pageAct.toString()})(${JSON.stringify({ ...command, ...limits })})`
}
