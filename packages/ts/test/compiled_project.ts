// For tests: this package as a build leaves it in a project (`sdkMake`),
// and what a build leaves beside a project's copy of the handlers
// (src/compile.ts), made of a copy and a generated module a test wrote
// itself. The build's parser, which lists the imports, is `kissly`'s and
// not here: they are found by the fingerprint's pattern, outside comments.

import { spawnSync } from "node:child_process";
import {
  cpSync, mkdtempSync, readdirSync, readFileSync, rmSync, statSync, symlinkSync, writeFileSync,
} from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join, relative } from "node:path";
import { fileURLToPath } from "node:url";
import { handlersCompile, imports_name, type Imports } from "../src/compile.ts";
import { importResolve } from "../src/fingerprint.ts";

const pattern = /(\bfrom\s*|\bimport\s*\(?\s*|\brequire\s*\(\s*)(["'])([^"'\n]+)\2/g;

let sdk: string | null = null;

/** This package as JavaScript, in a folder of this process's, made once:
 *  what runs a program of it, before its arguments. */
export function sdkProgram(name: string): string[] {
  if (sdk === null) {
    const made = mkdtempSync(join(tmpdir(), "framework-sdk-test-"));
    process.on("exit", () => rmSync(made, { recursive: true, force: true }));
    const own = fileURLToPath(new URL("..", import.meta.url));
    cpSync(join(own, "src"), join(made, "src"), { recursive: true });
    cpSync(join(own, "package.json"), join(made, "package.json"));
    symlinkSync(join(own, "native"), join(made, "native"));
    const run = spawnSync(process.execPath, [join(made, "src/bin/framework-build.mjs")],
      { cwd: join(own, "../.."), encoding: "utf8" });
    if (run.status !== 0) throw new Error(run.stdout + run.stderr);
    sdk = made;
  }
  return ["--enable-source-maps", join(sdk, "js", name)];
}

/** The list `kissly build` writes, of the copy in `run`. */
export function importsWrite(run: string): void {
  const imports: Imports = {};
  for (const name of readdirSync(run, { recursive: true }).map(String).sort()) {
    const path = join(run, name);
    if (!/\.[cm]?[jt]s$/.test(name) || name.includes("node_modules")) continue;
    if (!statSync(path).isFile()) continue;
    const text = readFileSync(path, "utf8");
    imports[name] = [];
    for (const match of text.matchAll(pattern)) {
      const line = text.slice(text.lastIndexOf("\n", match.index) + 1, match.index);
      if (/^\s*(\/\/|\/?\*|import\s+type\b)/.test(line + match[0])) continue;
      const start = Buffer.byteLength(text.slice(0, match.index + match[1].length));
      const end = start + Buffer.byteLength(match[3]) + 2;
      const file = match[3].startsWith(".") ? importResolve(dirname(path), match[3]) : null;
      imports[name].push(file === null ? { start, end, package: match[3] }
        : { start, end, file: relative(run, file).split("\\").join("/") });
    }
  }
  writeFileSync(join(run, imports_name), JSON.stringify(imports));
}

/** Compile the project in `project`, whose generated module is there and
 *  imports its copy as `./run/...`. */
export async function projectCompile(project: string, build = "framework"): Promise<void> {
  const source_path = join(project, build, "handlers.generated.ts");
  const run = join(project, build, "run");
  importsWrite(run);
  const text = readFileSync(source_path, "utf8");
  await handlersCompile({
    run_directory: run, last_directory: null, source_path, project_directory: project,
    registry: (specifier) => text.replaceAll(/(["'])\.\/run\/([^"'\n]+)\1/g,
      (_, _quote, file) => JSON.stringify(specifier(file))),
  });
}
