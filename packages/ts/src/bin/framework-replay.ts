// framework-replay — the project's handlers, given recorded CALLs again.
//
// Started by the server's `replay` command (src/replay_command.zig),
// from the project's directory, as
//
//   node --enable-source-maps framework/node/js/bin/framework-replay.js
//
// with the recorded CALLs on standard input and the descriptor answers
// go to in FRAMEWORK_REPLAY_FD (replay.ts). Run by `node` itself, not
// through `npx`, so NODE_OPTIONS (`--inspect-brk`) reaches this process
// and no other.

import { appendFileSync } from "node:fs";
import { resolve } from "node:path";
import { ambientInstall } from "../ambient.js";
import { assertsWatch } from "../assert.js";
import { generatedLoad, sidecarDispatch, type SidecarRegistry } from "../dispatch.js";
import {
  left_fails_variable, replayHello, replayReport, replayServe, replay_fd_variable,
} from "../replay.js";
import { handlersRead } from "../fingerprint.js";
import { build_directory } from "../place.js";

const fdText = process.env[replay_fd_variable] ?? "";
const fd = Number(fdText);
if (!/^[0-9]+$/.test(fdText) || fd < 3) {
  console.error(`error: ${replay_fd_variable} is "${fdText}": framework-replay is started by ` +
    "the server's replay command (kissly replay), which gives it the descriptor answers go to");
  process.exit(2);
}

const genPath = resolve(process.cwd(), build_directory, "handlers.generated.ts");

// The code this process answers with, as the live sidecar states its own
// (fingerprint.ts): replay compares it with the record's.
let fingerprint: bigint;
let module: string;
try {
  ({ fingerprint, module } = handlersRead(process.cwd()));
} catch (e: any) {
  const message = String(e?.message ?? e);
  console.error(message.startsWith("error[") ? message : `error[handlers_stale]: your handlers cannot be read\n  = cause: ${message}\n` +
    "  = help: `kissly build`, in the project's folder, writes what they are loaded from");
  process.exit(2);
}

// Before the handler modules load, as the live sidecar does: a
// reference one takes at load is then the wrapper that refuses it in a
// phase (ambient.ts).
ambientInstall();

// `check` gives a file for the places of the asserts that run
// (src/check_audit.zig). Before the modules load: one may assert then.
const assertsPath = process.env.FRAMEWORK_ASSERTS_SEEN ?? "";
const assertsNew = assertsPath === "" ? null : assertsWatch();

let registry: SidecarRegistry;
try {
  registry = await generatedLoad(genPath, module);
} catch (e: any) {
  console.error(e?.message ?? e);
  // Replay is run to read a handler's failure: the whole stack of what
  // could not be loaded. `check` is not, and its place is said above.
  const stack = e?.cause?.stack;
  if (typeof stack === "string" && process.env[left_fails_variable] !== "1") {
    console.error(stack);
  }
  process.exit(2);
}

// `check` reads what the handlers of a failed test print
// (src/check_printed.zig), and has said why the CALL failed already.
const quiet = process.env.FRAMEWORK_REPLAY_QUIET === "1";
const answer = sidecarDispatch(registry, quiet ? () => {} : replayReport);
/** Written before the answer is: the process is killed at any time. */
const answerSeen: typeof answer = (...call) => {
  const answered = answer(...call);
  for (const place of assertsNew?.() ?? []) appendFileSync(assertsPath, `${place}\n`);
  return answered;
};
await replayServe(
  answerSeen, replayHello(registry.OperationValues, registry.buildDigest, fingerprint), 0, fd,
  process.env[left_fails_variable] === "1");
process.exit(0);
