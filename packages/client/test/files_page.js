// The guide's app of files (examples/files, docs/guide/files.md), in a real
// browser: headless Chromium (chromium.js) against a running site of it,
// whose database is new. The last argument says where the site keeps its
// files: `folder` for `tiger-web dev`, `bucket` for `tiger-web start` with
// a provider's.
//
//   node packages/client/test/files_page.js <base url> <folder for the files it chooses> folder|bucket
//
// A photo is chosen, sent, made smaller by the worker and shown, on this
// page and on another; a contract is chosen, sent, and given back to the
// browser that added it and to no other; what the actions refuse is said.
//
// Run with `folder` by `zig build test-project` (src/project_tests_files.zig);
// with `bucket` by hand, for it needs an account. No browser: the run
// fails, naming where it looked.
import fs from 'node:fs'
import path from 'node:path'
import zlib from 'node:zlib'
import { launch } from './chromium.js'

const [base, folder, kept] = process.argv.slice(2)
if (process.argv.length !== 5 || (kept !== 'folder' && kept !== 'bucket')) {
  console.error('usage: node packages/client/test/files_page.js <base url> <folder> folder|bucket')
  process.exit(2)
}
const { browser, cdp, js, logs, close } = await launch()
// A browser of its own: another cookie.
const other = await launch()
console.log(`browser: ${browser}`)

const results = []
function check(name, actual, expected) {
  const pass = JSON.stringify(actual) === JSON.stringify(expected)
  results.push({ name, pass })
  const said = `\n      expected ${JSON.stringify(expected)}\n      actual   ${JSON.stringify(actual)}`
  console.log(`${pass ? 'pass' : 'FAIL'}  ${name}${pass ? '' : said}`)
}
const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms))
// `check`, once the page shows it or the time is up.
async function shows(name, expression, expected, on = js) {
  let actual
  for (let t = 0; t < 12000; t += 25) {
    try { actual = await on(expression) } catch {}
    if (JSON.stringify(actual) === JSON.stringify(expected)) break
    await sleep(25)
  }
  check(name, actual, expected)
}

// A picture of `width` by 2 grey points, and `padding` bytes that say
// nothing, so that it is larger than any request may be.
function png(width, padding) {
  const chunk = (type, data) => {
    const body = Buffer.concat([Buffer.from(type, 'latin1'), data])
    const head = Buffer.alloc(4)
    const crc = Buffer.alloc(4)
    head.writeUInt32BE(data.length)
    crc.writeUInt32BE(zlib.crc32(body))
    return Buffer.concat([head, body, crc])
  }
  const header = Buffer.alloc(13)
  header.writeUInt32BE(width, 0)
  header.writeUInt32BE(2, 4)
  header[8] = 8
  return Buffer.concat([Buffer.from('89504e470d0a1a0a', 'hex'), chunk('IHDR', header),
    chunk('tEXt', Buffer.concat([Buffer.from('Comment\0'), Buffer.alloc(padding, 'a')])),
    chunk('IDAT', zlib.deflateSync(Buffer.alloc((width + 1) * 2))), chunk('IEND', Buffer.alloc(0))])
}
// As a person chooses a file: the browser tells the input that it changed.
async function choose(input, name, bytes) {
  const file = path.join(folder, name)
  fs.writeFileSync(file, bytes)
  const { root } = await cdp('DOM.getDocument')
  const { nodeId } = await cdp('DOM.querySelector', { nodeId: root.nodeId, selector: `#${input}` })
  await cdp('DOM.setFileInputFiles', { nodeId, files: [file] })
}

const message = `document.getElementById('message').textContent`
// The widths of the photos as the browser has read them.
const widths = `[...document.querySelectorAll('#photos img')].map((img) => img.complete ? img.naturalWidth : null)`

async function photos() {
  await choose('photo', 'cat.png', png(7, 3_000_000))
  await shows('a photo of 3 MB is added', message, 'Photo added.')
  await shows('and shown, from the worker\'s file', widths, [7])
  await shows('and on a page of another browser\'s', widths, [7], other.js)
  const [small, whole] = await js(`(() => { const img = document.querySelector('#photos img')
    return [new URL(img.src).pathname, new URL(img.closest('a').href).pathname] })()`)
  check('the worker\'s is a file of its own', [small === whole, small.endsWith('.jpg'), whole.endsWith('.png')],
    [false, true, true])
  // Anyone who has its name may see it, and the browser keeps it.
  const seen = await fetch(base + whole)
  check('a public file is served by its name', [seen.status, seen.headers.get('content-type')], [200, 'image/png'])
  check('and is the file that was chosen', Buffer.from(await seen.arrayBuffer()).equals(png(7, 3_000_000)), true)

  await choose('photo', 'cat.pdf', Buffer.from('%PDF-1.4 no picture'))
  await shows('no picture: the action says so', message, 'Choose a JPEG, PNG or WebP picture.')
  await choose('photo', 'cat.exe', Buffer.from('MZ'))
  // Its words, not that it is there: a page keeps an empty one.
  await shows('a type that is not taken: the notice says so', `document.getElementById('kissly-failure')?.textContent`,
    'The file was not added. Files of this kind cannot be added here.')
  check('one photo as before', (await js(widths)).length, 1)
  await cdp('Page.navigate', { url: base + '/' })
  await shows('loaded again, it is there', widths, [7])
}

async function contracts() {
  const bytes = Buffer.concat([Buffer.from('%PDF-1.4\n'), Buffer.alloc(100_000, 'c')])
  await choose('contract', 'mine.pdf', bytes)
  await shows('a contract is added', message, 'Contract added.')
  const links = `[...document.querySelectorAll('#contracts a')].map((a) => a.getAttribute('href'))`
  await shows('and there is a link to it', `${links}.length`, 1)
  check('not for the other browser', await other.js(links), [])
  const [href] = await js(links)
  check('its browser is given it, to be saved', await js(`fetch('${href}').then(async (response) =>
    [response.status, response.headers.get('content-type'), (await response.arrayBuffer()).byteLength])`),
  [200, 'application/pdf', bytes.length])
  // The way there, by hand: a page may not read a redirect, nor the file's
  // name from the answer of a bucket, which is another origin.
  const { cookies } = await cdp('Network.getCookies', { urls: [base] })
  const cookie = cookies.map(({ name, value }) => `${name}=${value}`).join('; ')
  const sent = await fetch(base + href, { redirect: 'manual', headers: { cookie } })
  check('it is sent to the file, and nobody keeps the way', [sent.status, sent.headers.get('cache-control')], [302, 'no-store'])
  const address = new URL(sent.headers.get('location'), base)
  check(`which the ${kept} has`, address.origin === new URL(base).origin ? 'folder' : 'bucket', kept)
  const file = await fetch(address)
  check('under the name to save it by', [file.status, file.headers.get('content-disposition')],
    [200, `attachment; filename*=UTF-8''contract.pdf`])
  check('and is the contract', Buffer.from(await file.arrayBuffer()).equals(bytes), true)
  const refused = await fetch(base + href)
  check('another is not', [refused.status, (await refused.text()).includes('There is no such contract.')], [200, true])
}

try {
  for (const page of [{ cdp, js }, other]) {
    await page.cdp('Page.navigate', { url: base + '/' })
    await shows('the page is loaded, and empty', `[document.readyState, document.querySelectorAll('#photo').length,
      document.querySelectorAll('li').length]`, ['complete', 1, 0], page.js)
  }
  await photos()
  await contracts()
  // The call with a file that was not taken failed, and the page's code did
  // not catch it: Chromium says so, wherever files are kept. A line of
  // anything else is shown as it is.
  const notTaken = (line) => line.includes('action.add_photo: the server did not take the file (type_not_taken)')
  check('nothing in the console of the other', other.logs, [])
  check('in this one the file that was not taken', logs.filter(notTaken).length, 1)
  check('and nothing else', logs.filter((line) => !notTaken(line)), [])
} catch (error) {
  results.push({ name: 'the run', pass: false })
  console.log(`FAIL  the run stopped: ${error.stack ?? error}`)
}
await close()
await other.close()
const failed = results.filter((r) => !r.pass)
console.log(`${results.length} checks: ${results.length - failed.length} passed, ${failed.length} failed`)
process.exit(failed.length === 0 && results.length > 0 ? 0 : 1)
