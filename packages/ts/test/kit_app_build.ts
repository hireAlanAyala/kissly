// The kit's app built as a project is (packages/ts/adapter.json,
// `app.build`): its handlers run from a copy, `<build>/run/`, as the
// JavaScript the build makes of it (src/compile.ts). `kissly build` has the
// scan write that copy, with each page compiled for the browser. The kit's
// pages are bytes to compare and no pages of a browser's, which the scan
// refuses, so the copy is made here, as the files are.
//
// Run: node --import tsx packages/ts/test/kit_app_build.ts <build's folder>,
// in the copy of the app.

import { cpSync, readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { runCodegen } from "../src/codegen.ts";
import { handlersCompile } from "../src/compile.ts";
import { importsWrite } from "./compiled_project.ts";

const build = process.argv[2];
if (!build) throw new Error("the build's folder is not given");
const at = (name: string) => join(build, name);

const run = at("run");
cpSync("src", join(run, "src"), { recursive: true });
importsWrite(run);
const manifest = JSON.parse(readFileSync(at("manifest.json"), "utf8"));
writeFileSync(at("manifest.run.json"), JSON.stringify({ ...manifest, run }));
const source_path = at("handlers.generated.ts");
const registry = runCodegen({
  manifestPath: at("manifest.run.json"), outputPath: source_path,
  opsRegistryPath: at("operations.json"), opsOutputPath: at("operations.ts"),
});
await handlersCompile({ run_directory: run, last_directory: null, source_path, registry });
