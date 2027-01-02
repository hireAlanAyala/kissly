#!/usr/bin/env -S npx tsx
// framework-codegen — reads scanner manifest and generates handler dispatch code.
//
// Usage: framework-codegen <manifest.json> <output.ts> [operations.json] [operations.ts] [run]
// `run` is the copy of the handlers the scan wrote: their JavaScript is
// then made in it too (compile.ts), from the copy before it when `run` is
// the next one's (`framework/run.next`).
// Run by `kissly build`, from the copy of this package in the
// project's framework/node/.

import { codegenFailureSay, runCodegen } from "../codegen.js";
import { CompileError, handlersCompile } from "../compile.js";

const manifestPath = process.argv[2];
const outputPath = process.argv[3];
const opsRegistryPath = process.argv[4];
const opsOutputPath = process.argv[5];
const runDirectory = process.argv[6];

if (!manifestPath || !outputPath) {
  console.error("Usage: framework-codegen <manifest.json> <output.ts> [operations.json] " +
    "[operations.ts] [run]");
  process.exit(1);
}

// What fails is said once, without a stack: the developer's setup (a
// file it cannot read or write) plainly, with what to do, and
// anything else as the framework's fault, with its cause
// (`codegenFailureSay`).
try {
  const registry = runCodegen({ manifestPath, outputPath, opsRegistryPath, opsOutputPath });
  if (runDirectory !== undefined) {
    await handlersCompile({
      run_directory: runDirectory,
      last_directory: runDirectory.endsWith(".next") ? runDirectory.slice(0, -5) : null,
      source_path: outputPath, registry,
    });
  }
} catch (error) {
  // The developer's code, said as the build says it.
  console.error(error instanceof CompileError ? error.message : codegenFailureSay(error));
  process.exit(1);
}
