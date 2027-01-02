// What is said when a handler file does not load (src/load_failure.ts):
// the real loader's failures, each with the developer's own file and line.
//
// Each case is a project in a directory of its own, as a build leaves it:
// the handlers, their copy in framework/run/, and the generated module that
// imports the copy, loaded by a process of its own (a module that failed
// stays failed in the process that loaded it).
//
// Run: npx tsx packages/ts/test/load_failure_test.ts
//   Each case runs the package's JavaScript as the sidecar does, and says
//   what the sidecar would.

import { spawnSync } from "node:child_process";
import { mkdirSync, mkdtempSync, readFileSync, rmSync, utimesSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { pathToFileURL } from "node:url";
import { load_failure_size_max } from "../src/load_failure.js";
import { projectCompile, sdkProgram } from "./compiled_project.ts";

let failed = 0;
function check(name: string, ok: boolean, got: string) {
  console.log(`  ${name}: ${ok ? "OK" : `FAIL\n${got}`}`);
  if (!ok) failed += 1;
}

/** What the sidecar does with a module that does not load. */
const loader = `
const { generatedLoad } = await import(process.argv[1]);
const { startFailureSay } = await import(new URL("load_failure.js", process.argv[1]));
const { compiledCheck } = await import(new URL("compiled.js", process.argv[1]));
try {
  await generatedLoad(process.argv[2] + "/handlers.generated.ts",
    compiledCheck(process.argv[2]).registry);
  startFailureSay("loaded");
} catch (e) {
  startFailureSay(e.message);
}
process.exit(0);
`;
// A path from one file to another, built: tidy reads a quoted relative
// path in a .ts file as an import of this repository's.
const here = "." + "/";

interface Case {
  /** The handler file, src/a.ts. */
  source: string;
  /** Other files, from the project's directory; those in src/ and lib/
   *  are copied too. */
  files?: Record<string, string>;
  /** After the copy is made. */
  after?: (project: string) => void;
  /** After it is compiled. */
  spoil?: (project: string) => void;
}

async function said(
  { source, files = {}, after, spoil }: Case, env: Record<string, string> = {},
): Promise<string> {
  const project = mkdtempSync(join(tmpdir(), "framework-load-test-"));
  const write = (path: string, text: string) => {
    mkdirSync(dirname(join(project, path)), { recursive: true });
    writeFileSync(join(project, path), text);
  };
  try {
    write("package.json", JSON.stringify({ type: "module", dependencies: { listed: "1" } }));
    for (const [path, text] of Object.entries({ "src/a.ts": source, ...files })) {
      write(path, text);
      if (/^(src|lib)\//.test(path)) write(`framework/run/${path}`, text);
    }
    write("framework/handlers.generated.ts", `import { a } from "${here}run/src/a.ts";\nexport { a };\n`);
    after?.(project);
    try {
      await projectCompile(project);
    } catch (error: any) {
      return `${error.message}\n`;
    }
    spoil?.(project);
    const [maps, dispatch] = sdkProgram("dispatch.js");
    const run = spawnSync(process.execPath, [
      maps, "--input-type=module", "--eval", loader, pathToFileURL(dispatch).href,
      join(project, "framework"),
    ], { cwd: project, encoding: "utf8", env: { ...process.env, FRAMEWORK_START_FAILURE: undefined, ...env } });
    return run.stderr;
  } finally {
    rmSync(project, { recursive: true });
  }
}

const why_whole = " = why: the process that runs your handlers loads every file they are in " +
  "before it answers a request, so one that does not load stops them all\n";
const why_thrown = " = why: code outside a file's functions runs once, as the file loads, " +
  "before any request is answered; what it throws stops all your handlers\n" +
  "PAD = help: give it what it needs (an environment variable, a file), or move it into the " +
  "function that uses it\n";

/** The text is `expected`, whole. `PAD` is the last place's margin. */
async function is(name: string, of: Case, expected: string, pad = "  ") {
  const got = await said(of);
  const want = expected.replaceAll("PAD", pad.slice(1));
  check(name, got === want, `--- got\n${got}--- expected\n${want}`);
}

// A type and an interface above, which the loader takes out: the line is
// the source's, not the compiled code's.
const above = "export interface Row {\n  id: string;\n}\nexport const a = 1;\n";

console.log("a syntax error the build's parser takes:");
await is("declared twice", { source: `${above}const count = 1;\nconst count = 2;\n` },
  'error[handlers_syntax]: a handler file is not valid JavaScript: The symbol "count" has already been declared\n' +
  " --> src/a.ts:6:7\n  |\n5 | const count = 1;\n6 | const count = 2;\n" +
  '  |       ^^^^^ The symbol "count" has already been declared\n  |\n' + "PAD" + why_whole +
  "PAD = help: fix it there and save\n", "  ");
{
  const got = await said({ source: `${above}export const r = /(/;\n` });
  check("a regular expression, which only the engine refuses",
    got.startsWith("error[handlers_syntax]: a handler file is not valid JavaScript: Invalid regular expression") &&
    got.includes(" --> src/a.ts:5:18\n") && got.includes("  |                  ^^^ does not compile\n"),
    got);
}

console.log("an import:");
await is("a package that is not installed", {
  source: `${above}// import x from "left-pad-not";\nimport pad from "left-pad-not/sub";\nconsole.log(pad);\n`,
}, "error[handlers_import]: a handler file imports a package that is not installed: left-pad-not\n" +
  ' --> src/a.ts:6:17\n  |\n5 | // import x from "left-pad-not";\n' +
  '6 | import pad from "left-pad-not/sub";\n' +
  "  |                 ^^^^^^^^^^^^^^^^^^ `left-pad-not` is not in node_modules/\n  |\nPAD" + why_whole +
  "PAD = help: run `npm install left-pad-not` in the project's directory; if the name is " +
  "misspelt, correct the import\n");
{
  const got = await said({ source: `${above}import x from "listed";\nconsole.log(x);\n` });
  check("one package.json lists: npm install",
    got.includes(" --> src/a.ts:5:15\n") && got.includes("run `npm install` in the project's"), got);

  const builtin = await said({ source: `${above}import x from "node:fss";\nconsole.log(x);\n` });
  check("a module Node does not have",
    builtin.startsWith("error[handlers_import]: a handler file imports a module Node does not have: node:fss\n") &&
    builtin.includes(" --> src/a.ts:5:15\n"), builtin);

  const name = await said({
    source: `${above}import {\n  gone } from "${here}b.ts";\nconsole.log(gone);\n`,
    files: { "src/b.ts": "export const b = 1;\n" },
  });
  check("a name its module does not export",
    name.startsWith("error[handlers_import]: a handler file imports a name its module does not export: gone\n") &&
    name.includes(" --> src/a.ts:6:3\n") && name.includes("\n  |   ^^^^ The requested"), name);

  const inside = await said({
    source: `${above}import "outer";\n`,
    files: {
      "node_modules/outer/package.json": '{"type":"module","main":"i.js"}',
      "node_modules/outer/i.js": 'import "inner-not";\n',
    },
  });
  check("an import inside a package: the project's import of it",
    inside.includes("Cannot find package 'inner-not'") &&
    inside.includes(" --> src/a.ts:5:8\n"), inside);

  const copy = await said({
    source: `${above}import { b } from "${here}b.ts";\nconsole.log(b);\n`,
    files: { "src/b.ts": "export const b = 1;\n" },
    spoil: (project) => rmSync(join(project, "framework/run/src/b.ts.mjs")),
  });
  check("a file no longer in the copy",
    copy.startsWith("error[handlers_stale]: what was built here is not whole\n") &&
      copy.includes("/framework/run/src/b.ts.mjs\n"), copy);

  const typescript = await said({
    source: `${above}import { t } from "typed";\nconsole.log(t);\n`,
    files: {
      "node_modules/typed/package.json": '{"type":"module","main":"i.ts"}',
      "node_modules/typed/i.ts": "export const t: number = 1;\n",
    },
  });
  check("a package that is TypeScript", typescript.startsWith("error[handlers_import]: a " +
    "handler file imports a package that is TypeScript: node_modules/typed/i.ts\n" +
    " --> src/a.ts:5:19\n"), typescript);
}

console.log("a throw:");
await is("in the file's own code", {
  source: `${above}\n\n\n\n\nthrow new Error("DATABASE_KEY is not set");\n`,
}, "error[handlers_threw]: a handler file threw as it loaded: Error: DATABASE_KEY is not set\n" +
  '  --> src/a.ts:10:7\n   |\n10 | throw new Error("DATABASE_KEY is not set");\n' +
  "   |       ^ thrown here\n   |\nPAD" + why_thrown, "   ");
await is("in a helper, called as the file loads", {
  source: `import { boom } from "${here}../lib/b.ts";\n${above}boom();\n`,
  files: { "lib/b.ts": "export function boom() {\n  throw new TypeError(\"no\");\n}\n" },
}, "error[handlers_threw]: a handler file threw as it loaded: TypeError: no\n" +
  ' --> lib/b.ts:2:9\n  |\n1 | export function boom() {\n2 |   throw new TypeError("no");\n' +
  "  |         ^ thrown here\n  |\n" +
  " --> src/a.ts:6:1\n  |\n5 | export const a = 1;\n6 | boom();\n" +
  "  | ^ called from here, as the file loads\n  |\nPAD" + why_thrown);
{
  const value = await said({
    source: `import "${here}b.ts";\n${above}`,
    files: { "src/b.ts": "throw 5;\n" },
  });
  // Node 26 says three lines of its own first, whoever catches the
  // throw: an empty one, the place in its loader that ran the file, and
  // a mark under it (`node:internal/modules/esm/module_job:702`, seen
  // with no framework: a module of `throw 5;`, imported and caught).
  // Node 22 says nothing. They are not the framework's to keep back; its
  // own words follow them, whole.
  const nodes = /^\nnode:internal\/[^\n]*\n[^\n]*\n[^\n]*\n/;
  check("no Error, so no line: the file that threw it, not its importer",
    value.replace(nodes, "").startsWith("error[handlers_threw]: a handler file threw as it loaded: " +
      "5, not an Error\n --> src/b.ts\n"),
    value);

  const inside = await said({
    source: `${above}import "bad";\n`,
    files: {
      "node_modules/bad/package.json": '{"type":"module","main":"i.js"}',
      "node_modules/bad/i.js": 'throw new Error("inner");\n',
    },
  });
  check("inside a package: the project's import of it",
    inside.includes(" --> src/a.ts:5:8\n") &&
    inside.includes("thrown as this package loaded, at node_modules/bad/i.js:1:7\n"), inside);

  const lines = await said({
    source: `${above}throw new Error("one\\ntwo", { cause: new Error("three") });\n`,
  });
  check("a message of two lines, and a cause: both whole",
    lines.startsWith("error[handlers_threw]: a handler file threw as it loaded: Error: one\n") &&
    lines.includes("\n  = thrown: one\n    two\n  = cause: Error: three\n"), lines);

  const long = await said({ source: `${above}throw new Error("é".repeat(1e6) + "\\n" + "é".repeat(1e6));\n` });
  check("a message of megabytes: cut",
    Buffer.byteLength(long) <= load_failure_size_max + 1 && long.includes(" [cut]") &&
    !long.includes("\ufffd") && long.includes(" --> src/a.ts:5:7\n"), long.slice(0, 500));
}

console.log("the project's file is not the copy's:");
{
  // Written over in the copy, the project's own as old as it was.
  const source = `${above}throw new Error("x");\n`;
  const rewritten = await said({
    source,
    after: (project) => {
      writeFileSync(join(project, "framework/run/src/a.ts"), `${above}throw new Error( "x");\n`);
      utimesSync(join(project, "src/a.ts"), 1, 1);
    },
  });
  check("a line the build rewrote: the place, and no line of source",
    rewritten.includes("\n --> src/a.ts:5: thrown here\n") && !rewritten.includes("5 |"), rewritten);

  // Until the next build is done the same failure reads the same.
  const saved = await said({
    source,
    after: (project) => {
      writeFileSync(join(project, "src/a.ts"), `${above}// saved since\n`);
      utimesSync(join(project, "src/a.ts"), 4e9, 4e9);
    },
  });
  check("saved since the build: what was loaded", saved === await said({ source }) &&
    saved.includes('5 | throw new Error("x");\n'), saved);

  // A save in place, read between its truncation and its time: empty,
  // as old as it was. Not a line the build rewrote.
  const saving = await said({
    source,
    after: (project) => {
      writeFileSync(join(project, "src/a.ts"), "");
      utimesSync(join(project, "src/a.ts"), 1, 1);
    },
  });
  check("being saved: what was loaded", saving === await said({ source }), saving);

  const alone = await said({
    source: `${above}throw new Error("x");\n`,
    after: (project) => rmSync(join(project, "src"), { recursive: true }),
  });
  check("not there (a server's image): the copy's line",
    alone.includes('\n --> src/a.ts:5:7\n') && alone.includes('5 | throw new Error("x");\n'), alone);
}

console.log("where it is said:");
{
  const directory = mkdtempSync(join(tmpdir(), "framework-load-said-"));
  const path = join(directory, "said");
  const source = `${above}throw new Error("x");\n`;
  const missing = await said({ source }, { FRAMEWORK_START_FAILURE: path });
  check("the server's file is not there: printed", missing.startsWith("error[handlers_threw]: "), missing);
  writeFileSync(path, "");
  const printed = await said({ source }, { FRAMEWORK_START_FAILURE: path });
  const left = readFileSync(path, "utf8");
  rmSync(directory, { recursive: true });
  check("the server's file: written there, not printed",
    printed === "" && `${left}\n` === missing, printed + left);
}

if (failed > 0) {
  console.error(`load_failure_test: ${failed} failed`);
  process.exit(1);
}
console.log("load_failure_test: all passed");
