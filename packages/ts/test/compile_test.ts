// The handlers' JavaScript (src/compile.ts) runs as their TypeScript did.
//
// Each case is a project, loaded twice: by tsx, file by file as its source
// is, which is how handlers were loaded before the build compiled them;
// and as the build's JavaScript, by Node alone. Both must come to the same
// values, in the same order, and fail the same way. Then what a process
// does with a build that is not whole, and what the next build takes from
// the last one.
//
// Run: npx tsx packages/ts/test/compile_test.ts

import { spawnSync } from "node:child_process";
import {
  appendFileSync, copyFileSync, existsSync, mkdirSync, mkdtempSync, readFileSync, renameSync, rmSync,
  statSync, symlinkSync, unlinkSync, writeFileSync,
} from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";
import { compiledCheck } from "../src/compiled.ts";
import { handlersCompile } from "../src/compile.ts";
import { handlersRead } from "../src/fingerprint.ts";
import { importsWrite, projectCompile } from "./compiled_project.ts";

let failed = 0;
function check(name: string, ok: boolean, detail = ""): void {
  if (ok) {
    console.log(`  ${name}: OK`);
  } else {
    failed += 1;
    console.error(`  ${name}: FAILED ${detail}`);
  }
}

const scratch = mkdtempSync(join(tmpdir(), "framework-compile-test-"));
const repository = fileURLToPath(new URL("../../..", import.meta.url));
// A path from one file to another, built: tidy reads a quoted relative
// path in a .ts file as an import of this repository's.
const here = "." + "/";

/** The packages every project has. */
const packages: Record<string, string> = {
  "node_modules/old/package.json": '{"main":"i.js"}',
  "node_modules/old/i.js": 'globalThis.log?.push("old");\n' +
    'Object.defineProperty(exports, "__esModule", { value: true });\n' +
    "exports.default = 5; exports.named = 6;\n",
  "node_modules/old/part.js": 'module.exports = function part() { return "part"; };\n',
  "node_modules/old/folder/index.js": 'exports.inside = "folder";\n',
  "node_modules/old/data.json": '{"version":"1.2.3","a-b":1,"list":[1,2]}',
  "node_modules/old/words.json": '["one","two"]',
  "node_modules/@of/new/package.json":
    `{"type":"module","exports":{".":"${here}i.js","${here}sub":"${here}s.js",` +
    `"${here}data.json":"${here}d.json"}}`,
  "node_modules/@of/new/i.js": 'globalThis.log?.push("new");\nexport const made = "new";\n',
  "node_modules/@of/new/s.js": 'export default "sub";\n',
  "node_modules/@of/new/d.json": '{"deep":{"x":1}}',
};

const addon = join(repository, "packages/ts/native/dist",
  `${process.arch === "arm64" ? "aarch64" : "x86_64"}-linux/shm.node`);

let count = 0;
function project(files: Record<string, string>, manifest = '{"type":"module"}'): string {
  const root = join(scratch, `p${count++}`);
  const write = (path: string, text: string) => {
    mkdirSync(dirname(join(root, path)), { recursive: true });
    writeFileSync(join(root, path), text);
  };
  write("package.json", manifest);
  for (const [path, text] of Object.entries(packages)) write(path, text);
  symlinkSync(join(repository, "node_modules/tsx"), join(root, "node_modules/tsx"));
  symlinkSync(join(repository, "node_modules/esbuild"), join(root, "node_modules/esbuild"));
  for (const [path, text] of Object.entries(files)) {
    write(path.startsWith("^") ? path.slice(1) : `framework/run/${path}`, text);
    if (path.endsWith(".node")) copyFileSync(addon, join(root, path.slice(1)));
  }
  if (!("^framework/handlers.generated.ts" in files)) {
    write("framework/handlers.generated.ts",
      `import { value } from "${here}run/src/a.ts";\nexport { value };\n`);
  }
  return root;
}

const runner = join(scratch, "load.mjs");
writeFileSync(runner, `
globalThis.log = [];
let said;
try {
  const module = await import(process.argv[2]);
  const value = typeof module.value === "function" ? await module.value() : module.value;
  said = { value };
} catch (error) {
  said = { threw: error.name, message: error.message.replace(/(\\.[cm]?[jt]s)\\.[cm]js/g, "$1")
      .replace(/(module '[^']*)\\.ts'/, "$1'"),
    at: /[^/]*\\/[^/]*:\\d+:\\d+/.exec(error.stack.split("\\n    at ")[1] ?? "")?.[0] };
}
console.log(JSON.stringify({ ...said, log: globalThis.log }));
`);

function load(root: string, module: string, options: string[]): string {
  const run = spawnSync(process.execPath, [...options, runner, pathToFileURL(module).href],
    { cwd: root, encoding: "utf8" });
  return run.stdout.trim() + run.stderr;
}

/** Both ways of loading come to the same, which holds `has`. */
async function same(name: string, root: string, has: string): Promise<void> {
  const source = load(root, join(root, "framework/handlers.generated.ts"), ["--import", "tsx"]);
  let compiled: string;
  try {
    await projectCompile(root);
    compiled = load(root, compiledCheck(join(root, "framework")).registry,
      ["--enable-source-maps"]);
  } catch (error: any) {
    compiled = `the build: ${error.stack}`;
  }
  check(name, source === compiled && source.includes(has),
    `\n    source:   ${source}\n    compiled: ${compiled}\n    has:      ${has}`);
}

const esm = '{"type":"module"}';
const cjs = '{"name":"old-style"}';

try {
  console.log("a module of the project:");
  for (const [kind, manifest] of [["esm", esm], ["commonjs", cjs]]) {
    await same(`${kind}: two that import each other, one read too early throws`, project({
      "src/a.ts": `import { b } from "${here}b";\nexport const early = 1;\n` +
        "export const value = b;\n",
      "src/b.ts": `import { early } from "${here}a";\nexport const b = [early];\n`,
    }, manifest), "Cannot access 'early' before initialization");
    await same(`${kind}: and read later, is the value`, project({
      "src/a.ts": `import { b } from "${here}b";\nexport const late = 1;\n` +
        "export const value = () => b();\n",
      "src/b.ts": `import { late } from "${here}a";\nexport const b = () => late + 1;\n`,
    }, manifest), '"value":2');
    await same(`${kind}: modules and packages run in the order they are imported`, project({
      "src/a.ts": `import "${here}one";\nimport "old";\nimport "${here}two";\nimport "@of/new";\n` +
        "(globalThis as any).log.push(\"a\");\nexport const value = 1;\n",
      "src/one.ts": '(globalThis as any).log.push("one");\n',
      "src/two.ts": `import "${here}one";\n(globalThis as any).log.push("two");\n`,
    }, manifest), '["one","old","two","new","a"]');
    await same(`${kind}: a module two import is one module`, project({
      "^framework/handlers.generated.ts": `import { a } from "${here}run/src/a.ts";\n` +
        `import { b } from "${here}run/src/b.ts";\nexport const value = () => [a(), b(), a()];\n`,
      "src/a.ts": `import { next } from "${here}lib/count.js";\nexport const a = next;\n`,
      "src/b.ts": `import { next } from "${here}lib/count.ts";\nexport const b = next;\n`,
      "src/lib/count.ts": "let count = 0;\nexport function next(): number { return ++count; }\n",
    }, manifest), "[1,2,3]");
    await same(`${kind}: its own address, and a file beside it`, project({
      "src/a.ts": 'import { readFileSync } from "node:fs";\n' +
        "export const value = [import.meta.url, import.meta.filename, import.meta.dirname,\n" +
        '  readFileSync(new URL("words.txt", import.meta.url), "utf8")];\n',
      "src/words.txt": "the words",
    }, manifest), 'src/a.ts","');
    await same(`${kind}: names of functions and classes`, project({
      "src/a.ts": "export const arrow = () => 1;\nexport default class {}\n" +
        "const Inner = class {};\nenum Size { small = 1 }\n" +
        "export const value = [arrow.name, Inner.name, new Inner().constructor.name, Size[1]];\n",
    }, manifest), '["arrow","Inner","Inner","small"]');
    await same(`${kind}: exports passed on, a default, a type`, project({
      "src/a.ts": `export * from "${here}b";\nexport { default as value } from "${here}b";\n` +
        `import type { T } from "${here}gone";\nexport type U = T;\n`,
      "src/b.ts": "export const other = 1;\nexport default { it: true };\n",
    }, manifest), '{"it":true}');
    await same(`${kind}: one that is loaded when it is needed`, project({
      "src/a.ts": "export const value = async () =>\n" +
        `  (await import("${here}later.js")).default + (await import('@of/new')).made +\n` +
        `  (await import("${here}named.ts")).named + (await import("old")).named +\n` +
        `  (await import("${here}module.mts")).default;\n`,
      "src/later.ts": "export default 7;\n",
      "src/named.ts": "export const named = 8;\n",
      "src/module.mts": "export default 9;\n",
    }, manifest), '"7new869"');
    await same(`${kind}: each ending`, project({
      "src/a.ts": `import { t } from "${here}t.mjs";\nimport { c } from "${here}c.cjs";\n` +
        `import { j } from "${here}j";\nimport { i } from "${here}folder";\n` +
        "export const value = [t, c, j, i];\n",
      "src/t.mts": 'export const t: string = "mts";\n',
      "src/c.cts": 'exports.c = "cts " + typeof require("old");\n',
      "src/j.js": 'export const j = "js";\n',
      "src/folder/index.ts": 'export const i = "index";\n',
    }, manifest), '["mts","cts object","js","index"]');
    await same(`${kind}: text before an import that is more bytes than letters`, project({
      "src/a.ts": `// é — 漢字 🎉\nconst é = "—"; import { b } from '${here}b';\n` +
        "export const value = é + b;\n",
      "src/b.ts": 'export const b = "🎉";\n',
    }, manifest), '"—🎉"');
    await same(`${kind}: a throw says the source's line`, project({
      "src/a.ts": "interface Row {\n  id: string;\n}\n\nexport function value(row: Row) {\n" +
        "  throw new TypeError(\"no \" + row);\n}\n",
    }, manifest), '"at":"src/a.ts:6:9"');
    await same(`${kind}: a name that is not exported`, project({
      "src/a.ts": `import { gone } from "${here}b";\nexport const value = typeof gone;\n`,
      "src/b.ts": "export const b = 1;\n",
    }, manifest), kind === "esm" ? "SyntaxError" : '"undefined"');
    await same(`${kind}: a folder with a package.json of its own`, project({
      "src/a.ts": `import { kind } from "${here}lib/b";\nexport const value = kind;\n`,
      "src/lib/package.json": kind === "esm" ? "{}" : esm,
      // Under tsx a module that CommonJS loads is CommonJS whatever its
      // folder says; Node goes by the folder. Each has what it exports.
      "src/lib/b.ts": kind === "esm" ? "export const kind = typeof require;\n"
        : "export const kind = [1].map((n) => n + 1);\n",
    }, manifest), kind === "esm" ? '"function"' : "[2]");

    console.log("a package:");
    await same(`${kind}: one of CommonJS`, project({
      "src/a.ts": 'import it, { named } from "old";\nexport const value = [it, named];\n',
    }, manifest), kind === "esm" ? '[{"default":5,"named":6},6]' : "[5,6]");
    await same(`${kind}: one that is a native addon, and the addon itself`, project({
      "^node_modules/native/package.json": '{"main":"i.js"}',
      "^node_modules/native/i.js": 'exports.addon = require("./addon.node");\n',
      "^node_modules/native/addon.node": "",
      "src/a.ts": 'import { createRequire } from "node:module";\nimport { addon } from "native";\n' +
        'const own = createRequire(import.meta.url)("native/addon.node");\n' +
        "export const value = [typeof addon.mmapShm, own === addon];\n",
    }, manifest), '["function",true]');
    await same(`${kind}: one with names of its own`, project({
      "src/a.ts": 'import { made } from "@of/new";\nimport sub from "@of/new/sub";\n' +
        "export const value = [made, sub];\n",
    }, manifest), '["new","sub"]');
    await same(`${kind}: a file of one, without its ending`, project({
      "src/a.ts": 'import part from "old/part";\nimport { inside } from "old/folder";\n' +
        "export const value = [part(), inside];\n",
    }, manifest), '["part","folder"]');
    await same(`${kind}: the JSON of one`, project({
      "src/a.ts": 'import data, { version } from "old/data.json";\n' +
        'import words from "old/words.json";\nimport deep from "@of/new/data.json";\n' +
        "export const value = [data, version, words, deep];\n",
    }, manifest), '"1.2.3",["one","two"],{"deep":{"x":1}}');
    await same(`${kind}: and as Node has it`, project({
      "src/a.ts": 'import data from "old/data.json" with { type: "json" };\n' +
        "export const value = data.version;\n",
    }, manifest), '"1.2.3"');
    await same(`${kind}: Node's own`, project({
      "src/a.ts": 'import { readFile } from "fs/promises";\nimport { posix } from "node:path";\n' +
        'import posix2 from "path/posix";\n' +
        "export const value = [typeof readFile, posix.sep, posix2.sep];\n",
    }, manifest), '["function","/","/"]');
  }

  console.log("what only one kind of module has:");
  await same("esm: an await outside a function, which others wait for", project({
    "src/a.ts": `import { b } from "${here}b";\n(globalThis as any).log.push("a");\n` +
      "export const value = b;\n",
    "src/b.ts": "export const b = await new Promise((done) => setTimeout(() => {\n" +
      '  (globalThis as any).log.push("b");\n  done(3);\n}, 20));\n',
  }), '"value":3,"log":["b","a"]');
  await same("esm: no `require`", project({
    "src/a.ts": "export const value = [typeof require, typeof module, typeof __dirname];\n",
  }), '["undefined","undefined","undefined"]');
  await same("commonjs: `require`, and where the file is", project({
    "src/a.ts": 'const { b } = require("' + here + 'b");\nconst old = require("old");\n' +
      "export const value = [b, old.named, __dirname, __filename];\n",
    "src/b.ts": 'module.exports = { b: "b" };\n',
  }, cjs), 'src/a.ts"]');
  await same("commonjs: what has no import or export", project({
    "src/a.ts": "const count: number = 2;\nexports.value = count;\n",
  }, cjs), '"value":2');

  console.log("a debugger:");
  for (const [kind, manifest] of [["esm", esm], ["commonjs", cjs]]) {
    const root = project({
      "src/a.ts": "interface Row {\n  id: string;\n}\n\nexport const value = (row: Row) => {\n" +
        "  debugger;\n  return row;\n};\n",
    }, manifest);
    await projectCompile(root);
    // What a debugger is told of each file, and where it stops, which it
    // shows by the file's map.
    const debug = join(root, "debug.mjs");
    writeFileSync(debug, `
import { Session } from "node:inspector";
import { findSourceMap } from "node:module";
import { fileURLToPath } from "node:url";
const session = new Session();
session.connect();
const scripts = new Map();
session.on("Debugger.scriptParsed", ({ params }) => scripts.set(params.scriptId, params));
session.on("Debugger.paused", ({ params }) => {
  const { scriptId, lineNumber, columnNumber } = params.callFrames[0].location;
  const script = scripts.get(scriptId);
  const path = script.url.startsWith("file:") ? fileURLToPath(script.url) : script.url;
  const entry = findSourceMap(path).findEntry(lineNumber, columnNumber);
  console.log(script.sourceMapURL, entry.originalSource, entry.originalLine + 1);
});
session.post("Debugger.enable");
(await import(process.argv[2])).value({});
`);
    const said = spawnSync(process.execPath, ["--enable-source-maps", debug,
      pathToFileURL(handlersRead(root).module).href], { cwd: root, encoding: "utf8" });
    const own = pathToFileURL(join(root, "framework/run/src/a.ts")).href;
    check(`${kind}: stops at the source's line`, said.stdout ===
      `a.ts.${kind === "esm" ? "mjs" : "cjs"}.map ${own} 6\n`, said.stdout + said.stderr);
  }

  console.log("a build that is not whole:");
  const built = () => project({
    "src/a.ts": `import { b } from "${here}b";\nimport data from "old/data.json";\n` +
      "export const value = [b, data.version];\n",
    "src/b.ts": "export const b = 1;\n",
  });
  const refused = async (name: string, spoil: (root: string) => void, path: string) => {
    const root = built();
    await projectCompile(root);
    const before = handlersRead(root).fingerprint;
    spoil(root);
    let said = `loaded, with fingerprint ${handlersTry(root)} and before ${before}`;
    try {
      handlersRead(root);
    } catch (error: any) {
      said = error.message;
    }
    check(name, said.startsWith("error[handlers_stale]") && said.includes(path), said);
  };
  const append = (path: string) => (root: string) =>
    writeFileSync(join(root, path), `${readFileSync(join(root, path), "utf8")}\n// more\n`);
  for (const path of [
    "framework/run/src/a.ts", "framework/run/src/b.ts", "framework/run/src/a.ts.mjs",
    "framework/run/src/b.ts.mjs", "framework/handlers.generated.ts",
    "framework/run/handlers.generated.mjs", "framework/run/package-json/old/data.json.mjs",
  ]) {
    await refused(`${path} changed`, append(path), path);
    await refused(`${path} gone`, (root) => unlinkSync(join(root, path)), path);
  }
  await refused("a list cut short", (root) => {
    const path = join(root, "framework/run/compiled.json");
    writeFileSync(path, readFileSync(path, "utf8").slice(0, 50));
  }, "compiled.json");
  await refused("a file the build did not make, which a source names", (root) => {
    const list_path = join(root, "framework/run/compiled.json");
    const list = JSON.parse(readFileSync(list_path, "utf8"));
    delete list.files["src/b.ts"];
    writeFileSync(list_path, JSON.stringify(list));
  }, "src/b.ts");
  {
    const root = built();
    await projectCompile(root);
    unlinkSync(join(root, "framework/run/compiled.json"));
    let said = "";
    try {
      handlersRead(root);
    } catch (error: any) {
      said = error.message;
    }
    check("no list: not built", said.startsWith("error[handlers_unbuilt]"), said);
  }

  console.log("the next build:");
  {
    const root = built();
    await projectCompile(root);
    const inode = (path: string) => statSync(join(root, "framework/run", path)).ino;
    const was = { a: inode("src/a.ts.mjs"), b: inode("src/b.ts.mjs") };
    const again = async (change: (next: string) => void) => {
      const next = join(root, "framework/run.next");
      mkdirSync(join(next, "src"), { recursive: true });
      for (const name of ["a.ts", "b.ts"]) {
        writeFileSync(join(next, "src", name), readFileSync(join(root, "framework/run/src", name)));
      }
      change(next);
      importsWrite(next);
      const source_path = join(root, "framework/handlers.generated.ts");
      await handlersCompile({
        run_directory: next, last_directory: join(root, "framework/run"), source_path,
        project_directory: root,
        registry: (specifier) =>
          `import { value } from "${specifier("src/a.ts")}";\nexport { value };\n`,
      });
      rmSync(join(root, "framework/run"), { recursive: true });
      renameSync(next, join(root, "framework/run"));
    };
    const value = () => load(root, handlersRead(root).module, ["--enable-source-maps"]);
    await again((next) => writeFileSync(join(next, "src/b.ts"), "export const b = 2;\n"));
    check("a file that changed is made again", value().includes('[2,"1.2.3"]'), value());
    check("one that did not is the last build's", inode("src/a.ts.mjs") === was.a &&
      inode("src/b.ts.mjs") !== was.b);

    await again((next) => appendFileSync(join(next, "src/a.ts"), "// said\n"));
    const listed = Object.keys(
      JSON.parse(readFileSync(join(root, "framework/run/compiled.json"), "utf8")).files);
    check("the list has one order, whichever file was made again",
      listed.join() === "src/a.ts,src/b.ts", listed.join());

    writeFileSync(join(root, "framework/run/src/a.ts.mjs"), "export const value = 'spoiled';\n");
    await again(() => {});
    check("one that was spoiled is not taken", value().includes('[2,"1.2.3"]'), value());

    writeFileSync(join(root, "tsconfig.json"), 
      '{"compilerOptions":{"experimentalDecorators":true}}');
    const before = inode("src/a.ts.mjs");
    await again(() => {});
    check("other settings in tsconfig.json: all are made again", inode("src/a.ts.mjs") !== before);

    await again((next) => {
      unlinkSync(join(next, "src/b.ts"));
      writeFileSync(join(next, "src/c.ts"), "export const c = 3;\n");
      writeFileSync(join(next, "src/a.ts"),
        `import { c as b } from "${here}c";\nexport const value = [b];\n`);
    });
    check("a file that was renamed leaves nothing", value().includes("[3]") &&
      !existsSync(join(root, "framework/run/src/b.ts.mjs")), value());
  }

  console.log("a project with no action:");
  {
    const root = project({
      "^framework/handlers.generated.ts": 'export const value = "none";\n',
    });
    await handlersCompile({
      run_directory: join(root, "framework/run"), last_directory: null, project_directory: root,
      source_path: join(root, "framework/handlers.generated.ts"),
      registry: () => 'export const value = "none";\n',
    });
    const said = load(root, handlersRead(root).module, []);
    check("loads, and binds none", said.includes('"none"'), said);
  }

  console.log("the fingerprint:");
  {
    const root = built();
    await projectCompile(root);
    const before = handlersRead(root).fingerprint;
    writeFileSync(join(root, "framework/run/src/b.ts"), "export const b = 1; // said\n");
    await projectCompile2(root);
    check("is of the sources: a comment changes it", handlersRead(root).fingerprint !== before);
  }

  console.log("what the build refuses:");
  const refusal = async (root: string) => {
    try {
      await projectCompile(root);
      return "built";
    } catch (error: any) {
      return `${error.name === "Error" ? "" : error.name}${error.message}`;
    }
  };
  {
    const said = await refusal(project({
      "^src/a.ts": "export const value = 1;\nconst value = 2;\n",
      "src/a.ts": "export const value = 1;\nconst value = 2;\n",
    }));
    check("a name declared twice, at its line", said ===
      'error[handlers_syntax]: a handler file is not valid JavaScript: The symbol "value" has ' +
      "already been declared\n --> src/a.ts:2:7\n  |\n1 | export const value = 1;\n" +
      '2 | const value = 2;\n  |       ^^^^^ The symbol "value" has already been declared\n' +
      "  |\n  = why: the process that runs your handlers loads every file they are in before it " +
      "answers a request, so one that does not load stops them all\n  = help: fix it there and save",
      said);
    const waits = await refusal(project({
      "^src/a.ts": "export const value = await 1;\n", "src/a.ts": "export const value = await 1;\n",
    }, cjs));
    check("commonjs: an await outside a function", waits.startsWith("error[handlers_syntax]") &&
      waits.includes('help: write `"type": "module"` in package.json'), waits);
  }
} finally {
  rmSync(scratch, { recursive: true, force: true });
}

/** As a process would, whatever it says. */
function handlersTry(root: string): string {
  try {
    return String(handlersRead(root).fingerprint);
  } catch {
    return "none";
  }
}

/** A build over what the last one left. */
async function projectCompile2(root: string): Promise<void> {
  const run = join(root, "framework/run");
  for (const path of [
    "src/a.ts.mjs", "src/b.ts.mjs", "handlers.generated.mjs", "src/a.ts.mjs.map",
    "src/b.ts.mjs.map",
    "handlers.generated.mjs.map", "package-json/old/data.json.mjs",
  ]) rmSync(join(run, path));
  await projectCompile(root);
}

if (failed > 0) {
  console.error(`${failed} failed`);
  process.exit(1);
}
console.log("compile: OK");
