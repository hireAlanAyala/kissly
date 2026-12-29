import type { RenderContext, Page } from "kissly";
import { dollars } from "./lib/dollars.js";
import { promise, TERMS_TODAY } from "./lib/refund.js";

export const PRICE = 8000;

// [route] .show_cabin
// match GET /
export function route() {
  return {};
}

// [prefetch] .show_cabin
export function prefetch() {
  return {};
}

// [handle] .show_cabin
export function handle() {
  return "ok";
}

// [render] .show_cabin
export function render(ctx: RenderContext, page: Page) {
  const offer = { starts_at: ctx.now, paid_cents: PRICE, terms: TERMS_TODAY };
  page.html(`<!DOCTYPE html>
<html>
<head><meta charset="utf-8"><title>The cabin</title></head>
<body>
<script type="kissly">
sig day = "";
let id = genId();
async function book(form) {
  await action.book(id, { starts: day, terms: Number(form.dataset.terms) });
}
</script>
<h1>The cabin, ${dollars(PRICE)}</h1>
<p id="promise">${promise(offer)}</p>
<form data-terms="${TERMS_TODAY}" onsubmit="book(this)">
  <input type="date" required aria-label="Day" value="{{day}}" oninput="day = this.value">
  <button>Book</button>
</form>
<p id="answer" role="status"></p>
</body>
</html>`, {});
}
