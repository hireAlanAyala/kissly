// A response as the server wrote it, read as its bytes come: `check` gives
// a page the bytes of an answer in the pieces and the order it chooses,
// and the page (pages.mjs) reads them with these two functions. A request
// here is
// `{buffer, head, mode, left}`: the bytes not yet read, the head once
// read, how the body ends ('length', 'chunked' or 'close') and what is
// left of the length or of the chunk.

export function responseNew() {
  return { buffer: Buffer.alloc(0), head: null, mode: null, left: 0 }
}

// Read the head once its bytes have all come: the status, the headers
// and how the body ends. False until then.
export function headRead(request) {
  const end = request.buffer.indexOf('\r\n\r\n')
  if (end < 0) return false
  const lines = request.buffer.subarray(0, end).toString('latin1').split('\r\n')
  const status = Number(lines[0].split(' ')[1])
  const headers = []
  for (const line of lines.slice(1)) {
    const colon = line.indexOf(':')
    // The cookie is the person's, and `check` keeps it: a page's script
    // never sees an HttpOnly cookie.
    const name = line.slice(0, colon).trim()
    if (name.toLowerCase() !== 'set-cookie') headers.push([name, line.slice(colon + 1).trim()])
  }
  const header = (name) => headers.find(([own]) => own.toLowerCase() === name)?.[1]
  request.buffer = request.buffer.subarray(end + 4)
  request.head = { status, headers }
  if ((header('transfer-encoding') ?? '').toLowerCase() === 'chunked') request.mode = 'chunked'
  else if (header('content-length') !== undefined) {
    request.mode = 'length'
    request.left = Number(header('content-length'))
  } else request.mode = 'close'
  return true
}

// Give the body the bytes that have come, through `give`; true when it
// is whole.
export function bodyRead(request, give) {
  if (request.mode === 'length') {
    const taken = request.buffer.subarray(0, request.left)
    request.left -= taken.length
    request.buffer = request.buffer.subarray(taken.length)
    give(taken)
    return request.left === 0
  }
  if (request.mode === 'close') {
    give(request.buffer)
    request.buffer = Buffer.alloc(0)
    return false
  }
  for (;;) {
    if (request.left > 0) {
      const taken = request.buffer.subarray(0, request.left)
      request.left -= taken.length
      request.buffer = request.buffer.subarray(taken.length)
      give(taken)
      if (request.left > 0) return false
      request.left = -2 // the line end after a chunk
    }
    if (request.left === -2) {
      if (request.buffer.length < 2) return false
      request.buffer = request.buffer.subarray(2)
      request.left = 0
    }
    const lineEnd = request.buffer.indexOf('\r\n')
    if (lineEnd < 0) return false
    const size = parseInt(request.buffer.subarray(0, lineEnd).toString('latin1'), 16)
    request.buffer = request.buffer.subarray(lineEnd + 2)
    if (size === 0) return true
    request.left = size
  }
}
