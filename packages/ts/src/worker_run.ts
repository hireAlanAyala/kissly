// A worker's own code, run by `kissly check` (src/check_worker_code.zig).
//
// `check` plays a project's tests on a simulated server, and a step of a
// test only says how a worker ended. This is the other half: the
// worker's real function, given the id and the data a test gave it, in a
// process that has no network but `check`'s stand-in
// (src/check_worker_sandbox.zig). The stand-in starts this process,
// writes one command a line to its standard input, and reads one answer
// a line from the descriptor in FRAMEWORK_WORKER_RUN_FD:
//
//   in   {"run": {"worker", "id", "data", "now", "timeout"}}
//                                                    data: JSON, as text
//        {"abort": true}                             stop: `check` waits no longer
//        {"quiet": {"question": n, "activity": a}}   to "idle": nothing is on its way
//        {"answer": {"ok": true, "rows": hex}}       to a query
//        {"answer": {"ok": false, "text": "..."}}
//   out  {"ready": true}                             the project is loaded
//        {"load_failed": "..."}
//        {"query": {"mode", "sql", "count", "params": hex}}
//        {"file": "pack"}                            it asked for a file
//        {"idle": n}                                 the worker only waits
//        {"aborted": true}                           its `// timeout` passed
//        {"waits": ms}                               after that, it began a wait
//        {"end": {"kind": "named", "action", "data"}}
//        {"end": {"kind": "threw", "text"}}
//
// A run is what the worker host makes of a CALL (worker_host.ts): the
// same scope, the same `ctx`, the same rules for `action.<name>`. Three
// things are otherwise, and each is said where it shows:
//
// - The clock is the test's, and nobody waits for it (worker_clock.ts).
//   A test's time is not today's: a worker that compares a row's time
//   with `Date.now()` would find every hold of every test long over. And
//   a worker is given the whole of its `// timeout`: when it only waits
//   (`idleNow`) and the stand-in says that nothing is on its way to it
//   or from it, the clock moves to its next timer at once (`Jumps`).
//   When the `// timeout` has passed, `ctx.signal` says so and the
//   clock moves no more: what the worker does then takes the time it
//   takes, as the stand-in measures it.
// - A query is answered from the test's database as it was at the step.
// - A file is not given (`pack`, `unpack`): the run is told so.

import { writeSync } from "node:fs";
import {
  failure_text_max, frame_max, worker_queries_max,
} from "./protocol_generated.js";
import { readRowSet, writeParams } from "./serde.js";
import { sqlShown, statementRefusal, statementRefused, thrownAt } from "./answer.js";
import { actionRuns } from "./left.js";
import { thrownWords } from "./place.js";
import { runWorker, RunScope } from "./action.js";
import type { SidecarRegistry } from "./dispatch.js";
import { invariant as assert, type ReadDb } from "./types.js";
import { parametersRefusal } from "./arguments.js";
import { limitError, textCut } from "./failure.js";
import {
  clockAfter, clockEpoch, clockJump, clockSet, clockWaits, clockWatch,
} from "./worker_clock.js";

export { clockInstall, clockSet } from "./worker_clock.js";

/** The variable that names the descriptor answers go to. */
export const worker_run_fd_variable = "FRAMEWORK_WORKER_RUN_FD";
/** The variable that holds the time the clock begins at, in milliseconds. */
export const worker_run_now_variable = "FRAMEWORK_WORKER_RUN_NOW";

// --- A run ---

const decoder = new TextDecoder();
const encoder = new TextEncoder();

/** What the stand-in is told. */
export type Said =
  | { ready: true }
  | { load_failed: string }
  | { query: { mode: "query" | "queryAll"; sql: string; count: number; params: string } }
  | { file: string }
  | { idle: number }
  | { aborted: true }
  | { waits: number }
  | { settled: true }
  | { end: { kind: "named"; action: string; data: string } |
      { kind: "threw"; text: string } };

export type QueryAnswer = { ok: true; rows: string } | { ok: false; text: string };

/** One run of one worker, as `runner` below makes them. */
export class WorkerRun {
  readonly controller = new AbortController();
  private readonly say: (said: Said) => void;
  private readonly params = new Uint8Array(frame_max);
  private queries = 0;
  private queue: Promise<void> = Promise.resolve();
  /** The query that waits for its answer. */
  private waiting: ((answer: QueryAnswer) => void) | null = null;
  private returned = false;

  /** A query waits for its answer: the run does not only wait. */
  get asks(): boolean {
    return this.waiting !== null;
  }

  constructor(say: (said: Said) => void) {
    this.say = say;
  }

  /** The run's time is up: its signal says so, and its queries are
   *  refused, as the worker host does when the server stops a run. */
  abort(worker: string): void {
    if (this.controller.signal.aborted) return;
    this.controller.abort(new Error(`the run of .${worker} has ended: its timeout passed`));
    const waiting = this.waiting;
    this.waiting = null;
    waiting?.({ ok: false, text: "the run has ended: its timeout passed" });
  }

  /** The stand-in's answer to the query that waits. */
  answer(answer: QueryAnswer): void {
    const waiting = this.waiting;
    // One that came after the run's time was up: nobody waits.
    if (waiting === null) return;
    this.waiting = null;
    waiting(answer);
  }

  async run(
    registry: Pick<SidecarRegistry, "workerFunctions" | "OperationValues">,
    worker: string, id: string, data: string,
  ): Promise<void> {
    const entry = registry.workerFunctions[worker];
    if (entry === undefined) {
      const text = `.${worker} is no worker of this project as it is loaded`;
      this.say({ end: { kind: "threw", text } });
      return;
    }
    actionRuns(worker);
    const scope = new RunScope(worker, new Set(entry.operations), registry.OperationValues);
    const run = this;
    const read = (mode: "query" | "queryAll") => {
      const name = mode === "query" ? "db.query" : "db.queryAll";
      const query: ReadDb["query" | "queryAll"] = function (sql, parameters) {
        const shape = parametersRefusal(name, arguments.length, parameters);
        const refused = shape === null ? null : thrownAt(new Error(shape), query);
        return run.query(worker, name, mode, query, String(sql),
          refused === null ? parameters.slice() : [], refused);
      };
      return query;
    };
    const db: ReadDb = { query: read("query"), queryAll: read("queryAll") };
    scope.files = {
      signal: this.controller.signal,
      ask: (what) => {
        this.say({ file: what });
        return Promise.reject(new Error(`${what}: \`kissly check\` gives a worker's own code ` +
          "no file: this run is not one of a server's"));
      },
    };
    let end: Extract<Said, { end: unknown }>["end"];
    try {
      const ctx = { id, data: JSON.parse(data), signal: this.controller.signal };
      const call = await runWorker(
        scope, entry.fn as (ctx: unknown, db: unknown) => unknown, ctx, db);
      end = {
        kind: "named", action: actionName(registry.OperationValues, call.operation),
        data: decoder.decode(call.data),
      };
    } catch (e) {
      const text = decoder.decode(textCut(encoder.encode(thrownWords(e)), failure_text_max));
      end = { kind: "threw", text };
    }
    this.returned = true;
    this.say({ end });
  }

  /** A query of the run's, one at a time and in the order asked, as the
   *  worker host hands them over. */
  private query(
    worker: string, name: string, mode: "query" | "queryAll", call: Function, sql: string,
    params: unknown[], refusedCall: Error | null,
  ): Promise<any> {
    const refusal = refusedCall === null ? statementRefusal(sql, params) : null;
    const refused = refusal === null ? refusedCall : statementRefused(name, refusal, call);
    const answer = this.queue.then(() => this.queryNow(worker, name, mode, sql, params, refused));
    this.queue = answer.then(() => {}, () => {});
    return answer;
  }

  private queryNow(
    worker: string, name: string, mode: "query" | "queryAll", sql: string, params: unknown[],
    refused: Error | null,
  ): Promise<any> {
    if (this.controller.signal.aborted) {
      const ended = `${name}: the run of .${worker} has ended: its timeout passed`;
      return Promise.reject(new Error(ended));
    }
    if (this.returned) {
      return Promise.reject(new Error(`${name}: the worker .${worker} has already ended`));
    }
    if (this.queries >= worker_queries_max) {
      return Promise.reject(limitError(new Error(
        `${name}: a worker may make ${worker_queries_max} queries (worker_queries_max), ` +
        "and this one has")));
    }
    if (refused !== null) return Promise.reject(refused);
    let length: number;
    try {
      const view = new DataView(this.params.buffer);
      length = writeParams(view, 0, params as any[]);
    } catch (e) {
      return Promise.reject(e);
    }
    this.queries += 1;
    assert(this.waiting === null, "a run has one query waiting at a time");
    return new Promise<any>((resolve, reject) => {
      this.waiting = (answer) => {
        if (!answer.ok) {
          reject(new Error(`${name}: ${answer.text}: ${sqlShown(sql)}`));
          return;
        }
        try {
          const bytes = Buffer.from(answer.rows, "hex");
          const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
          const read = readRowSet(view, 0, `a row of \`${sqlShown(sql)}\``);
          // The rows are the whole of what was given, as a worker's
          // process holds an answer to (worker_host.ts, queryResultRead).
          if (read.offset !== bytes.length || bytes.length * 2 !== answer.rows.length) {
            throw new Error(`the rows given for \`${sqlShown(sql)}\` are not exactly a row set`);
          }
          const rows = read.result?.rows || [];
          resolve(mode === "queryAll" ? rows : (rows.length > 0 ? rows[0] : null));
        } catch (e) {
          reject(e);
        }
      };
      this.say({ query: {
        mode, sql, count: params.length,
        params: Buffer.from(this.params.subarray(0, length)).toString("hex"),
      } });
    });
  }
}

function actionName(values: Readonly<Record<string, number>>, value: number): string {
  for (const name of Object.keys(values)) if (values[name] === value) return name;
  throw new Error(`the worker named an action of value ${value}, which the project has not`);
}

// --- When the worker only waits ---

const realSetImmediate = globalThis.setImmediate;
const realSetInterval = globalThis.setInterval;
const realClearInterval = globalThis.clearInterval;

/** How often a run is looked at to see whether it only waits, by the
 *  machine's clock. What it bounds: how long a wait that can be jumped
 *  is waited for real before it is. Why this number: the shortest a
 *  timer of Node's can be; a look is a list of a few names. */
const look_every_ms = 1;

/** What the process keeps open by itself: the pipes its commands come on
 *  and its errors go to. Counted when the runner is made. */
function pipesCount(): number {
  return process.getActiveResourcesInfo().filter((kind) => kind === "PipeWrap").length;
}

/** How many looks a connection that is made and has carried nothing is
 *  taken for work. What it bounds: how long a worker that waits for a
 *  service to speak first (a mail server's greeting) is waited for
 *  before the clock jumps. Why: a process's first `fetch` connects, and
 *  then waits for Node to compile its reader of HTTP on another thread,
 *  which Node lists nowhere. That was 1 ms, and 21 on a busy processor;
 *  a quarter of a second is ten times that. Looks are counted and not
 *  time, so that a machine that gives this process no turn does not use
 *  them up. */
export const unsaid_looks_max = 250;

const unsaid_looks = new WeakMap<object, number>();

/** Whether a connection among `handles` is made, has carried nothing,
 *  and was looked at less than `unsaid_looks_max` times. */
export function unsaidYet(handles: readonly object[]): boolean {
  let yet = false;
  for (const handle of handles) {
    const socket = handle as { remoteAddress?: string; bytesRead?: number; bytesWritten?: number };
    // A pipe has no address, and what listens carries nothing.
    if (typeof socket.remoteAddress !== "string") continue;
    if (socket.bytesRead !== 0 || socket.bytesWritten !== 0) continue;
    const looks = unsaid_looks.get(handle) ?? 0;
    if (looks >= unsaid_looks_max) continue;
    unsaid_looks.set(handle, looks + 1);
    yet = true;
  }
  return yet;
}

/**
 * Whether the worker only waits: nothing of it runs, and nothing it
 * began is on its way but connections (what they carry is the
 * stand-in's to say) and timers of the clock. A file being read, a name
 * being asked, a child process, a timer Node keeps for itself (a
 * socket's own timeout): each is work that takes its own time, and the
 * clock does not jump past it.
 */
export function idleNow(run: WorkerRun, pipes: number, ended: boolean): boolean {
  if (run.asks) return false;
  let pipes_now = 0;
  for (const kind of process.getActiveResourcesInfo()) {
    if (kind === "TCPSocketWrap") continue;
    if (kind === "PipeWrap") pipes_now += 1; else return false;
  }
  if (pipes_now > pipes) return false;
  const handles = (process as unknown as { _getActiveHandles(): { timeout?: unknown }[] })
    ._getActiveHandles();
  // Of a run that ended too: what it sent and did not wait for is counted.
  if (unsaidYet(handles)) return false;
  // A run that ended is not jumped: a timer of Node's own is no matter.
  if (ended) return true;
  for (const handle of handles) {
    if (typeof handle.timeout === "number" && handle.timeout > 0) return false;
  }
  return true;
}

/**
 * The jumps of one run's clock. A jump is made when the worker only
 * waits, twice over: asked in two turns of the loop, the stand-in said
 * both times that it holds nothing unread and sent nothing since
 * (`activity` the same), and no timer changed here between. One turn
 * lies between the two, so what the stand-in sent before its first
 * answer has been read here before the second.
 *
 * When the run has ended (`settle`), the same is asked once more, and no
 * jump follows: what the run sent and did not wait for (a request beside
 * the one it awaited, one it forgot) has come to the stand-in by then,
 * every time, and so the stand-in counts the same requests at every run.
 */
class Jumps {
  private asked = 0;
  private asked_epoch = -1;
  private stable: number | null = null;
  private on = true;
  private settled: (() => void) | null = null;
  private looks: ReturnType<typeof realSetInterval>;
  private static questions = 0;

  constructor(
    private readonly waits: (ended: boolean) => boolean,
    private readonly say: (said: Said) => void,
  ) {
    this.looks = realSetInterval(() => this.look(), look_every_ms);
    this.looks.unref();
  }

  stop(): void {
    this.on = false;
    realClearInterval(this.looks);
  }

  /** The run has ended: say so to `done` when nothing is on its way. */
  settle(done: () => void): void {
    this.stop();
    this.on = true;
    this.settled = done;
    this.asked = 0;
    this.stable = null;
    this.looks = realSetInterval(() => this.look(), look_every_ms);
    this.looks.unref();
  }

  private look(): void {
    if (!this.on || this.asked !== 0) return;
    const ended = this.settled !== null;
    if ((!ended && !clockWaits()) || !this.waits(ended)) {
      this.stable = null;
      return;
    }
    Jumps.questions += 1;
    this.asked = Jumps.questions;
    this.asked_epoch = clockEpoch();
    this.say({ idle: this.asked });
  }

  quiet(question: number, activity: number): void {
    if (question !== this.asked) return;
    // In a turn of its own: after everything that came with the answer.
    realSetImmediate(() => {
      this.asked = 0;
      if (!this.on) return;
      const done = this.settled;
      const moved = done === null && clockEpoch() !== this.asked_epoch;
      if (moved || !this.waits(done !== null)) {
        this.stable = null;
        return;
      }
      if (this.stable !== activity) {
        this.stable = activity;
        this.look();
        return;
      }
      this.stable = null;
      if (done !== null) {
        this.stop();
        done();
        return;
      }
      clockJump();
      realSetImmediate(() => this.look());
    });
  }
}

/**
 * Serve the stand-in: each line of `input` is a command, and `say`
 * writes an answer. One run at a time, as a worker process has; a `run`
 * while one is on is the stand-in's mistake, and ends the process.
 * `waits` is `idleNow` but in a test, whose own process never only waits.
 */
export function runner(
  registry: Pick<SidecarRegistry, "workerFunctions" | "OperationValues">,
  say: (said: Said) => void,
  waits: (run: WorkerRun, pipes: number, ended: boolean) => boolean = idleNow,
): (line: string) => void {
  let current: { run: WorkerRun; worker: string; jumps: Jumps } | null = null;
  // The run before, whose last requests may still be on their way.
  let settling: Jumps | null = null;
  // The pipes of the process itself, counted when the first run begins:
  // the one its commands come by is open by then, and so are these two,
  // which Node opens at first use. Any more is a child's, and a wait.
  void process.stdout;
  void process.stderr;
  let pipes = -1;
  return (line) => {
    const command = JSON.parse(line);
    if (command.run !== undefined) {
      assert(current === null, "the stand-in asks for one run at a time");
      const { worker, id, data, now, timeout } = command.run;
      assert(Number.isSafeInteger(timeout) && timeout > 0, "a run has its worker's timeout");
      settling?.stop();
      settling = null;
      if (pipes < 0) pipes = pipesCount();
      const pipes_own = pipes;
      clockSet(now);
      const run = new WorkerRun(say);
      const mine = { run, worker, jumps: new Jumps((ended) => waits(run, pipes_own, ended), say) };
      current = mine;
      // The worker's own `// timeout`, on its clock. From then on the
      // clock is the machine's: how long the worker takes to stop is
      // measured, and not jumped.
      const cancel = clockAfter(timeout, () => {
        mine.jumps.stop();
        let told = false;
        clockWatch((delay_ms) => {
          if (!told) say({ waits: delay_ms });
          told = true;
        });
        run.abort(worker);
        say({ aborted: true });
      });
      void run.run(registry, worker, id, data).finally(() => {
        cancel();
        clockWatch(null);
        if (current === mine) current = null;
        settling = mine.jumps;
        mine.jumps.settle(() => {
          if (settling === mine.jumps) settling = null;
          say({ settled: true });
        });
      });
    } else if (command.abort !== undefined) {
      current?.jumps.stop();
      current?.run.abort(current.worker);
    } else if (command.quiet !== undefined) {
      current?.jumps.quiet(command.quiet.question, command.quiet.activity);
      settling?.quiet(command.quiet.question, command.quiet.activity);
    } else if (command.answer !== undefined) {
      current?.run.answer(command.answer);
    } else {
      throw new Error(`the stand-in said what is no command: ${line}`);
    }
  };
}

/** Write one answer as a line to the descriptor: whole, before anything
 *  else runs, since the process may be killed at any time. */
export function sayTo(fd: number): (said: Said) => void {
  return (said) => {
    const bytes = encoder.encode(`${JSON.stringify(said)}\n`);
    let written = 0;
    while (written < bytes.length) written += writeSync(fd, bytes, written);
  };
}
