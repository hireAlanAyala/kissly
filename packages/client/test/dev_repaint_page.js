// `kissly dev` draws the open pages again after each save, end to end:
// headless Chromium (chromium.js) against `dev` with its real sidecar, on a
// project whose files this saves.
//
//   node packages/client/test/dev_repaint_page.js <base url> <project> [compiled]
//
// The project is the scaffold (templates/ts) with the stylesheet and the
// two pages of src/project_tests_dev_repaint.zig, which runs this and
// proves that the server was one process throughout: no save here compiles
// it. What a repaint does to a page, piece by piece and in three browsers,
// is browser_test.js, section AA. With `compiled`: a save that does compile
// it, run after that was proved. Here are the parts that only the real
// thing has: the files, the build, the handlers' restart, the database.
//
// No wait is for a time: each is for what a save shows. No browser: the run
// fails, naming where it looked.
import crypto from 'node:crypto'
import fs from 'node:fs'
import path from 'node:path'
import { launch } from './chromium.js'

const [base, project, compiled] = process.argv.slice(2)
if (process.argv.length < 4 || ![undefined, 'compiled'].includes(compiled)) {
  console.error('usage: node packages/client/test/dev_repaint_page.js <base url> <project> [compiled]')
  process.exit(2)
}
const { browser, cdp, js, logs, close } = await launch()
console.log(`browser: ${browser}`)

const results = []
function check(name, actual, expected) {
  const pass = JSON.stringify(actual) === JSON.stringify(expected)
  results.push({ name, pass })
  const said = `\n      expected ${JSON.stringify(expected)}\n      actual   ${JSON.stringify(actual)}`
  console.log(`${pass ? 'pass' : 'FAIL'}  ${name}${pass ? '' : said}`)
}
const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms))
// `check`, once the page shows it or the time is up. A page that is not
// there yet (it is loading) is asked again.
async function shows(name, expression, expected) {
  const start = performance.now()
  let actual
  while (performance.now() - start < 30000) {
    try { actual = await js(expression) } catch {}
    if (JSON.stringify(actual) === JSON.stringify(expected)) break
    await sleep(10)
  }
  check(name, actual, expected)
  return Math.round(performance.now() - start)
}

const file = (name) => path.join(project, name)
const read = (name) => fs.readFileSync(file(name), 'utf8')
function save(name, before, after) {
  const text = read(name)
  if (!text.includes(before)) throw new Error(`${name} does not hold ${before}`)
  fs.writeFileSync(file(name), text.replace(before, after))
}
const heading = `document.querySelector('h1').textContent`
const items = `[...document.querySelectorAll('#items > li')].map((li) => li.textContent)`
const notices = `[...document.querySelectorAll('#engine-repaint, #engine-failure')].map((e) => e.textContent).filter((t) => t !== '')`
const colour = `getComputedStyle(document.querySelector('h1')).color`
// How many times `dev` has said `text`: its output is the project's dev.log.
const said = (text) => read('dev.log').split(text).length - 1
async function until(condition, what) {
  for (let t = 0; !condition(); t += 10) {
    if (t > 30000) throw new Error(`timed out waiting for ${what}`)
    await sleep(10)
  }
}
// What the database holds, asked for by no page of the browser's.
async function itemsKept() {
  const page = await (await fetch(base + '/')).text()
  return [...page.matchAll(/<li id="item-[^>]*>([^<]*)/g)].map((match) => match[1])
}
// The engine's file as a page drawn now names it, and whether the server has
// that file there: bytes of the address's digest. The page's answer script
// states the same build, which its calls are held to.
async function engineNamed() {
  const page = await (await fetch(base + '/')).text()
  const build = /<script src=\/engine-([0-9a-f]{32})\.js>/.exec(page)?.[1]
  const response = await fetch(`${base}/engine-${build}.js`)
  const digest = crypto.createHash('sha256').update(Buffer.from(await response.arrayBuffer())).digest('hex')
  return { build, whole: digest.slice(0, 32) === build, stated: page.split(build).length - 1 > 1 }
}
async function typeName(text) {
  await js(`document.getElementById('name').focus()`)
  await cdp('Input.insertText', { text })
}

async function run() {
  await cdp('Page.navigate', { url: base + '/' })
  await shows('the page is open', `[${heading}, ${colour}, window.kissly?.ready]`, ['Items', 'rgb(1, 1, 1)', true])
  await typeName('Apples')
  await js(`document.querySelector('form button').click()`)
  await shows('an action added an item', items, ['Apples'])
  await typeName('half a na')
  await js('window.__mark = 1')
  const kept = `[document.getElementById('name').value, document.activeElement.id, window.__mark]`

  save('src/list_items.ts', '<h1>Items</h1>', '<h1>Things</h1>')
  const handlerMs = await shows('a handler saved: the open page says what it says now', heading, 'Things')
  check('... and keeps what was typed, the focus and what its code holds', await js(kept), ['half a na', 'name', 1])
  check('... and the action is not sent again', [await js(items), await itemsKept()], [['Apples'], ['Apples']])

  // Code below a line that was added stands elsewhere, and is the same.
  save('src/list_items.ts', '<h1>Things</h1>', '<h1>Things</h1>\n<p id="added">added</p>')
  await shows('a line added above the page\'s code: the page is drawn, not loaded anew', `document.getElementById('added')?.textContent`, 'added')
  check('... and says nothing', [await js(kept), await js(notices)], [['half a na', 'name', 1], []])
  const place = `src/list_items.ts:${read('src/list_items.ts').split('\n').findIndex((line) => line.includes('oninput=')) + 1}:`
  // The field's handler on an element the build never put it on.
  await js(`fetch('/').then((response) => response.text()).then((page) => {
    const id = /data-k-h-input="(\\d+)"/.exec(page)[1]
    document.body.insertAdjacentHTML('beforeend', '<b id="other" data-k-h-input="' + id + '"></b>')
    document.getElementById('other').dispatchEvent(new Event('input'))
    return 1
  })`)
  await shows('... and a report names the line as it is now', `kissly.debug.record.reports.some((r) => String(r.detail).includes('${place}'))`, true)

  save('assets/css/site.css', 'rgb(1, 1, 1)', 'rgb(2, 2, 2)')
  const sheetMs = await shows('a stylesheet saved: the open page is drawn with it', colour, 'rgb(2, 2, 2)')
  await shows('... and the old one is gone', `document.querySelectorAll('link[rel=stylesheet]').length`, 1)
  check('... and what was typed is kept', await js(kept), ['half a na', 'name', 1])
  console.log(`from the save to the screen: a handler ${handlerMs} ms, a stylesheet ${sheetMs} ms`)

  // The page's own code saved: another engine's file, and the same server.
  const engineBefore = await engineNamed()
  save('src/list_items.ts', 'oninput="name = this.value"', 'oninput="name = this.value.toUpperCase()"')
  await shows('the page\'s own code saved, and something typed: the page says it is out of date', `${notices}.some((text) => text.includes('out of date'))`, true)
  check('... and keeps what was typed', await js(kept), ['half a na', 'name', 1])
  const engineAfter = await engineNamed()
  check('... a page drawn now names another engine\'s file, which is there, and is of its build',
    [engineBefore, engineAfter].map(({ whole, stated }) => [whole, stated]), [[true, true], [true, true]])
  check('... the other one', engineBefore.build !== engineAfter.build, true)
  await js(`document.querySelector('form button').click()`)
  await sleep(200)
  check('... and an action of the old page is not run', await itemsKept(), ['Apples'])
  await js('location.reload()')
  await shows('... reloaded, it is another page', `[window.__mark === undefined, window.kissly?.ready]`, [true, true])
  await typeName('pears')
  check('... that runs the new code', await js(`document.getElementById('name').value`), 'PEARS')
  await js(`document.querySelector('form button').click()`)
  await shows('... and whose actions are taken', items, ['PEARS', 'Apples'])
  await js(`document.getElementById('name').value = ''; document.getElementById('name').dispatchEvent(new Event('input')); window.__mark = 2`)
  save('src/list_items.ts', 'this.value.toUpperCase()', 'this.value.toLowerCase()')
  await shows('with nothing typed, a page whose code is saved loads again', `[window.__mark === undefined, window.kissly?.ready]`, [true, true])
  await typeName('FIGS')
  check('... with the new code', await js(`document.getElementById('name').value`), 'figs')

  // A page that is the answer of a form the browser sent: the server gives
  // it no answer script and no version, so it asks nothing and is not asked
  // for again. (One that has them, of an action with a GET route too, says
  // that it `posted`: browser_test.js, AA, and sim_sidecar_changes.zig.)
  const asked = `performance.getEntriesByType('resource').filter((entry) => entry.name.includes('/engine-dev?')).length`
  await cdp('Page.navigate', { url: base + '/plain' })
  await shows('a page with a form of the browser\'s own', heading, 'Plain')
  await js(`document.getElementById('send').click()`)
  await shows('its answer is a page', heading, 'Sent')
  check('... that added one item', await itemsKept(), ['By a form', 'PEARS', 'Apples'])
  const rebuilt = said('\nrebuilt\n')
  save('src/plain_send.ts', '<h1>Sent</h1>', '<h1>Sent anew</h1>')
  await until(() => said('\nrebuilt\n') > rebuilt, 'dev to serve the save')
  check('a save: it is as it was, and the form was not sent twice',
    [await js(heading), await js(asked), await itemsKept()], ['Sent', 0, ['By a form', 'PEARS', 'Apples']])

  // A page that ends its handlers' process: loaded once for a save.
  const loads = `Number(sessionStorage.getItem('loads'))`
  await cdp('Page.addScriptToEvaluateOnNewDocument', { source: `sessionStorage.setItem('loads', Number(sessionStorage.getItem('loads') ?? 0) + 1)` })
  const death = '(globalThis as any).process.kill((globalThis as any).process.pid, "SIGKILL");\n  page.html(`<!DOCTYPE html><html><head><title>Plain'
  const rebuiltBefore = said('\nrebuilt\n')
  save('src/plain.ts', 'page.html(`<!DOCTYPE html><html><head><title>Plain', death)
  await until(() => said('\nrebuilt\n') > rebuiltBefore, 'dev to serve the save')
  await cdp('Page.navigate', { url: base + '/plain' })
  await shows('a page that ends its handlers\' process is the failure page', `document.body.hasAttribute('data-framework-failure')`, true)
  // The process is back three times over: another page is drawn by it.
  for (let i = 0; i < 3; i++) {
    let page = ''
    for (let t = 0; !page.includes('<h1>Things</h1>'); t += 50) {
      if (t > 30000) throw new Error('timed out waiting for a page of the handlers started again')
      page = await fetch(base + '/').then((response) => response.text(), () => '')
      await sleep(50)
    }
  }
  check('... and is not loaded again for the same handlers', await js(loads), 1)
  save('src/plain.ts', death, 'page.html(`<!DOCTYPE html><html><head><title>Plain')
  await shows('... but is for the save that mends them', heading, 'Plain')

  // Handlers that do not load: nothing can draw a page.
  const good = read('src/list_items.ts')
  const notStarted = 'your handlers did not start'
  const before = said(notStarted)
  fs.writeFileSync(file('src/list_items.ts'), good.replace('\n', ' throw new Error("broken on purpose")\n'))
  await until(() => said(notStarted) > before, 'dev to say that the handlers did not start')
  await cdp('Page.navigate', { url: base + '/' })
  await shows('a page opened while the handlers do not load is the failure page',
    `document.body.hasAttribute('data-framework-failure')`, true)
  fs.writeFileSync(file('src/list_items.ts'), good.replace('<h1>Things</h1>', '<h1>Mended</h1>'))
  await shows('... and the save that mends them loads it', heading, 'Mended')
}

// A save that compiles the server, and a stylesheet with it: the handlers
// of before answer for seconds, and the stylesheet they name must be there.
async function runCompiled() {
  const rebuilt = said('\nrebuilt\n')
  const plain = read('src/plain.ts')
  save('assets/css/site.css', 'rgb(2, 2, 2)', 'rgb(3, 3, 3)')
  fs.writeFileSync(file('src/plain_more.ts'), plain.replaceAll('.plain', '.plain_more').replaceAll('/plain', '/plain_more'))
  const seen = { 'rgb(2, 2, 2)': 0, 'rgb(3, 3, 3)': 0, none: 0 }
  while (said('\nrebuilt\n') === rebuilt || seen['rgb(3, 3, 3)'] === 0) {
    if (seen.none > 0 || seen['rgb(3, 3, 3)'] > 1000) break
    // Between the two servers there is no page, or the failure page.
    const page = await fetch(base + '/').then((response) => response.text(), () => '')
    const address = /href="(\/assets\/css\/site[^"]*)"/.exec(page)?.[1]
    const sheet = address === undefined ? null : await fetch(base + address).then((response) => response.text(), () => null)
    if (sheet !== null) seen[/rgb\([^)]*\)/.exec(sheet)?.[0] ?? 'none']++
    await sleep(50)
  }
  check('while the server is compiled, every page has the stylesheet it names', [seen.none, seen['rgb(2, 2, 2)'] > 5, seen['rgb(3, 3, 3)'] > 0], [0, true, true])
}

let failed = false
try { await (compiled === undefined ? run() : runCompiled()) } catch (error) {
  failed = true
  console.log(`FAIL  the run\n${error.stack}`)
} finally {
  await close()
}
const bad = results.filter((result) => !result.pass).length
console.log(`${results.length} checks: ${results.length - bad} passed, ${bad} failed`)
if (bad > 0 || failed) console.log(logs.slice(-20).join('\n'))
process.exit(bad > 0 || failed ? 1 : 0)
