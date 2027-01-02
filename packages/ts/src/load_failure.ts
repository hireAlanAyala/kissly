// Why the project's handlers did not load, said as the build says what
// it refuses (docs/guide/build-errors.md): what went wrong, the
// developer's own file and line with a caret under it, why, and what to
// do.
//
// The build catches most of what stops a file from loading. What
// reaches here is what it does not look for: a package that is not
// installed, a syntax error its parser takes (a name declared twice), a
// name another module does not export, and code outside a file's
// functions that throws.
//
// Node says these in several shapes, and the file is in a different
// place in each: in the message (the loader's syntax errors, and
// "imported from"), in the first line of the stack (a missing export),
// in the stack's frames (a throw), or nowhere (a value thrown that is
// no Error, a regular expression that does not compile, a builtin that
// does not exist). In the last case it is looked for in the files the
// handlers are, which are the ones the generated module reaches.
//
// The files that run are the build's copy (`framework/run/`), whose
// lines are the project's own: the build rewrites literals on their own
// lines. So a place in the copy is said as the project's file and line.
// The source shown is the copy's, which is what was loaded: a file saved
// since the build may have another line there, and until the next build
// is done the same failure must read the same, or the server says it
// again. A line the build rewrote is not the developer's, and has other
// columns: its place is said without it.

import { existsSync, readFileSync, statSync, writeFileSync } from "node:fs";
import { dirname, join, relative } from "node:path";
import { SourceMap } from "node:module";
import { pathToFileURL } from "node:url";
import { importPattern, importResolve } from "./fingerprint.js";
import { build_directory, ownPaths, pathOf, projectPath, sourceNames } from "./place.js";

/** The most bytes of a failure's text. The server reads as many
 *  (`size_max`, src/dte/start_failure.zig) to say it once. The parts
 *  the framework writes are under 1 KiB; the rest is the message of what
 *  was thrown, which may be of any length and is cut. */
export const load_failure_size_max = 8 * 1024;

/** The most bytes of what was thrown, and of a line of source, that are
 *  shown: some screens of text, and a line of four times the usual
 *  width. Either past it is cut, with a mark. */
const thrown_size_max = 4 * 1024;
const source_line_max = 320;

/** The most places one failure shows: esbuild counts every error of a
 *  file, and the first few say what to fix. */
const places_max = 4;

/** A place in a file that ran: an absolute path, a line, and a column
 *  where one is known, from 1. */
interface Place {
  path: string;
  line: number | null;
  column: number | null;
  /** How many characters the caret underlines. */
  length: number;
  note: string;
}

interface Failure {
  /** Of the server's own list (`Name`, src/dte/start_error.zig). */
  name: "handlers_syntax" | "handlers_import" | "handlers_threw";
  title: string;
  places: Place[];
  why: string;
  help: string;
}

/** The text for `error`, thrown as the generated module at `genPath`
 *  (`<project>/framework/handlers.generated.ts`, its links followed, as
 *  the loader names files) was imported. */
export async function loadFailureText(error: unknown, genPath: string): Promise<string> {
  const project = join(dirname(genPath), relative(build_directory, "."));
  const failure = syntaxFailure(error, project) ??
    importFailure(error, project, genPath) ??
    await thrownFailure(error, project, genPath);
  const lines = [`error[${failure.name}]: ${failure.title}`];
  const places = failure.places.slice(0, places_max);
  for (const place of places) lines.push(...placeLines(place, project));
  // Under the last place's bar, as the build writes them.
  const mark = `${" ".repeat(String(places.at(-1)?.line ?? 0).length)} =`;
  if (failure.places.length > places_max) {
    lines.push(`${mark} and ${failure.places.length - places_max} more`);
  }
  // A message of several lines, whole: the title holds its first.
  const thrown = messageOf(error);
  if (thrown.includes("\n")) {
    lines.push(`${mark} thrown: ${cut(thrown, thrown_size_max).split("\n").join("\n    ")}`);
  }
  const cause = (error as any)?.cause;
  if (cause !== undefined && cause !== null) {
    lines.push(`${mark} cause: ${cut(thrownText(cause), thrown_size_max).split("\n").join("\n    ")}`);
  }
  // No place of the project's was found: all that is known of where.
  const stack = (error as any)?.stack;
  if (places.length === 0 && typeof stack === "string") {
    lines.push(`${mark} stack: ${ownPaths(cut(stack, thrown_size_max), project)}`);
  }
  lines.push(`${mark} why: ${failure.why}`, `${mark} help: ${failure.help}`);
  return cut(lines.join("\n"), load_failure_size_max);
}

// --- What went wrong ---

const why_whole = "the process that runs your handlers loads every file they are in before it " +
  "answers a request, so one that does not load stops them all";

/** What esbuild could not read as it made the handlers' JavaScript
 *  (compile.ts), said by the build: `errors` are its own. */
export function compileFailureText(
  errors: { text: string; location: null | {
    file: string; line: number; column: number; length: number;
  } }[], project: string, run: string,
): string {
  const places = errors.filter((error) => error.location !== null).slice(0, places_max)
    .map(({ text, location }) => {
      const path = relative(run, join(project, location!.file));
      return { path, line: location!.line, column: location!.column + 1,
        length: Math.max(1, location!.length), note: text };
    });
  const mark = `${" ".repeat(String(places.at(-1)?.line ?? 0).length)} =`;
  const lines = [`error[handlers_syntax]: a handler file is not valid JavaScript: ` +
    lineFirst(errors[0].text)];
  for (const place of places) {
    const copy = join(run, place.path);
    // As `placeLines`: a line the build rewrote is not the developer's.
    const own = textOf(join(project, place.path))?.split("\n")[place.line - 1];
    lines.push(...(own === textOf(copy)?.split("\n")[place.line - 1]
      ? sourceLines(place.path, copy, place)
      : [` --> ${place.path}:${place.line}: ${place.note}`]));
  }
  if (errors.length > places.length) lines.push(`${mark} and ${errors.length - places.length} more`);
  lines.push(`${mark} why: ${why_whole}`);
  lines.push(`${mark} help: ` + (errors.some(({ text }) => text.startsWith("Top-level await"))
    ? "write `\"type\": \"module\"` in package.json, or await it in the function that uses it"
    : "fix it there and save"));
  return cut(lines.join("\n"), load_failure_size_max);
}

/** What the engine could not read as JavaScript, and the build's compiler
 *  could. */
function syntaxFailure(error: unknown, project: string): Failure | null {
  const message = messageOf(error);
  // The engine's own names no file. Its message holds the expression.
  const expression = message.match(/^Invalid regular expression: (\/.*\/[a-z]*): /s);
  if ((error as any)?.name === "SyntaxError" && expression !== null &&
    frames(error, project).length === 0) {
    const place = textFind(project, expression[1]);
    if (place !== null) return syntaxError(message, [{ ...place, note: "does not compile" }]);
  }
  return null;
}

function syntaxError(text: string, places: Place[]): Failure {
  return {
    name: "handlers_syntax",
    title: `a handler file is not valid JavaScript: ${lineFirst(text)}`,
    places,
    why: why_whole,
    help: "fix it there and save",
  };
}

/** An import that finds no module, or a name its module does not have. */
function importFailure(error: unknown, project: string, genPath: string): Failure | null {
  const message = messageOf(error);
  const code = (error as any)?.code;

  if (code === "ERR_UNKNOWN_BUILTIN_MODULE") {
    const name = message.match(/: (\S+)$/)?.[1];
    if (name === undefined) return null;
    const place = importFind(filesOf(project), (specifier) => specifier === name);
    return {
      name: "handlers_import",
      title: `a handler file imports a module Node does not have: ${name}`,
      places: place === null ? [] : [{ ...place, note: "no such built-in module" }],
      why: why_whole,
      help: "correct the name; Node's own modules are `node:fs`, `node:crypto` and the others " +
        "in its documentation",
    };
  }

  // A package whose files are TypeScript: the build compiles the project's.
  const typescript = message.match(/(?:file:\/\/)?\/[^\s"']+\.[cm]?tsx?\b/)?.[0];
  if (/^ERR_(UNKNOWN_FILE_EXTENSION|UNSUPPORTED_(NODE_MODULES_TYPE_STRIPPING|TYPESCRIPT_SYNTAX))$/
    .test(String(code)) && typescript !== undefined) {
    const path = pathOf(typescript);
    const place = packageFind(project, path);
    return {
      name: "handlers_import",
      title: `a handler file imports a package that is TypeScript: ${ownPaths(path, project)}`,
      places: place === null ? [] : [{ ...place, note: "imported here" }],
      why: "the build makes JavaScript of the project's own files, and Node loads a package as " +
        "it is, which is JavaScript",
      help: "use the package's JavaScript, which its own build makes, or move the code into src/",
    };
  }

  const importerText = message.match(/ imported from (.+)$/m)?.[1];
  if (typeof code === "string" && importerText !== undefined) {
    const importer = pathOf(importerText);
    if (importer === genPath) return null;
    const missing = message.match(/^Cannot find package '([^']+)'/)?.[1] ?? null;
    if (missing !== null && !missing.startsWith("/") && projectPath(importer, project) !== null) {
      const place = importFind([importer], (specifier) => packageIs(specifier, missing));
      const listed = packageListed(project, missing);
      return {
        name: "handlers_import",
        title: `a handler file imports a package that is not installed: ${missing}`,
        places: [{
          ...(place ?? { path: importer, line: null, column: null, length: 0 }),
          note: `\`${missing}\` is not in node_modules/`,
        }],
        why: why_whole,
        help: listed
          ? "run `npm install` in the project's directory: package.json lists it, and it is " +
            "not installed here"
          : `run \`npm install ${missing}\` in the project's directory; if the name is ` +
            "misspelt, correct the import",
      };
    }
    // Any other the loader could not resolve: a path a package does not
    // export, or an import inside a package. The project's import that
    // leads there, when it is found.
    const url = (error as any)?.url;
    const target = typeof url === "string" ? pathOf(url) : null;
    const place = projectPath(importer, project) !== null
      ? importFind([importer], (specifier) => target !== null && specifier.startsWith(".")
        ? join(dirname(importer), specifier) === target
        : message.includes(`node_modules/${packageOf(specifier)}/`))
      : packageFind(project, importer);
    return {
      name: "handlers_import",
      title: `a handler file's import cannot be loaded: ${ownPaths(lineFirst(message), project)}`,
      places: place === null ? [] : [{ ...place, note: "imported here" }],
      why: why_whole,
      help: "correct the import, or the package it names; if a file was moved or deleted since " +
        "the last build, run `kissly build`",
    };
  }

  // Linking: the stack begins with the importer's place and its line,
  // with a caret, as Node writes it.
  const linked = stackOf(error)
    .match(/^((?:file:\/\/)?\/[^\n]*):(\d+)\n[^\n]*\n( *)\^+\n/);
  if ((error as any)?.name === "SyntaxError" && linked !== null) {
    const path = pathOf(linked[1]);
    if (projectPath(path, project) === null) return null;
    const name = message.match(/does not provide an export named '([^']+)'/)?.[1] ??
      message.match(/^Named export '([^']+)' not found/)?.[1];
    return {
      name: "handlers_import",
      title: name === undefined
        ? `a handler file's import cannot be loaded: ${lineFirst(message)}`
        : `a handler file imports a name its module does not export: ${name}`,
      places: [{
        ...linkedPlace(linked[1], Number(linked[2]), linked[3].length + 1, name),
        length: name === undefined || name === "default" ? 1 : name.length,
        note: lineFirst(message),
      }],
      why: why_whole,
      help: "export the name from that module, or correct it here; a type is imported with " +
        "`import type`",
    };
  }
  return null;
}

/** What a file's own code threw as it ran, outside its functions. */
async function thrownFailure(error: unknown, project: string, genPath: string): Promise<Failure> {
  const places: Place[] = [];
  const own = frames(error, project).filter((frame) => frame.path !== genPath);
  if (own.length > 0) {
    // Where it was thrown (or where the project called what threw), and
    // the line of the file, outside its functions, that led there.
    const first = own[0];
    const last = own[own.length - 1];
    places.push({ ...first, note: "thrown here" });
    if (last.path !== first.path || last.line !== first.line) {
      places.push({ ...last, note: "called from here, as the file loads" });
    }
  } else {
    // No Error, or none of the project's lines in it: the file whose
    // loading failed with it, and its import of the package it was
    // thrown in.
    const path = await fileThatThrew(error, project, genPath);
    if (path !== null) {
      const thrower = stackOf(error)
        .match(/node_modules\/((?:@[^/\n]+\/)?[^/\n]+)\/[^\n)]*/);
      const place = thrower === null ? null
        : importFind([path], (specifier) => packageIs(specifier, thrower[1]));
      places.push(place === null
        ? { path, line: null, column: null, length: 0, note: "" }
        : { ...place, note: `thrown as this package loaded, at ${thrower![0]}` });
    }
  }
  return {
    name: "handlers_threw",
    title: `a handler file threw as it loaded: ${lineFirst(thrownText(error))}`,
    places,
    why: "code outside a file's functions runs once, as the file loads, before any request is " +
      "answered; what it throws stops all your handlers",
    help: "give it what it needs (an environment variable, a file), or move it into the " +
      "function that uses it",
  };
}

// --- Where ---

/** The project's file that failed to load with `error`: each is asked
 *  for again, in the order they were evaluated (an import before its
 *  importer), and the first that fails so is it. The loader keeps what
 *  each came to, so none before it runs again, and none after it is
 *  asked. Null when none fails so. */
async function fileThatThrew(
  error: unknown, project: string, genPath: string,
): Promise<string | null> {
  for (const path of filesOf(project)) {
    if (path === genPath) continue;
    try {
      // What ran is the file the build made of it.
      await import(pathToFileURL(existsSync(`${path}.mjs`) ? `${path}.mjs` : `${path}.cjs`).href);
    } catch (e) {
      return Object.is(e, error) ? path : null;
    }
  }
  return null;
}

/** The files of the project that the generated module reaches by
 *  relative imports, each after those it imports, the module last. */
function filesOf(project: string): string[] {
  const files: string[] = [];
  const seen = new Set<string>();
  // Its own stack, not the engine's: a file is entered once, and left
  // when every import of it was.
  const open: { path: string; imports: string[] }[] = [];
  const enter = (path: string) => {
    if (seen.has(path)) return;
    seen.add(path);
    const text = textOf(path);
    if (text === null) return;
    const imports: string[] = [];
    for (const match of text.matchAll(importPattern)) {
      const target = importResolve(dirname(path), match[2]);
      if (target !== null && projectPath(target, project) !== null) imports.push(target);
    }
    open.push({ path, imports: imports.reverse() });
  };
  enter(join(project, build_directory, "handlers.generated.ts"));
  while (open.length > 0) {
    const top = open[open.length - 1];
    const next = top.imports.pop();
    if (next !== undefined) {
      enter(next);
    } else {
      files.push(top.path);
      open.pop();
    }
  }
  return files;
}

type Found = Omit<Place, "note">;

/** The place in the source of one in the file the build made of it, which
 *  `text` names: where the import is, and in it `name`. Node gives the
 *  place of a link that failed as that of what it loaded, whatever maps
 *  there are. */
function linkedPlace(text: string, line: number, column: number, name?: string): Found {
  const path = pathOf(text);
  const given = { path, line, column, length: 1 };
  try {
    const url = new URL(text.startsWith("file:") ? text : pathToFileURL(text));
    const map = new SourceMap(JSON.parse(readFileSync(`${url.pathname}.map`, "utf8")));
    const entry = map.findEntry(line - 1, column - 1);
    if (!("originalLine" in entry)) return given;
    const source = readFileSync(path, "utf8");
    const lines = source.split("\n");
    const start = lines.slice(0, entry.originalLine).join("\n").length +
      (entry.originalLine > 0 ? 1 : 0) + entry.originalColumn;
    const at = name === undefined ? -1 : source.indexOf(name, start);
    return placeAt(path, source, at < 0 ? start : at);
  } catch {
    return given;
  }
}

/** The first import in `files` whose module `is` the one. */
function importFind(files: string[], is: (specifier: string) => boolean): Found | null {
  const specifiers = /(?:\bfrom\s*|\bimport\s*\(?\s*)(["'])([^"'\n]+)\1/g;
  for (const path of files) {
    const text = textOf(path);
    if (text === null) continue;
    for (const match of text.matchAll(specifiers)) {
      if (!is(match[2])) continue;
      const at = match.index + match[0].length - match[2].length - 2;
      const line = text.lastIndexOf("\n", at) + 1;
      // One in a comment imports nothing.
      if (/^\s*(\/\/|\/?\*)/.test(text.slice(line, at))) continue;
      return { ...placeAt(path, text, at), length: match[2].length + 2 };
    }
  }
  return null;
}

/** The project's import of the package that `path` is a file of. */
function packageFind(project: string, path: string): Found | null {
  const name = path.match(/.*\/node_modules\/((?:@[^/]+\/)?[^/]+)\//)?.[1];
  if (name === undefined) return null;
  return importFind(filesOf(project), (specifier) => packageIs(specifier, name));
}

/** Where `wanted` is written in the project's files. Null when it is
 *  nowhere, or in more than one place: which is not known. */
function textFind(project: string, wanted: string): Found | null {
  let found: Found | null = null;
  for (const path of filesOf(project)) {
    const text = textOf(path);
    if (text === null) continue;
    const at = text.indexOf(wanted);
    if (at < 0) continue;
    if (found !== null || text.indexOf(wanted, at + 1) >= 0) return null;
    found = { ...placeAt(path, text, at), length: wanted.length };
  }
  return found;
}

function placeAt(path: string, text: string, at: number): Found {
  const start = text.lastIndexOf("\n", at - 1) + 1;
  return { path, line: text.slice(0, at).split("\n").length, column: at - start + 1, length: 1 };
}

/** The stack's frames in the files the handlers are, the innermost
 *  first. */
function frames(error: unknown, project: string): Found[] {
  const files = new Set(filesOf(project));
  const found: Found[] = [];
  const stack = stackOf(error);
  for (const match of stack.matchAll(/^ +at .*?((?:file:\/\/)?\/[^()\n]*):(\d+):(\d+)\)?$/gm)) {
    const path = pathOf(match[1]);
    if (!files.has(path)) continue;
    found.push({ path, line: Number(match[2]), column: Number(match[3]), length: 1 });
  }
  return found;
}

function packageOf(specifier: string): string {
  return specifier.split("/").slice(0, specifier.startsWith("@") ? 2 : 1).join("/");
}

function packageIs(specifier: string, name: string): boolean {
  return packageOf(specifier) === name;
}

/** Whether the project's package.json asks for the package. */
function packageListed(project: string, name: string): boolean {
  try {
    const manifest = JSON.parse(readFileSync(join(project, "package.json"), "utf8"));
    return ["dependencies", "devDependencies", "optionalDependencies"].some((kind) =>
      typeof manifest[kind] === "object" && manifest[kind] !== null &&
      Object.hasOwn(manifest[kind], name));
  } catch {
    return false;
  }
}

function textOf(path: string): string | null {
  try {
    return readFileSync(path, "utf8");
  } catch {
    return null;
  }
}

// --- In words ---

/** The place as the build writes one: `-->`, the line above, the line,
 *  and a caret under what is meant. */
function placeLines(place: Place, project: string): string[] {
  const path = projectPath(place.path, project) ?? place.path;
  if (place.line === null) return [` --> ${path}${place.note === "" ? "" : `: ${place.note}`}`];
  const number = place.line;
  const ran = textOf(place.path)?.split("\n");
  const source = ran?.[number - 1];
  if (source === undefined || rewritten(place.path, join(project, path), number)) {
    return [` --> ${path}:${number}: ${place.note}`];
  }
  return sourceLines(path, place.path, { ...place, line: number });
}

/** A place whose line is shown, from the file at `from`. */
function sourceLines(path: string, from: string, place: Place & { line: number }): string[] {
  const number = place.line;
  const ran = textOf(from)?.split("\n") ?? [];
  const source = ran[number - 1] ?? "";
  const pad = " ".repeat(String(number).length);
  const column = Math.min(place.column ?? 1, source.length + 1);
  const lines = [`${pad}--> ${path}:${number}:${column}`, `${pad} |`];
  const above = ran[number - 2];
  if (above !== undefined && above.trim() !== "") {
    lines.push(`${String(number - 1).padStart(pad.length)} | ${cut(above, source_line_max)}`);
  }
  lines.push(`${number} | ${cut(source, source_line_max)}`);
  if (column <= source_line_max) {
    // A tab stays one, so that the caret stands under its character.
    const before = source.slice(0, column - 1).replace(/[^\t]/g, " ");
    const length = Math.max(1, Math.min(place.length, source.length - column + 1));
    lines.push(`${pad} | ${before}${"^".repeat(length)} ${place.note}`);
  } else {
    lines.push(`${pad} = ${place.note}`);
  }
  lines.push(`${pad} |`);
  return lines;
}

/** Whether the build rewrote this line of the copy at `path`: it is not
 *  the line of the project's own file, which has as many lines as the
 *  copy (the build keeps every line where it was: `rewrite`,
 *  src/client_build.zig) and was not saved since. One that is not there
 *  (a server's image may not hold it) tells nothing: the copy's line is
 *  shown. Nor does one with another count of lines, which was saved
 *  since, whatever its time says: a save in place can be read empty with
 *  the time it had before (seen on Linux's ext4, which sets a truncation's
 *  size before its time). Taken for a rewritten line, the same failure
 *  read otherwise as a fix was saved, and was said again. */
function rewritten(path: string, own: string, line: number): boolean {
  const copy = textOf(path)?.split("\n");
  const project = textOf(own)?.split("\n");
  if (copy === undefined || project === undefined) return false;
  if (project.length !== copy.length) return false;
  try {
    return copy[line - 1] !== project[line - 1] &&
      statSync(own).mtimeMs <= statSync(path).mtimeMs;
  } catch {
    return false;
  }
}

function stackOf(error: unknown): string {
  return String((error as any)?.stack ?? "");
}

function messageOf(error: unknown): string {
  return error instanceof Error ? sourceNames(error.message) : "";
}

/** What was thrown, as a line begins with it: an Error by its name and
 *  message, anything else as itself. */
function thrownText(error: unknown): string {
  if (error instanceof Error) return `${error.name}: ${error.message}`;
  try {
    return `${typeof error === "string" ? JSON.stringify(error) : String(error)}, not an Error`;
  } catch {
    return `${typeof error}, not an Error`;
  }
}

/** Leave `text`, why this process could not start, with the server that
 *  started it: in the file it named (`FRAMEWORK_START_FAILURE`), which it
 *  reads as this process ends, so that it says one reason once however
 *  many processes fail for it. The server made the file: one that is not
 *  there (no server that makes one, or another file system) is not
 *  made, and the reason is printed here. */
export function startFailureSay(text: string): void {
  const path = process.env.FRAMEWORK_START_FAILURE;
  if (path !== undefined) {
    try {
      writeFileSync(path, text, { flag: "r+" });
      return;
    } catch {
      // Printed instead.
    }
  }
  console.error(text);
}

function lineFirst(text: string): string {
  return cut(text.split("\n")[0], source_line_max);
}

/** The first `size_max` bytes of `text`, whole characters, marked when
 *  that is not all of it. */
function cut(text: string, size_max: number): string {
  const bytes = Buffer.from(text, "utf8");
  if (bytes.length <= size_max) return text;
  const mark = " [cut]";
  let end = size_max - mark.length;
  while ((bytes[end] & 0xc0) === 0x80) end -= 1;
  return bytes.subarray(0, end).toString("utf8") + mark;
}
