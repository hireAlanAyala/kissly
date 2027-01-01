// The recipe "One source of truth", in a real browser: headless
// Chromium (chromium.js) against `kissly dev` with its real sidecar.
//
//   node packages/client/test/recipe_one_source_of_truth.js saves|fails <base url>
//
// The app of site/docs/recipes/one-source-of-truth.md as it is
// (examples/recipes/one-source-of-truth): the board as the server draws
// it, a card shown in its new list before the answer, a move the server
// refuses and draws back, and a move with no answer. After each, a page
// loaded anew says what was saved. `fails` goes on from there, with a
// `move_task` that throws after its write.
//
// Run by `zig build test-project`
// (src/project_tests_recipe_one_source_of_truth.zig). No browser: the run
// fails, naming where it looked.
import { launch } from './chromium.js'

const [run, base] = process.argv.slice(2)
if (process.argv.length !== 4 || !['saves', 'fails'].includes(run)) {
  console.error('usage: node packages/client/test/recipe_one_source_of_truth.js saves|fails <base url>')
  process.exit(2)
}
const { browser, cdp, js, logs, newPage, close } = await launch()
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

const board = `['todo', 'doing', 'done'].map((col) =>
  [...document.querySelectorAll('#' + col + ' li')].map((li) => li.innerText).join(' '))`
const message = `document.getElementById('message').innerText`
const add = (name) => `{
  const input = document.querySelector('input')
  input.value = ${JSON.stringify(name)}
  input.dispatchEvent(new Event('input', { bubbles: true }))
  document.querySelector('form button').click()
}`
// What a hand does: take the card, let it go over the list. The board is
// read in the same turn, before any answer can have come.
const drag = (name, col) => `(() => {
  const card = [...document.querySelectorAll('li')].find((li) => li.innerText === ${JSON.stringify(name)})
  card.dispatchEvent(new DragEvent('dragstart', { bubbles: true }))
  document.getElementById(${JSON.stringify(col)}).dispatchEvent(new DragEvent('drop', { bubbles: true, cancelable: true }))
  return ${board}
})()`
// The requests this page has open, so that "saved" is not said too soon.
const settled = () => sleep(300)

async function open(page) {
  await page.cdp('Page.navigate', { url: base + '/board' })
  await shows('/board is loaded', `location.pathname + ' ' + document.readyState`, '/board complete', page.js)
}

// What a page loaded anew shows is what the database has. The page does
// not change once loaded, and a save may land after it was (a slow disk,
// a busy machine: `settled` is a pause, not a promise). So it is loaded
// again until it shows the saves, for as long as `shows` would wait.
async function saved(name, expected) {
  const other = await newPage()
  await open(other)
  const same = (actual) => JSON.stringify(actual) === JSON.stringify(expected)
  const loaded = `location.pathname + ' ' + document.readyState`
  let actual
  for (let t = 0; t < 12000; t += 300) {
    try { actual = await other.js(board) } catch {}
    if (same(actual)) break
    await sleep(300)
    await other.cdp('Page.navigate', { url: base + '/board' })
    for (let w = 0; w < 3000; w += 25) {
      let state
      try { state = await other.js(loaded) } catch {}
      if (state === '/board complete') break
      await sleep(25)
    }
  }
  check(name, actual, expected)
}

// The server says that nothing was changed, and the call rejects: only
// the page's own code puts the card back, in its place.
async function moveFails() {
  const before = ['Salt', 'Bread Milk Jam', '']
  await open({ cdp, js })
  await shows('the board as it was left', board, before)
  check('Milk is shown in its new list at once', await js(drag('Milk', 'done')),
    ['Salt', 'Bread Jam', 'Milk'])
  await shows('the server says nothing was changed',
    `document.getElementById('engine-failure')?.getAttribute('data-framework-failure')`, 'failed')
  await shows('the card is back, between the two it was between', board, before)
  check('the page does not say that no answer came', await js(message), '')
  await saved('which is what the database has', before)

  // The card after it goes too, before either answer: the first back finds
  // its neighbour gone from the list.
  check('Milk and then Jam are shown in the new list', await js(`${drag('Milk', 'done')}, ${drag('Jam', 'done')}`),
    ['Salt', 'Bread', 'Milk Jam'])
  await shows('both are back, in their places', board, before)
}

async function saves() {
  await open({ cdp, js })
  await shows('an empty board', board, ['', '', ''])
  await js('window.not_reloaded = true')
  let todo = ''
  for (const name of ['Tea', 'Milk', 'Bread', 'Jam', 'Salt']) {
    todo = `${todo} ${name}`.trim()
    await js(add(name))
    await shows(`${name} is drawn by the server`, board, [todo, '', ''])
  }

  check('a dragged card is in its new list at once', await js(drag('Tea', 'done')),
    ['Milk Bread Jam Salt', '', 'Tea'])
  await settled()
  check('and stays there', await js(board), ['Milk Bread Jam Salt', '', 'Tea'])
  await saved('and is saved', ['Milk Bread Jam Salt', '', 'Tea'])

  const button = `(() => {
    const one = document.querySelector('form + button')
    return [one.innerText, one.disabled]
  })()`
  check('the first press disables the button, and it says why', await js(`(() => {
    document.querySelector('form + button').click()
    return new Promise((resolve) => queueMicrotask(() => resolve(${button})))
  })()`), ['Clearing…', true])
  await shows('Clear done: the server draws the board', board, ['Milk Bread Jam Salt', '', ''])
  await shows('and the button can be pressed again', button, ['Clear done', false])
  await saved('and it is saved', ['Milk Bread Jam Salt', '', ''])

  let doing = ''
  for (const name of ['Bread', 'Milk', 'Jam']) {
    doing = `${doing} ${name}`.trim()
    await js(drag(name, 'doing'))
    await settled()
  }
  check('three in Doing, in the order they came', await js(board), ['Salt', doing, ''])
  await saved('saved in that order', ['Salt', doing, ''])

  check('a fourth is shown there at once', await js(drag('Salt', 'doing')), ['', `${doing} Salt`, ''])
  await shows('the server says no: it says why', message, 'Doing holds three tasks.')
  check('and the card is back', await js(board), ['Salt', doing, ''])
  await saved('and was never saved', ['Salt', doing, ''])

  await cdp('Network.enable')
  const network = (offline) => cdp('Network.emulateNetworkConditions',
    { offline, latency: 0, downloadThroughput: -1, uploadThroughput: -1 })
  await network(true)
  await js(drag('Salt', 'done'))
  await shows('no answer: the page says so', message, 'No answer came. Reload to see where it is.')
  check('and does not guess where the card is', await js(board), ['', doing, 'Salt'])
  await network(false)
  await saved('here it was not saved', ['Salt', doing, ''])

  check('the page was not loaded again', await js('window.not_reloaded === true'), true)
  // Chromium's own line of the connection that was cut.
  check('nothing else in the console',
    logs.filter((line) => !JSON.stringify(line).includes('ERR_INTERNET_DISCONNECTED')), [])
}

try {
  if (run === 'saves') await saves()
  else await moveFails()
} catch (error) {
  results.push({ name: 'the run', pass: false })
  console.log(`FAIL  the run stopped: ${error.stack ?? error}`)
}
await close()
const failed = results.filter((r) => !r.pass)
console.log(`${results.length} checks: ${results.length - failed.length} passed, ${failed.length} failed`)
process.exit(failed.length === 0 && results.length > 0 ? 0 : 1)
