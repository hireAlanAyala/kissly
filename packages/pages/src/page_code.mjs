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
// "Hidden" is HTML's own (`hidden` on the element or above it, a closed
// <dialog>, what a closed <details> holds but its summary) and the
// element's own `style`: `display: none`, `visibility: hidden`. Nothing
// here knows what a rule of a style sheet hides: none is loaded.

// The most matches, and the most of what the page has, that an answer
// names: a failure shows them, and a screen holds this many.
export const namedMax = 12

// The most characters of a name in an answer.
export const nameSizeMax = 80

export function pageAct(command) {
  const namedMax = command.namedMax
  const nameSizeMax = command.nameSizeMax
  const fold = (text) => String(text).replace(/\s+/g, ' ').trim()
  const short = (text) => (text.length > nameSizeMax ? text.slice(0, nameSizeMax) + '...' : text)
  const developmentBox = 'engine-development'

  // Hidden by itself, whatever is above it.
  function hiddenOwn(element) {
    if (element.hasAttribute('hidden')) return true
    const style = element.style
    if (style !== undefined && style !== null) {
      if (style.display === 'none') return true
      if (style.visibility === 'hidden' || style.visibility === 'collapse') return true
    }
    if (element.id === developmentBox) return true
    if (element.localName === 'dialog' && !element.hasAttribute('open')) return true
    const parent = element.parentElement
    if (parent !== null && parent.localName === 'details' && !parent.hasAttribute('open')) {
      const summary = [...parent.children].find((child) => child.localName === 'summary')
      return element !== summary
    }
    return false
  }
  function hidden(element) {
    for (let node = element; node !== null && node.nodeType === 1; node = node.parentElement) {
      if (hiddenOwn(node)) return true
    }
    return false
  }

  // The text of an element that a person reads: its own, without what is
  // hidden in it, and a picture's `alt`.
  function textOf(element) {
    const parts = []
    const walk = (node) => {
      for (const child of node.childNodes) {
        if (child.nodeType === 3) { parts.push(child.data); continue }
        if (child.nodeType !== 1 || hiddenOwn(child)) continue
        if (['script', 'style', 'template', 'select', 'textarea'].includes(child.localName)) continue
        if (child.localName === 'img') parts.push(' ' + (child.getAttribute('alt') ?? '') + ' ')
        else walk(child)
      }
    }
    walk(element)
    return fold(parts.join(''))
  }

  // How a failure names an element: by its id, or the nearest above it.
  function describe(element) {
    const tag = `<${element.localName}>`
    if (element.id !== '') return `${tag} #${element.id}`
    for (let node = element.parentElement; node !== null; node = node.parentElement) {
      if (node.id !== '') return `${tag} in #${node.id}`
    }
    return `${tag}, under no id`
  }

  function rootOf() {
    if (command.in === null) return { root: document }
    const root = document.getElementById(command.in)
    if (root === null) return { refused: { why: 'no_id' } }
    return { root }
  }
  const under = (root, selector) => {
    const found = [...root.querySelectorAll(selector)]
    if (root.nodeType === 1 && root.matches(selector)) found.unshift(root)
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

  // The page as markup with what is hidden taken out and each field's
  // value as it is now: `check` reads its text as it reads a response's.
  function look() {
    const body = document.body
    if (body === null) return { why: null, html: '', title: document.title }
    const copy = body.cloneNode(true)
    const pairs = []
    const pair = (from, to) => {
      const fromChildren = from.children
      const toChildren = to.children
      for (let index = 0; index < fromChildren.length; index++) {
        pairs.push([fromChildren[index], toChildren[index]])
        pair(fromChildren[index], toChildren[index])
      }
    }
    pair(body, copy)
    for (const [from, to] of pairs) {
      if (hiddenOwn(from) || ['script', 'style', 'template'].includes(from.localName)) {
        to.remove()
        continue
      }
      if (from.localName === 'input') {
        const kind = from.type
        if (kind === 'checkbox' || kind === 'radio' || kind === 'hidden' || kind === 'password' ||
          kind === 'file') to.removeAttribute('value')
        else to.setAttribute('value', from.value)
      }
      if (from.localName === 'textarea') to.textContent = from.value
      if (from.localName === 'option' && !from.selected) to.remove()
    }
    return { why: null, title: document.title, html: copy.innerHTML,
      at: location.pathname + location.search }
  }

  switch (command.do) {
    case 'click': return click()
    case 'type': return type()
    case 'look': return look()
  }
  throw new Error('page_code: unknown ' + command.do)
}

// The source that calls `pageAct` with `command`, for a page to run.
export function pageActSource(command) {
  return `(${pageAct.toString()})(${JSON.stringify({ ...command, namedMax, nameSizeMax })})`
}
