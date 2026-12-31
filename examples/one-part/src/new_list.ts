import type { RouteRequest, RouteResult, PrefetchContext, PrefetchDb, RenderContext, Page } from "kissly";

// The first page: tonight's closing list, typed a task to a line.

// [route] .new_list
// match GET /
export function route(_req: RouteRequest): RouteResult | null {
  return {};
}

// [prefetch] .new_list
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return {};
}

// [handle] .new_list
export function handle(): string {
  return "ok";
}

// [render] .new_list
export function render(ctx: RenderContext, page: Page): void {
  page.html(`<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>A new closing list</title>
</head>
<body>
<script type="kissly">
sig lines = "";
sig message = "";
const id = genId();
async function start() {
  await action.start_list(id, { lines });
}
</script>
<h1>A new closing list</h1>
<form onsubmit="start()">
  <label for="lines">Tasks, one to a line</label>
  <textarea id="lines" oninput="lines = this.value">{{lines}}</textarea>
  <button>Start</button>
</form>
<p id="message" role="status">{{message}}</p>
</body>
</html>`, {});
}
