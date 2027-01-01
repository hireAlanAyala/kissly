// What a render writes (items.ts): the pieces `page.html`, `page.sig`
// and `page.run` add to a page's list, in order, the page sealed when the
// render returns (`pageSeal`), and the pieces as the handle answer
// encodes them (answer.ts, `handleAnswerEncode`), protocol 19. Each
// piece the SDK makes is one the server takes (sidecar_answer.zig,
// `item_check`): the JSON one line, no control byte, no `<`, nested at
// most `json_depth_max` deep; what it would refuse throws here first, at
// the call that wrote it.
//
// Run: npx tsx packages/ts/test/items_test.ts

import { readFileSync } from "node:fs";
import { pageMake, pageSeal, signalValue, type Page, type RenderItem } from "../src/items.ts";
import { handleAnswerEncode } from "../src/answer.ts";
import {
  ItemKind, items_max, json_depth_max, page_max, selector_max,
} from "../src/protocol_generated.ts";
import { vectorPath } from "./vectors_folder.ts";

let passed = 0;

function check(condition: boolean, msg: string, detail: unknown = ""): void {
  if (!condition) {
    console.error(`FAIL: ${msg} ${JSON.stringify(detail)}`);
    process.exit(1);
  }
  passed += 1;
}

function throws(run: () => unknown, words: string, msg: string): void {
  try {
    run();
  } catch (e: any) {
    check(String(e?.message).includes(words), msg, e?.message);
    return;
  }
  check(false, `${msg}: it did not throw`);
}

/// The one piece `write` puts on a fresh page.
function one(write: (page: Page) => void): RenderItem {
  const page = pageMake();
  write(page);
  const items = pageSeal(page);
  check(items.length === 1, "one piece", items.length);
  return items[0];
}
const html = (markup: string) => one((page) => page.html(markup, {}));
const js = (code: string, values: Record<string, unknown>) => one((page) => page.run(code, values));
const signals = (values: Record<string, boolean | number | string>) =>
  one((page) => page.sig(values));

// --- html
check(html("<p>a</p>").kind === "html" && html("<p>a</p>").text === "<p>a</p>", "html: as given");
check(html("a\tb\nc\r").text === "a\tb\nc\r", "html: tab, line feed and carriage return kept");
throws(() => html("a\x00b"), "control character U+0000 at 1", "html: NUL refused");
throws(() => html("\x7f"), "U+007F", "html: DEL refused");

// Markup is searched in native code (native/markup.zig), 32 bytes a step:
// what `html` says is what a walk over the characters says, the character
// and its place in the string, not in its bytes.
function walked(markup: string): string | null {
  for (let i = 0; i < markup.length; i++) {
    const code = markup.charCodeAt(i);
    const control = code < 0x20 || code === 0x7f;
    if (control && code !== 0x09 && code !== 0x0a && code !== 0x0d) {
      return `page.html(markup, place): holds the control character ` +
        `U+${code.toString(16).padStart(4, "0").toUpperCase()} at ${i}; markup holds none but ` +
        `tab, line feed and carriage return`;
    }
  }
  return null;
}

function said(markup: string): string | null {
  try {
    const item = html(markup);
    check(item.text === markup, "html: searched, and kept as given");
    return null;
  } catch (e: any) {
    return e.message;
  }
}

{
  const codes = [...Array(0x82).keys(), 0xe9, 0x101, 0x201c, 0xd83d, 0xfeff];
  let wrong = 0;
  for (let length = 1; length <= 66; length++) {
    const plain = "a".repeat(length);
    for (let place = 0; place < length; place++) for (const code of codes) {
      const markup = plain.slice(0, place) + String.fromCharCode(code) + plain.slice(place + 1);
      if (said(markup) !== walked(markup)) wrong += 1;
    }
  }
  check(wrong === 0, "html: every code at every place round one and two steps", wrong);
}

{
  // A generator with a fixed seed (mulberry32): the same strings each run.
  let state = 0x6b6973;
  const below = (limit: number): number => {
    state = (state + 0x6d2b79f5) | 0;
    let t = Math.imul(state ^ (state >>> 15), 1 | state);
    t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t;
    return ((t ^ (t >>> 14)) >>> 0) % limit;
  };
  const alphabets = [0x80, 0x100, 0x3000, 0x10000];
  let wrong = 0;
  let refused = 0;
  for (let run = 0; run < 20_000; run++) {
    const alphabet = alphabets[below(alphabets.length)];
    let markup = "";
    for (let left = below(200); left > 0; left--) {
      const code = 0x20 + below(alphabet - 0x20);
      markup += code === 0x7f ? "\n" : String.fromCharCode(code);
    }
    for (let left = below(3); left > 0; left--) {
      const place = below(markup.length + 1);
      markup = markup.slice(0, place) + String.fromCharCode(below(0x21)) + markup.slice(place);
    }
    const expected = walked(markup);
    if (expected !== null) refused += 1;
    if (said(markup) !== expected) wrong += 1;
  }
  check(wrong === 0, "html: random markup, lone surrogates among it, as walked", wrong);
  check(refused > 5_000 && refused < 15_000, "html: random markup, some refused", refused);
}

// The page's most, and past it: the control character is said first.
{
  const full = "a".repeat(page_max - 1);
  check(said(`${full}\x01`) === walked(`${full}\x01`), "html: at the last byte of a full page");
  check(said(`${full}aa\x01`) === walked(`${full}aa\x01`), "html: past a full page");
  const wide = "\u201c".repeat(page_max / 3);
  check(said(wide) === null, "html: a full page of three bytes a character");
  check(said(`${wide}a`)?.includes(`would be ${page_max + 1} bytes`) === true,
    "html: one byte over, counted in UTF-8", said(`${wide}a`));
}
throws(() => html(5 as any), "page.html(markup, place): markup is a number; it is a string", "html: not a string");

// Its place is always given: left out, it is refused with the call to
// write; `{}` is no place, and a third argument is none it takes.
for (const left of [() => one((page: any) => page.html("<p>")),
  () => one((page: any) => page.html("<p>", undefined))]) {
  throws(left, "page.html(markup, place): its last argument is left out; it is always given, " +
    "empty when there is nothing to say: page.html(markup, {})", "html: place left out");
}
throws(() => one((page: any) => page.html("<p>", null)), "place is null; it is {}, or one of",
  "html: place null");
throws(() => one((page: any) => page.html("<p>", {}, 1)), "given 3 arguments; it takes 2",
  "html: a third argument");

// --- js
throws(() => one((page: any) => page.run("x()")), "page.run(code, values): its last argument is " +
  "left out; it is always given, empty when there is nothing to say: page.run(code, {})",
  "js: values left out");
const run = js("document.getElementById(id).scrollIntoView()", { id: "m-</script>" });
check(run.kind === "js", "js: kind");
check(run.text === '{"code":"document.getElementById(id).scrollIntoView()",' +
  '"values":{"id":"m-\\u003c/script>"}}', "js: one line, < escaped", run.text);
check(!run.text.includes("<"), "js: no <");
check(JSON.parse(run.text).values.id === "m-</script>", "js: reads back as given");
check(js("x()", {}).text === '{"code":"x()","values":{}}', "js: values {}");
const separators = js("a<b\u2028\u2029\x7f\n", {});
check(separators.text === '{"code":"a\\u003cb\\u2028\\u2029\\u007f\\n","values":{}}',
  "js: line separators, DEL escaped", separators.text);
throws(() => js(1 as any, {}), "page.run(code, values): code is a number; it is a string", "js: code not a string");
throws(() => js("x", [] as any), "values is an array", "js: values an array");
throws(() => js("x", new Date() as any), "values is an object; it is a plain object",
  "js: values of a class");
throws(() => js("x", { toJSON: () => 1 } as any), "plain object", "js: values with toJSON");
throws(() => js("x", { s: "\ud800" }), "lone surrogate (U+D800)", "js: a lone surrogate");
check(js("x", { s: "😀" }).text.includes("😀"), "js: a pair is kept");
// Nested to the limit: the item's object 1, values 2, then 14 more.
let deep: unknown = 1;
for (let i = 0; i < json_depth_max - 2; i++) deep = [deep];
check(js("x", { deep }).kind === "js", "js: nested to the limit");
throws(() => js("x", { deep: [deep] }), `nests more than ${json_depth_max} deep`,
  "js: one level more");

throws(() => js("x(total)", { total: undefined } as any), "page.run(code, values): values' total " +
  "is undefined, which JSON cannot carry; write null if empty is meant", "js: undefined");
throws(() => js("x(o)", { o: { rate: NaN } }), "values' o.rate is NaN", "js: NaN");

// --- signals
check(signals({ draft: "", count: -2.5, open: true }).text ===
  '{"draft":"","count":-2.5,"open":true}', "signals: one line");
check(signals({ "<a": "<b>" }).text === '{"\\u003ca":"\\u003cb>"}', "signals: < escaped");
throws(() => signals({ n: NaN }), '"n" is NaN; a signal is a boolean', "signals: NaN");
throws(() => signals({ n: Infinity }), "Infinity", "signals: Infinity");
throws(() => signals({ n: null } as any), '"n" is null', "signals: null");
throws(() => signals({ n: {} } as any), '"n" is an object', "signals: an object");
throws(() => signals([] as any), "page.sig(values): values is an array", "signals: an array");

// --- the page: one list, in the order written, sealed when the render
// returns
const ordered = pageMake();
ordered.sig({ a: 1 });
ordered.html("<p id=x>x</p>", {});
ordered.run("y()", {});
ordered.html("<p id=z>z</p>", {});
const list = pageSeal(ordered);
check(list.map((each) => each.kind).join(",") === "signals,html,js,html", "in the order written",
  list.map((each) => each.kind));
check(Object.isFrozen(list), "the list is sealed");
throws(() => ordered.html("<p>", {}), "page.html(markup, place): called after the render returned",
  "a call after the seal");
throws(() => ordered.sig({ a: 2 }), "page.sig(values): called after the render returned",
  "set after the seal");
throws(() => ordered.run("x()", {}), "page.run(code, values): called after the render returned",
  "run after the seal");
throws(() => pageSeal(ordered), "sealed already", "sealed twice");
throws(() => pageSeal(pageMake()), "the render wrote nothing on page", "an empty page");
check(Object.isFrozen(pageMake()), "a page's methods cannot be replaced");
// The limit on pieces, at the call that passes it.
const full = pageMake();
for (let i = 0; i < items_max; i++) full.html("a", {});
throws(() => full.sig({ a: 1 }), `page.sig(values): piece ${items_max + 1} of the page; a ` +
  `render writes at most ${items_max} pieces`, "one piece more, at its call");
// Caught by the render, the page stays refused.
throws(() => pageSeal(full), `piece ${items_max + 1} of the page`, "refused at the seal");
const many = pageMake();
for (let i = 0; i < items_max; i++) many.run("x()", {});
check(pageSeal(many).length === items_max, "items_max pieces");
// The page's markup is held to page_max at the call.
const big = pageMake();
big.html("a".repeat(page_max - 1), {});
throws(() => big.html("é", {}), `the page's markup would be ${page_max + 1} bytes; the most a ` +
  `response carries is ${page_max}`, "markup over page_max at its call, in UTF-8 bytes");
throws(() => pageSeal(big), `${page_max + 1} bytes`, "page_max refused at the seal");
const exact = pageMake();
exact.html("a".repeat(page_max - 2), {});
exact.html("é", {});
check(pageSeal(exact).length === 2, "markup of page_max bytes");
// A document is the only markup of its page.
const documented = pageMake();
documented.html("<!DOCTYPE html><p>", {});
documented.run("x()", {});
documented.sig({});
check(pageSeal(documented).length === 3, "a document beside run and set");
throws(() => { const p = pageMake(); p.html("<p>", {}); p.html("  <HTML lang=en>", {}); },
  "a whole document", "a document after markup");
throws(() => { const p = pageMake(); p.html("\n<!doctype html>", {}); p.html("<p>", {}); },
  "a whole document", "markup after a document");
// A refused piece is not written: the list holds what was before it.
const kept = pageMake();
kept.html("<p>", {});
throws(() => kept.html("a\x01", {}), "control character U+0001", "a control character");
check(pageSeal(kept).length === 1, "the refused piece is not on the list");

// --- handleAnswerEncode: the items after the dispatches.
const buf = new Uint8Array(1024);
const dv = new DataView(buf.buffer);
function encode(items: readonly RenderItem[]): Uint8Array {
  const end = handleAnswerEncode(buf, dv, 0, "op", "ok", { kind: "none" }, false, [], [], [], items);
  return buf.slice(0, end);
}
// status_len(2) "ok"(2) session keep write_count dispatch_count delete_count.
const head = 2 + 2 + 5;
const none = encode([]);
check(none.length === head + 1 && none[head] === 0, "no items: the count alone", none.length);
const two = encode([html("é"), signals({ a: 1 })]);
const twoView = new DataView(two.buffer);
check(two[head] === 2, "two items: the count");
check(two[head + 1] === ItemKind.html && twoView.getUint32(head + 2, false) === 2,
  "an html item: its kind and its length in bytes");
check(two[head + 6] === 0xc3 && two[head + 7] === 0xa9, "its bytes, UTF-8");
check(two[head + 8] === ItemKind.signals && twoView.getUint32(head + 9, false) === 7,
  "a signals item: its kind and length");
check(new TextDecoder().decode(two.subarray(head + 13)) === '{"a":1}', "nothing after it");
// The page is the html items together, held to page_max.
const large = new Uint8Array(page_max + 64);
const largeView = new DataView(large.buffer);
throws(() => handleAnswerEncode(large, largeView, 0, "op", "ok", { kind: "none" }, false, [], [], [],
  [{ kind: "html", text: "a".repeat(page_max - 1) }, { kind: "html", text: "bb" }]),
  `the page is ${page_max + 1} bytes`, "two html items over page_max together, at the encoder too");
throws(() => encode([html("a".repeat(2000))]), "its items are 2005 bytes, and the answer has " +
  `room for ${1024 - head - 1}`, "items over the buffer");

// --- placement and removal (protocol 23)
for (const kind of ["append", "prepend", "before", "after"] as const) {
  const item = one((page) => page.html("<li id=\"r\">x</li>", { [kind]: "#list" } as any));
  check(item.kind === kind && item.text === "#list\n<li id=\"r\">x</li>",
    `${kind}: its selector, a line feed, its markup`, item);
}
check(one((page) => page.remove("ul > li:last-child")).text === "ul > li:last-child",
  "remove: its selector alone");
const placedOrder = (() => {
  const page = pageMake();
  page.html("<b id=\"a\">a</b>", {});
  page.html("<i>n</i>", { append: "#a" });
  page.sig({ n: 1 });
  page.remove("#old");
  page.html("<hr>", { before: ".x" });
  return pageSeal(page).map((item) => item.kind);
})();
check(JSON.stringify(placedOrder) === '["html","append","signals","remove","before"]',
  "placements and removals keep their place in the order written", placedOrder);
throws(() => one((page) => page.html("x", { append: "" })), "the selector is empty",
  "placement: an empty selector");
throws(() => one((page) => page.remove("a\nb")), "control character U+000A",
  "remove: a line feed in the selector");
throws(() => one((page) => page.remove("x".repeat(selector_max + 1))),
  `the selector is ${selector_max + 1} bytes; a selector is at most ${selector_max}`,
  "remove: a selector past selector_max");
check(one((page) => page.remove("é".repeat(selector_max / 2))).kind === "remove",
  "remove: a selector of selector_max bytes, counted in UTF-8");
throws(() => one((page) => page.remove("\ud800")), "lone surrogate", "remove: a lone surrogate");
throws(() => one((page) => page.remove(7 as any)), "selector is a number", "remove: not a string");
throws(() => one((page) => page.html("x", { append: "#a", before: "#b" } as any)),
  'place has "append", "before"', "placement: two places");
throws(() => one((page) => page.html("x", { inside: "#a" } as any)), 'place has "inside"',
  "placement: a key that is no place");
throws(() => one((page) => page.html("x", "#a" as any)), "place is a string",
  "placement: a selector with no place");
throws(() => one((page) => page.html("<!doctype html><p>x</p>", { append: "#a" })),
  "is not placed", "placement: a whole document");
throws(() => one((page) => { page.html("<!doctype html><p>x</p>", {}); page.html("y", { append: "#a" }); }),
  "is the only markup of its page", "placement: beside a document");
// Its markup counts toward page_max; its selector does not.
throws(() => one((page) => { page.html("a".repeat(page_max), {}); page.html("b", { after: "#a" }); }),
  `the page's markup would be ${page_max + 1} bytes`, "placement: markup over page_max");
check(one((page) => page.html("a".repeat(page_max), { after: "#" + "s".repeat(200) })).kind === "after",
  "placement: page_max of markup beside its selector");
// The encoder counts its markup as the server does.
throws(() => handleAnswerEncode(large, largeView, 0, "op", "ok", { kind: "none" }, false, [], [], [],
  [{ kind: "html", text: "a".repeat(page_max - 1) }, { kind: "append", text: "#x\nbb" }]),
  `the page is ${page_max + 1} bytes`, "a placement's markup over page_max, at the encoder too");

// --- a packed file
const packed = "/engine-pack/v019b5f0a7c00-00112233445566778899aabbccddeeff-0000bc55-" +
  "0123456789abcdef0123456789abcdef.pdf";
const file = (name: unknown, shown: unknown) => one((page: any) => page.pack(name, shown));
check(file(packed, {}).kind === "pack" && file(packed, {}).text === `${packed}\n`,
  "pack: its name and a line feed");
check(file(packed, { download: "paye d'août.pdf" }).text === `${packed}\npaye d'août.pdf`,
  "pack: and the name to save it under");
check(file(packed, { download: undefined }).text === `${packed}\n`, "pack: download undefined");
check(file(packed, { download: "é".repeat(50) }).text.length === packed.length + 51,
  "pack: a download of pack_download_max bytes, counted in UTF-8");
throws(() => one((page: any) => page.pack(packed)), "write: page.pack(name, {})".slice(7),
  "pack: options left out");
throws(() => file(null, {}), "name is null; it is what pack(...) gave", "pack: a row with no file");
throws(() => file("payslip.pdf", {}), "name is no file's name", "pack: any text");
throws(() => file(`${packed}\n`, {}), "name is no file's name", "pack: a line feed after it");
throws(() => file(packed, "a.pdf"), "shown is a string; it is {}, or {", "pack: shown a string");
throws(() => file(packed, { name: "a.pdf" }), 'shown has "name"', "pack: another option");
throws(() => file(packed, { download: "" }), "download is empty", "pack: an empty download");
throws(() => file(packed, { download: 5 }), "download is a number", "pack: a number");
throws(() => file(packed, { download: "a/b.pdf" }), "holds no slash", "pack: a path");
throws(() => file(packed, { download: "a\nb" }), "no control character", "pack: a line break");
throws(() => file(packed, { download: "a\ud800" }), "lone surrogate", "pack: a lone surrogate");
throws(() => file(packed, { download: "é".repeat(51) }), "download is 102 bytes; the most is 100",
  "pack: a download too long");
throws(() => one((page) => { page.html("<p>", {}); page.pack(packed, {}); }),
  "this page has other pieces", "pack: after markup");
throws(() => one((page) => { page.pack(packed, {}); page.sig({ a: 1 }); }),
  "this page answers with a file", "pack: before a signal");
throws(() => one((page) => { page.pack(packed, {}); page.pack(packed, {}); }),
  "this page has other pieces", "pack: twice");

// json_vectors.json (src/dte/wire_vectors.zig): a string as an SDK
// writes it in an item, `JSON.stringify`'s escapes and then `<`, U+2028,
// U+2029 and DEL (the Zig test reads each back, and puts it in a
// signals item the server's reader takes).
{
  const vectors = JSON.parse(readFileSync(
    vectorPath("json_vectors.json"), "utf-8"));
  for (const row of vectors.canonical) {
    check(signalValue(row.string, "s") === row.written, `json vector: ${row.name}`,
      signalValue(row.string, "s"));
  }
  check(vectors.canonical.length >= 6, "json vectors: the canonical strings");
}

// The encoder of a signal's first value, which the build writes round
// `sig name = ${x};` and imports from `kissly/build`: a string, a boolean
// or a finite number as JSON no script element ends, and anything else
// refused in the signal's name.
{
  check(signalValue("a</script>\"", "title") === '"a\\u003c/script>\\""', "signal: a string",
    signalValue("a</script>\"", "title"));
  check(signalValue(true, "open") === "true", "signal: a boolean");
  check(signalValue(-1.5, "count") === "-1.5", "signal: a number");
  const holds = "a signal holds a boolean, a finite number or a string";
  throws(() => signalValue(null, "list"), `sig list: its first value is null; ${holds}`,
    "signal: null");
  throws(() => signalValue(undefined, "list"), `sig list: its first value is undefined; ${holds}`,
    "signal: undefined");
  throws(() => signalValue({ a: 1 }, "row"), "sig row: its first value is an object;",
    "signal: an object");
  throws(() => signalValue([1], "rows"), "sig rows: its first value is an array;",
    "signal: an array");
  throws(() => signalValue(NaN, "count"), "sig count: its first value is NaN;", "signal: NaN");
  throws(() => signalValue(1n, "count"), "sig count: its first value is bigint;",
    "signal: a bigint");
  // What the build's import names is there, and the index, what a
  // developer is given, has no encoder.
  const build = await import("../src/build.ts");
  check(build.signalValue === signalValue, "signal: kissly/build gives the encoder");
  check(Object.keys(build).join() === "signalValue", "signal: and nothing else",
    Object.keys(build));
  const index: Record<string, unknown> = await import("../src/index.ts");
  check(!("value" in index) && !("signalValue" in index), "signal: the index has no encoder");
}

console.log(`items_test: ${passed} assertions passed`);
