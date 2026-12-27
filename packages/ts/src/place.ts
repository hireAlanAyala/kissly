// What was thrown, and where in the developer's own files.
//
// The files that run are the build's copy (`tigerweb/run/`), whose lines
// are the project's own: the build rewrites literals on their own lines.
// So a place in the copy is said as the project's file and line, which
// is the one to open: the next build writes the copy again, and a fix
// made in it is gone.
//
// What is thrown is thrown by the developer's line, by the SDK it
// called, or by Node: of the stack's frames the first in a file of the
// project's is the line to look at, whatever threw.

import { realpathSync } from "node:fs";
import { dirname, join, relative, sep } from "node:path";
import { fileURLToPath } from "node:url";

/** The SDK's own files. They are under node_modules/ in a project, and
 *  this repository's tests run them from beside it. */
const sdk_directory = dirname(fileURLToPath(import.meta.url));

/** The causes said after a message, each the last one's: Node's `fetch`
 *  has one, and a wrapper of a wrapper two. */
const causes_max = 4;

export function pathOf(text: string): string {
  const path = text.startsWith("file://") ? fileURLToPath(text) : text;
  return path.split("?")[0];
}

/** `path` from the project's directory, the copy's as the file it is a
 *  copy of. Null for a file that is not the project's. */
export function projectPath(path: string, project: string): string | null {
  const inside = relative(project, path).split(sep);
  if (inside[0] === ".." || inside.includes("node_modules")) return null;
  if (inside[0] === "tigerweb" && inside[1] === "run") inside.splice(0, 2);
  return inside.join("/");
}

/** `text` with the copy's paths as the project's own. */
export function ownPaths(text: string, project: string): string {
  return text.replaceAll(join(project, "tigerweb/run") + sep, "").replaceAll(project + sep, "");
}

/** The directory the project's files are named from, as the loader names
 *  them: its links followed. */
export function projectDirectory(): string {
  return realpathSync(process.cwd());
}

/** " (at src/job.ts:14:22)", the first of the project's lines in the
 *  stack of `error`; empty when it has none: a value that is no Error,
 *  or what the SDK refused once the handler had returned. */
export function thrownPlace(error: unknown): string {
  const stack = (error as any)?.stack;
  if (typeof stack !== "string") return "";
  const project = projectDirectory();
  for (const match of stack.matchAll(/^ +at .*?((?:file:\/\/)?\/[^()\n]*):(\d+):(\d+)\)?$/gm)) {
    const path = pathOf(match[1]);
    if (dirname(path) === sdk_directory) continue;
    const own = projectPath(path, project);
    // What is generated is not the developer's to read.
    if (own === null || own.startsWith("tigerweb/")) continue;
    return ` (at ${own}:${match[2]}:${match[3]})`;
  }
  return "";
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
