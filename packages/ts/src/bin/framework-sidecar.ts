#!/usr/bin/env -S node --import tsx
// framework-sidecar — loads generated handler registry and starts the SHM sidecar.
//
// Usage: framework-sidecar <shm-name> <socket-path>
// Started by the project's server (`command_typescript`,
// server_processes.zig), in the project's folder:
//   node --enable-source-maps framework/node/js/bin/framework-sidecar.js <shm-name> <socket-path>
// node itself: no loader, no npx and no shell around it. What it loads is
// the JavaScript the build made of the project's files (compile.ts) and of
// this package (framework-build.mjs); the option has every stack say the
// TypeScript's own file and line.
// The server pairs only the process it started (contract clause P9),
// and refuses, and stops, when a process it started started this one.
//
// What the process is, the server says in the environment, beside SHM
// and SOCK, so the start line is the same for both: FRAMEWORK_ROLE=requests
// runs the request sidecar, FRAMEWORK_ROLE=worker the worker host
// (worker_host.ts), which runs one worker's run at a time. The server
// always sets it (supervisor.zig, under `kissly dev` too), so unset is an
// error: a start wrapper that dropped the environment would otherwise
// make every worker process a request process the server refuses, and
// its runs would wait without a word. The name is the framework's own,
// not one a developer's wrapper uses for something else. Beside it,
// FRAMEWORK_PROCESS, the id the server started the process with.

import { resolve } from "path";
import { createSidecar, processIdDraw, processIdFromEnvironment } from "../sidecar.js";
import { debugSay } from "../shm_client.js";
import { createWorkerHost } from "../worker_host.js";
import { generatedLoad } from "../dispatch.js";
import { build_directory } from "../place.js";
import { ambientInstall } from "../ambient.js";
import { handlersRead } from "../fingerprint.js";
import { leftInRequests, leftInWorker } from "../left.js";
import { startFailureSay } from "../load_failure.js";

const shmName = process.argv[2];
const sockPath = process.argv[3];

if (!shmName) {
  console.error("Usage: framework-sidecar <shm-name> <socket-path>");
  process.exit(1);
}

const role = process.env.FRAMEWORK_ROLE;
if (role === undefined) {
  console.error("error: FRAMEWORK_ROLE is not set; the server sets it to \"requests\" or " +
    "\"worker\" when it starts this process. A `node` of your own that clears the environment " +
    "must pass it on.");
  process.exit(1);
}
if (role !== "requests" && role !== "worker") {
  console.error(`error: FRAMEWORK_ROLE is ${JSON.stringify(role)}; it is "requests" or "worker"`);
  process.exit(1);
}

// The id the server started this process with (FRAMEWORK_PROCESS), which
// READY says: a server that starts its sidecars pairs no process it did
// not start, and asks a kill by this id (protocol 22). A worker process
// is started only so: a server pairs one only if it can kill it. A
// request process started by someone else (`--sidecar`)
// draws its own.
let processId: bigint;
try {
  processId = processIdFromEnvironment(process.env.FRAMEWORK_PROCESS) ?? (() => {
    if (role === "worker") {
      throw new Error("error: FRAMEWORK_PROCESS is not set; the server sets it when it starts " +
        "a worker process, and pairs no worker process it did not start. A `node` of your " +
        "own that clears the environment must pass it on.");
    }
    return processIdDraw();
  })();
} catch (e: any) {
  console.error(String(e?.message ?? e));
  process.exit(1);
}

// The module that binds the project's functions, as it is named.
const genPath = resolve(process.cwd(), build_directory, "handlers.generated.ts");

// Before the handler modules load: a reference one takes at load
// (`const now = Date.now`) is then the wrapper that refuses it in a
// phase (ambient.ts).
ambientInstall();

try {
  // The code this process answers with, said in its READY
  // (fingerprint.ts): once, before the handlers load, so it is what is
  // about to be loaded.
  const fingerprintStart = performance.now();
  const { fingerprint, module } = handlersRead(process.cwd());
  const fingerprint_ms = (performance.now() - fingerprintStart).toFixed(1);
  // What is wrong with the generated module, if anything, is said by
  // `generatedLoad` in the text it throws.
  const registry = await generatedLoad(genPath, module);
  // Said once they loaded: handlers that do not are tried again and
  // again, and why is said once (load_failure.ts).
  debugSay(`[shm] handlers ${(fingerprint >> 80n).toString(16).padStart(12, "0")} ` +
    `(fingerprint in ${fingerprint_ms} ms)`);
  if (role === "worker") {
    leftInWorker();
    createWorkerHost(shmName, sockPath, registry, fingerprint, processId);
  } else {
    leftInRequests();
    createSidecar(shmName, sockPath, registry, fingerprint, processId);
  }
} catch (e: any) {
  const message = String(e?.message ?? e);
  startFailureSay(
    message.startsWith("error[") ? message :
      `error[handlers_stale]: your handlers cannot be loaded\n  = cause: ${message}\n` +
      "  = help: `kissly build`, in the project's folder, writes what they are loaded from");
  process.exit(1);
}
