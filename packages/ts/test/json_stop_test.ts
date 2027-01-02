// Where a text stops being JSON (json_stop.ts). Its verdict is held to
// the engine's on random texts, JSON cut and changed at random; the place
// is held by hand on one of each kind, and to the engine's wherever the
// engine gives one. No word of the text is in what it says.
//
// Run: npx tsx packages/ts/test/json_stop_test.ts

import { jsonStop } from "../src/json_stop.ts";

let failed = 0;
function check(name: string, ok: boolean, detail = ""): void {
  if (ok) return;
  console.log(`  ${name}: FAILED\n${detail}`);
  failed += 1;
}

for (const [text, wanted] of [
  ["{}", null], [" [1, {\"a\": [] }] ", null], ["\"é\"", null], ["-0.5e+3", null],
  ["", "it ends too early, at byte 0"],
  ["{\"name\":\"Ann\"", "it ends too early, at byte 13"],
  ["{\"name\":Ann}", "at byte 8 of 12"],
  ["{\"é\":Ann}", "at byte 6 of 10"],
  ["{\"name\":\"Ann", "at byte 8 of 12"],
  ["name=Ann&age=7", "at byte 0 of 14"],
  ["{\"a\":1,}", "at byte 7 of 8"],
  ["[1 2]", "at byte 3 of 5"],
  ["[1,]", "at byte 3 of 4"],
  ["[}", "at byte 1 of 2"],
  ["{\"a\" 1}", "at byte 5 of 7"],
  ["{} x", "at byte 3 of 4"],
  ["01", "at byte 1 of 2"],
  ["\"a\nb\"", "at byte 0 of 5"],
] as Array<[string, string | null]>) {
  const said = jsonStop(text);
  check(JSON.stringify(text), said === wanted, `said ${said}, wanted ${wanted}`);
}

// A seed of its own each run, said when a text fails.
let state = Number(process.argv[2] ?? Date.now() % 1_000_000);
const seed = state;
function below(bound: number): number {
  state = (Math.imul(state, 1_103_515_245) + 12_345) >>> 0;
  return Math.floor((state / 2 ** 32) * bound);
}
function value(depth: number): unknown {
  switch (below(depth > 3 ? 4 : 6)) {
    case 0: return below(1000) - 500;
    case 1: return ["Ann", "é\"\\", "a\nb", ""][below(4)];
    case 2: return [true, false, null][below(3)];
    case 3: return below(1000) / 7;
    case 4: return Array.from({ length: below(4) }, () => value(depth + 1));
    default: return Object.fromEntries(
      Array.from({ length: below(4) }, (_, index) => [`k${index}`, value(depth + 1)]));
  }
}
const pieces = ["{", "}", "[", "]", ",", ":", "\"", "\\", " ", "0", "-", ".", "e", "true", "x", "\n"];
const counts = { json: 0, not: 0 };
for (let turn = 0; turn < 50_000; turn += 1) {
  let text = JSON.stringify(value(0), null, below(3));
  for (let change = below(3); change > 0; change -= 1) {
    const at = below(text.length + 1);
    const piece = below(4) === 0 ? "" : pieces[below(pieces.length)];
    text = text.slice(0, at) + piece + text.slice(at + below(3));
  }
  let json = true;
  try { JSON.parse(text); } catch { json = false; }
  counts[json ? "json" : "not"] += 1;
  const said = jsonStop(text);
  check(`seed ${seed}, text ${turn}`, (said === null) === json,
    `${JSON.stringify(text)}: said ${said}, and JSON.parse ${json ? "took" : "refused"} it`);
  // Numbers and our own words, whatever the text was.
  check(`seed ${seed}, text ${turn}: its words`, said === null ||
    /^(at byte \d+ of \d+|it ends too early, at byte \d+)$/.test(said), String(said));
}
check("both kinds were made", counts.json > 5_000 && counts.not > 5_000, JSON.stringify(counts));

// The longest data a CALL holds: a string that never ends, and depth.
check("a long string", jsonStop("\"" + "a".repeat(65_535)) === "at byte 0 of 65536");
check("a deep text", jsonStop("[".repeat(65_535)) === "it ends too early, at byte 65535");

if (failed > 0) {
  console.error(`json_stop_test: ${failed} failed`);
  process.exitCode = 1;
} else {
  console.log("json_stop_test: every check passed");
}
