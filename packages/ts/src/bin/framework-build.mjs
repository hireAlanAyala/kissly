// framework-build — the one program `kissly build` starts by Node.
//
// Usage: node framework-build.mjs <what framework-codegen takes>
//        node framework-build.mjs            (the package alone)
//
// It makes the package's JavaScript (`js/`, beside `src/`) from its
// TypeScript, each file by itself, and then runs the package's own
// program from there (`framework-codegen`), in this process. Nothing
// else of the package is JavaScript as it is written: this is what has to
// run before there is any.
//
// A loader of TypeScript (tsx) did it as each program ran, and took 0.2 s
// of every save before the first line of ours. The compiler is the same:
// esbuild, the copy that tsx itself uses, so a project installs nothing
// more.
//
// `js/` is made again when a source, the compiler or an option changed,
// which `compiled.json` in it says, and only then. That list is taken away
// first and written last, so a run that was cut short leaves none, and the
// next makes all of it. Each file is put in place in one step: a process
// that loads them meanwhile finds the old one or the new, whole. Two
// builds are never here at once (`src/build_lock.zig`).

import { createHash } from "node:crypto";
import {
  mkdirSync, readdirSync, readFileSync, renameSync, rmSync, writeFileSync,
} from "node:fs";
import { createRequire } from "node:module";
import { dirname, join, relative, sep } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";

const source_directory = dirname(dirname(fileURLToPath(import.meta.url)));
const output_directory = join(dirname(source_directory), "js");
const list_path = join(output_directory, "compiled.json");

/** The compiler as tsx finds it: the packages of the project this is run
 *  in first, and this package's own. */
function compilerFind() {
  for (const from of [join(process.cwd(), "package.json"), import.meta.url]) {
    try {
      return createRequire(createRequire(from).resolve("tsx/package.json"))("esbuild");
    } catch {
      // Asked of the next.
    }
  }
  console.error("error[packages_missing]: the project's packages are not installed: esbuild " +
    "is not there\n  = help: `npm install`, in the project's folder");
  process.exit(1);
}

const sha = (bytes) => createHash("sha256").update(bytes).digest("hex");

/** Every file under `directory`, from it, with `/`, in one order. */
function filesUnder(directory) {
  return readdirSync(directory, { recursive: true, withFileTypes: true })
    .filter((entry) => entry.isFile())
    .map((entry) => relative(directory, join(entry.parentPath, entry.name)).split(sep).join("/"))
    .sort();
}

async function packageCompile() {
  const esbuild = compilerFind();
  const options = {
    bundle: false, format: "esm", platform: "node", target: "node22", keepNames: true,
    sourcemap: true, sourcesContent: false, charset: "utf8", tsconfigRaw: {},
  };
  const sources = filesUnder(source_directory).filter((path) => path.endsWith(".ts"));
  const made_of = sha(JSON.stringify([
    esbuild.version, options,
    sources.map((path) => [path, sha(readFileSync(join(source_directory, path)))]),
  ]));
  if (current(made_of)) return;

  rmSync(list_path, { force: true });
  const built = await esbuild.build({
    ...options, entryPoints: sources.map((path) => join(source_directory, path)),
    outdir: output_directory, outbase: source_directory, write: false, logLevel: "silent",
  });
  const outputs = {};
  for (const file of built.outputFiles) {
    const path = relative(output_directory, file.path).split(sep).join("/");
    mkdirSync(dirname(file.path), { recursive: true });
    writeFileSync(`${file.path}.next`, file.contents);
    renameSync(`${file.path}.next`, file.path);
    outputs[path] = sha(file.contents);
  }
  // What an older version had.
  for (const path of filesUnder(output_directory)) {
    if (outputs[path] === undefined) rmSync(join(output_directory, path));
  }
  writeFileSync(`${list_path}.next`, JSON.stringify({ made_of, outputs }, null, 1));
  renameSync(`${list_path}.next`, list_path);
}

/** Whether `js/` is whole and of these sources. */
function current(made_of) {
  try {
    const list = JSON.parse(readFileSync(list_path, "utf8"));
    return list.made_of === made_of && Object.entries(list.outputs).every(
      ([path, digest]) => sha(readFileSync(join(output_directory, path))) === digest);
  } catch {
    return false;
  }
}

await packageCompile();
if (process.argv.length > 2) {
  await import(pathToFileURL(join(output_directory, "bin/framework-codegen.js")).href);
}
