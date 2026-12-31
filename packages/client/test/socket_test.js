// The drivers' connection to a browser (socket.js), against a server of
// this test's own: every frame is masked anew however many are sent, every
// length arrives whole, and a command always ends.
//
//   node packages/client/test/socket_test.js
import assert from 'node:assert/strict'
import http from 'node:http'
import crypto from 'node:crypto'
import { connect, commandsOver } from './socket.js'

// The server's side: unmasks each frame, and gives it to `heard`.
async function serve(heard) {
  const server = http.createServer()
  server.on('upgrade', (request, tcp) => {
    const accept = crypto.createHash('sha1').update(request.headers['sec-websocket-key'] + '258EAFA5-E914-47DA-95CA-C5AB0DC85B11').digest('base64')
    tcp.write(`HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: ${accept}\r\n\r\n`)
    let received = Buffer.alloc(0)
    tcp.on('error', () => {})
    tcp.on('data', (data) => {
      received = Buffer.concat([received, data])
      while (received.length >= 6) {
        const said = received[1] & 0x7f
        const start = said < 126 ? 2 : said === 126 ? 4 : 10
        if (received.length < start + 4) return
        const size = said < 126 ? said : said === 126 ? received.readUInt16BE(2) : Number(received.readBigUInt64BE(2))
        if (received.length < start + 4 + size) return
        const mask = received.subarray(start, start + 4)
        const text = Buffer.from(received.subarray(start + 4, start + 4 + size).map((byte, i) => byte ^ mask[i % 4])).toString()
        heard({ tcp, opcode: received[0] & 0x0f, masked: (received[1] & 0x80) !== 0, mask: mask.readUInt32BE(0), text })
        received = received.subarray(start + 4 + size)
      }
    })
  })
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve))
  return { server, address: `ws://127.0.0.1:${server.address().port}/session?a=1` }
}
// A frame as a browser sends it, with no mask.
function frame(first, payload) {
  const size = payload.length
  const head = size < 126 ? Buffer.from([first, size]) : size < 65536 ? Buffer.alloc(4, 0) : Buffer.alloc(10, 0)
  if (size >= 126) { head[0] = first; head[1] = size < 65536 ? 126 : 127 }
  if (head.length === 4) head.writeUInt16BE(size, 2)
  if (head.length === 10) head.writeBigUInt64BE(BigInt(size), 2)
  return Buffer.concat([head, payload])
}

// More commands than Node 22's own WebSocket masks (socket.js, its top):
// each answered, and masks of zero as rare as chance has them.
{
  let zeros = 0
  const { server, address } = await serve(({ tcp, masked, mask, text }) => {
    assert.equal(masked, true)
    if (mask === 0) zeros++
    tcp.write(frame(0x81, Buffer.from(text)))
  })
  const socket = await connect(address)
  const commands = commandsOver(socket)
  socket.on.text = (text) => { const { id, params } = JSON.parse(text); commands.answered(id, params, null) }
  for (let id = 1; id <= 5000; id++) {
    assert.equal(await commands.ask(id, 'echo', id, { id, params: id }), id)
  }
  assert.ok(zeros <= 1, `${zeros} masks of zero`)
  // Each form a length has, both ways.
  for (const size of [0, 125, 126, 65535, 65536, 200000]) {
    const params = 'é'.repeat(size)
    assert.equal(await commands.ask(9000 + size, 'echo', '', { id: 9000 + size, params }), params)
  }
  socket.close()
  server.close()
}

// A message in parts with a ping between them, all of it cut anywhere.
{
  let pong = null
  const { server, address } = await serve(({ tcp, opcode, text }) => {
    if (opcode === 10) { pong = text; return }
    const bytes = Buffer.concat([frame(0x01, Buffer.from('one ')), frame(0x89, Buffer.from('p')), frame(0x80, Buffer.from('two'))])
    for (const byte of bytes) tcp.write(Buffer.from([byte]))
  })
  const socket = await connect(address)
  const text = await new Promise((resolve) => { socket.on.text = resolve; socket.send('go') })
  assert.equal(text, 'one two')
  for (let turn = 0; pong === null && turn < 200; turn++) await new Promise((resolve) => setTimeout(resolve, 10))
  assert.equal(pong, 'p')
  socket.close()
  server.close()
}

// A command that is never answered ends, named, and so does each after it,
// at once.
{
  const { server, address } = await serve(() => {})
  const socket = await connect(address)
  const commands = commandsOver(socket, 100)
  await assert.rejects(commands.ask(1, 'page.create', { a: 1 }, {}), /did not answer within 100 ms: page\.create \{"a":1\}/)
  const start = performance.now()
  await assert.rejects(commands.ask(2, 'page.next', {}, {}), /did not answer within 100 ms: page\.next/)
  assert.ok(performance.now() - start < 50)
  socket.close()
  server.close()
}

// So do the commands of a connection that the browser ends, and one that
// the browser refuses is refused alone.
{
  const { server, address } = await serve(({ tcp, text }) => {
    if (text.includes('"end"')) tcp.write(frame(0x88, Buffer.from([0x03, 0xe9])))
  })
  const socket = await connect(address)
  const commands = commandsOver(socket)
  const refused = commands.ask(1, 'page.bad', {}, {})
  commands.answered(1, undefined, 'no such page')
  await assert.rejects(refused, /^Error: page\.bad: no such page$/)
  await assert.rejects(commands.ask(2, 'end', {}, { method: 'end' }), /is gone \(the browser closed it, code 1001\): end/)
  await assert.rejects(commands.ask(3, 'after', {}, {}), /is gone .*: after/)
  server.close()
  await assert.rejects(connect(address), /did not open/)
}
console.log('socket: every command ends')
