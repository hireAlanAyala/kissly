import { test } from "node:test";
import assert from "node:assert/strict";
import { refund } from "./refund.ts";

test("January: half back, in the last 24 hours only", () => {
  const hour = 60 * 60 * 1000;
  const starts_at = Date.parse("2026-03-01");
  const ann = { starts_at, paid_cents: 8000, terms: 1 };
  assert.equal(refund(ann, starts_at - 12 * hour), 4000);
  assert.equal(refund(ann, starts_at - 48 * hour), 8000);
});
