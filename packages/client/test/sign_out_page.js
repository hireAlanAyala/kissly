// Back after signing out, in a real browser against the built server: the
// private page is not shown again (docs/internal/decision-sessions.md,
// "Back after signing out").
//
//   node packages/client/test/sign_out_page.js <base url> [--browser=chromium|firefox|webkit]
//
// The server is reached through a proxy of this file's own, which counts
// what is asked and can take a header out of an answer. A browser keeps a
// page in two places, and each of the server's two headers reaches one:
//
//   Clear-Site-Data   the back/forward cache: the page whole, as it was left
//   Vary: Cookie      the ordinary cache, where Back looks next
//
// So each is tried without the other, and Back is tried without both, where
// it must show the page: a test that cannot see the fault proves nothing.
//
// Run by `zig build test-project` (src/project_tests_sign_out.zig) in
// Chromium and Firefox. WebKitGTK by hand: it keeps our cookie only over
// HTTPS, so it is given a certificate, made by `openssl`.
import { execFileSync } from 'node:child_process'
import { randomBytes } from 'node:crypto'
import fs from 'node:fs'
import http from 'node:http'
import https from 'node:https'
import os from 'node:os'
import path from 'node:path'

const browserName = process.argv[3]?.startsWith('--browser=') ? process.argv[3].slice(10) : 'chromium'
if (![3, 4].includes(process.argv.length) || !['chromium', 'firefox', 'webkit'].includes(browserName)) {
  console.error('usage: node packages/client/test/sign_out_page.js <base url> [--browser=chromium|firefox|webkit]')
  process.exit(2)
}
const upstream = new URL(process.argv[2])
const { launch } = await import(`./${browserName}.js`)

const results = []
function check(name, actual, expected) {
  const pass = JSON.stringify(actual) === JSON.stringify(expected)
  results.push({ name, pass })
  const said = `\n      expected ${JSON.stringify(expected)}\n      actual   ${JSON.stringify(actual)}`
  console.log(`${pass ? 'pass' : 'FAIL'}  ${name}${pass ? '' : said}`)
}
const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms))

// --- The proxy ---

// `without`: the headers taken out of every answer. `private_asked`: how
// often the private page was asked for. `slow_ms`: how long its answer is
// kept back, so that a page the browser kept is seen before it.
const proxy = { without: [], private_asked: 0, slow_ms: 0 }

function forward(request, response) {
  const is_private = request.url === '/private'
  if (is_private) proxy.private_asked++
  const up = http.request({ host: upstream.hostname, port: upstream.port, method: request.method,
    path: request.url, headers: request.headers }, async (from) => {
    const headers = { ...from.headers }
    delete headers.connection
    for (const name of proxy.without) delete headers[name]
    if (is_private) await sleep(proxy.slow_ms)
    response.writeHead(from.statusCode, headers)
    from.pipe(response)
  })
  up.on('error', () => response.destroy())
  request.pipe(up)
}

async function proxy_listen() {
  const secure = browserName === 'webkit'
  let server
  if (secure) {
    const folder = fs.mkdtempSync(path.join(os.tmpdir(), 'sign-out-tls-'))
    const [key, cert] = ['key.pem', 'cert.pem'].map((name) => path.join(folder, name))
    execFileSync('openssl', ['req', '-x509', '-newkey', 'ec', '-pkeyopt', 'ec_paramgen_curve:prime256v1',
      '-nodes', '-days', '1', '-subj', '/CN=localhost', '-keyout', key, '-out', cert], { stdio: 'ignore' })
    server = https.createServer({ key: fs.readFileSync(key), cert: fs.readFileSync(cert) }, forward)
    fs.rmSync(folder, { recursive: true })
  } else server = http.createServer(forward)
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve))
  return { base: `http${secure ? 's' : ''}://localhost:${server.address().port}`,
    stop: () => { server.close(); server.closeAllConnections() } }
}

// --- The browser ---

const cache_off = {
  chromium: { flags: ['--disable-features=BackForwardCache'] },
  firefox: { preferences: { 'browser.sessionhistory.max_total_viewers': 0 } },
  webkit: { flags: ['--enable-page-cache=false'] },
}[browserName]

// The project tells them apart by the first digit. New ones at each run: a
// revoke here ends that user's sign-ins in every other run on the server.
const ana = 'a' + randomBytes(16).toString('hex').slice(1)
const ben = 'b' + randomBytes(16).toString('hex').slice(1)
const heading = `document.querySelector('h1')?.textContent`
const said = `document.getElementById('said')?.textContent`

// An evaluation in a document that is going away may never be answered.
const ask = (page, expression) => Promise.race([
  page.js(expression), sleep(4000).then(() => { throw new Error(`no answer to ${expression}`) })])

async function until(page, expression, expected) {
  let actual
  for (let t = Date.now(); Date.now() - t < 15000; await sleep(25)) {
    try { actual = await ask(page, expression) } catch { continue }
    if (actual === expected) return
  }
  throw new Error(`waited for ${JSON.stringify(expected)} from ${expression}; it is ${JSON.stringify(actual)}`)
}

const loaded = `location.pathname + ' ' + document.readyState + ' ' + (window.kissly?.ready ?? false)`

async function open(page, base, address) {
  await page.navigate(base + address)
  await until(page, loaded, `${address} complete true`)
}

// Sign Ana in, look at the private page, leave it for the public one.
async function leave_private(page, base) {
  await open(page, base, '/public')
  await ask(page, `void kissly.action.sign_in(null, { user: '${ana}' })`)
  await until(page, said, 'signed in')
  await open(page, base, '/private')
  await until(page, heading, 'SECRET OF ANA')
  await ask(page, `void (window.mark = 1)`)
  await sleep(200)
  await ask(page, `void document.getElementById('to-public').click()`)
  await until(page, loaded, '/public complete true')
}

// Go back `steps` pages, to the private one's address. What its heading
// was, each different one in turn, until the page has stood for a while; how
// often the server was asked; and whether it is the very document that was
// left.
async function back(page, steps = 1) {
  const asked = proxy.private_asked
  proxy.slow_ms = 400
  if (steps === 1) page.back().catch(() => {})
  else ask(page, `void history.go(-${steps})`).catch(() => {})
  const shown = []
  let restored = false
  let since = Date.now()
  const start = since
  while (shown.length === 0 || Date.now() - since < 1000) {
    if (Date.now() - start > 15000) throw new Error('Back did not show the private address')
    try {
      const [at, now, mark] = await ask(page, `[location.pathname, ${heading} ?? null, window.mark === 1]`)
      if (at === '/private' && now !== null && now !== shown.at(-1)) { shown.push(now); restored = mark; since = Date.now() }
    } catch {}
    await sleep(20)
  }
  proxy.slow_ms = 0
  return { shown, asked: proxy.private_asked - asked, restored }
}

const kept = (restored) => ({ shown: ['SECRET OF ANA'], asked: 0, restored })
const gone = { shown: ['Nobody is signed in'], asked: 1, restored: false }

// Every way the person signed in on this browser is changed. The page the
// first three leave open stays where it is: the answer alone must do it, and
// no later request.
const ways = {
  'signed out': async (page) => {
    await ask(page, `void kissly.action.sign_out(null, {})`)
    await until(page, said, 'signed out')
    return { steps: 1, then: gone }
  },
  'signed out everywhere (a revoke)': async (page) => {
    await ask(page, `void kissly.action.sign_out_everywhere(null, {})`)
    await until(page, said, 'signed out everywhere')
    return { steps: 1, then: gone }
  },
  'another person signed in': async (page) => {
    await ask(page, `void kissly.action.sign_in(null, { user: '${ben}' })`)
    await until(page, said, 'signed in')
    return { steps: 1, then: { ...gone, shown: ['SECRET OF BEN'] } }
  },
  'signed out by a form, which loads a page': async (page) => {
    await ask(page, `void document.getElementById('form').submit()`)
    await until(page, heading, 'Signed out')
    return { steps: 2, then: gone }
  },
}

async function run(cache) {
  // One tab for each case: they share the profile, and so the cookie.
  const tabs = Object.keys(ways).length * 2 + 2
  const { base, stop } = await proxy_listen()
  const session = await launch({ pages: tabs, insecure: browserName === 'webkit', ...(cache ? {} : cache_off) })
  console.log(`browser: ${session.browser}, back/forward cache ${cache ? 'on' : 'off'}`)
  let given = 0
  const tab = () => given++ === 0 ? session : session.newPage()
  const cased = (text) => `cache ${cache ? 'on' : 'off'}: ${text}`
  try {
    {
      const page = await tab()
      await leave_private(page, base)
      check(cased('still signed in, Back shows the page at once and asks nobody'), await back(page), kept(cache))
    }
    for (const [name, way] of Object.entries(ways)) {
      const page = await tab()
      await leave_private(page, base)
      const { steps, then } = await way(page)
      check(cased(`${name}, Back does not show the page`), await back(page, steps), then)
    }
    // One header at a time: with the cache on, what WebKitGTK shows without
    // Vary is the copy on its disk.
    const alone = cache ? 'clear-site-data' : 'vary'
    const other = cache ? 'vary' : 'clear-site-data'
    if (!(cache && browserName === 'webkit')) {
      proxy.without = [other]
      const page = await tab()
      await leave_private(page, base)
      await ways['signed out'](page)
      check(cased(`${alone} is enough here without ${other}`), await back(page), gone)
    }
    {
      proxy.without = ['clear-site-data', 'vary']
      const page = await tab()
      await leave_private(page, base)
      await ways['signed out'](page)
      check(cased('without both headers Back shows the page: this test sees the fault'), await back(page), kept(cache))
    }
  } finally {
    proxy.without = []
    await session.close()
    stop()
  }
}

for (const cache of [true, false]) {
  try { await run(cache) } catch (error) {
    results.push({ name: 'the run', pass: false })
    console.log(`FAIL  the run stopped: ${error.stack ?? error}`)
  }
}
const failed = results.filter((r) => !r.pass)
console.log(`${results.length} checks: ${results.length - failed.length} passed, ${failed.length} failed`)
process.exit(failed.length === 0 && results.length > 0 ? 0 : 1)
