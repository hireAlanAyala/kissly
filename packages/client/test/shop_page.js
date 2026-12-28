// The example shop's forms, in a real browser: headless Chromium
// (chromium.js) against `tiger-web dev` with its real sidecar.
//
//   node packages/client/test/shop_page.js <base url>
//
// What a person typed and the shop refuses: the page keeps it, and each
// message is beside its field (examples/ecommerce-ts/handlers/limits.ts).
// Taken, the messages are gone and the form is empty.
//
// Run by `zig build test-project` (src/project_tests_shop.zig). No
// browser: the run fails, naming where it looked.
import { launch } from './chromium.js'

if (process.argv.length !== 3) {
  console.error('usage: node packages/client/test/shop_page.js <base url>')
  process.exit(2)
}
const base = process.argv[2]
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
// `check`, once the page shows it or the time is up.
async function shows(name, expression, expected) {
  let actual
  for (let t = 0; t < 8000; t += 25) {
    try { actual = await js(expression) } catch {}
    if (JSON.stringify(actual) === JSON.stringify(expected)) break
    await sleep(25)
  }
  check(name, actual, expected)
}

async function open(path) {
  await cdp('Page.navigate', { url: base + path })
  await shows(`${path} is loaded`, `location.pathname + ' ' + document.readyState`, `${path} complete`)
}
async function type(id, text) {
  await js(`document.getElementById('${id}').select()`)
  if (text === '') await js(`document.execCommand('delete')`)
  else await cdp('Input.insertText', { text })
}
const press = (label) => js(`[...document.querySelectorAll('button')].find((b) => b.textContent === '${label}').click()`)
const message = `document.getElementById('message').textContent`
// Each field's value, and what is said in the element right after it.
const fields = (ids) => `${JSON.stringify(ids)}.map((id) => {
  const input = document.getElementById(id)
  return [input.value, input.nextElementSibling.textContent]
})`

async function home() {
  await open('/')
  const product = fields(['name', 'description', 'price', 'inventory'])
  const long = 'x'.repeat(101)
  await type('name', long)
  await type('description', 'Of brass')
  await type('price', 'ten')
  await press('Add product')
  await shows('each message is beside its field, and what was typed stays', product, [
    [long, 'A name is at most 100 characters.'],
    ['Of brass', ''],
    ['ten', 'A price is a whole number of cents.'],
    ['', 'Stock is a whole number, 0 or more.'],
  ])
  await type('name', 'Lamp')
  await type('price', '1250')
  await press('Add product')
  await shows('a field put right has no message; one that is not keeps its own', product, [
    ['Lamp', ''], ['Of brass', ''], ['1250', ''], ['', 'Stock is a whole number, 0 or more.'],
  ])
  await type('inventory', '3')
  await press('Add product')
  await shows('taken: it is said', message, 'Product added.')
  check('and no message is left, and the form is empty', await js(product), [['', ''], ['', ''], ['', ''], ['', '']])
  await shows('and the product is on the page, which is live',
    `[...document.querySelectorAll('[id^=product-]')].map((card) => card.textContent.replace(/[0-9a-f]{32}$/, ''))`,
    ['Lamp \u2014 $12.50 \u2014 inv: 3 \u2014 v1'])

  // Over what the server takes in one request (.tigerweb's body_max), no
  // handler sees it: the server's notice says so.
  const endless = 'y'.repeat(9000)
  await type('name', 'Desk')
  await type('description', endless)
  await press('Add product')
  await shows('a text too long to send: the notice says so, and the limit',
    `document.getElementById('kissly-failure').textContent`,
    'What was sent is too large Nothing was changed. At most 8,192 bytes can be sent at once.')
  check('and what was typed stays', await js(product), [['Desk', ''], [endless, ''], ['', ''], ['', '']])

  const collection = fields(['collection-name'])
  await press('Add collection')
  await shows('a collection with no name: said beside it', collection, [['', 'Give it a name.']])
  await type('collection-name', 'Lights')
  await press('Add collection')
  await shows('and taken', message, 'Collection added.')
  check('with no message left', await js(collection), [['', '']])
}

async function login() {
  await open('/login')
  const typed = fields(['email', 'code'])
  await type('code', '12')
  await press('Sign in')
  await shows('both fields are told at once', typed, [
    ['', 'Give your email address.'], ['12', 'A code is six digits.'],
  ])
  await type('email', 'a@example.com')
  await press('Send me a code')
  await shows('a code is sent', message, 'Code sent')
  check('the email stays, for the code, and has no message', (await js(typed))[0], ['a@example.com', ''])
}

try {
  await home()
  await login()
  // The page does not catch the call that was too long to send: the
  // browser says so, once.
  const left = (line) => line.includes('NotConfirmed: action.create_product: it was not done; nothing was changed')
  check('the console says that call was not done, once', logs.filter(left).length, 1)
  check('and nothing else', logs.filter((line) => /error|EXCEPTION|violat|kissly/i.test(line) && !left(line)), [])
} catch (error) {
  results.push({ name: 'the run', pass: false })
  console.log(`FAIL  the run stopped: ${error.stack ?? error}`)
}
await close()
const failed = results.filter((r) => !r.pass)
console.log(`${results.length} checks: ${results.length - failed.length} passed, ${failed.length} failed`)
process.exit(failed.length === 0 && results.length > 0 ? 0 : 1)
