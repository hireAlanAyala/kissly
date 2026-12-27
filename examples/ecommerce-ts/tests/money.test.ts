import { test } from "node:test";
import assert from "node:assert/strict";
import { price } from "../handlers/money.ts";

test("an amount is shown in dollars and cents", () => {
  assert.equal(price(5), "$0.05");
  assert.equal(price(1250), "$12.50");
});
