// The package's JavaScript (src/bin/framework-build.mjs): what
// `kissly build` makes of this package before any of it runs.
//
// The generator run from it writes what the source writes. An output that
// is not of its source is never loaded: a source changed, added or taken
// out, an output damaged or cut short, and a run that ended before its
// list each make all of it again; when nothing changed nothing is written.
//
// Run: npx tsx packages/ts/test/package_build_test.ts

import { spawnSync } from "node:child_process";
import {
  cpSync, existsSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, statSync,
  symlinkSync, writeFileSync,
} from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";

let failed = 0;
function check(name: string, ok: boolean, detail = ""): void {
  if (ok) {
    console.log(`  ${name}: OK`);
  } else {
    failed += 1;
    console.error(`  ${name}: FAILED ${detail}`);
  }
}

const repository = fileURLToPath(new URL("../../..", import.meta.url));
const scratch = mkdtempSync(join(tmpdir(), "framework-package-build-test-"));
const sdk = join(scratch, "framework/node");
mkdirSync(sdk, { recursive: true });
cpSync(join(repository, "packages/ts/src"), join(sdk, "src"), { recursive: true });
writeFileSync(join(sdk, "package.json"), '{"type":"module"}\n');
writeFileSync(join(scratch, "package.json"), '{"type":"module"}\n');
symlinkSync(join(repository, "node_modules"), join(scratch, "node_modules"));

const manifest = join(repository, "examples/ecommerce-ts/framework/manifest.json");
const registry = join(repository, "examples/ecommerce-ts/operations.json");

function build(out: string): { status: number | null; said: string } {
  const run = spawnSync(process.execPath, [
    join(sdk, "src/bin/framework-build.mjs"), manifest, join(scratch, `${out}.ts`), registry,
    join(scratch, `${out}-operations.ts`),
  ], { cwd: scratch, encoding: "utf8" });
  return { status: run.status, said: run.stdout + run.stderr };
}

const js = join(sdk, "js");
const list = join(js, "compiled.json");
const text = (path: string) => readFileSync(path, "utf8");

try {
  const first = build("javascript");
  check("the generator runs from the JavaScript", first.status === 0, first.said);
  const source = spawnSync(process.execPath, [
    "--import", "tsx", join(sdk, "src/bin/framework-codegen.ts"), manifest,
    join(scratch, "typescript.ts"), registry, join(scratch, "typescript-operations.ts"),
  ], { cwd: scratch, encoding: "utf8" });
  check("and from its source", source.status === 0, source.stderr);
  for (const name of [".ts", "-operations.ts"]) {
    check(`both write the same${name}`,
      text(join(scratch, `javascript${name}`)) === text(join(scratch, `typescript${name}`)));
  }
  check("every source has its output", readdirSync(join(sdk, "src"), { recursive: true })
    .filter((path) => String(path).endsWith(".ts"))
    .every((path) => existsSync(join(js, String(path).replace(/\.ts$/, ".js")))));

  const index = join(js, "index.js");
  const whole = text(index);
  const inode = () => statSync(index).ino;
  const before = inode();
  build("again");
  check("nothing changed: nothing is written", inode() === before);

  writeFileSync(index, whole.slice(0, 40));
  build("cut");
  check("an output cut short is made again", text(index) === whole);

  rmSync(list);
  writeFileSync(index, whole + "\nthrow new Error();\n");
  build("no-list");
  check("a run that left no list is not taken for a whole one", text(index) === whole);

  const index_source = join(sdk, "src/index.ts");
  writeFileSync(index_source, `${text(index_source)}\nexport const x_ = 1;\n`);
  writeFileSync(join(sdk, "src/added.ts"), "export const added = 1;\n");
  build("changed");
  check("a source that changed is made again", text(index).includes("x_"));
  check("a source that was added is made", existsSync(join(js, "added.js")));

  rmSync(join(sdk, "src/added.ts"));
  build("gone");
  check("a source that is gone leaves no output", !existsSync(join(js, "added.js")) &&
    !existsSync(join(js, "added.js.map")));

  writeFileSync(join(sdk, "src/codegen.ts"), "export const = ;\n");
  const broken = build("broken");
  check("a source that does not parse stops the build", broken.status !== 0);
  check("and leaves no list", !existsSync(list));
} finally {
  rmSync(scratch, { recursive: true, force: true });
}

if (failed > 0) {
  console.error(`${failed} failed`);
  process.exit(1);
}
console.log("package build: OK");
