// The page process alone, with no server: this test is its network and
// its clock, as `check` is (src/check_pages.zig). Run by `zig build
// test-client`.
import { spawn } from 'node:child_process'
import assert from 'node:assert/strict'
import path from 'node:path'
import readline from 'node:readline'
import { fileURLToPath } from 'node:url'

const here = path.dirname(fileURLToPath(import.meta.url))
const child = spawn(process.execPath, [path.join(here, '../src/pages.mjs')], {
  stdio: ['pipe', 'pipe', 'inherit'],
})
const answers = readline.createInterface({ input: child.stdout })[Symbol.asyncIterator]()

async function ask(command) {
  child.stdin.write(JSON.stringify(command) + '\n')
  const { value, done } = await answers.next()
  assert.equal(done, false, 'the page process ended')
  const answer = JSON.parse(value)
  assert.equal(answer.failed, undefined, answer.failed)
  return answer
}

const base64 = (text) => Buffer.from(text).toString('base64')
const policy = "Content-Security-Policy: script-src 'self'; object-src 'none'; base-uri 'none'\r\n"
const response = (html, more = '') =>
  base64(`HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\n${more}\r\n${html}`)
const open = (person, html, more) =>
  ask({ do: 'open', person, url: '/', response: response(html, more), now_ms: 1000 })
const look = async (person) => (await ask({ do: 'look', person })).result.html
const click = (person, text, within = null) => ask({ do: 'click', person, text, in: within })
const type = (person, text, control, within = null) =>
  ask({ do: 'type', person, text, control, in: within })
const answer = (id, text, end = true) => ask({ do: 'answer', id, bytes: base64(text), end })

let tests = 0
async function test(name, run) {
  await ask({ do: 'reset', now_ms: 1000 })
  try { await run() } catch (error) {
    console.error(`pages_test: failed: ${name}`)
    throw error
  }
  tests++
}

await test('a script of the page runs, and a press calls its handler', async () => {
  const opened = await open('ann', `<p id=said>no</p><button id=b>Press</button>
    <script>document.getElementById('b').onclick = () => { said.textContent = 'yes' }</script>`)
  assert.deepEqual(opened.requests, [])
  assert.deepEqual(opened.errors, [])
  const pressed = await click('ann', 'Press')
  assert.equal(pressed.result.why, null)
  assert.match(await look('ann'), /<p id="said">yes<\/p>/)
})

await test('a name that matches none, and one that matches two', async () => {
  await open('ann', `<div id=a><button>Go</button></div><div id=b><button>Go</button></div>
    <button hidden>Secret</button><button disabled>Off</button>`)
  const none = (await click('ann', 'Stop')).result
  assert.equal(none.why, 'none')
  assert.deepEqual(none.named, ['Go', 'Off'])
  const several = (await click('ann', 'Go')).result
  assert.equal(several.why, 'several')
  assert.deepEqual(several.named, ['<button> in #a', '<button> in #b'])
  assert.equal((await click('ann', 'Go', 'b')).result.why, null)
  assert.equal((await click('ann', 'Go', 'c')).result.why, 'no_id')
  assert.equal((await click('ann', 'Secret')).result.why, 'none')
  assert.equal((await click('ann', 'Off')).result.disabled, true)
})

// Four rooms with a button "free": a screen reader is told which by the
// `aria-label`, and so is a step. The text a person sees still names one.
await test('a press by the `aria-label` a screen reader says, or by the text', async () => {
  const row = (room, hour) => `<td><button aria-label="${room} at ${hour}:00,
    free" onclick="said.textContent += '${room} ${hour} '">free</button></td>`
  await open('ann', `<p id=said></p><table><tr>${row('Red', 18)}${row('Blue', 18)}</tr></table>
    <button aria-label="Close" onclick="said.textContent += 'closed '">x</button>
    <a href="#" aria-label="" title="By title" onclick="said.textContent += 'title '"></a>
    <button title="Not its name" onclick="said.textContent += 'text '">By text</button>
    <input type=submit value=Go aria-label="Go to the day">
    <div id=c><button>Save</button><button aria-label="Save">s</button></div>`)
  const said = async () => /<p id="said">(.*?) ?<\/p>/.exec(await look('ann'))[1]
  for (const name of ['Blue at 18:00, free', 'Close', 'x', 'By title', 'By text']) {
    assert.equal((await click('ann', name)).result.why, null, name)
  }
  assert.equal(await said(), 'Blue 18 closed closed title text')
  for (const name of ['Go', 'Go to the day']) {
    assert.equal((await click('ann', name)).result.why, null, name)
  }
  // Named by both, and pressed by neither: the first is never taken.
  const free = (await click('ann', 'free')).result
  assert.equal(free.why, 'several')
  assert.equal(free.count, 2)
  assert.equal(free.called, true)
  assert.deepEqual(free.named, ['<button>, under no id, called Red at 18:00, free',
    '<button>, under no id, called Blue at 18:00, free'])
  // One has the name on it, and the other is called it.
  const save = (await click('ann', 'Save')).result
  assert.equal(save.why, 'several')
  assert.equal(save.called, false)
  assert.deepEqual(save.named, ['<button> in #c', '<button> in #c'])
  // Not by a part of a name, nor by a `title` beside a name.
  for (const name of ['Blue', 'Not its name']) {
    assert.equal((await click('ann', name)).result.why, 'none', name)
  }
  assert.deepEqual((await click('ann', 'Blue')).result.named, ['Red at 18:00, free',
    'Blue at 18:00, free', 'Close', 'By title', 'By text', 'Go to the day', 'Save'])
  assert.equal(await said(), 'Blue 18 closed closed title text')
})

await test('typing replaces the value and tells the page', async () => {
  await open('ann', `<label for=n>Name</label><input id=n value=old><p id=said></p>
    <select aria-label="Size"><option value=s>Small</option><option value=l>Large</option></select>
    <script>n.oninput = () => { said.textContent = n.value }</script>`)
  const typed = (await type('ann', 'Lamp', 'Name')).result
  assert.equal(typed.why, null)
  assert.equal(typed.kept, 'Lamp')
  assert.match(await look('ann'), /<p id="said">Lamp<\/p>/)
  assert.equal((await type('ann', 'Large', 'Size')).result.kept, 'l')
  assert.equal((await type('ann', 'Huge', 'Size')).result.why, 'no_option')
  assert.equal((await type('ann', 'x', 'Colour')).result.why, 'none')
})

await test('a fetch is told, and answered by the test; a cookie never reaches the script', async () => {
  const opened = await open('ann', `<p id=said></p><script>
    fetch('/things', { method: 'POST', body: '{"a":1}', headers: { 'Engine-Request': '1 1' } })
      .then((r) => r.text()).then((text) => { said.textContent = text + document.cookie })
  </script>`)
  assert.equal(opened.requests.length, 1)
  const request = opened.requests[0]
  assert.deepEqual([request.kind, request.method, request.url], ['call', 'POST', '/things'])
  assert.equal(Buffer.from(request.body, 'base64').toString(), '{"a":1}')
  await answer(request.id, 'HTTP/1.1 200 OK\r\nSet-Cookie: visit_id=x\r\nContent-Length: 2\r\n\r\nhi')
  assert.match(await look('ann'), /<p id="said">hi<\/p>/)
})

await test('a stream comes in pieces, and ends as a failed read', async () => {
  const opened = await open('ann', `<p id=said></p><script>
    fetch('/', { headers: { 'Engine-Request': '1 0', 'Engine-Stream': '1' } }).then(async (r) => {
      const reader = r.body.pipeThrough(new TextDecoderStream()).getReader()
      try { for (;;) { const { value, done } = await reader.read(); if (done) break; said.textContent += value } }
      catch { said.textContent += '!' }
    })
  </script>`)
  const request = opened.requests[0]
  assert.equal(request.kind, 'stream')
  await answer(request.id, 'HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n3\r\nab', false)
  assert.match(await look('ann'), /<p id="said">ab<\/p>/)
  await answer(request.id, 'c\r\n1\r\nd\r\n', false)
  assert.match(await look('ann'), /<p id="said">abcd<\/p>/)
  await answer(request.id, '', true)
  assert.match(await look('ann'), /<p id="said">abcd!<\/p>/)
})

await test('a timer fires when the time is moved to it, and not before', async () => {
  const opened = await open('ann', `<p id=said>0</p><script>
    setTimeout(() => { said.textContent = '1' }, 2000)
    setTimeout(() => { said.textContent += 'now' }, 0)
  </script>`)
  assert.equal(opened.timer_ms, 3000)
  assert.match(await look('ann'), /<p id="said">0now<\/p>/)
  assert.equal((await ask({ do: 'time', now_ms: 2999 })).timer_ms, 3000)
  assert.match(await look('ann'), /<p id="said">0now<\/p>/)
  assert.equal((await ask({ do: 'time', now_ms: 3000 })).timer_ms, null)
  assert.match(await look('ann'), /<p id="said">1<\/p>/)
})

await test('an open page is before its person, not in a hidden tab', async () => {
  await open('ann', `<p id=said></p><script>
    said.textContent = document.hidden + ' ' + document.visibilityState
  </script>`)
  assert.match(await look('ann'), /<p id="said">false visible<\/p>/)
})

await test('a link and a script that sends the person on are navigations', async () => {
  await open('ann', '<a href="/next?a=1">Next</a><button onclick="location.href = \'/far\'">Far</button>')
  assert.deepEqual((await click('ann', 'Next')).leaves, [{ person: 'ann', url: '/next?a=1' }])
  await open('ann', '<button id=b>Far</button><script>b.onclick = () => { location.href = "/far" }</script>')
  assert.deepEqual((await click('ann', 'Far')).leaves, [{ person: 'ann', url: '/far' }])
})

await test('what the page of check does not have is said, never passed over', async () => {
  const opened = await open('ann', `<button id=b>Save</button><script>
    b.onclick = () => { localStorage.setItem('a', '1') }
  </script>`)
  assert.deepEqual(opened.lacks, [])
  const pressed = await click('ann', 'Save')
  assert.equal(pressed.lacks.length, 1)
  assert.equal(pressed.lacks[0].person, 'ann')
  assert.match(pressed.lacks[0].name, /localStorage/)
  const form = await open('bob', '<form method=post action="/x"><button>Send</button></form>')
  assert.deepEqual(form.lacks, [])
  const sent = await click('bob', 'Send')
  assert.equal(sent.lacks.length, 1)
  assert.match(sent.lacks[0].name, /a form the browser sends itself by POST/)
  // By GET it is a navigation, which `check` makes.
  await open('eve', '<form action="/find"><input name=q value="a b"><button>Find</button></form>')
  const found = await click('eve', 'Find')
  assert.deepEqual(found.lacks, [])
  assert.deepEqual(found.leaves, [{ person: 'eve', url: '/find?q=a+b' }])
})

await test('what a script throws is told', async () => {
  const opened = await open('ann', '<button id=b>Break</button><script>b.onclick = () => { nothing.here() }</script>')
  assert.deepEqual(opened.errors, [])
  const pressed = await click('ann', 'Break')
  assert.equal(pressed.errors.length, 1)
  assert.match(pressed.errors[0].text, /nothing is not defined/)
})

await test('the policy of the response is the page\'s: no script in the markup, no text as code', async () => {
  const opened = await open('ann', `<p id=said>no</p><button onclick="said.textContent = 'yes'">Press</button>
    <script>said.textContent = 'script'</script>
    <script type="kissly">sig a = 1</script>`, policy)
  assert.equal(opened.reports.length, 2)
  assert.match(opened.reports[0].text, /the browser refuses the attribute `onclick` of a <button>/)
  assert.match(opened.reports[1].text, /the browser refuses a <script> with its code in the page/)
  assert.equal((await click('ann', 'Press')).result.why, null)
  // Two reports: a script of another type is no script to a browser,
  // and is left for the engine to read.
  assert.match(await look('ann'), /<p id="said">no<\/p>/)

  // The same markup with no policy runs, as in a browser.
  await open('bob', `<p id=said>no</p><button onclick="said.textContent = 'yes'">Press</button>`)
  await click('bob', 'Press')
  assert.match(await look('bob'), /<p id="said">yes<\/p>/)
})

await test('a handler put in the page later is refused too, and eval', async () => {
  const opened = await open('ann', '<div id=box></div><p id=said>no</p><script src="/own.js"></script>', policy)
  assert.equal(opened.requests[0].kind, 'script')
  const own = `
    box.innerHTML = '<button onclick="said.textContent = 1">Late</button>'
    try { eval('said.textContent = 2') } catch (error) { said.textContent = error.name }
    try { new Function('return 1')() } catch { said.textContent += '!' }
  `
  const loaded = await answer(opened.requests[0].id,
    `HTTP/1.1 200 OK\r\nContent-Length: ${own.length}\r\n\r\n${own}`)
  assert.deepEqual(loaded.errors, [])
  assert.equal(loaded.reports.length, 1)
  await click('ann', 'Late')
  assert.match(await look('ann'), /<p id="said">EvalError!<\/p>/)
})

await test('two people have two pages, and the same commands give the same answers', async () => {
  const html = '<p id=said></p><script>said.textContent = Math.random() + " " + crypto.randomUUID()</script>'
  await open('ann', html)
  await open('bob', html)
  const ann = await look('ann')
  const bob = await look('bob')
  assert.notEqual(ann, bob)
  await ask({ do: 'reset', now_ms: 1000 })
  await open('ann', html)
  assert.equal(await look('ann'), ann)
})

await test('a file a page sends is refused in words', async () => {
  // The engine's `pack` asks the server where a file may go.
  await open('fay', `<button id=b>Send</button><script>
    b.onclick = () => { fetch('/engine-pack', { method: 'POST', body: '{}' }).catch(() => {}) }
  </script>`)
  const packed = await click('fay', 'Send')
  assert.deepEqual(packed.requests, [])
  assert.equal(packed.lacks.length, 1)
  assert.match(packed.lacks[0].name, /a file a page sends \(`pack\(\.\.\.\)`\)/)
})

await test('a link or a script to the page\'s own address loads the page again', async () => {
  const own = '<a href="/">Refresh</a><a href="#totals">Totals</a><button id=b>Again</button>' +
    '<script>b.onclick = () => { location.href = "/" }</script>'
  await open('ann', own)
  assert.deepEqual((await click('ann', 'Refresh')).leaves, [{ person: 'ann', url: '/' }])
  await open('ann', own)
  assert.deepEqual((await click('ann', 'Again')).leaves, [{ person: 'ann', url: '/' }])
  // To a place in the open page, no page is asked for.
  await open('ann', own)
  assert.deepEqual((await click('ann', 'Totals')).leaves, [])
})

await test('`form.submit()` sends the form: a GET is followed, a POST is said', async () => {
  const form = (method) => `<form action="/find" method="${method}">
    <select name=q aria-label="Which" onchange="this.form.submit()"><option>a<option>b</select></form>`
  await open('ann', form('get'))
  const followed = await type('ann', 'b', 'Which')
  assert.deepEqual(followed.lacks, [])
  assert.deepEqual(followed.leaves, [{ person: 'ann', url: '/find?q=b' }])
  await open('ann', form('post'))
  const said = await type('ann', 'b', 'Which')
  assert.deepEqual(said.leaves, [])
  assert.equal(said.lacks.length, 1)
  assert.match(said.lacks[0].name, /a form the browser sends itself by POST/)
})

await test('a module script does not run here, and is said', async () => {
  const opened = await open('ann', '<p>Chart</p><script type="module" src="/chart.js"></script>')
  assert.deepEqual(opened.requests, [])
  assert.equal(opened.lacks.length, 1)
  assert.match(opened.lacks[0].name, /a <script type="module">: its code does not run here/)
})

await test('what the element\'s own style hides is not seen, and not pressed', async () => {
  await open('ann', `<p style="display: none">Saved</p><p id=late>Late</p><p>Here</p>
    <div style="visibility: hidden"><button>Gone</button></div><button id=b>Hide</button>
    <script>b.onclick = () => { late.style.display = 'none' }</script>`)
  const before = await look('ann')
  assert.doesNotMatch(before, /Saved/)
  assert.doesNotMatch(before, /Gone/)
  assert.match(before, /Late/)
  assert.equal((await click('ann', 'Gone')).result.why, 'none')
  await click('ann', 'Hide')
  const after = await look('ann')
  assert.doesNotMatch(after, /Late/)
  assert.match(after, /Here/)
})

await test('a page that merely has what is lacking is tested; using it is said', async () => {
  const html = `<a href="/terms" target="_blank">Terms</a><a href="/x.csv" download>Export</a>
    <label for=f>Photo</label><input type=file id=f><p id=said></p><button id=b>Draw</button>
    <button id=c>Log</button><script>
    b.onclick = () => { said.textContent = crypto.getRandomValues(new Uint32Array(2)).length }
    c.onclick = () => { console.error('the list is long'); said.textContent = 'logged' }
  </script>`
  const opened = await open('ann', html)
  assert.deepEqual(opened.lacks, [])
  // Random numbers wider than a byte.
  const drawn = await click('ann', 'Draw')
  assert.deepEqual(drawn.errors, [])
  assert.match(await look('ann'), /<p id="said">2<\/p>/)
  // A line the page writes is a line, and no throw.
  const logged = await click('ann', 'Log')
  assert.deepEqual(logged.errors, [])
  assert.deepEqual(logged.reports, [{ person: 'ann', text: 'console.error: the list is long' }])
  // Pressed, each is said, and the page is not left.
  const terms = await click('ann', 'Terms')
  assert.deepEqual(terms.leaves, [])
  assert.match(terms.lacks[0].name, /a link that opens another window/)
  await open('ann', html)
  const exported = await click('ann', 'Export')
  assert.deepEqual(exported.leaves, [])
  assert.match(exported.lacks[0].name, /a link that downloads a file/)
  await open('ann', html)
  const photo = await click('ann', 'Photo')
  assert.match(photo.lacks[0].name, /a file to choose: pressed/)
})

await test('a box the person must answer is said in plain words', async () => {
  await open('ann', '<button id=b>Delete</button><script>b.onclick = () => { if (confirm("Sure?")) fetch("/x") }</script>')
  const pressed = await click('ann', 'Delete')
  assert.deepEqual(pressed.requests, [])
  assert.equal(pressed.lacks.length, 1)
  assert.match(pressed.lacks[0].name, /`confirm\(\)`: a box the person must answer, and no step of a test answers one/)
  assert.match(pressed.lacks[0].name, /test what it sends with a request step/)
})

await test('a field takes no more than its `maxlength`; other words of a failure', async () => {
  await open('ann', `<input aria-label="Code" maxlength=3><a href="mailto:a@b.example">Write</a>
    <button id=b>Send</button><script>
    b.onclick = () => { fetch('/find', { method: 'POST', body: new URLSearchParams({ q: 'a b' }) }) }
  </script>`)
  const long = (await type('ann', 'abcdef', 'Code')).result
  assert.deepEqual([long.why, long.count], ['too_long', 3])
  assert.equal((await type('ann', 'abc', 'Code')).result.kept, 'abc')
  const sent = await click('ann', 'Send')
  assert.deepEqual(sent.lacks, [])
  assert.equal(Buffer.from(sent.requests[0].body, 'base64').toString(), 'q=a+b')
  const mail = await click('ann', 'Write')
  assert.match(mail.lacks[0].name, /a link that leaves the site \(mailto:\)/)
})


// ---- the elements a selector matches (`shows #booking "Cancelled"`) ----

const foundSizeMax = 4 * 1024 * 1024
const find = async (person, lines, more = {}) => (await ask({
  do: 'find', person, selectors: lines.map((line) => line[0]), texts: lines.map((line) => line[1] ?? null),
  foundSizeMax, ...more,
})).result.found
const markup = `<title>Booking</title><div id=booking>Status: <b>Open</b><i hidden> late</i></div>
  <button id=pay class="primary big">Pay</button><button disabled>Cancel</button><button>Back</button>
  <ul id=rooms><li>Red<li hidden>Blue<li style="display: none">Grey<li>Green</ul>
  <input id=email name=email aria-invalid=true value=a><input id=agree type=checkbox>
  <select id=colour><option>One<option selected>Two</select>
  <details><summary>More</summary><p id=more>inside</p></details><dialog><p id=asked>sure?</p></dialog>
  <template><p id=later>x</p></template><script type="text/plain" id=code>y</script>
  <a href="/bookings/7/receipt">Receipt</a>`

await test('a selector matches what a person sees of an open page, as it stands now', async () => {
  await open('ann', markup + `<script>
    document.getElementById('pay').onclick = () => {
      document.getElementById('pay').disabled = true
      document.getElementById('booking').firstChild.data = 'Status: paid '
      document.getElementById('rooms').appendChild(document.createElement('li')).textContent = 'New'
    }</script>`)
  const before = await find('ann', [['#pay:disabled'], ['#rooms li'], ['#booking', 'Status'],
    ['a[href="/bookings/7/receipt"]'], ['#email[aria-invalid="true"]'], ['#agree:checked']])
  assert.deepEqual(before.map((found) => found.count), [0, 2, 1, 1, 1, 0])
  // Asked for its text: each match as markup, without what is hidden in it.
  assert.deepEqual(before[2].markup, ['<div id="booking">Status: <b>Open</b></div>'])
  assert.deepEqual(before[1].markup, [])
  assert.equal(before[1].hidden, 2)
  await click('ann', 'Pay')
  const after = await find('ann', [['#pay:disabled', 'Pay'], ['#rooms li', 'x'], ['#booking', 'x']])
  assert.deepEqual(after.map((found) => found.count), [1, 3, 1])
  assert.deepEqual(after[1].markup, ['<li>Red</li>', '<li>Green</li>', '<li>New</li>'])
  assert.match(after[2].markup[0], /Status: paid/)
  // A field holds what was typed, and a box what was ticked: the state is
  // CSS's, the attribute is the markup's.
  await type('ann', 'b@c.d', 'email')
  const typed = await find('ann', [['#email', 'x'], ['#email[value="a"]'], ['#email[value="b@c.d"]']])
  assert.deepEqual(typed[0].markup, ['<input id="email" name="email" aria-invalid="true" value="b@c.d">'])
  assert.deepEqual(typed.map((found) => found.count), [1, 1, 0])
})

// What each of `lines` finds in `markup`: the same on a page a person has
// open and in an answer nobody has open, as one rule says what matches.
const lines = [['#rooms li:nth-child(2)'], ['#rooms li[style]'], ['#booking i'], ['#more'],
  ['#asked'], ['#later'], ['#code'], ['title'], ['#colour option'], ['summary'], ['html'],
  ['head'], ['body'], ['meta[name="robots"]'], ['#rooms li'], ['template'], ['template p']]
const linesCount = [0, 0, 0, 0, 0, 0, 0, 1, 2, 1, 1, 1, 1, 1, 2, 0, 0]
const linesHidden = [1, 1, 1, 1, 1, 0, 1, 0, 0, 0, 0, 0, 0, 0, 2, 1, 0]

await test('what a page hides matches nothing; its head and the choices of a list do', async () => {
  await open('ann', '<meta name=robots content=none>' + markup)
  const found = await find('ann', lines)
  assert.deepEqual(found.map((one) => one.count), linesCount)
  assert.deepEqual(found.map((one) => one.hidden), linesHidden)
  assert.deepEqual(found[0].brief, ['<li hidden>Blue</li>'])
  // The whole of a list is there, and its text is the choice made.
  const said = await find('ann', [['#colour', 'x'], ['#colour option', 'x'], ['title', 'x']])
  assert.deepEqual(said[0].markup, ['<select id="colour"><option selected="">Two</option></select>'])
  assert.deepEqual(said[1].markup, ['<option>One</option>', '<option selected="">Two</option>'])
  assert.deepEqual(said[2].markup, ['<title>Booking</title>'])
  // The page's text and the selectors agree on every one of them.
  const seen = await look('ann')
  for (const word of ['Blue', 'Grey', 'late', 'inside', 'sure?', '>x<', '>y<', 'Booking', 'One']) {
    assert.equal(seen.includes(word), false, word)
  }
  assert.match(seen, /Two/)
})

await test('nothing matches: the nearest thing that does, and what is not there', async () => {
  await open('ann', markup)
  const found = await find('ann', [['#pay:disabled', 'Pay'], ['button.primary.small'],
    ['#room li'], ['lamp'], ['#rooms > li:nth-child(9)'], ['button:disabled:not(.primary)[x]'],
    ['#rooms > :checked'], ['#booking'], ['button:disabled', 'Pay'], ['button:checked', 'Pay'],
    ['button:checked', 'Nobody']])
  // Of the two buttons that are not disabled, the one that says "Pay".
  assert.deepEqual(found[0].near,
    { without: ':disabled', count: 1, brief: '<button id="pay" class="primary big">Pay</button>' })
  assert.equal(found[1].near.without, '.small')
  assert.equal(found[2].near, null)
  assert.deepEqual(found[2].ids, ['#room'])
  assert.deepEqual([found[3].near, found[3].ids, found[3].unknown], [null, [], undefined])
  assert.deepEqual(found[4].near, { without: ':nth-child(9)', count: 2, brief: '<li>Red</li>' })
  // The last part first.
  assert.equal(found[5].near.without, '[x]')
  // A part that leaves nothing where it stood leaves `*`.
  assert.deepEqual(found[6].near, { without: ':checked', count: 2, brief: '<li>Red</li>' })
  assert.equal(found[7].near, null)
  assert.deepEqual(found[7].brief, ['<div id="booking">Status: Open</div>'])
  assert.deepEqual(found[9].near,
    { without: ':checked', count: 1, brief: '<button id="pay" class="primary big">Pay</button>' })
  assert.equal(found[10].near.count, 3)
  // One that matches is never said to be near.
  assert.equal(found[8].count, 1)
  assert.equal(found[8].near, null)
})

await test('a selector that is none is said, and no other is lost with it', async () => {
  await open('ann', markup)
  const found = await find('ann', [['li:'], ['#rooms li'], ['#1a'], ['a[href="x'], ['li:foo']])
  assert.deepEqual(found.map((one) => one.why), ['invalid', null, 'invalid', null, 'invalid'])
  assert.equal(found[1].count, 2)
  const valid = (await ask({ do: 'valid', selectors: ['#rooms li', 'li:', '#1a', '[id="1a"]', '',
    'button "Pay"', 'a:is(.b, #c) > d ~ e + f', 'p::first-line'] })).result.valid
  assert.deepEqual(valid, [true, false, false, true, false, false, true, true])
})

await test('matches of more markup than the limit are refused, and never cut', async () => {
  await open('ann', `<ul>${'<li>abcdefghij</li>'.repeat(10)}</ul>`)
  const [counted, read, over] = await find('ann', [['li'], ['li', 'a'], ['li', 'a']], { foundSizeMax: 250 })
  assert.equal(counted.count, 10)
  assert.equal(read.markup.length, 10)
  assert.deepEqual(over, { why: 'too_much' })
})

const b64 = (text) => Buffer.from(text).toString('base64')

await test('an answer nobody has open: a document, and each piece of an update alone', async () => {
  // The one rule: what the page hides matches in neither, and what it
  // has in its head in both.
  const answered = await find(null, lines,
    { document: b64('<meta name=robots content=none>' + markup), pieces: null })
  assert.deepEqual(answered.map((found) => found.count), linesCount)
  assert.deepEqual(answered.map((found) => found.hidden), linesHidden)
  const whole = await find(null, [['#rooms li', 'e'], ['#pay:disabled'], ['#booking', 'x']],
    { document: b64(markup + '<script>document.title = "ran"</script>'), pieces: null })
  assert.deepEqual(whole.map((found) => found.count), [2, 0, 1])
  assert.deepEqual(whole[0].markup, ['<li>Red</li>', '<li>Green</li>'])
  assert.deepEqual(whole[2].markup, ['<div id="booking">Status: <b>Open</b></div>'])
  assert.equal(whole[1].near.without, ':disabled')
  assert.equal(whole[0].pieces, null)
  // Several pieces, each by itself, whatever element one begins with.
  const pieces = [b64('<li id=a>One</li><li>Two</li>'), b64('<tr id=r><td>x</td></tr>'),
    b64('<p id=late hidden>Late</p><template><b id=kept>x</b></template><i id=in>y</i>')]
  const update = await find(null, [['li', 'One'], ['tr td'], ['#rooms li'], ['li, td'], ['#late'],
    ['#kept'], ['#in'], ['li + li'], ['#r + p']], { document: null, pieces })
  assert.deepEqual(update.map((found) => found.count), [2, 1, 0, 3, 0, 0, 1, 1, 0])
  assert.deepEqual(update.map((found) => found.hidden), [0, 0, 0, 0, 1, 0, 0, 0, 0])
  assert.deepEqual(update[0].markup, ['<li id="a">One</li>', '<li>Two</li>'])
  assert.equal(update[2].pieces, 3)
  assert.deepEqual(update[2].ids, ['#rooms'])
  // A piece that is a whole document is asked as one: an action that
  // answers a script with its page.
  const page = await find(null, [['body > #rooms li'], ['html title'], ['#later']],
    { document: null, pieces: [b64('<!DOCTYPE html>\n<html><head>' + markup)] })
  assert.deepEqual(page.map((found) => [found.count, found.pieces]), [[2, null], [1, null], [0, null]])
  // The engine's own marks are in no element's description.
  const marked = await find(null, [['button']], { document: b64('<button id=a data-k-h-click="0">Go</button>'), pieces: null })
  assert.deepEqual(marked[0].brief, ['<button id="a">Go</button>'])
  // No page was opened for it, and none is left.
  await assert.rejects(ask({ do: 'look', person: 'nobody' }))
})

await test('the page itself, its head and what is in it are never hidden', async () => {
  const page = '<!DOCTYPE html><html hidden><head style="display: none"><title hidden>T</title>' +
    '</head><body style="display: none"><p id=p>x</p></body></html>'
  const counts = [['html'], ['head'], ['title'], ['body'], ['#p']]
  const answered = await find(null, counts, { document: b64(page), pieces: null })
  assert.deepEqual(answered.map((found) => [found.count, found.hidden]),
    [[1, 0], [1, 0], [1, 0], [1, 0], [0, 1]])
  await open('ann', page)
  const opened = await find('ann', counts)
  assert.deepEqual(opened.map((found) => [found.count, found.hidden]),
    [[1, 0], [1, 0], [1, 0], [1, 0], [0, 1]])
})

await test('an update is a part of a page with a doctype: letter for letter', async () => {
  const pieces = [b64('<button id=cancel class=Big>Cancel</button>')]
  const found = await find(null, [['#cancel'], ['#Cancel'], ['.Big'], ['.big'], ['BUTTON']],
    { document: null, pieces })
  assert.deepEqual(found.map((one) => one.count), [1, 0, 1, 0, 1])
  // A page with no doctype is what its browser makes of it.
  const loose = await find(null, [['#Cancel']], { document: pieces[0], pieces: null })
  assert.equal(loose[0].count, 1)
})

await test('a visible child of what is not visible is seen, by a selector and as text', async () => {
  const page = `<section id=w><div id=c style="visibility: hidden">gone <img alt=pic>
    <b id=v style="visibility: visible">seen</b><i id=n>not</i>
    <input id=f value=typed><button id=g style="visibility: visible">Go</button></div></section>`
  const selectors = [['#c'], ['#v'], ['#n'], ['#f'], ['#w', 'x'], ['#g']]
  await open('ann', page)
  for (const found of [await find('ann', selectors),
    await find(null, selectors, { document: b64(page), pieces: null })]) {
    assert.deepEqual(found.map((one) => one.count), [0, 1, 0, 0, 1, 1])
    assert.match(found[4].markup[0], /seen/)
    assert.doesNotMatch(found[4].markup[0], /gone|not|pic|typed/)
  }
  const seen = await look('ann')
  assert.match(seen, /seen/)
  assert.doesNotMatch(seen, /gone|not<|pic|typed/)
  // It is pressed by its words, as what a person sees is.
  assert.equal((await click('ann', 'Go')).result.why, null)
})

await test('a field named as a property of its form does not stand in for it', async () => {
  const names = ['children', 'parentNode', 'parentElement', 'childNodes', 'localName', 'style',
    'hasAttribute', 'getAttribute', 'cloneNode', 'outerHTML', 'nodeType', 'id', 'remove',
    'querySelectorAll', 'matches', 'closest', 'getAttributeNames', 'innerHTML']
  const fields = names.map((name) => `<input name=${name} value=${name}1>`).join('')
  await open('ann', `<form id=f>${fields}<input name=note aria-label=Note><p hidden>Secret</p>
    <b>Shown</b></form><img name=body alt=pic><img name=title alt=pic2><p id=after>After</p>`)
  await type('ann', 'late', 'Note')
  const found = await find('ann', [['#f', 'x'], ['#f input'], ['#f p'], ['#after'], ['#f > b']])
  assert.deepEqual(found.map((one) => one.count), [1, names.length + 1, 0, 1, 1])
  assert.match(found[0].markup[0], /value="late"/)
  assert.match(found[0].markup[0], /children1/)
  assert.doesNotMatch(found[0].markup[0], /Secret/)
  assert.match(found[0].brief[0], /^<form id="f">Shown/)
  const seen = await look('ann')
  assert.match(seen, /value="late"/)
  assert.match(seen, /After/)
  assert.doesNotMatch(seen, /Secret/)
})

await test('what is pressed has the focus, as in a browser', async () => {
  await open('ann', `<button id=go>Go</button><a id=to href="#top">To</a><input id=n aria-label=Name>
    <label for=n>Its label</label><button id=off disabled>Off</button>`)
  assert.equal((await find('ann', [['#go:focus']]))[0].count, 0)
  await click('ann', 'Go')
  assert.equal((await find('ann', [['#go:focus']]))[0].count, 1)
  await click('ann', 'To')
  assert.deepEqual((await find('ann', [['#to:focus'], ['#go:focus']])).map((one) => one.count), [1, 0])
  await click('ann', 'Off')
  assert.equal((await find('ann', [['#off:focus']]))[0].count, 0)
})

await test('a page nested too deep to copy is said so, and the next selector is answered', async () => {
  const deep = '<div id=top>' + '<div>'.repeat(5000) + '<i id=zz>x</i>' + '</div>'.repeat(5000) + '</div>'
  const found = await find(null, [['#top', 'x'], ['#zz'], ['#zz', 'x']], { document: b64(deep), pieces: null })
  assert.deepEqual(found[0], { why: 'too_deep' })
  assert.equal(found[1].count, 1)
  assert.deepEqual(found[2].markup, ['<i id="zz">x</i>'])
})

child.stdin.end()
await new Promise((resolve) => child.on('exit', resolve))

// The process ends when the one that started it does, though a page's
// script loops and nothing is read: a `check` that was killed leaves none.
{
  const middle = spawn(process.execPath, ['-e', `
    const { spawn } = require('node:child_process')
    const pages = spawn(process.execPath, [${JSON.stringify(path.join(here, '../src/pages.mjs'))}],
      { stdio: ['pipe', 'ignore', 'inherit'] })
    const html = '<script>for (;;) {}</script>'
    const response = Buffer.from('HTTP/1.1 200 OK\\r\\nContent-Type: text/html\\r\\n\\r\\n' + html).toString('base64')
    pages.stdin.write(JSON.stringify({ do: 'open', person: 'ann', url: '/', response, now_ms: 1 }) + '\\n')
    console.log(pages.pid)
    setInterval(() => {}, 1000)
  `], { stdio: ['ignore', 'pipe', 'inherit'] })
  const said = readline.createInterface({ input: middle.stdout })[Symbol.asyncIterator]()
  const pid = Number((await said.next()).value)
  assert.ok(pid > 0)
  // In its loop by now.
  await new Promise((resolve) => setTimeout(resolve, 1500))
  process.kill(pid, 0)
  middle.kill('SIGKILL')
  let gone = false
  for (let waited = 0; waited < 50 && !gone; waited++) {
    await new Promise((resolve) => setTimeout(resolve, 100))
    try { process.kill(pid, 0) } catch { gone = true }
  }
  if (!gone) process.kill(pid, 'SIGKILL')
  assert.ok(gone, 'the page process ran on after the process that started it ended')
  tests++
}
console.log(`pages_test: ${tests} tests passed`)
