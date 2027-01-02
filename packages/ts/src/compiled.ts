// The JavaScript of the project's handlers: what a process that runs them
// loads, and how it knows that it is of the files it says it is of.
//
// The build compiles each file of the copy of the handlers
// (`framework/run/`) by itself and writes the JavaScript beside it:
// `src/item.ts` and `src/item.ts.mjs`, one module each, as the project has
// them (compile.ts). `compiled.json`, written last, names every one with
// the SHA-256 of both. A process reads that list first, and then every
// file in it: a source or an output that is not the one listed, or is
// gone, is `handlers_stale`, and nothing is loaded. So the fingerprint,
// which is of the sources (fingerprint.ts), is of the code that runs.
//
// It is no defence against somebody who writes both: it is for what a
// copy that was cut short, a file edited in `framework/`, and a deploy of
// half a build leave.

import { createHash } from "node:crypto";
import { readFileSync } from "node:fs";
import { join } from "node:path";

/** In the copy's directory: written when everything it names is. */
export const compiled_name = "compiled.json";

/** In the same: the module that binds the handlers, which a process
 *  loads, without its ending. Its source is beside the copy
 *  (`handlers.generated.ts`, codegen.ts). */
export const registry_name = "handlers.generated";

/** The ending of each format, after the source's own name. */
export const endings = { esm: ".mjs", cjs: ".cjs" } as const;

export type Format = keyof typeof endings;

export interface CompiledFile {
  format: Format;
  /** SHA-256, in hex, of the file's bytes. */
  source: string;
  /** Of its JavaScript's, and of the map of it to the source. */
  output: string;
  map: string;
  /** What the JavaScript was made of: the source, where its imports lead,
   *  the compiler and its options. */
  made_of: string;
}

export interface CompiledList {
  /** By path from the copy's directory: the project's own paths. */
  files: Record<string, CompiledFile>;
  registry: CompiledFile;
  /** The modules that give a package's JSON, each with its SHA-256. */
  packages: Record<string, string>;
}

export function sha256(bytes: Uint8Array | string): string {
  return createHash("sha256").update(bytes).digest("hex");
}

/** The sources a list names, by path, as they were read and checked. */
export type Sources = ReadonlyMap<string, Buffer>;

/** Every file the build in `directory` (`framework`, or a copy of it)
 *  names is the one it made: its sources' bytes, by absolute path, and the
 *  module to load. Throws what to do when one is not. */
export function compiledCheck(directory: string): { sources: Sources; registry: string } {
  const run = join(directory, "run");
  let list: CompiledList;
  try {
    list = JSON.parse(readFileSync(join(run, compiled_name), "utf8"));
  } catch (error: any) {
    if (error?.code !== "ENOENT") throw stale(join(run, compiled_name), "it cannot be read");
    throw new Error("error[handlers_unbuilt]: the project has not been built here\n" +
      `  --> ${join(run, compiled_name)}\n` +
      "  = cause: there is no such file\n" +
      "  = help: `kissly build`, in the project's folder, writes it");
  }
  const sources = new Map<string, Buffer>();
  const one = (source: string, output: string, file: CompiledFile) => {
    sources.set(source, same(source, file.source));
    same(output + endings[file.format], file.output);
  };
  for (const [path, file] of Object.entries(list.files)) {
    one(join(run, path), join(run, path), file);
  }
  for (const [path, digest] of Object.entries(list.packages)) same(join(run, path), digest);
  const registry = join(run, registry_name);
  one(join(directory, `${registry_name}.ts`), registry, list.registry);
  return { sources, registry: registry + endings[list.registry.format] };
}

/** The bytes of `path`, whose SHA-256 is `digest`. */
function same(path: string, digest: string): Buffer {
  let bytes: Buffer;
  try {
    bytes = readFileSync(path);
  } catch {
    throw stale(path, "the build wrote it, and it is not there");
  }
  if (sha256(bytes) !== digest) throw stale(path, "it is not as the build wrote it");
  return bytes;
}

function stale(path: string, cause: string): Error {
  return new Error("error[handlers_stale]: what was built here is not whole\n" +
    `  --> ${path}\n  = cause: ${cause}\n` +
    "  = why: the handlers run as JavaScript the build made of them, and it is of these files " +
    "only when all are as it left them\n" +
    "  = help: `kissly build` writes it again");
}
