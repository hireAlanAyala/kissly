// What a handler or a worker left running, and that failed: a promise
// nobody waits for (`save(ctx)` of an async function, a `fetch` without
// `await`), or a callback that threw after the phase returned. No call
// of the SDK's is on the stack then to say whose it was, and Node's own
// words for it are a stack of its internals and the end of the process.
//
// It is the application's, and is said so, with its line. The action
// named is the last that ran before it: most often the one that left it,
// and said as what is known, since a promise may have been left by one
// before.

import { placeSaid, thrownPlace, thrownWords } from "./place.js";

let action_last = "";

/** `action`, or a worker, runs now: what is left failing after this is
 *  said to have come after it. */
export function actionRuns(action: string): void {
  action_last = action;
}

/** The failure of a promise that was left, on one line, as a phase's is
 *  written: for a CALL's answer, beside its place (`thrownPlace`). */
export function leftWords(reason: unknown): string {
  return `[action] .${action_last}: a promise failed that nobody waits for: ` +
    thrownWords(reason);
}

/** The same for the log, with the action, why and what to write. */
function leftText(title: string, reason: unknown, why: string, help: string): string {
  const after = action_last === "" ? "" : `  = after: .${action_last}, the last to run\n`;
  return `error: ${title}: ${thrownWords(reason)}${placeSaid(thrownPlace(reason))}\n${after}` +
    `  = why: ${why}\n  = help: ${help}`;
}

/** In a process that answers requests: a promise that failed is said, and
 *  the next CALL answered, as after a handler that threw. A callback that
 *  threw ends the process, as Node ends it: its server starts another. */
export function leftInRequests(): void {
  process.on("unhandledRejection", (reason) => console.error(leftText(
    "a promise that a handler left failed", reason,
    "a [route], [prefetch], [handle] or [render] is done when it returns: nobody waits for a " +
      "promise it leaves, and the request was answered without it",
    "take the call out, or do the work in a [worker] and `await` it there")));
  leftCallbacks("a [worker] is where work that takes time belongs: `await` it there");
}

/** In a worker's process: either ends it, and the server ends the run
 *  that is on as one that gave no answer. */
export function leftInWorker(): void {
  process.on("unhandledRejection", (reason) => {
    console.error(leftText(
      "a promise that a [worker] left failed", reason,
      "a worker's run is over when its function returns: nobody waits for a promise it " +
        "leaves, so this process ends",
      "`await` it, and name the action after it"));
    process.exit(1);
  });
  leftCallbacks("in a [worker], `await` the work, and name the action after it");
}

function leftCallbacks(help: string): void {
  process.on("uncaughtException", (error) => {
    console.error(leftText(
      "a callback threw after its handler had returned", error,
      "nothing of the application is there to catch it, so this process ends, and the server " +
        "starts another",
      help));
    process.exit(1);
  });
}
