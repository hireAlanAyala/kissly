// That surface_check.ts catches what it is there for: each way an SDK
// can leave the one shape of a call, planted one at a time in a copy of
// each SDK, and what is said of it.
//
//   npx --no -- tsx src/scripts/surface_check_test.ts [--show]
//
// (`zig build test-surface`.) TypeScript's plants are texts the compiler
// is given in place of the files; Rust's are made in a copy of the
// crate under .zig-cache. Nothing of the tree is written. `--show`
// prints each refusal.

import { cpSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import {
  compare, directoriesCheck, exceptionsRead, exceptions_path, kitLines, list_path, listRead,
  unexcepted,
  type Exception, type Surface,
} from "./surface_check.js";
import { rustSurface } from "./surface_rust.js";
import { tsSurface } from "./surface_ts.js";

const root = process.cwd();
const show = process.argv.includes("--show");
const list_text = readFileSync(join(root, list_path), "utf8");
const list = listRead(list_text);
const exceptions = exceptionsRead(readFileSync(join(root, exceptions_path), "utf8"));

let failed = 0;
let passed = 0;

/** `said` is exactly the refusals `expected` begins or names. */
function expect(what: string, said: string[], expected: string[]): void {
  const right = said.length === expected.length &&
    expected.every((text) => said.some((each) => each.includes(text)));
  if (right) passed += 1;
  else failed += 1;
  if (right && !show) return;
  const print = right ? console.log : console.error;
  print(`${right ? "as expected" : "FAILED"}: ${what}`);
  for (const text of said) print(`        ${text}`);
  if (!right) for (const text of expected) print(`      expected: ${text}`);
}

function sayOf(sdk: string, surface: Surface, except: Exception[]): string[] {
  return [
    ...surface.refused.map((text) => `${sdk}: ${text}`),
    ...unexcepted(sdk, compare(list, surface), except),
  ];
}

/** `text` with each edit made, its place found exactly once. */
function edited(file: string, text: string, edits: Array<[string, string]>): string {
  for (const [before, after] of edits) {
    if (text.split(before).length !== 2) throw new Error(`${file}: ${before}: not there once`);
    text = text.replace(before, () => after);
  }
  return text;
}

/** One plant: the file, its edits, and what is said, in part, of each
 *  thing found. */
interface Plant {
  what: string;
  edits: Record<string, Array<[string, string]>>;
  expected: string[];
}

const ts_html = "html(markup: string, place: Place): void;";
// The directory a planted import begins at. Apart from the plant: tidy
// reads a relative import in any text of this file as this file's own.
const here = ".";

const ts_plants: Plant[] = [
  {
    what: "ts: an optional argument, declared",
    edits: { "items.ts": [[ts_html, "html(markup: string, place?: Place): void;"]] },
    expected: [
      "page.html(markup, place?): its argument place is optional",
      "page.html is declared to take (markup, place (optional))",
    ],
  },
  {
    what: "ts: any number of arguments, declared",
    edits: {
      "types.ts": [[
        "execute(sql: string, parameters: readonly unknown[], options: WriteOptions): void;",
        "execute(sql: string, ...parameters: unknown[]): void;",
      ]],
    },
    expected: [
      "write_db.execute(sql, ...parameters): its argument parameters is any number",
      "write_db.execute is declared to take (sql, parameters (any number))",
    ],
  },
  {
    what: "ts: a default, in the function behind a right declaration",
    edits: {
      "items.ts": [["html(markup: string, place: Place): void {",
        "html(markup: string, place: Place = {}): void {"]],
    },
    expected: ["and the function behind it takes (markup, place (with a default))"],
  },
  {
    what: "ts: any number, in the function behind a right declaration",
    edits: {
      "worker.ts": [
        ["= function (id, data) {", "= function (id, ...rest) {\n      const data = rest[0];"],
      ],
    },
    expected: ["worker.<name> is declared to take (id, data)"],
  },
  {
    what: "ts: a parameter the function behind leaves out",
    edits: {
      "prefetch_capture.ts": [
        ["= function (sql, parameters) {", "= function (sql) {\n      const parameters: any = [];"],
      ],
    },
    expected: [
      "prefetch_db.query is declared to take (sql, parameters)",
      "prefetch_db.query_all is declared to take (sql, parameters)",
    ],
  },
  {
    what: "ts: a default, in a function of no object",
    edits: {
      "pack.ts": [["function packDelete(name: string, options: Record<string, never>): void {",
        "function packDelete(name: string, options: Record<string, never> = {}): void {"]],
    },
    expected: ["pack_delete(name, options = ...): its argument options has a default"],
  },
  {
    what: "ts: a call hung on a function, as `pack.delete` was",
    edits: {
      "pack.ts": [["type Try<T> =", "pack.delete = (name: string, options: object): void => {};\ntype Try<T> ="]],
    },
    expected: ["pack.delete(name, options)"],
  },
  {
    what: "ts: an extra method",
    edits: {
      "items.ts": [
        [ts_html, `${ts_html}\n  title(text: string): void;`],
        ["    remove(selector: string): void {",
          "    title(text: string): void { void text; },\n    remove(selector: string): void {"],
      ],
    },
    expected: ["page.title(text) is not in the list"],
  },
  {
    what: "ts: an extra object, reached through a method's result",
    edits: {
      "types.ts": [
        ["export interface PrefetchQuery {\n",
          "export interface QueryPlan { explain(depth: number): string }\n" +
          "export interface PrefetchQuery {\n  readonly plan?: QueryPlan;\n"],
      ],
    },
    expected: ["query_plan.explain(depth) is not in the list", "query_plan.explain: no function"],
  },
  {
    what: "ts: a method missing",
    edits: {
      "types.ts": [["  int(name: string, n: number): number;\n", ""]],
    },
    expected: ["random.int(name, n) is in the list, and the SDK does not have it"],
  },
  {
    what: "ts: two arguments swapped",
    edits: {
      "types.ts": [["bytes(name: string, n: number): Uint8Array;",
        "bytes(n: number, name: string): Uint8Array;"]],
    },
    expected: [
      "random.bytes(n, name): its arguments are in another order",
      "random.bytes is declared to take (n, name)",
      "Property 'bytes' in type 'HandlerRandom' is not assignable",
      "Type 'HandlerRandom' is not assignable to type 'Random'",
    ],
  },
  {
    what: "ts: an argument renamed",
    edits: {
      "items.ts": [
        ["  remove(selector: string): void;", "  remove(element: string): void;"],
        ["    remove(selector: string): void {", "    remove(element: string): void {\n" +
          "      const selector = element;"],
      ],
    },
    expected: ["page.remove(element): its argument 1 is named element, and the list's selector"],
  },
  {
    what: "ts: a call declared two ways",
    edits: {
      "types.ts": [["  int(name: string, n: number): number;\n",
        "  int(name: string, n: number): number;\n  int(name: string, n: number): any;\n"]],
    },
    expected: ["random.int is declared 2 ways"],
  },
  {
    what: "ts: a word of the options renamed",
    edits: {
      "items.ts": [
        ["| { readonly prepend: string }", "| { readonly first: string }"],
      ],
    },
    expected: ["the words of place: append, first, before, after"],
  },
  {
    what: "ts: an export no one is told of",
    edits: {
      "index.ts": [["export { action }", `export { idBytes } from "${here}/worker.js";\nexport { action }`]],
    },
    expected: ["id_bytes(id) is not in the list"],
  },
];

const rust_html = "pub fn html(&mut self, markup: Html, place: Place<'_>)";
const rust_plants: Plant[] = [
  {
    what: "rust: an optional argument",
    edits: {
      "items.rs": [["pub fn remove(&mut self, selector: &str)",
        "pub fn remove(&mut self, selector: Option<&str>)"]],
    },
    expected: ["page.remove(selector?): its argument selector is optional"],
  },
  {
    what: "rust: an extra method",
    edits: {
      "items.rs": [[rust_html, "pub fn title(&mut self, text: &str) {\n        let _ = text;\n" +
        `    }\n\n    ${rust_html}`]],
    },
    expected: ["page.title(text) is not in the list"],
  },
  {
    what: "rust: a method missing (renamed)",
    edits: {
      "items.rs": [["pub fn remove(&mut self, selector", "pub fn take(&mut self, selector"]],
    },
    expected: [
      "page.take(selector) is not in the list",
      "page.remove(selector) is in the list, and the SDK does not have it",
    ],
  },
  {
    what: "rust: two arguments swapped",
    edits: {
      "random.rs": [["pub fn int(&self, name: &str, n: u64)",
        "pub fn int(&self, n: u64, name: &str)"]],
    },
    expected: ["random.int(n, name): its arguments are in another order"],
  },
  {
    what: "rust: a public module nothing reads",
    edits: { "lib.rs": [["mod boundary;", "pub mod boundary;"]] },
    expected: ["the module boundary is public"],
  },
];

async function main(): Promise<void> {
  // The tree as it is: nothing said.
  expect("ts: the SDK as it is", sayOf("ts", await tsSurface(root), exceptions.ts), []);
  for (const { what, edits, expected } of ts_plants) {
    const overlay = new Map(Object.entries(edits).map(([file, each]) => {
      const path = join(root, "packages/ts/src", file);
      return [path, edited(file, readFileSync(path, "utf8"), each)];
    }));
    expect(what, sayOf("ts", await tsSurface(root, overlay), exceptions.ts), expected);
  }

  mkdirSync(join(root, ".zig-cache/tmp"), { recursive: true });
  const work = mkdtempSync(join(root, ".zig-cache/tmp/surface-"));
  try {
    const crate = join(work, "kissly");
    cpSync(join(root, "packages/rust/sdk"), crate, { recursive: true });
    // The pin beside it, as in the tree: rustup looks upwards from the
    // crate for its toolchain, and finds the machine's default without it.
    const pin = "rust-toolchain.toml";
    cpSync(join(root, "packages/rust", pin), join(work, pin));
    const read = () => rustSurface(crate, root, join(work, "target"));
    expect("rust: the SDK as it is", sayOf("rust", read(), exceptions.rust), []);
    for (const { what, edits, expected } of rust_plants) {
      const kept = Object.keys(edits).map((file) =>
        [join(crate, "src", file), readFileSync(join(crate, "src", file), "utf8")] as const);
      for (const [file, each] of Object.entries(edits)) {
        const path = join(crate, "src", file);
        writeFileSync(path, edited(file, readFileSync(path, "utf8"), each));
      }
      expect(what, sayOf("rust", read(), exceptions.rust), expected);
      for (const [path, text] of kept) writeFileSync(path, text);
    }
  } finally {
    rmSync(work, { recursive: true });
  }

  others();
  console.log(`surface_check_test: ${passed} passed, ${failed} failed`);
  if (failed > 0) process.exit(1);
}

/** What is refused with no SDK read. */
function others(): void {
  expect("the packages as they are",
    directoriesCheck(["client", "compiler", "core", "kit", "pages", "vectors", "zig", "ts", "rust"]), []);
  expect("a new SDK nothing compares",
    directoriesCheck([
      "client", "compiler", "core", "kit", "pages", "vectors", "zig", "ts", "rust", "python",
    ]),
    ["packages/python: an SDK whose calls nothing compares"]);
  expect("an SDK gone",
    directoriesCheck(["client", "compiler", "core", "kit", "pages", "vectors", "zig", "ts"]),
    ["packages/rust: src/scripts/surface_check.ts names it, and it is gone"]);
  expect("an exception that no longer applies",
    unexcepted("ts", [], [{ kind: "extra", calls: ["page.title(text)"], reason: "once" }]),
    ['excepts "extra" page.title(text), and the SDK no longer differs so: take it out ("once")']);

  const refusal = (read: () => unknown): string[] => {
    try {
      read();
    } catch (error: any) {
      return [String(error.message)];
    }
    return [];
  };
  const listed = (before: string, after: string) => () =>
    listRead(edited(list_path, list_text, [[before, after]]));
  expect("an argument said to be optional in the list",
    refusal(listed('"html": ["markup", "place"]', '"html": ["markup", "place?"]')),
    ['page.html holds "place?"; an argument is a name in snake_case and nothing else']);
  expect("an argument that is more than a name in the list",
    refusal(listed('["markup", "place"]', '["markup", { "name": "place", "optional": true }]')),
    ['page.html holds {"name":"place","optional":true}']);
  expect("options that are not last in the list",
    refusal(listed('["markup", "place"]', '["place", "markup"]')),
    ["page.html: its options, place, are not last"]);
  expect("a key of the list's nothing reads",
    refusal(listed('"options": {', '"optional": {}, "options": {')),
    ["its keys are about,objects,optional,options"]);
  // What the adapter kit is told (`--kit=<sdk>`), for its rule `one-list`.
  const made_up: Surface = {
    calls: [{ object: "page", method: "made_up", arguments: [], at: "nowhere:1" }],
    options: {}, refused: [],
  };
  const extras = (lines: string[]) => lines.filter((line) => line.startsWith("kit: extra"));
  expect("the kit is told of a call on no row",
    extras(kitLines("some", list, made_up, [])), ["kit: extra page.made_up"]);
  expect("the kit is told of a kept exception as of any other difference",
    extras(kitLines("some", list, made_up,
      [{ kind: "extra", calls: [extras(kitLines("some", list, made_up, []))[0].slice(11)],
        reason: "kept" }])),
    ["(a kept exception)"]);
  expect("the kit is told how many calls were read",
    kitLines("some", list, made_up, []).slice(0, 1), ["kit: calls 1"]);
  expect("the kit is told when a directory has no reader",
    kitLines("some", list, null, []), ["kit: no reader for some"]);
  expect("an exception with no reason",
    refusal(() => exceptionsRead('{"ts":[{"kind":"extra","calls":["a()"],"reason":""}]}')),
    ["an exception is {"]);
}

main().catch((error) => {
  console.error(`surface_check_test: ${error?.stack ?? error}`);
  process.exit(1);
});
