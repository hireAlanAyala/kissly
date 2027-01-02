// The handlers' JavaScript, made by the build: each file of their copy by
// itself (`framework/run/src/item.ts` gives `src/item.ts.mjs`), and the
// module that binds them. Every process that runs handlers loads it, under
// `dev`, `start`, `replay`, `repl` and `check` alike, with Node's own
// loader (compiled.ts).
//
// A loader of TypeScript in the process (tsx) compiled each file as it was
// imported, at every start: 1.1 s for 900 actions, and 0.2 s for a
// project of any size before the first. Here a file that did not change
// since the last build is taken from it.
//
// Not one file of them all (a bundle), which would load sooner still: put
// together by esbuild, a `const` read before its module ran is `undefined`
// where the language throws, packages run before the project's own files,
// and `import.meta.url` is another directory. Each of those is a wrong
// page and no error. File by file the modules are the project's own, and
// Node links, orders and names them as it did.
//
// Only an import's path is changed, to the file it names: `./item` and
// `./item.js` are `./item.ts.mjs`. Where each path is and where it leads is
// what the build's parser read (`imports.json`, src/annotation_imports.zig).
// esbuild, which parses the file again, lists the imports of what it wrote,
// and one that leads to no file of this build stops it here.
//
// A module is ESM or CommonJS as Node says by its name and the
// `package.json` above it; a file of a project that is not
// `"type": "module"` is CommonJS, with `require` and `__dirname`, as it was
// under tsx. What Node does not do for a module and tsx did is written out:
// a package's file named without its ending, and its JSON
// (`packageTarget`).

import {
  copyFileSync, existsSync, linkSync, mkdirSync, readFileSync, realpathSync, writeFileSync,
} from "node:fs";
import { createRequire } from "node:module";
import { dirname, isAbsolute, join, posix, relative, resolve, sep } from "node:path";
import {
  compiled_name, endings, registry_name, sha256, type CompiledFile, type CompiledList, type Format,
} from "./compiled.js";
import { compileFailureText } from "./load_failure.js";

/** In the copy's directory, the build's: each file of code, and where its
 *  imports are in it, in bytes, quotes included. An import of the
 *  project's has the file it leads to; a package's has its name. */
export const imports_name = "imports.json";

export interface ImportPlace {
  start: number;
  end: number;
  file?: string;
  package?: string;
}

export type Imports = Record<string, ImportPlace[]>;

/** What was refused, said already as the build says it. */
export class CompileError extends Error {}

/** What no project can cause. */
function fault(text: string): Error {
  return new Error(`error[build_fault]: the handlers were not compiled: ${text}\n` +
    "  = help: this is a fault of Kissly, not of your project: report it, with these lines");
}

/** One file to make. */
interface Work {
  /** From the copy's directory; the registry's is `registry_name`. */
  path: string;
  /** The source's own name, which a place in it is said by. */
  source: string;
  format: Format;
  /** What the compiler is given: the source, its imports' paths changed. */
  contents: string;
  entry: Omit<CompiledFile, "output" | "map">;
}

/** Make the JavaScript of the copy in `run_directory`, and of the module
 *  that binds it: `registry` writes that module's source, its imports of
 *  the project's files by the specifiers it is given. `source_path` is
 *  where the same module is as TypeScript. */
export async function handlersCompile(options: {
  run_directory: string;
  /** The copy the last build left, whose output is taken. */
  last_directory: string | null;
  source_path: string;
  registry: (specifier: (file: string) => string) => string;
  project_directory?: string;
}): Promise<void> {
  // A project with no action yet has no copy: only the module that binds
  // them is made, which binds none.
  if (!existsSync(options.run_directory)) {
    mkdirSync(options.run_directory, { recursive: true });
    writeFileSync(join(options.run_directory, imports_name), "{}\n");
  }
  // Links followed, as the compiler names files.
  const run = realpathSync(options.run_directory);
  const project = realpathSync(options.project_directory ?? ".");
  const imports: Imports = JSON.parse(readFileSync(join(run, imports_name), "utf8"));
  const esbuild = compilerFind(project);
  const made_with = sha256(JSON.stringify([
    esbuild.version, compiler_options, defines, configuration(project),
  ]));
  const formats = new Map<string, Format>();
  const module_types = new Map<string, Format>();
  for (const path of Object.keys(imports)) {
    formats.set(path, formatOf(path, run, project, module_types));
  }
  const specifier = (from: string, to: string): string => {
    const format = formats.get(to);
    if (format === undefined) {
      throw fault(`${from} imports ${to}, which is not in ${imports_name}`);
    }
    const path = posix.relative(posix.dirname(from), to + endings[format]);
    return path.startsWith(".") ? path : `./${path}`;
  };

  const works: Work[] = [];
  const packages = new Packages(run);
  for (const [path, places] of Object.entries(imports)) {
    const bytes = readFileSync(join(run, path));
    const format = formats.get(path)!;
    const contents = importsReplace(bytes, places, (place) =>
      place.file !== undefined ? specifier(path, place.file)
        : format === "esm" ? packages.target(path, place.package!, bytes, place) : null);
    const source = sha256(bytes);
    works.push({
      path, source: posix.basename(path), format, contents,
      entry: { format, source, made_of: sha256(JSON.stringify([made_with, format, contents])) },
    });
  }
  const registry_format = formatOf("", run, project, module_types);
  const registry_contents = options.registry((file) => specifier(registry_name, file));
  works.push({
    path: registry_name, format: registry_format, contents: registry_contents,
    source: posix.relative(run.split(sep).join("/"),
      realpathSync(options.source_path).split(sep).join("/")),
    entry: {
      format: registry_format, source: sha256(readFileSync(options.source_path)),
      made_of: sha256(JSON.stringify([made_with, registry_format, registry_contents])),
    },
  });
  const package_modules = packages.write();

  const files: Record<string, CompiledFile> = {};
  const last = options.last_directory === null ? null : lastRead(options.last_directory);
  const left = works.filter((work) => {
    const entry = last === null ? null : taken(work, last, run);
    if (entry !== null) files[work.path] = entry;
    return entry === null;
  });
  await compile(esbuild, left, run, project, files, new Set(works.map(outputOf)), packages);

  // In the order of their paths, not of the work: what was taken from the
  // last build comes first in `files`, and a build of the same sources has
  // the same bytes whatever was there before it.
  const { [registry_name]: registry, ...unordered } = files;
  const rest = Object.fromEntries(
    Object.keys(unordered).sort().map((path) => [path, unordered[path]!]));
  const list: CompiledList = { files: rest, registry, packages: package_modules };
  if (Object.keys(rest).length !== Object.keys(imports).length) {
    throw fault("a file of the copy was not compiled");
  }
  writeFileSync(join(run, compiled_name), JSON.stringify(list, null, 1));
}

function outputOf(work: Work): string {
  return work.path + endings[work.format];
}

// --- The compiler ---

/** As tsx had them, so that what runs is what ran: names kept
 *  (`keepNames`), and the source's lines through the map. */
const compiler_options = {
  bundle: false, platform: "node", target: "node22", keepNames: true, charset: "utf8",
  sourcemap: true, sourcesContent: false,
} as const;

/** The compiler is the one the package tsx brings: nothing more is
 *  installed. Looked for from the project, and from this package. */
function compilerFind(project: string): any {
  for (const from of [join(project, "package.json"), import.meta.url]) {
    try {
      return createRequire(createRequire(from).resolve("tsx/package.json"))("esbuild");
    } catch {
      // Asked of the next.
    }
  }
  throw new CompileError("error[packages_missing]: the project's packages are not installed: " +
    "esbuild is not there\n  = help: `npm install`, in the project's folder");
}

/** The project's tsconfig.json, or the nearest above it: what its options
 *  say of the code (`experimentalDecorators`) is done. */
function configurationFind(project: string): string | null {
  for (let directory = project; ; directory = dirname(directory)) {
    const path = join(directory, "tsconfig.json");
    if (existsSync(path)) return path;
    if (dirname(directory) === directory) return null;
  }
}

/** What of it a compilation depends on. One that extends another is not
 *  followed: nothing is then taken from the last build. */
function configuration(project: string): string {
  const path = configurationFind(project);
  if (path === null) return "";
  const text = readFileSync(path, "utf8");
  return /"extends"/.test(text) ? `extends ${process.pid} ${Date.now()}` : text;
}

/** What stands for a module's own address, before its first line: that of
 *  the source, as it was when the source was what ran. */
function bannerOf(work: Work): string {
  const name = JSON.stringify(work.source);
  if (work.format === "esm") {
    return `const __framework_url = new URL(${JSON.stringify(encodeURIComponent(work.source))}, ` +
      "import.meta.url).href, __framework_filename = import.meta.dirname + " +
      `${JSON.stringify(sep)} + ${name};`;
  }
  return `const __framework_filename = require("node:path").join(__dirname, ${name}), ` +
    "__framework_meta = { url: require(\"node:url\").pathToFileURL(__framework_filename).href, " +
    "filename: __framework_filename, dirname: __dirname };";
}

const defines = {
  esm: {
    "import.meta.url": "__framework_url", "import.meta.filename": "__framework_filename",
  },
  cjs: { "import.meta": "__framework_meta", "__filename": "__framework_filename" },
};

async function compile(
  esbuild: any, works: Work[], run: string, project: string,
  files: Record<string, CompiledFile>, outputs: ReadonlySet<string>, packages: Packages,
): Promise<void> {
  for (const format of ["esm", "cjs"] as const) {
    for (const addressed of [false, true]) {
      const some = works.filter((work) => work.format === format &&
        /\bimport\.meta\b|\b__filename\b/.test(work.contents) === addressed);
      // The banner holds the file's own name: one that has it is alone.
      const groups = addressed ? some.map((work) => [work]) : some.length > 0 ? [some] : [];
      for (const group of groups) {
        await compileGroup(esbuild, group, run, project, files, outputs, packages,
          addressed ? { banner: { js: bannerOf(group[0]) }, define: defines[format] } : {});
      }
    }
  }
}

async function compileGroup(
  esbuild: any, works: Work[], run: string, project: string,
  files: Record<string, CompiledFile>, outputs: ReadonlySet<string>, packages: Packages,
  more: Record<string, unknown>,
): Promise<void> {
  const format = works[0].format;
  const configured = configurationFind(project);
  const by_source = new Map(works.map((work) =>
    [resolve(run, dirname(work.path), work.source), work]));
  let built: any;
  try {
    built = await esbuild.build({
      ...compiler_options, ...more, ...(configured === null ? {} : { tsconfig: configured }),
      format, write: false, metafile: true, logLevel: "silent",
      absWorkingDir: project, outdir: run, outExtension: { ".js": endings[format] },
      entryPoints: [...by_source].map(([path, work]) => ({ in: path, out: work.path })),
      plugins: [{
        name: "imports",
        setup(build: any) {
          build.onLoad({ filter: /.*/ }, ({ path }: { path: string }) => {
            const work = by_source.get(path)!;
            return { contents: work.contents, loader: /\.[mc]?js$/.test(path) ? "js" : "ts" };
          });
        },
      }],
    });
  } catch (error: any) {
    if (!Array.isArray(error?.errors)) throw error;
    throw new CompileError(compileFailureText(error.errors, project, run));
  }
  // Modules of CommonJS with an `import()` of another: Node gives it all
  // that one exports as its default, and TypeScript its own default. They
  // are made again, with the `import()` as the `require` it then is.
  const waits = new Set<string>();
  for (const [path, output] of Object.entries<any>(built.metafile.outputs)) {
    if (path.endsWith(".map")) continue;
    const own = relative(run, resolve(project, path)).split(sep).join("/");
    for (const { path: to, kind } of output.imports) {
      if (!to.startsWith(".")) continue;
      if (format === "cjs" && kind === "dynamic-import" && to.endsWith(".cjs")) waits.add(own);
      const named = posix.join(posix.dirname(own), to);
      if (!outputs.has(named) && !packages.has(named)) {
        throw fault(`${own} imports ${to}, which this build did not make`);
      }
    }
  }
  const again = works.filter((work) => more.supported === undefined && waits.has(outputOf(work)));
  if (again.length > 0) {
    await compileGroup(esbuild, again, run, project, files, outputs, packages,
      { ...more, supported: { "dynamic-import": false } });
    works = works.filter((work) => !again.includes(work));
  }
  const digests = new Map<string, string>();
  const names = new Set(works.flatMap((work) =>
    ["", ".map"].map((ending) => join(run, outputOf(work) + ending))));
  for (const file of built.outputFiles) {
    if (!names.has(file.path)) continue;
    mkdirSync(dirname(file.path), { recursive: true });
    writeFileSync(file.path, file.contents, { flag: "wx" });
    digests.set(file.path, sha256(file.contents));
  }
  for (const work of works) {
    const output = join(run, outputOf(work));
    files[work.path] = {
      ...work.entry, output: digests.get(output)!, map: digests.get(`${output}.map`)!,
    };
  }
}

// --- The last build's ---

function lastRead(directory: string): { directory: string; list: CompiledList } | null {
  try {
    const list = JSON.parse(readFileSync(join(directory, compiled_name), "utf8"));
    return { directory, list };
  } catch {
    return null;
  }
}

/** `work` taken from the last build, when that made it of the same: the
 *  file itself, under its new name too (a link), or a copy. */
function taken(
  work: Work, last: { directory: string; list: CompiledList }, run: string,
): CompiledFile | null {
  const was = work.path === registry_name ? last.list.registry : last.list.files?.[work.path];
  if (was === undefined || was.made_of !== work.entry.made_of) return null;
  const names = [outputOf(work), `${outputOf(work)}.map`];
  try {
    const whole = [was.output, was.map].every((digest, at) =>
      sha256(readFileSync(join(last.directory, names[at]))) === digest);
    if (!whole) return null;
  } catch {
    return null;
  }
  for (const name of names) {
    mkdirSync(dirname(join(run, name)), { recursive: true });
    try {
      linkSync(join(last.directory, name), join(run, name));
    } catch {
      copyFileSync(join(last.directory, name), join(run, name));
    }
  }
  return { ...work.entry, output: was.output, map: was.map };
}

// --- The imports ---

/** `bytes` with each place's string replaced by what `path` gives for it;
 *  null leaves it. */
function importsReplace(
  bytes: Buffer, places: ImportPlace[], path: (place: ImportPlace) => string | null,
): string {
  const parts: Buffer[] = [];
  let at = 0;
  for (const place of [...places].sort((a, b) => a.start - b.start)) {
    const quote = bytes[place.start];
    if (place.start < at || bytes[place.end - 1] !== quote || (quote !== 34 && quote !== 39)) {
      throw fault(`${imports_name}: no import's path is at byte ${place.start}`);
    }
    const to = path(place);
    if (to === null) continue;
    parts.push(bytes.subarray(at, place.start), Buffer.from(JSON.stringify(to)));
    at = place.end;
  }
  parts.push(bytes.subarray(at));
  return Buffer.concat(parts).toString("utf8");
}

/** Node's rule: by the ending, else by the nearest package.json. The
 *  copy holds each one below the project's own. */
function formatOf(path: string, run: string, project: string, known: Map<string, Format>): Format {
  if (/\.m[tj]s$/.test(path)) return "esm";
  if (/\.c[tj]s$/.test(path)) return "cjs";
  let directory = posix.dirname(path);
  for (;;) {
    const found = known.get(directory);
    if (found !== undefined) return found;
    const top = directory === ".";
    const manifest = join(top ? project : join(run, directory), "package.json");
    if (top || existsSync(manifest)) {
      const format = packageType(manifest);
      known.set(directory, format);
      return format;
    }
    directory = posix.dirname(directory);
  }
}

function packageType(manifest: string): Format {
  try {
    return JSON.parse(readFileSync(manifest, "utf8")).type === "module" ? "esm" : "cjs";
  } catch {
    return "cjs";
  }
}

/** The packages' files that a module of the project names as tsx let it,
 *  and Node does not. */
class Packages {
  /** The modules that give a package's JSON, by path from the copy. */
  private readonly json = new Map<string, string>();

  constructor(private readonly run: string) {}

  has(path: string): boolean {
    return this.json.has(path);
  }

  /** The specifier to write for `name`, imported by the module `from`.
   *  Null: as it is, which Node loads, or says why it does not. */
  target(from: string, name: string, bytes: Buffer, place: ImportPlace): string | null {
    const parts = /^(@[^/]+\/[^/]+|[^@/][^/]*)\/(.+)$/.exec(name);
    if (parts === null || name.startsWith("node:")) return null;
    const require = createRequire(join(this.run, from));
    let found: string;
    try {
      found = require.resolve(name);
    } catch {
      return null;
    }
    if (!isAbsolute(found)) return null;
    if (found.endsWith(".json")) {
      const after = bytes.subarray(place.end, place.end + 64).toString("utf8");
      // Node's own way: with its attribute it loads.
      if (/^\s*(with|assert)\b/.test(after)) return null;
      return this.jsonModule(from, name, found);
    }
    const directory = (require.resolve.paths(name) ?? [])
      .map((path) => join(path, parts[1])).find((path) => existsSync(path));
    if (directory === undefined) return null;
    // A package that names its own files: Node reads the names.
    const manifest = join(directory, "package.json");
    if (existsSync(manifest) && JSON.parse(readFileSync(manifest, "utf8")).exports !== undefined) {
      return null;
    }
    const inside = relative(realpathSync(directory), found).split(sep).join("/");
    return inside.startsWith("../") ? null : `${parts[1]}/${inside}`;
  }

  /** A module whose default is the JSON, and whose names are its keys. */
  private jsonModule(from: string, name: string, found: string): string {
    const path = `package-json/${name}.mjs`;
    const value = JSON.parse(readFileSync(found, "utf8"));
    const keys = value !== null && typeof value === "object" && !Array.isArray(value)
      ? Object.keys(value).filter((key) => /^[A-Za-z_$][\w$]*$/.test(key) && key !== "default")
      : [];
    this.json.set(path, 'import { createRequire } from "node:module";\n' +
      `const value = createRequire(import.meta.url)(${JSON.stringify(name)});\n` +
      "export default value;\n" +
      keys.map((key, at) => `const _${at} = value.${key};\nexport { _${at} as ${key} };\n`)
        .join(""));
    const to = posix.relative(posix.dirname(from), path);
    return to.startsWith(".") ? to : `./${to}`;
  }

  /** Write them: each one's SHA-256. */
  write(): Record<string, string> {
    const digests: Record<string, string> = {};
    for (const [path, text] of this.json) {
      mkdirSync(dirname(join(this.run, path)), { recursive: true });
      writeFileSync(join(this.run, path), text, { flag: "wx" });
      digests[path] = sha256(text);
    }
    return digests;
  }
}
