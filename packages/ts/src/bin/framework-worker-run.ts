// framework-worker-run — the project's workers, run by `kissly check`.
//
// Started by the stand-in `check` makes for the outside
// (src/check_worker_standin.zig), from the project's directory, as
//
//   node --enable-source-maps framework/node/js/bin/framework-worker-run.js
//
// in a process that has no network but that stand-in, and none of the
// developer's environment. Commands come on standard input, and answers
// go to the descriptor in FRAMEWORK_WORKER_RUN_FD (worker_run.ts).

import { join, resolve } from "node:path";
import { createInterface } from "node:readline";
import { ambientInstall } from "../ambient.js";
import { generatedLoad, type SidecarRegistry } from "../dispatch.js";
import { leftInWorker } from "../left.js";
import { compiledCheck } from "../compiled.js";
import { build_directory } from "../place.js";
import {
  clockInstall, runner, sayTo, worker_run_fd_variable, worker_run_now_variable,
} from "../worker_run.js";

const fdText = process.env[worker_run_fd_variable] ?? "";
const fd = Number(fdText);
if (!/^[0-9]+$/.test(fdText) || fd < 3) {
  console.error(`error: ${worker_run_fd_variable} is "${fdText}": framework-worker-run is ` +
    "started by `kissly check`, which gives it the descriptor answers go to");
  process.exit(2);
}
const say = sayTo(fd);

// Before the handler modules load, as the worker host does: a reference
// one takes at load is the test's clock, and the wrapper over it. The
// clock reads the test's time from the first line that loads: a value a
// module makes of the time is the same in every `check`.
const startText = process.env[worker_run_now_variable] ?? "";
if (!/^[0-9]+$/.test(startText)) {
  console.error(`error: ${worker_run_now_variable} is "${startText}", and no time`);
  process.exit(2);
}
clockInstall(Number(startText));
ambientInstall();

let registry: SidecarRegistry;
try {
  const directory = resolve(process.cwd(), build_directory);
  registry = await generatedLoad(join(directory, "handlers.generated.ts"),
    compiledCheck(directory).registry);
} catch (e: any) {
  say({ load_failed: String(e?.message ?? e) });
  process.exit(2);
}
// A promise a worker left that fails ends its process, as it ends a
// server's worker process: the stand-in sees it gone.
leftInWorker();

const take = runner(registry, say);
const lines = createInterface({ input: process.stdin, crlfDelay: Infinity });
lines.on("line", take);
// The stand-in is done with this process.
lines.on("close", () => process.exit(0));
say({ ready: true });
