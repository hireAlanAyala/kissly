import type { RouteRequest, RenderContext, Page } from "tigerweb-node";
import { value } from "tigerweb-node";

// [route] .get_note
// match GET /notes/:id
export function route(req: RouteRequest) {
  return { id: req.params.id };
}

// [prefetch] .get_note
export function prefetch() {
  return {};
}

// [handle] .get_note
export function handle() {
  return "ok";
}

// [render] .get_note
export function render(ctx: RenderContext, page: Page) {
  page.html(`<!DOCTYPE html>
<html>
<head><meta charset="utf-8"><title>Note</title></head>
<body>
<script type="kissly">
sig id = ${value(ctx.id)};
sig text = "";
sig message = "";
async function save() {
  await action.save_note(id, { text });
  await action.list_notes(null, {});
}
action.list_notes(null, {});
action.note_summary(id, {});
</script>
<form onsubmit="save()">
  <textarea required maxlength="1000" oninput="text = this.value">{{text}}</textarea>
  <button>Save</button>
</form>
<p id="message">{{message}}</p>
<p id="summary"></p>
<ul id="notes"></ul>
</body>
</html>`, {});
}
