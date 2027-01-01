// A live page whose signals take a first value from the server, one for each
// way a page may use such a signal, and a live part drawn by a call.
import { engineElement } from './head.js'

// As the SDK's encoder writes one in a page: a JSON text no markup ends.
const value = (v) => JSON.stringify(v).replace(/</g, '\\u003c')

let renders = 0

export function render(ctx, page) {
  const row = ctx.prefetched.row
  renders += 1
  page.html(`<!DOCTYPE html>
<html>
<head>${engineElement}<meta charset="utf-8"><title>Old values</title></head>
<body>
<script type=application/json data-k-s=8>[${[row.back, row.same, row.name, row.told, renders, row.hidden, row.panel].map(value).join(',')}]</script>
<p id="version">${row.version}</p>
<p id="back"><!--k:40-->x<!--/k--></p>
<p id="same"><!--k:41-->x<!--/k--></p>
<input id="name" data-k-h-input="50" value="" data-k-a-30=1 >
<p id="told"><!--k:43-->x<!--/k--></p>
<p id="chance"><!--k:44-->x<!--/k--></p>
<button id="open" data-k-h-click="51">Open</button>
<p id="panel"><!--k:45-->x<!--/k--></p>
${row.extra === null ? '' : `<div id="extra"><script type=application/json data-k-s=9>[${value(row.extra)}]</script><p id="extra-text"><!--k:46-->x<!--/k--></p></div>`}
<div id="part"></div>
</body>
</html>`, {})
}

export function renderPart(ctx, page) {
  const row = ctx.prefetched.row
  page.html(`<div id="part"><script type=application/json data-k-s=10>[${value(row.part)}]</script><p id="part-text" data-version="${row.version}"><!--k:47-->x<!--/k--></p></div>`, {})
}

// A call's answer that sets one of the signals.
export function renderTell(ctx, page) {
  page.sig({ told: ctx.prefetched.told })
}
