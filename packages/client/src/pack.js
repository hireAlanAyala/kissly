// `pack(file, options)`: a file in the data of an action's call, too large
// to be sent with it (docs/plans/pack.md). The file goes first, to the
// store the server names, and the call is made once every file of it is
// there, with each file's name where its `pack` stood:
//
//   POST /kissly-pack        its size, type and ending: is it allowed?
//   PUT  <the store>         the bytes, at an address good for ten minutes
//   POST /kissly-pack/done   "the upload ended": the name, or ask again
//   the action's own request
//
// So a handler is never given the name of a file that is not there, and an
// upload that failed changed nothing: the action was never sent.
//
// No DOM here: what a page shows of a failure is the engine's (engine.js).

// The most files in one call. What it bounds: what one press of a button
// starts, and the files a handle is told of (`ctx.packs`). Why 8: the
// server's own number (src/framework/pack_fields.zig, `fields_max`, with
// its reasons; held to it by test/vectors_test.js). A page that adds more
// calls its action for each. An excess throws, at the call.
export const packsMax = 8

// How many files are sent at once. Why 4: the server asks the store about
// so many of one visitor's uploads at once (server_packs.zig,
// `visitor_calls_max`); a fifth would be told to ask again.
const sendsMax = 4

// A file is a field of the call's data, and nothing deeper: the handle is
// told of it by its field, `ctx.packs.photo`.
const fieldsWords = 'a packed file is a field of the data, not inside a list or an object in ' +
  'it. Give several files numbered fields: { photo_0: pack(a, { public: false }), ' +
  'photo_1: pack(b, { public: false }) }, or Object.fromEntries(files.map((f, i) => ' +
  '["photo_" + i, pack(f, { public: false })])); the handle reads them as ' +
  'Object.values(ctx.packs)'

// How long one upload may take: the server's pass, `pack_store.pass_ms`.
const putMs = 10 * 60 * 1000
// How often the bytes are sent, all told, when the store has no file after
// an upload that failed. A person waits, and three in a row fail together.
const putsMax = 3
// How long the server is asked for the name after an upload. Why a minute:
// the store has the file in a second or less; a server that starts again is
// back in a few.
const nameMs = 60 * 1000
// How often the store may say that it has no file after an upload that
// failed, before the bytes are sent again: a cut upload can still arrive.
const notThereMax = 3
// The wait before asking again where the server did not say one.
const againMs = 1000

const connectionWords = 'The file could not be sent. Please check your connection and try again.'

// Why a file did not get its name: `message` for the developer, `words`
// for the visitor.
export class PackFailed extends Error {
  constructor(message, words) {
    super(message)
    this.words = words
  }
}

// The packs of the data being written as JSON, or null while none is.
let taking = null

class Packed {
  #file
  #open
  constructor(file, open) {
    this.#file = file
    this.#open = open
  }
  get file() { return this.#file }
  get open() { return this.#open }
  // `JSON.stringify` puts this in its place. Outside a call's data it would
  // be a value that says nothing of the file, kept as if it did.
  toJSON() {
    if (taking === null) throw new TypeError('pack(file, options) is given in the data of an ' +
      'action\'s call, which sends the file: ' +
      'action.name(id, { photo: pack(file, { public: false }) })')
    // Each is written once for each field that holds it: one that is
    // written more often, or is no field's, stands deeper in the data.
    const at = taking.packs.indexOf(this)
    if (at < 0 || taking.left[at] === 0)
      throw new TypeError(`action.${taking.name}: ${fieldsWords}`)
    taking.left[at] -= 1
    return taking.marks[at]
  }
}

export function pack(file, options) {
  const write = 'pack(input.files[0], { public: false })'
  if (file === undefined || file === null)
    throw new TypeError(`pack: no file is given; ask first whether one was chosen: ${write}`)
  if (!(file instanceof Blob))
    throw new TypeError(`pack: ${typeof file === 'object' ? 'this object' : `a ${typeof file}`} ` +
      `is not a file; one of an input's is: ${write}`)
  if (options === undefined || options === null || typeof options !== 'object')
    throw new TypeError(`pack: its options are ${options === undefined ? 'left out' :
      'not an object'}; they say who may see the file: ${write}`)
  for (const key of Object.keys(options)) {
    if (key !== 'public') throw new TypeError(`pack: it has no option "${key}"; it has "public"`)
  }
  // No default: a file sent as one is never the other. The build says so
  // first (`client_pack_access_missing`), where it reads the call.
  if (typeof options.public !== 'boolean')
    throw new TypeError('pack: it is not said who may see the file: { public: false }, for one ' +
      'that only an action of yours shows, or { public: true }, for one that anybody who has ' +
      'its address may see')
  return new Packed(file, options.public)
}

// `data` as JSON, and the packs in it, each marked in the text by the mark
// of its place. The packs are the fields of the data: one that stands
// anywhere else is refused while the text is written (`toJSON`).
export function packsTake(name, data) {
  taking = { name, packs: [], marks: [], left: [] }
  for (const value of Object.values(data)) {
    if (!(value instanceof Packed)) continue
    const at = taking.packs.indexOf(value)
    if (at >= 0) {
      taking.left[at] += 1
      continue
    }
    if (taking.packs.length === packsMax) {
      taking = null
      throw new TypeError(`action.${name}: a call takes at most ${packsMax} files; call the ` +
        'action for each')
    }
    taking.packs.push(value)
    taking.marks.push(`kissly-pack ${crypto.getRandomValues(new Uint32Array(4)).join(' ')}`)
    taking.left.push(1)
  }
  try {
    const body = JSON.stringify(data)
    return { body, packs: taking.packs, marks: taking.marks }
  } finally {
    taking = null
  }
}

// Send every file, `sendsMax` at a time, and give the text with their names
// in it. Rejects with PackFailed at the first that failed, and sends no
// more of the rest.
export const packsSend = async ({ body, packs, marks }) => {
  const controller = new AbortController()
  try {
    const names = new Array(packs.length)
    let next = 0
    const lane = async () => {
      while (next < packs.length && !controller.signal.aborted) {
        const at = next++
        names[at] = await packSend(packs[at], controller.signal)
      }
    }
    await Promise.all(Array.from({ length: Math.min(sendsMax, packs.length) }, lane))
    // A name is written by the server, and holds nothing JSON escapes.
    return marks.reduce((text, mark, at) => text.replaceAll(mark, names[at]), body)
  } finally {
    controller.abort()
  }
}

const wait = (ms) => new Promise((resolve) => setTimeout(resolve, ms))

async function ask(path, data, signal) {
  const response = await fetch(path, { method: 'POST', body: JSON.stringify(data), signal,
    headers: { 'content-type': 'application/json' }, credentials: 'same-origin',
    cache: 'no-store' })
  const said = await response.json()
  if (said.refused !== undefined)
    throw new PackFailed(`the server did not take the file (${said.refused})`, said.words)
  return said
}

async function packSend(packed, signal) {
  const { file, open } = packed
  const dot = typeof file.name === 'string' ? file.name.lastIndexOf('.') : -1
  // For a file whose type the browser does not know, or names otherwise.
  const ending = dot < 0 ? '' : file.name.slice(dot + 1).toLowerCase()
  let given
  try {
    given = await ask('/kissly-pack',
      { size: file.size, type: file.type, ending, public: open }, signal)
  } catch (error) {
    if (error instanceof PackFailed) throw error
    throw new PackFailed('the server did not answer when it was asked to take the file',
      connectionWords)
  }
  let why = ''
  for (let puts = 0; puts < putsMax; puts++) {
    why = await put(given, file, signal)
    const name = await nameOf(given, why === '', signal)
    if (name !== null) return name
  }
  throw new PackFailed(`the file did not reach the store: ${why === '' ?
    'it said that it took it, and has it not' : why}`, connectionWords)
}

// Why the upload failed, or nothing. Either way the store is asked: an
// answer can be lost, and a file that is there already is no failure.
async function put(given, file, signal) {
  const own = new AbortController()
  const stop = () => own.abort()
  const timer = setTimeout(stop, putMs)
  signal.addEventListener('abort', stop)
  try {
    const response = await fetch(given.put, { method: 'PUT', headers: given.headers, body: file,
      signal: own.signal })
    return response.ok ? '' : `it answered ${response.status}`
  } catch (error) {
    return String(error?.message ?? error)
  } finally {
    clearTimeout(timer)
    signal.removeEventListener('abort', stop)
  }
}

// The file's name, or null when the store has no such file. `sent`: it said
// that it took it, and is asked until it says it has it.
async function nameOf(given, sent, signal) {
  let notThere = 0
  for (const until = performance.now() + nameMs; ;) {
    let againIn = againMs
    try {
      const said = await ask('/kissly-pack/done', { pass: given.pass }, signal)
      if (said.name !== undefined) return said.name
      againIn = said.again_ms
      if (said.why === 'not_there' && !sent && ++notThere === notThereMax) return null
    } catch (error) {
      if (error instanceof PackFailed) throw error
      // No answer: asked again, as long as there is time.
    }
    if (signal.aborted) throw new PackFailed('another file of the call failed', connectionWords)
    if (performance.now() + againIn > until) {
      if (sent) throw new PackFailed('the server could not say whether the file is there',
        connectionWords)
      return null
    }
    await wait(againIn)
  }
}
