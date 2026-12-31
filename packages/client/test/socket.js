// The connection to a browser that the tests drive: a WebSocket of our own,
// and the commands sent over it, each of which ends.
//
// Not node's WebSocket. In Node 22 (undici 6: 22.22 to 22.24, and older)
// it draws the masks of its frames from 16,386 random bytes, four at a time,
// and starts again only when it stands at exactly the end. After 4,096
// frames two bytes are left, it steps over the end, and from the 4,098th on
// every mask is 0,0,0,0. Firefox closes the connection at such a frame, and
// node's `send` says nothing on a closed one: the browser tests in Firefox,
// which send more than that, waited for ever (2026-12-30; Node 24 and 26 do
// not have it). The masks here are drawn anew for each frame.
//
// What it speaks is what the browsers' debugging sockets need: whole text
// messages out, text in one frame or several in, ping and close.
import http from 'node:http'
import crypto from 'node:crypto'

const opcodes = { continued: 0, text: 1, close: 8, ping: 9, pong: 10 }

// A connection that opens in this time, or fails.
const openMs = 60000

// -> { send(text), close(), on: { text, closed } }: `on.text(text)` for each
// message, `on.closed(why)` once.
export function connect(address) {
  const { hostname, port, pathname, search } = new URL(address)
  return new Promise((resolve, reject) => {
    const request = http.request({ hostname, port, path: pathname + search, timeout: openMs, headers: {
      connection: 'Upgrade', upgrade: 'websocket', 'sec-websocket-version': 13,
      'sec-websocket-key': crypto.randomBytes(16).toString('base64') } })
    request.on('timeout', () => request.destroy(new Error(`it did not open within ${openMs} ms`)))
    request.on('error', (error) => reject(new Error(`the socket ${address} did not open: ${error.message}`)))
    request.on('response', (response) => { response.destroy(); reject(new Error(`the socket ${address} did not open: status ${response.statusCode}`)) })
    request.on('upgrade', (response, tcp, head) => {
      tcp.setTimeout(0)
      tcp.setNoDelay(true)
      resolve(framed(tcp, head))
    })
    request.end()
  })
}

function framed(tcp, head) {
  const on = { text() {}, closed() {} }
  let received = head
  let parts = []
  let ended = false
  const end = (why) => {
    if (ended) return
    ended = true
    tcp.destroy()
    on.closed(why)
  }
  const write = (opcode, payload) => {
    const size = payload.length
    const length = size < 126 ? Buffer.alloc(0) : Buffer.alloc(size < 65536 ? 2 : 8)
    if (length.length === 2) length.writeUInt16BE(size)
    if (length.length === 8) length.writeBigUInt64BE(BigInt(size))
    const mask = crypto.randomBytes(4)
    const masked = Buffer.allocUnsafe(size)
    for (let i = 0; i < size; i++) masked[i] = payload[i] ^ mask[i & 3]
    const said = size < 126 ? size : size < 65536 ? 126 : 127
    tcp.write(Buffer.concat([Buffer.from([0x80 | opcode, 0x80 | said]), length, mask, masked]))
  }
  // One frame off the front of what was received, or null when it is not
  // whole yet.
  const frameTake = () => {
    if (received.length < 2) return null
    const said = received[1] & 0x7f
    const start = said < 126 ? 2 : said === 126 ? 4 : 10
    if (received.length < start) return null
    const size = said < 126 ? said : said === 126 ? received.readUInt16BE(2) : Number(received.readBigUInt64BE(2))
    if (received.length < start + size) return null
    const frame = { last: (received[0] & 0x80) !== 0, opcode: received[0] & 0x0f, payload: received.subarray(start, start + size) }
    received = received.subarray(start + size)
    return frame
  }
  const read = () => {
    for (let frame = frameTake(); frame !== null && !ended; frame = frameTake()) {
      const { opcode, payload, last } = frame
      if (opcode === opcodes.ping) write(opcodes.pong, payload)
      else if (opcode === opcodes.close) end(`the browser closed it, code ${payload.length < 2 ? 'none' : payload.readUInt16BE(0)}`)
      else if (opcode === opcodes.text || opcode === opcodes.continued) {
        parts.push(payload)
        if (!last) continue
        const text = Buffer.concat(parts).toString()
        parts = []
        on.text(text)
      } else if (opcode !== opcodes.pong) end(`a frame of kind ${opcode}, which nothing here reads`)
    }
  }
  tcp.on('data', (data) => { received = received.length === 0 ? data : Buffer.concat([received, data]); read() })
  tcp.on('error', (error) => end(error.message))
  tcp.on('close', () => end('its connection ended'))
  // What came with the answer, once the caller has said who listens.
  setImmediate(read)
  return { on,
    send(text) { if (!ended) write(opcodes.text, Buffer.from(text)) },
    close() { if (!ended) { write(opcodes.close, Buffer.alloc(0)); end('closed here') } } }
}

// A command that the browser has not answered in this time never will be: a
// page takes milliseconds, and what a test evaluates waits for seconds at
// most.
export const commandMs = 30000

// The commands sent over `socket` that wait for their answers. After one
// that is never answered, or when the connection has ended, every other
// fails at once with the same words: a test that asks again and again until
// something is so would else wait the time above at each turn.
export function commandsOver(socket, answerMs = commandMs) {
  const waiting = new Map()
  let lost = null
  const lose = (why) => {
    lost ??= why
    for (const { reject, what, timer } of waiting.values()) { clearTimeout(timer); reject(new Error(`${lost}: ${what}`)) }
    waiting.clear()
  }
  socket.on.closed = (why) => lose(`the connection to the browser is gone (${why})`)
  return {
    ask: (id, method, params, message) => new Promise((resolve, reject) => {
      const what = `${method} ${JSON.stringify(params).slice(0, 300)}`
      if (lost !== null) return reject(new Error(`${lost}: ${what}`))
      const timer = setTimeout(() => lose(`the browser did not answer within ${answerMs} ms`), answerMs)
      waiting.set(id, { method, resolve, reject, what, timer })
      socket.send(JSON.stringify(message))
    }),
    // `error`: the browser's words when it refused the command, or null.
    answered(id, result, error) {
      const command = waiting.get(id)
      if (command === undefined) return
      waiting.delete(id)
      clearTimeout(command.timer)
      if (error === null) command.resolve(result)
      else command.reject(new Error(`${command.method}: ${error}`))
    },
  }
}
