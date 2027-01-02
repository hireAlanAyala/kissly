// What was thrown, and where in the developer's own files.
//
// The files that run are the build's copy (`framework/run/`), whose lines
// are the project's own: the build rewrites literals on their own lines.
// What is loaded is each one's JavaScript (`src/item.ts.mjs`, compile.ts),
// whose map Node follows back to the copy.
// So a place in the copy is said as the project's file and line, which
// is the one to open: the next build writes the copy again, and a fix
// made in it is gone.
//
// What is thrown is thrown by the developer's line, by the SDK it
// called, or by Node: of the stack's frames the first in a file of the
// project's is the line to look at, whatever threw.

import { readFileSync, realpathSync } from "node:fs";
import { basename, dirname, join, relative, sep } from "node:path";
import { fileURLToPath } from "node:url";

/** The SDK's own files. They are in framework/node/ in a project, which
 *  node_modules/kissly is a link to, and this repository's tests
 *  run them from beside it. */
const sdk_directory = dirname(fileURLToPath(import.meta.url));

/** Its TypeScript, which its JavaScript (`js/`, bin/framework-build.mjs) is
 *  beside: the places in a stack are in the source, and the fingerprint is
 *  of it. */
export const sdk_source_directory = basename(sdk_directory) === "js"
  ? join(dirname(sdk_directory), "src") : sdk_directory;

/** Where the build's files are that this process runs, from the project's
 *  directory: `framework`, or the copy of it that `check` and `replay` run
 *  (src/build_lock.zig). */
export const build_directory = process.env.FRAMEWORK_BUILD ?? "framework";

/** The causes said after a message, each the last one's: Node's `fetch`
 *  has one, and a wrapper of a wrapper two. */
const causes_max = 4;

export function pathOf(text: string): string {
  const path = text.startsWith("file://") ? fileURLToPath(text) : text;
  return sourceNames(path.split("?")[0]);
}

/** `text` with each of the handlers' compiled files named as the file it
 *  was made of: `src/item.ts.mjs` is `src/item.ts`. */
export function sourceNames(text: string): string {
  return text.replaceAll(/(\.[cm]?[jt]s)\.[cm]js\b/g, "$1");
}

/** `path` from the project's directory, the copy's as the file it is a
 *  copy of. Null for a file that is not the project's. */
export function projectPath(path: string, project: string): string | null {
  const inside = relative(project, path).split(sep);
  if (inside[0] === ".." || inside.includes("node_modules")) return null;
  // The SDK, by its links followed (`sdk_directory`).
  if (inside[0] === "framework" && inside[1] === "node") return null;
  const own = inside.join("/");
  const copied = `${build_directory}/run/`;
  return own.startsWith(copied) ? own.slice(copied.length) : own;
}

/** `text` with the copy's paths as the project's own. */
export function ownPaths(text: string, project: string): string {
  return sourceNames(text).replaceAll(join(project, build_directory, "run") + sep, "")
    .replaceAll(project + sep, "");
}

/** The directory the project's files are named from, as the loader names
 *  them: its links followed. */
export function projectDirectory(): string {
  return realpathSync(process.cwd());
}

/** The places of errors whose stack does not hold them (`placeSet`). */
const places = new WeakMap<object, string>();

/** `error`, which the SDK made once the handler had returned, with the
 *  line of the project's it is about. */
export function placeSet<E extends Error>(error: E, place: string): E {
  if (place !== "") places.set(error, place);
  return error;
}

/** `to`, made again around `from`, with the place `from` was given. */
export function placeCarry(to: Error, from: unknown): void {
  const place = from !== null && typeof from === "object" ? places.get(from) : undefined;
  if (place !== undefined) places.set(to, place);
}

/** A place after the words it belongs to, on one line. */
export function placeSaid(place: string): string {
  return place === "" ? "" : ` (at ${place})`;
}

/** `src/job.ts:14:22`, the first of the project's lines in the stack of
 *  `error`; empty when it has none: a value that is no Error, or what
 *  the SDK refused once the handler had returned. */
export function thrownPlace(error: unknown): string {
  const given = error !== null && typeof error === "object" ? places.get(error) : undefined;
  if (given !== undefined) return given;
  const stack = (error as any)?.stack;
  if (typeof stack !== "string") return "";
  const project = projectDirectory();
  for (const match of stack.matchAll(/^ +at .*?((?:file:\/\/)?\/[^()\n]*):(\d+):(\d+)\)?$/gm)) {
    const path = pathOf(match[1]);
    if (dirname(path) === sdk_source_directory || dirname(path) === sdk_directory) continue;
    const own = projectPath(path, project);
    // What is generated is not the developer's to read.
    if (own === null || own.startsWith("framework/")) continue;
    return `${own}:${match[2]}:${match[3]}`;
  }
  return "";
}

/** `src/probe.ts:9:12`, where the route of `operation` returns its
 *  id: for a refusal made once `route` has returned, whose stack holds no
 *  line of the project's. The `id` its body returns, or, when it returns
 *  several, the function. Read from the files only when a request has
 *  failed; empty when they do not say. */
export function routeIdPlace(operation: string): string {
  try {
    const project = projectDirectory();
    const file = boundFile(project, `route__${operation}`);
    if (file === null) return "";
    const lines = readFileSync(join(project, file), "utf8").split("\n");
    const annotation = lines.findIndex((line) =>
      /^\s*\/\/ \[route\] \.(\w+)/.exec(line)?.[1] === operation);
    const start = declared(lines, annotation);
    if (annotation < 0 || start < 0) return "";
    // The function ends at the first line that is its closing brace.
    const end = lines.findIndex((line, at) => at > start && line.startsWith("}"));
    const found: string[] = [];
    let returned = false;
    for (let at = start; at < end; at++) {
      if (/\breturn\b/.test(lines[at])) returned = true;
      const key = returned ? /(?<![\w.$"'])id(?=\s*[:,}])/.exec(lines[at]) : null;
      if (key !== null) found.push(`${at + 1}:${key.index + 1}`);
    }
    const place = found.length === 1 ? found[0]
      : `${start + 1}:${lines[start].search(/\S/) + 1}`;
    return `${file}:${place}`;
  } catch {
    return "";
  }
}

/** The line an annotation's declaration begins on, whatever its form:
 *  the first under the annotation that is code. Blank lines and comments
 *  stand between them, a block comment of several lines too. -1 for
 *  none. */
function declared(lines: string[], annotation: number): number {
  if (annotation < 0) return -1;
  let block = false;
  for (let at = annotation + 1; at < lines.length; at++) {
    let rest = lines[at];
    // Each comment that begins the line is taken off it.
    for (;;) {
      if (block) {
        const end = rest.indexOf("*/");
        if (end < 0) { rest = ""; break; }
        rest = rest.slice(end + 2);
        block = false;
      }
      rest = rest.trimStart();
      if (!rest.startsWith("/*")) break;
      rest = rest.slice(2);
      block = true;
    }
    if (rest !== "" && !rest.startsWith("//")) return at;
  }
  return -1;
}

/** The file of the function that the registry imports as `alias`
 *  (codegen.ts), or null. */
function boundFile(project: string, alias: string): string | null {
  const registry = readFileSync(join(project, build_directory, "handlers.generated.ts"), "utf8");
  const bound = registry.split("\n").find((line) => line.includes(` as ${alias} }`));
  const file = bound === undefined ? null : /from "\.\/run\/([^"]+)"/.exec(bound);
  return file === null ? null : file[1];
}

/** `src/send_mail.ts:9:1`, where `worker` is declared, whatever form it
 *  has (the first line of code under its annotation): for a run that
 *  returned and named no action, whose stack holds no line of the
 *  project's. Which of its paths it took is not known: only that one of
 *  them names nothing. Read from the files only when a run has failed so;
 *  empty when they do not say. */
export function workerPlace(worker: string): string {
  try {
    const project = projectDirectory();
    const file = boundFile(project, `worker__${worker}`);
    if (file === null) return "";
    const lines = readFileSync(join(project, file), "utf8").split("\n");
    const annotation = lines.findIndex((line) =>
      /^\s*\/\/ \[worker\] \.(\w+)/.exec(line)?.[1] === worker);
    const start = declared(lines, annotation);
    if (annotation < 0 || start < 0) return "";
    return `${file}:${start + 1}:${lines[start].search(/\S/) + 1}`;
  } catch {
    return "";
  }
}

/** What was thrown, in words: an Error's message and those of its causes
 *  (Node's `fetch` says only "fetch failed", and why in the cause), any
 *  other value as itself, with what to throw to be told where. */
export function thrownWords(error: unknown): string {
  const message = (error as any)?.message;
  if (typeof message !== "string") {
    return `threw a value that is not an Error, ${shown(error)}: \`throw new Error("...")\` ` +
      "says where";
  }
  let words = message === "" ? String((error as any).name ?? "an Error with no message") : message;
  let cause = (error as any).cause;
  for (let count = 0; count < causes_max && cause !== undefined && cause !== null; count += 1) {
    words += `: ${causeWords(cause)}`;
    cause = cause.cause;
  }
  if (/^Failed to parse URL from .*\bundefined\b/.test(message)) {
    words += ". A part of the address is undefined: is an environment variable not set?";
  }
  return words;
}

/** One cause. A name with several addresses fails with an error for
 *  each, and no message of its own. */
function causeWords(cause: any): string {
  if (typeof cause?.message === "string" && cause.message !== "") return cause.message;
  if (Array.isArray(cause?.errors) && cause.errors.length > 0) {
    return cause.errors.slice(0, causes_max).map((one: any) => String(one?.message ?? one))
      .join(", ");
  }
  return shown(cause?.code ?? cause);
}

function shown(value: unknown): string {
  try {
    return String(JSON.stringify(value) ?? value);
  } catch {
    return `a value of type ${typeof value}`;
  }
}
