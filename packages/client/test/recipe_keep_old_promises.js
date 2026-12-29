// The recipe "Keep old promises", in a real browser: headless Chromium
// (chromium.js) against `kissly dev` with its real sidecar.
//
//   node packages/client/test/recipe_keep_old_promises.js <base url> <day> <ann's booking>
//
// Two pages were promised something: the cabin's, booked from here, and
// Ann's booking, made before the terms changed. The form sends the terms
// it showed, and the button on Ann's page pays what stands beside it.
//
// Run by `zig build test-project`
// (src/project_tests_recipe_keep_old_promises.zig). No browser: the run
// fails, naming where it looked.
import { launch } from './chromium.js'

const [base, day, ann] = process.argv.slice(2)
if (process.argv.length !== 5) {
  console.error('usage: node packages/client/test/recipe_keep_old_promises.js <base url> <day> <booking>')
  process.exit(2)
}
const { browser, cdp, js, logs, close } = await launch()
console.log(`browser: ${browser}`)

const results = []
// Once the page shows it, or the time is up.
async function shows(name, expression, expected) {
  let actual
  for (let t = 0; t < 12000; t += 25) {
    try { actual = await js(expression) } catch {}
    if (actual === expected) break
    await new Promise((resolve) => setTimeout(resolve, 25))
  }
  const pass = actual === expected
  results.push(pass)
  const said = `\n      expected ${JSON.stringify(expected)}\n      actual   ${JSON.stringify(actual)}`
  console.log(`${pass ? 'pass' : 'FAIL'}  ${name}${pass ? '' : said}`)
}

const booking = `document.getElementById('booking').innerText.trim()`
const loaded = (path) => shows(`${path} is loaded`,
  `location.pathname + ' ' + document.readyState`, `${path} complete`)

try {
  await cdp('Page.navigate', { url: base + '/' })
  await loaded('/')
  await shows('the page promises the new terms', `document.getElementById('promise').innerText`,
    'Cancel in the last 72 hours and you get $0.00 back.')
  await js(`{
    const input = document.querySelector('input')
    input.value = ${JSON.stringify(day)}
    input.dispatchEvent(new Event('input', { bubbles: true }))
    document.querySelector('form button').click()
  }`)
  await shows('it is booked', `document.getElementById('answer').innerText`, 'Your booking')
  await js(`document.querySelector('#answer a').click()`)
  await shows('the booking says what the page promised', booking,
    'Cancel in the last 72 hours and you get $0.00 back. Cancel')

  await cdp('Page.navigate', { url: `${base}/bookings/${ann}` })
  await loaded(`/bookings/${ann}`)
  await shows("Ann's booking says what she was promised", booking,
    'Cancel in the last 24 hours and you get $40.00 back. Cancel')
  await js(`document.querySelector('#booking button').click()`)
  await shows('she cancels late, and gets half', booking, 'Cancelled. You get $40.00 back.')
  await shows('nothing in the console', JSON.stringify(JSON.stringify(logs)), '[]')
} catch (error) {
  results.push(false)
  console.log(`FAIL  the run stopped: ${error.stack ?? error}`)
}
await close()
const failed = results.filter((pass) => !pass).length
console.log(`${results.length} checks: ${results.length - failed} passed, ${failed} failed`)
process.exit(failed === 0 && results.length > 0 ? 0 : 1)
