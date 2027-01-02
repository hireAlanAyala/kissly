// Every SDK's calls, held to the one list of them,
// packages/vectors/surface.json (docs/internal/decision-one-call-shape.md).
//
//   npx --no -- tsx src/scripts/surface_check.ts
//
// (`zig build test-surface` in the gates; CI's core job.) It fails, and
// names the call, when an SDK's public surface and the list differ
// either way: a call the SDK does not have, one the list does not have,
// an argument more or fewer, in another order or of another name, and an
// argument that is optional, has a default or is any number. It fails
// too on a directory under packages/ that is neither an SDK compared
// here nor said not to be one, and on an exception
// (packages/vectors/surface_exceptions.json) that no longer applies.
//
// Each SDK is read by its own language's compiler, never by its text:
//
// - TypeScript (surface_ts.ts): the declarations reachable from
//   packages/ts/src/index.ts, by the TypeScript compiler; then the
//   functions that implement them; then the objects themselves.
// - Rust (surface_rust.ts): what the crate's root and its prelude make
//   public, by rustdoc on the pinned toolchain.
//
// A new SDK is a new entry of `sdks` below, with a reader of its own
// that returns `Call`s. What a reader cannot see is said in its file.

import { existsSync, readdirSync, readFileSync } from "node:fs";
import { join } from "node:path";
import { rustSurface } from "./surface_rust.js";
import { tsSurface } from "./surface_ts.js";

/** One argument as an SDK declares it. `loose` is why the call can be
 *  made without it, or with several of it, or null. */
export interface Argument {
  name: string;
  loose: "optional" | "with a default" | "any number" | null;
}

/** One call an SDK gives a developer. */
export interface Call {
  /** An object of the list's, or the SDK's own type's name. */
  object: string;
  method: string;
  arguments: Argument[];
  /** The file and line that declare it. */
  at: string;
}

/** What an SDK is found to be: its calls, and what its reader refuses
 *  whatever the list says (each a sentence). */
export interface Surface {
  calls: Call[];
  /** The words inside each argument that is options, by its name; null
   *  for an SDK whose reader finds the argument nowhere. */
  options: Record<string, string[] | null>;
  refused: string[];
}

export interface List {
  objects: Record<string, Record<string, string[]>>;
  options: Record<string, string[]>;
}

/** What differs, in the words an exception names it by. */
export interface Finding {
  kind: "missing" | "extra" | "differs";
  /** The call: the SDK's, or the list's when the SDK has none. */
  call: string;
  says: string;
}

export interface Exception { kind: Finding["kind"]; calls: string[]; reason: string }

export const list_path = "packages/vectors/surface.json";
export const exceptions_path = "packages/vectors/surface_exceptions.json";

/** Each directory under packages/ that is an SDK, and its reader. */
const sdks: Record<string, (root: string) => Promise<Surface> | Surface> = {
  ts: (root) => tsSurface(root),
  rust: (root) =>
    rustSurface(join(root, "packages/rust/sdk"), root, join(root, ".zig-cache/engine-surface")),
};

/** Each that is not, and what it is. */
const not_sdks: Record<string, string> = {
  client: "the browser's engine and the build of a page's scripts",
  compiler: "the facts a build keeps of a project; no handler calls it",
  kit: "the adapter kit: the rules, the app and the controls every adapter is run against; no " +
    "handler calls it",
  core: "the hand-over of calls that adapters are built on, with a C header; no handler calls it",
  pages: "the pages of `kissly check`, which run a page's own code in node; no handler calls it",
  vectors: "the values every language is checked against",
  zig: "an SDK that is working and not official: its reader is owed before it is, and until " +
    "then its names are a list of their own (packages/zig/test/names_test.zig)",
};

const name_pattern = /^[a-z][a-z0-9_]*$/;

function objectOf(value: unknown, what: string): Record<string, unknown> {
  if (value === null || typeof value !== "object" || Array.isArray(value)) {
    throw new Error(`${list_path}: ${what} is not an object`);
  }
  return value as Record<string, unknown>;
}

function namesOf(value: unknown, what: string): string[] {
  if (!Array.isArray(value)) throw new Error(`${list_path}: ${what} is not a list of names`);
  for (const name of value) {
    if (typeof name !== "string" || !name_pattern.test(name)) {
      throw new Error(
        `${list_path}: ${what} holds ${JSON.stringify(name)}; an argument is a name in ` +
        `snake_case and nothing else: none is optional`);
    }
  }
  if (new Set(value).size !== value.length) throw new Error(`${list_path}: ${what} repeats a name`);
  return value;
}

/** The list, read strictly: a key or a value it does not define is
 *  refused, so nothing can be said in it that this does not check. */
export function listRead(text: string): List {
  const whole = objectOf(JSON.parse(text), "the file");
  const keys = Object.keys(whole).join();
  if (keys !== "about,objects,options") {
    throw new Error(`${list_path}: its keys are ${keys}; they are about, objects and options`);
  }
  const objects: List["objects"] = {};
  for (const [object, methods] of Object.entries(objectOf(whole.objects, "objects"))) {
    if (!name_pattern.test(object)) throw new Error(`${list_path}: the object ${object}`);
    objects[object] = {};
    for (const [method, given] of Object.entries(objectOf(methods, object))) {
      if (method !== "<name>" && !name_pattern.test(method)) {
        throw new Error(`${list_path}: ${object}.${method}: a method is a name in snake_case`);
      }
      objects[object][method] = namesOf(given, `${object}.${method}`);
    }
  }
  const options: List["options"] = {};
  for (const [name, words] of Object.entries(objectOf(whole.options, "options"))) {
    options[name] = namesOf(words, `options.${name}`);
    for (const [object, methods] of Object.entries(objects)) {
      for (const [method, given] of Object.entries(methods)) {
        if (given.includes(name) && given[given.length - 1] !== name) {
          throw new Error(`${list_path}: ${object}.${method}: its options, ${name}, are not last`);
        }
      }
    }
  }
  return { objects, options };
}

/** The exceptions of every SDK, read strictly. */
export function exceptionsRead(text: string): Record<string, Exception[]> {
  const whole = JSON.parse(text);
  const read: Record<string, Exception[]> = {};
  for (const [sdk, entries] of Object.entries(whole)) {
    if (sdk === "about") continue;
    if (sdks[sdk] === undefined) throw new Error(`${exceptions_path}: ${sdk} is no SDK compared`);
    read[sdk] = entries as Exception[];
    for (const entry of read[sdk]) {
      const shape = Object.keys(entry).join() === "kind,calls,reason" &&
        ["missing", "extra", "differs"].includes(entry.kind) &&
        Array.isArray(entry.calls) && entry.calls.length > 0 &&
        entry.calls.every((call) => typeof call === "string") &&
        typeof entry.reason === "string" && entry.reason.length > 0;
      if (!shape) {
        throw new Error(
          `${exceptions_path}: ${sdk}: an exception is { "kind": "missing", "extra" or ` +
          `"differs", "calls": [...], "reason": "..." }; got ${JSON.stringify(entry)}`);
      }
    }
  }
  return read;
}

function callName(object: string, method: string): string {
  return object === "functions" ? method : `${object}.${method}`;
}

function listedText(object: string, method: string, given: string[]): string {
  return `${callName(object, method)}(${given.join(", ")})`;
}

export function callText(call: Call): string {
  const given = call.arguments.map(({ name, loose }) => {
    if (loose === "optional") return `${name}?`;
    if (loose === "with a default") return `${name} = ...`;
    return loose === "any number" ? `...${name}` : name;
  });
  return `${callName(call.object, call.method)}(${given.join(", ")})`;
}

/** What is wrong with a call of the list's, in one sentence, or null. */
function difference(call: Call, listed: string[]): string | null {
  const loose = call.arguments.find((argument) => argument.loose !== null);
  if (loose !== undefined) {
    const what = {
      optional: "is optional", "with a default": "has a default", "any number": "is any number",
    }[loose.loose!];
    return `its argument ${loose.name} ${what}, and none may be: a call takes the same ` +
      `arguments every time, the empty ones given empty`;
  }
  const given = call.arguments.map(({ name }) => name);
  if (given.join() === listed.join()) return null;
  if (given.length !== listed.length) {
    return `it takes ${given.length} argument(s) and the list's takes ${listed.length}`;
  }
  if ([...given].sort().join() === [...listed].sort().join()) {
    return "its arguments are in another order";
  }
  const at = given.findIndex((name, index) => name !== listed[index]);
  return `its argument ${at + 1} is named ${given[at]}, and the list's ${listed[at]}`;
}

/** Everything that differs between an SDK's calls and the list. */
export function compare(list: List, surface: Surface): Finding[] {
  const findings: Finding[] = [];
  const met = new Set<string>();
  for (const call of surface.calls) {
    const name = callName(call.object, call.method);
    const listed = list.objects[call.object]?.[call.method];
    const text = callText(call);
    if (listed === undefined) {
      findings.push({
        kind: "extra", call: text,
        says: `${text} is not in the list (${call.at}). A call is added there, for every ` +
          `language at once`,
      });
      continue;
    }
    met.add(name);
    const why = difference(call, listed);
    if (why === null) continue;
    findings.push({
      kind: "differs", call: text,
      says: `${text}: ${why}. The list has ${listedText(call.object, call.method, listed)} ` +
        `(${call.at})`,
    });
  }
  for (const [object, methods] of Object.entries(list.objects)) {
    for (const [method, given] of Object.entries(methods)) {
      if (met.has(callName(object, method))) continue;
      const text = listedText(object, method, given);
      findings.push({
        kind: "missing", call: text, says: `${text} is in the list, and the SDK does not have it`,
      });
    }
  }
  for (const [name, words] of Object.entries(list.options)) {
    const given = surface.options[name] ?? null;
    if (given !== null && given.join() === words.join()) continue;
    const text = `${name}: ${given === null ? "none" : given.join(", ")}`;
    findings.push({
      kind: "differs", call: text,
      says: `the words of ${text}. The list has ${words.join(", ")}`,
    });
  }
  return findings;
}

/** The findings no exception names, and the exceptions that name none. */
export function unexcepted(
  sdk: string, findings: Finding[], exceptions: Exception[],
): string[] {
  const left = new Map(findings.map((found) => [`${found.kind} ${found.call}`, found]));
  const said: string[] = [];
  for (const { kind, calls, reason } of exceptions) {
    for (const call of calls) {
      if (left.delete(`${kind} ${call}`)) continue;
      said.push(
        `${sdk}: ${exceptions_path} excepts "${kind}" ${call}, and the SDK no longer differs so: ` +
        `take it out ("${reason}")`);
    }
  }
  return [...[...left.values()].map((found) => `${sdk}: ${found.says}`), ...said];
}

/** Each directory under packages/ nothing here knows, and each known
 *  one that is gone. */
export function directoriesCheck(directories: string[]): string[] {
  const said: string[] = [];
  const known = new Set([...Object.keys(sdks), ...Object.keys(not_sdks)]);
  for (const directory of directories) {
    if (known.has(directory)) continue;
    said.push(
      `packages/${directory}: an SDK whose calls nothing compares with ${list_path}. Give it a ` +
      `reader in src/scripts/surface_check.ts (\`sdks\`), or say there what it is (\`not_sdks\`)`);
  }
  for (const directory of known) {
    if (directories.includes(directory)) continue;
    said.push(`packages/${directory}: src/scripts/surface_check.ts names it, and it is gone`);
  }
  return said;
}

/** What the adapter kit is told of one SDK (`--kit=<directory under
 *  packages/>`; `src/kit_forms.zig`, `surface_finding`, reads it): how
 *  many calls it has, and each way it is not the list, an exception or
 *  not. To the kit an exception is a difference like any other: it names
 *  what an adapter does not meet, whatever the reason. A line a call: the
 *  call's own text, never a file's line, which moves. */
export function kitLines(
  sdk: string, list: List, surface: Surface | null, exceptions: Exception[],
): string[] {
  if (surface === null) return [`kit: no reader for ${sdk}`];
  const lines = [`kit: calls ${surface.calls.length}`];
  for (const text of surface.refused) lines.push(`kit: refused ${text.split("\n")[0]}`);
  const excepted = new Set(
    exceptions.flatMap(({ kind, calls }) => calls.map((call) => `${kind} ${call}`)));
  for (const found of compare(list, surface)) {
    const kept = excepted.has(`${found.kind} ${found.call}`) ? " (a kept exception)" : "";
    lines.push(`kit: ${found.kind} ${found.call}${kept}`);
  }
  return lines;
}

async function main(): Promise<void> {
  const root = process.cwd();
  if (!existsSync(join(root, list_path))) {
    throw new Error(`run from the repository's root: no ${list_path} here`);
  }
  const list = listRead(readFileSync(join(root, list_path), "utf8"));
  const exceptions = exceptionsRead(readFileSync(join(root, exceptions_path), "utf8"));
  const kit = process.argv.find((argument) => argument.startsWith("--kit="))?.slice(6);
  if (kit !== undefined) {
    const read = Object.hasOwn(sdks, kit) ? sdks[kit] : null;
    const surface = read === null ? null : await read(root);
    for (const line of kitLines(kit, list, surface, exceptions[kit] ?? [])) console.log(line);
    return;
  }
  const directories = readdirSync(join(root, "packages"), { withFileTypes: true })
    .filter((entry) => entry.isDirectory()).map((entry) => entry.name);
  const said = directoriesCheck(directories);
  const counts: string[] = [];
  for (const [sdk, read] of Object.entries(sdks)) {
    const surface = await read(root);
    said.push(...surface.refused.map((text) => `${sdk}: ${text}`));
    const excepted = exceptions[sdk] ?? [];
    said.push(...unexcepted(sdk, compare(list, surface), excepted));
    const excepted_count = excepted.reduce((sum, { calls }) => sum + calls.length, 0);
    counts.push(`${sdk} ${surface.calls.length} (${excepted_count} excepted)`);
  }
  if (said.length > 0) {
    console.error(`The SDKs' calls are not the ones ${list_path} lists`);
    console.error("(docs/internal/decision-one-call-shape.md):\n");
    for (const text of said) console.error(`  ${text}\n`);
    process.exit(1);
  }
  console.log(`surface_check: each SDK's calls are the list's: ${counts.join(", ")}`);
}

if (process.argv[1]?.endsWith("surface_check.ts")) {
  main().catch((error) => {
    console.error(`surface_check: ${error?.stack ?? error}`);
    process.exit(1);
  });
}
