import type { RouteRequest, RouteResult, RenderContext, Page } from "tigerweb-node";
import { value } from "tigerweb-node";

// [route] .get_report
// match GET /reports/:id
export function route(req: RouteRequest): RouteResult | null {
  return { id: req.params.id };
}

// [prefetch] .get_report
export function prefetch() {
  return {};
}

// [handle] .get_report
export function handle(): string {
  return "ok";
}

// [render] .get_report
export function render(ctx: RenderContext, page: Page): void {
  page.html(`<!DOCTYPE html>
<html>
<head><meta charset="utf-8"><title>Report</title></head>
<body>
<script type="kissly">
sig id = ${value(ctx.id)};
sig sending = false;
async function make() {
  sending = true;
  try {
    await action.make_report(id, {});
    await action.count_reports(null, {});
  } finally { sending = false; }
}
action.report_status(id, {});
</script>
<button onclick="make()" disabled="{{sending}}">Make the report</button>
<p id="note"></p>
<p id="count"></p>
<p id="report"></p>
</body>
</html>`, {});
}
