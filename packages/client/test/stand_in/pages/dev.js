// The page of the repaint's tests (section AA): what a save of `kissly dev`
// changes is in `ctl.dev.page`, and the page is drawn from it. It runs a
// piece of code at its load (`page.run`), which a repaint must not run
// again, and has a live part's place, which only its stream draws. `fields`
// is markup of a test's own.
import { engineElement } from './head.js'
import { inventoryMarkup } from './shop.js'

export function prefetch(dev) {
  if (dev.failing) throw new Error('the handler threw (the test asked)')
  return { ...dev.page }
}

export function render(ctx, page) {
  const { words, sheets, style, script, count, fields } = ctx.prefetched
  page.html(`<!DOCTYPE html>
<html>
<head>${engineElement}<meta charset="utf-8"><title>Dev ${words}</title>
${sheets.map((n) => `<link rel="stylesheet" href="/style-${n}.css">`).join('')}
<style>${style}</style>${script === null ? '' : `<script src="/dev-script-${script}.js"></script>`}</head>
<body>
<h1 id="title">${words}</h1>
<p id="count">${count}</p>
<form id="native" method="post" action="/dev"><input id="name" name="name" value="first"><button id="send">Send</button></form>
<div id="fields">${fields}</div>
<textarea id="text"></textarea>
<select id="pick"><option>a</option><option>b</option></select>
${inventoryMarkup({ version: 0, items: [] }, '', 'page')}
<div style="height:3000px"></div>
</body>
</html>`, {})
  page.run('window.__invRuns = (window.__invRuns || []).concat([tag])', { tag: words })
}
