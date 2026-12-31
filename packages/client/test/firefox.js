// A headless Firefox driven over WebDriver BiDi, with a WebSocket of our
// own (socket.js): no npm package and no geckodriver. The same small interface as
// chromium.js (a page: js, navigate, back, type, preload, logs; newPage for
// another tab of the same profile; close). A Firefox that is asked for and
// not found fails the run; it never skips.
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import { spawn } from 'node:child_process'
import { connect, commandsOver } from './socket.js'
import { profileMake, groupStop, startMs, attempts, openedMs } from './chromium.js'

// Where Firefox is looked for, in order: the path in CLIENT_FIREFOX, then
// the names Linux distributions install it under (GitHub's Ubuntu runner
// has /usr/bin/firefox, from Mozilla's package, not the snap) and macOS's.
export const browserPaths = [
  '/usr/bin/firefox', '/usr/bin/firefox-esr', '/snap/bin/firefox',
  '/Applications/Firefox.app/Contents/MacOS/firefox',
]

function browserFind() {
  const given = process.env.CLIENT_FIREFOX
  if (given !== undefined && given !== '') {
    if (!fs.existsSync(given)) throw new Error(`no browser: CLIENT_FIREFOX is ${given}, which is not there`)
    return given
  }
  const found = browserPaths.find((candidate) => fs.existsSync(candidate))
  if (found === undefined) {
    throw new Error(`no browser: none of ${browserPaths.join(', ')} is there, and CLIENT_FIREFOX is not set. ` +
      'Firefox was asked for: the browser tests fail without it; they do not skip. Install Firefox, or set CLIENT_FIREFOX to its path.')
  }
  return found
}

// As chromium.js: one attempt waits this long for the browser to say where
// it listens; one that does not is stopped and started again in a new
// profile, this many times in all.
const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms))

// A new profile's preferences: nothing of a first run, no update, no
// telemetry. focusmanager.testmode:
// a headless window is not the desktop's active one, and without it no
// focus or blur fires (Chromium's focus emulation).
const preferences = {
  'focusmanager.testmode': true,
  'remote.active-protocols': 1,
  'browser.shell.checkDefaultBrowser': false,
  'browser.aboutwelcome.enabled': false,
  'browser.startup.homepage_override.mstone': 'ignore',
  'browser.startup.page': 0,
  'browser.sessionstore.resume_from_crash': false,
  'browser.tabs.warnOnClose': false,
  'browser.warnOnQuit': false,
  'datareporting.policy.dataSubmissionEnabled': false,
  'datareporting.healthreport.uploadEnabled': false,
  'toolkit.telemetry.enabled': false,
  'toolkit.telemetry.reportingpolicy.firstRun': false,
  'app.update.enabled': false,
  'app.update.auto': false,
  'app.normandy.enabled': false,
  'extensions.update.enabled': false,
  'extensions.getAddons.cache.enabled': false,
  'browser.safebrowsing.malware.enabled': false,
  'browser.safebrowsing.phishing.enabled': false,
  'browser.safebrowsing.downloads.enabled': false,
  'network.captive-portal-service.enabled': false,
  'network.connectivity-service.enabled': false,
  'network.prefetch-next': false,
  'network.dns.disablePrefetch': true,
  'network.http.speculative-parallel-limit': 0,
  'browser.newtabpage.enabled': false,
  'browser.topsites.contile.enabled': false,
  'services.settings.server': 'http://127.0.0.1:9/dummy',
  // Nothing but this machine is reached: every other address goes to a
  // proxy that is not there. A machine's own policy (distribution/
  // policies.json) can install extensions into every profile, this one too,
  // from the network; one that injects an inline script into each page
  // would be refused by the page's policy and counted as the page's fault.
  'network.proxy.type': 1,
  'network.proxy.http': '127.0.0.1',
  'network.proxy.http_port': 9,
  'network.proxy.ssl': '127.0.0.1',
  'network.proxy.ssl_port': 9,
  'network.proxy.no_proxies_on': '127.0.0.1, localhost',
}

// A question is asked between two steps of the page's own work, never in the
// middle of one: every check is written so. Chromium keeps to it by itself.
// Firefox does not while a script waits for a synchronous request: it holds
// the page's events and timers back, and answers WebDriver. The engine makes
// one such request, in development, while it says where a piece of the
// page's code is written (`placeSaid`, src/repaint.js): a question asked
// then saw an answer that was applied and a report not yet made. So the page
// tells that it waits, from before its own scripts, and the question is
// asked again until it does not.
const waits = '__waitsForARequest'
const waitsTell = `
  const send = XMLHttpRequest.prototype.send;
  XMLHttpRequest.prototype.send = function (...given) {
    window.${waits} = true;
    try { return send.apply(this, given) } finally { window.${waits} = false }
  };`
const waitsSaid = 'the page waits for a synchronous request'
// As long as the longest wait of a check (`untilMs`, browser_test.js).
const waitsMs = 20000

// A value as BiDi serializes it, as the JSON a test compares.
function valueOf(remote) {
  switch (remote.type) {
    case 'null': return null
    case 'string': case 'boolean': return remote.value
    case 'number': return typeof remote.value === 'number' ? remote.value : Number(remote.value)
    case 'array': return remote.value === undefined ? [] : remote.value.map(valueOf)
    case 'object': return remote.value === undefined ? {} : Object.fromEntries(
      remote.value.map(([key, value]) => [typeof key === 'string' ? key : String(valueOf(key)), valueOf(value)]))
    default: return undefined
  }
}

// The keys of a text, one press each: Firefox has no "insert this text" as
// the DevTools protocol has, so the text is typed.
function keysOf(text) {
  const actions = []
  for (const key of text) actions.push({ type: 'keyDown', value: key }, { type: 'keyUp', value: key })
  return [{ type: 'key', id: 'keyboard', actions }]
}

// One start. What is waited for: the browser has read its profile, bound
// its WebDriver BiDi port and said so, on stderr ("WebDriver BiDi listening
// on") and in the profile's WebDriverBiDiServer.json; whichever is read
// first. Then its socket opens.
async function start(browser, options) {
  // A snap's Firefox sees a /tmp of its own: its profile goes under the
  // home directory (chromium.js, profileMake).
  const profile = profileMake(browser, 'engine-firefox-')
  const all = { ...preferences, ...(options.preferences ?? {}) }
  fs.writeFileSync(path.join(profile, 'user.js'),
    Object.entries(all).map(([name, value]) => `user_pref(${JSON.stringify(name)}, ${JSON.stringify(value)});\n`).join(''))
  // MOZ_HEADLESS too: a launcher script that drops the flag still opens no
  // window. No display is needed, and none is looked for.
  const firefox = spawn(browser, ['--headless', '--no-remote', '--profile', profile, '--remote-debugging-port', '0',
    '--width', '1000', '--height', '800', 'about:blank'],
  { stdio: ['ignore', 'ignore', 'pipe'], detached: true, env: { ...process.env, MOZ_HEADLESS: '1' } })
  let output = ''
  let exited = null
  firefox.stderr.on('data', (data) => { output = (output + data).slice(-4000) })
  firefox.on('exit', (code, signal) => { exited = code ?? signal })
  firefox.on('error', (error) => { exited = error.message })
  try {
    let address = null
    for (let waited = 0; address === null; waited += 50) {
      const said = /WebDriver BiDi listening on (ws:\/\/\S+)/.exec(output)
      if (said !== null) address = said[1]
      else {
        try {
          const told = JSON.parse(fs.readFileSync(path.join(profile, 'WebDriverBiDiServer.json'), 'utf8'))
          if (Number.isInteger(told.ws_port) && told.ws_port > 0) address = `ws://${told.ws_host}:${told.ws_port}`
        } catch {}
      }
      if (address !== null) break
      if (exited !== null) { await sleep(100); throw new Error(`exited (${exited}) before it listened`) }
      if (waited >= startMs) throw new Error(`did not listen within ${startMs} ms`)
      await sleep(50)
    }
    const socket = await connect(address + '/session')
    return { firefox, profile, socket }
  } catch (error) {
    await groupStop(firefox, profile)
    throw new Error(`${error.message}; its stderr: ${output.trim() === '' ? '(nothing)' : output.trim()}`)
  }
}

export async function launch(options = {}) {
  const browser = browserFind()
  const failures = []
  let started = null
  for (let attempt = 1; attempt <= attempts && started === null; attempt++) {
    try { started = await start(browser, options) } catch (error) { failures.push(`attempt ${attempt}: ${error.message}`) }
  }
  if (started === null) throw new Error(`${browser} did not start in ${attempts} attempts.\n${failures.join('\n')}`)
  for (const failure of failures) console.log(`${browser}: ${failure} (started again)`)
  const { firefox, profile, socket } = started
  const stop = () => groupStop(firefox, profile)
  let sequence = 0
  const commands = commandsOver(socket)
  const logsOf = new Map() // context -> the lines of its console
  socket.on.text = (text) => {
    const data = JSON.parse(text)
    if (data.id !== undefined) commands.answered(data.id, data.result, data.type === 'error' ? `${data.error}: ${data.message}` : null)
    if (data.method !== 'log.entryAdded') return
    const entry = data.params
    const logs = logsOf.get(entry.source?.context)
    if (logs === undefined) return
    if (entry.type === 'console') logs.push(`console.${entry.method}: ${entry.text}`)
    else logs.push(`log.${entry.level}: ${entry.text}`)
  }
  const bidi = (method, params = {}) => {
    const id = ++sequence
    return commands.ask(id, method, params, { id, method, params })
  }
  // options.insecure: a certificate nobody signed is accepted (a proxy's own, in a measurement).
  await bidi('session.new', { capabilities: options.insecure === true ? { alwaysMatch: { acceptInsecureCerts: true } } : {} })
  await bidi('session.subscribe', { events: ['log.entryAdded'] })

  async function pageOf(context) {
    const logs = []
    logsOf.set(context, logs)
    const js = async (expression) => {
      const asked = `if (window.${waits} === true) throw new Error('${waitsSaid}');\n${expression}`
      const start = performance.now()
      for (;;) {
        // What is thrown in the middle of the wait can have no stack, and
        // then the answer is an error of the protocol's that quotes it.
        const result = await bidi('script.evaluate', { expression: asked, target: { context }, awaitPromise: true, resultOwnership: 'none' })
          .catch((error) => ({ type: 'exception', exceptionDetails: { text: error.message } }))
        if (result.type !== 'exception') return valueOf(result.result)
        const why = result.exceptionDetails.text
        if (!why.endsWith(`Error: ${waitsSaid}`) || performance.now() - start > waitsMs) throw new Error(`${expression}\n${why}`)
        await sleep(5)
      }
    }
    const preload = (source) => bidi('script.addPreloadScript', { functionDeclaration: `() => {${source}}`, contexts: [context] })
    await preload(waitsTell)
    return {
      js, logs,
      // Reasons a page was not restored from the back/forward cache, where
      // the browser says them: Firefox does not.
      notRestored: [],
      preload,
      navigate: (url) => bidi('browsingContext.navigate', { context, url, wait: 'none' }),
      back: () => bidi('browsingContext.traverseHistory', { context, delta: -1 }),
      type: (text) => bidi('input.performActions', { context, actions: keysOf(text) }),
      closePage: () => bidi('browsingContext.close', { context }),
    }
  }
  const tree = await bidi('browsingContext.getTree', {})
  const first = await pageOf(tree.contexts[0].context)
  const newPage = async () => pageOf((await bidi('browsingContext.create', { type: 'tab' })).context)
  // The tab a page opened (`window.open`): the one nobody here drives yet.
  const openedPage = async () => {
    for (let waited = 0; waited < openedMs; waited += 50) {
      const found = (await bidi('browsingContext.getTree', {})).contexts.filter((c) => !logsOf.has(c.context))
      if (found.length > 1) throw new Error(`${found.length} tabs were opened, not one`)
      if (found.length === 1) return pageOf(found[0].context)
      await sleep(50)
    }
    throw new Error(`no tab was opened within ${openedMs} ms`)
  }
  // Resolves when the browser has exited (SIGTERM, then SIGKILL), its
  // profile removed: a run leaves no process and no directory behind.
  const close = () => { socket.close(); return stop() }
  return { name: 'firefox', browser, profile, bidi, newPage, openedPage, close, ...first }
}
