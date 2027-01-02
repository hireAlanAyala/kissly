// What the sidecar answers a CALL with: the one path from a CALL's
// bytes to its RESULT's, through the project's route, prefetch, handle
// and render.
//
// The live sidecar (sidecar.ts) gives it the CALLs it reads from shared
// memory; replay (replay.ts) gives it a recorded CALL read from a pipe.
// Neither has a second way to run a handler: what replay runs is what
// the server's requests ran. It holds no transport, no database and no
// worker: a handle's writes and dispatches are data in the answer, and
// nothing here applies or runs them. A worker runs in a process of its
// own (worker_host.ts); the operation it names comes back here as a
// submitted_prefetch CALL, then a handle_render with no visitor.
//
// 1-RT: the server routes and runs the prefetch's queries itself and
// sends one handle_render CALL; handle and render run here. 2-RT: the
// server sends a route_prefetch CALL, the answer declares the queries,
// the server runs them and sends a handle_render CALL.

import { routeFind, routeIndex } from "./routing.js";
import {
  methodNames, routedBodyJson, routedId, runRoute,
  type RequestContext, type RouteDeclined, type RouteEntry, type RouteOutcome,
  prefetchParamsMatch, type PrefetchQuerySpec,
} from "./route_request.js";
import { capturePrefetch, type PrefetchCapture } from "./prefetch_capture.js";
import {
  isAsyncFunction, notAsync, settleIgnored, synchronousPhases, thenable,
} from "./synchronous.js";
import {
  answerFieldsCheck, declarationsEncode, handleAnswerEncode, idRead, keepRead,
  operationContextRead, prefetchedRead, routeAnswerEncode, routeBodyCheck, route_body_max,
  sessionRead, statusRead, status_unknown_max, thrownAt, writeOptionsRefusal, writeRecord,
  type SessionAnswer, Write,
} from "./answer.js";
import { HandlerRandom } from "./random.js";
import { jsonStop } from "./json_stop.js";
import { packNamesRead, packsNone, packsOf } from "./packs.js";
import { pageMake, pageSeal, type RenderItem } from "./items.js";
import {
  ResultFlag, RouteDecline, failure_text_max, frame_max, body_max_default, declined_id_max,
  operation_context_size,
} from "./protocol_generated.js";
import { DispatchScope, runHandle } from "./worker.js";
import { ambientInstall, phaseRun } from "./ambient.js";
import { writeRefusal } from "./arguments.js";
import { loadFailureText } from "./load_failure.js";
import { actionRuns } from "./left.js";
import { listMeant } from "./rows.js";
import { pathOf, placeSaid, sourceNames, thrownPlace } from "./place.js";
import {
  failure_data_max, failureClassOf, failureDataWrite, phaseError, textCut, unreadableError,
} from "./failure.js";
import { existsSync, realpathSync } from "node:fs";
import { pathToFileURL } from "node:url";

// The phase names live in types.ts, which imports nothing, so the build's
// codegen.ts can share them without loading the sidecar's runtime.
import {
  invariant as assert, phaseList, phaseNames, phasesRequired, type OperationKind, type PhaseName,
  type WriteDb, type WriteOptions,
} from "./types.js";
export { phaseNames, type PhaseName };

/** One operation's functions, by phase, as the generated phases table
 *  holds them: exactly the keys its kind has (`phasesRequired`). */
export interface OperationEntry {
  route?: (req: any) => any;
  prefetch?: (ctx: any, db: any) => any;
  handle?: (ctx: any, db: any) => unknown;
  render?: (ctx: any, page: any) => unknown;
}

/** A worker, as the generated workers table holds it: its function,
 *  its `// timeout`, its `// failed` operation, and the operations its
 *  body names (`operation.<name>(`), the only ones it may call. */
export interface WorkerEntry {
  fn: (ctx: any, db: any) => unknown;
  timeout_ms: number;
  failed: string;
  operations: readonly string[];
}

/** Registry of the generated handlers — injected by the bin entry point.
 *  Every table keyed by operation has no prototype (codegen.ts writes
 *  them with `table`): a name that is not an operation of it, as
 *  `constructor`, is undefined there. */
export interface SidecarRegistry {
  /** Per operation, the function each of its annotations binds, by
   *  phase: the function under `// [handle] .op` is `phases.op.handle`,
   *  whatever it is called. */
  phases: Readonly<Record<string, OperationEntry>>;
  routeTable: ReadonlyArray<{ method: string; pattern: string; operation: string; query_params: string[] }>;
  prefetchKeyMap: Readonly<Record<string, Array<{ key: string; mode: "query" | "queryAll" }>>>;
  /** Per operation, the queries the server runs itself (one round trip). */
  prefetchParams: Readonly<Record<string, PrefetchQuerySpec[]>>;
  /** Every operation of the project, by name: the sidecar's, and the
   *  native ones and those no handler serves any more. */
  OperationValues: Readonly<Record<string, number>>;
  workerFunctions: Readonly<Record<string, WorkerEntry>>;
  /** The operations a worker submits: every worker's `failed` and every
   *  operation a worker's body names (`submittedOf`). Each may be sent
   *  as a submitted_prefetch, and a handle_render with no visitor. */
  submitted: ReadonlySet<string>;
  /** The project's body limit, `body_max` in `.framework` (codegen.ts
   *  writes it when it is set): the most bytes of JSON a `route` may
   *  return. Absent: the framework's default, `body_max_default`. */
  bodyMax?: number;
  /** The crons, by operation: each one's interval in milliseconds
   *  (codegen.ts). The server runs them on its schedule; a cron's CALL
   *  is a handle_render with no route, and nothing is rendered for it. */
  crons: Readonly<Record<string, number>>;
  /** Per operation with a handle, the statuses the build read in it, and
   *  "ok" (codegen.ts): one it returns that is not among them fails it. */
  statuses: Readonly<Record<string, readonly string[]>>;
  /** The build the table was generated in (codegen.ts, from the manifest's
   *  build_digest): stated in READY, where a server of another build refuses it. */
  buildDigest: bigint;
}

/** The tables of a registry that are keyed by operation. */
const operationTables = [
  "phases", "workerFunctions", "crons", "prefetchKeyMap", "prefetchParams", "OperationValues",
  "statuses",
] as const;

/** A table as `table` in the generated module makes one: an object
 *  with no prototype. */
function operationTableIs(value: unknown): boolean {
  return value !== null && typeof value === "object" && Object.getPrototypeOf(value) === null;
}

/** The operations the workers of `workerFunctions` submit: each one's
 *  failure operation and each operation its body names. The registry's
 *  `submitted`, derived from the workers table and not written apart
 *  from it, so the two cannot disagree. */
export function submittedOf(workerFunctions: SidecarRegistry["workerFunctions"]): Set<string> {
  const submitted = new Set<string>();
  for (const worker of Object.values(workerFunctions)) {
    // A worker that is not an entry is refused by `registryCheck`, after
    // this, in its own words.
    if (typeof worker?.failed === "string") submitted.add(worker.failed);
    if (!Array.isArray(worker?.operations)) continue;
    for (const operation of worker.operations) submitted.add(operation);
  }
  return submitted;
}

/** An operation's kind, by the tables that name it. An operation a
 *  worker submits is a request when it has a route as well. */
function operationKind(registry: SidecarRegistry, operation: string): OperationKind {
  if (Object.hasOwn(registry.crons, operation)) return "cron";
  if (Object.hasOwn(registry.workerFunctions, operation)) return "worker";
  if (registry.submitted.has(operation) && !Object.hasOwn(registry.phases[operation], "route")) {
    return "submitted";
  }
  return "request";
}

/** Refuse a registry that is not exactly what `kissly build`
 *  generates for a project whose handlers the build accepted: every
 *  operation of the phases table has exactly the phases of its kind,
 *  each a function, and
 *  every other table names only operations of it, as the kind it is.
 *  The generated table binds each annotation's function by its name;
 *  a name bound to something else (`export const handle = 5`) is
 *  accepted by the build and refused here, at load, before any CALL. A
 *  registry from any other road is held to the same. */
export function registryCheck(registry: SidecarRegistry): void {
  for (const name of operationTables) {
    if (!operationTableIs(registry[name])) tableRefuse(name);
  }
  if (!Array.isArray(registry.routeTable)) tableRefuse("routeTable");
  const { phases, OperationValues } = registry;
  workersAndCronsCheck(registry);

  const counts: Record<OperationKind, number> = { request: 0, worker: 0, cron: 0, submitted: 0 };
  for (const [operation, entry] of Object.entries(phases)) {
    if (entry === null || typeof entry !== "object") {
      throw new Error(`${operation}: its phases are not a table of functions`);
    }
    if (!Object.hasOwn(OperationValues, operation)) {
      throw new Error(`${operation}: it has handlers and is not in the operations table`);
    }
    if (operation === "root") {
      throw new Error("root: it has handlers, and root is the operation of no request");
    }
    const kind = operationKind(registry, operation);
    const found = Object.keys(entry);
    const required = phasesRequired(kind);
    const exact = found.length === required.length &&
      required.every((phase) => Object.hasOwn(entry, phase));
    if (!exact) {
      throw new Error(`${operation}: its phases are ${phaseList(found)}, and a ${kind} has ` +
        `exactly ${phaseList(required)}`);
    }
    for (const phase of required) {
      const value = entry[phase];
      if (typeof value !== "function") throw new Error(`${operation}: its ${phase} is not a function`);
    }
    counts[kind] += 1;
  }
  routesCheck(registry);
  statusesCheck(registry);
  assert(counts.request + counts.worker + counts.cron + counts.submitted ===
    Object.keys(phases).length,
    "every operation of the phases table is a request, a worker, a cron or submitted");
}

/** The workers and crons tables: each entry's operation has phases and
 *  is one or the other; each worker's entry is one (`workerEntryCheck`);
 *  the submitted operations are the ones the workers name. */
function workersAndCronsCheck(registry: SidecarRegistry): void {
  const { phases, workerFunctions, crons } = registry;
  for (const [operation, worker] of Object.entries(workerFunctions)) {
    if (Object.hasOwn(crons, operation)) throw new Error(`${operation}: it is a cron and a worker`);
    if (!Object.hasOwn(phases, operation)) throw new Error(`${operation}: its worker has no phases`);
    workerEntryCheck(registry, operation, worker);
  }
  workerFailuresCheck(workerFunctions);
  const submitted = submittedOf(workerFunctions);
  if (!(registry.submitted instanceof Set) || registry.submitted.size !== submitted.size ||
    ![...submitted].every((operation) => registry.submitted.has(operation))) {
    throw new Error("the submitted operations are not the ones the workers name: build the " +
      "registry with `registryFrom`");
  }
  for (const [operation, every] of Object.entries(crons)) {
    if (!Object.hasOwn(phases, operation)) throw new Error(`${operation}: its cron has no phases`);
    if (!Number.isInteger(every) || every <= 0) {
      throw new Error(`${operation}: its cron's interval is not a positive whole number`);
    }
  }
}

/** The statuses table: an entry for each operation with a handle, a list
 *  of names that holds "ok", and none for a worker, which has no handle. */
function statusesCheck(registry: SidecarRegistry): void {
  const { phases, statuses } = registry;
  for (const operation of Object.keys(phases)) {
    if (operationKind(registry, operation) === "worker") continue;
    if (!Object.hasOwn(statuses, operation)) {
      throw new Error(`${operation}: it has a handle and no statuses`);
    }
  }
  for (const [operation, names] of Object.entries(statuses)) {
    if (!Object.hasOwn(phases, operation) || operationKind(registry, operation) === "worker") {
      throw new Error(`${operation}: it has statuses and no handle`);
    }
    if (!Array.isArray(names) || !names.includes("ok") ||
      !names.every((name) => typeof name === "string" && name.length > 0)) {
      throw new Error(`${operation}: its statuses are not a list of names with "ok"`);
    }
  }
}

/** The route table and the prefetch keys: a route names a request, which
 *  has a [route]; keys are declared only for an operation with a prefetch. */
function routesCheck(registry: SidecarRegistry): void {
  const { phases, workerFunctions, crons } = registry;
  for (const entry of registry.routeTable) {
    const operation = entry?.operation;
    if (typeof operation !== "string" || !Object.hasOwn(phases, operation)) {
      throw new Error(`${operation}: a route names it, and it has no handlers`);
    }
    if (Object.hasOwn(workerFunctions, operation)) {
      throw new Error(`${operation}: a route names it, and a worker is one function, run in ` +
        "a worker process, never for a request");
    }
    if (Object.hasOwn(crons, operation)) {
      throw new Error(`${operation}: a route names it, and a cron has no request`);
    }
    if (typeof phases[operation].route !== "function") {
      throw new Error(`${operation}: a route names it, and it has no [route]`);
    }
  }
  for (const name of ["prefetchKeyMap", "prefetchParams"] as const) {
    for (const operation of Object.keys(registry[name])) {
      if (typeof phases[operation]?.prefetch !== "function") {
        throw new Error(`${operation}: prefetch keys are declared for it, and it has no prefetch`);
      }
    }
  }
}

/** A worker's entry of the workers table: a function, a timeout, a
 *  failure operation and the operations its body names, each one the
 *  server can submit (`workerTargetCheck`). */
function workerEntryCheck(registry: SidecarRegistry, operation: string, worker: WorkerEntry): void {
  if (typeof worker?.fn !== "function") {
    throw new Error(`${operation}: its worker is not a function`);
  }
  if (!Number.isInteger(worker.timeout_ms) || worker.timeout_ms <= 0) {
    throw new Error(`${operation}: its worker's timeout is not a positive whole number of ` +
      "milliseconds");
  }
  workerTargetCheck(registry, operation, worker.failed, "its failure action");
  if (!Array.isArray(worker.operations)) {
    throw new Error(`${operation}: its worker's operations are not a list`);
  }
  for (const target of worker.operations) {
    workerTargetCheck(registry, operation, target, "an action its body names");
  }
}

/** An operation a worker submits: one with handlers, not root, not a
 *  worker and not a cron. */
function workerTargetCheck(
  registry: SidecarRegistry, worker: string, target: unknown, what: string,
): void {
  if (typeof target !== "string" || !Object.hasOwn(registry.phases, target) || target === "root") {
    throw new Error(`${worker}: ${what}, ${JSON.stringify(target)}, is not an action ` +
      "with handlers");
  }
  if (Object.hasOwn(registry.workerFunctions, target)) {
    throw new Error(`${worker}: ${what}, .${target}, is a worker`);
  }
  if (Object.hasOwn(registry.crons, target)) {
    throw new Error(`${worker}: ${what}, .${target}, is a cron`);
  }
}

/** No worker's body names a failure operation, its own or another's:
 *  the server submits one only for a run that failed, with a body of
 *  its own shape. To fail, a worker throws. */
function workerFailuresCheck(workerFunctions: SidecarRegistry["workerFunctions"]): void {
  const failures = new Set(Object.values(workerFunctions).map((worker) => worker.failed));
  for (const [operation, worker] of Object.entries(workerFunctions)) {
    for (const target of worker.operations) {
      if (!failures.has(target)) continue;
      throw new Error(`${operation}: its body names .${target}, a worker's failure ` +
        "action: to fail, throw");
    }
  }
}

function tableRefuse(name: string): never {
  throw new Error(`the ${name} table is not as kissly build writes it. Run \`kissly build\``);
}

/** The registry from the module `kissly build` generates
 *  (`framework/handlers.generated.ts`): what both entry points load, the
 *  live sidecar's and replay's. Refused as `registryCheck` refuses. */
export function registryFrom(generated: any): SidecarRegistry {
  // A module generated before annotations bound their functions has a
  // `modules` table of namespaces, looked up by fixed names: it would
  // run none of a phase named otherwise, and say nothing.
  if (generated.phases === undefined) {
    throw new Error("framework/handlers.generated.ts has no `phases` table: it was generated by " +
      "an older Kissly. Run `kissly build`");
  }
  // A module generated before the build's digest: every server would
  // refuse its READY, saying only that the builds differ.
  if (generated.buildDigest === undefined) {
    throw new Error("framework/handlers.generated.ts has no `buildDigest`: it was generated by " +
      "an older Kissly. Run `kissly build`");
  }
  if (typeof generated.buildDigest !== "bigint" || generated.buildDigest < 0n ||
    generated.buildDigest >= 1n << 128n) {
    throw new Error("framework/handlers.generated.ts: its `buildDigest` is not a 128-bit " +
      "number. Run `kissly build`");
  }
  // A module generated before the statuses: a status the build did not
  // read could not be told from one it did.
  if (generated.statuses === undefined) {
    throw new Error("framework/handlers.generated.ts has no `statuses` table: it was generated " +
      "by an older Kissly. Run `kissly build`");
  }
  const registry: SidecarRegistry = {
    phases: generated.phases,
    routeTable: generated.routeTable,
    prefetchKeyMap: generated.prefetchKeyMap,
    prefetchParams: generated.prefetchParams,
    OperationValues: generated.OperationValues,
    workerFunctions: generated.workerFunctions,
    submitted: new Set<string>(),
    crons: generated.crons,
    statuses: generated.statuses,
    bodyMax: generated.bodyMax,
    buildDigest: generated.buildDigest,
  };
  // Derived from the workers table once it is known to be one.
  if (operationTableIs(registry.workerFunctions)) {
    registry.submitted = submittedOf(registry.workerFunctions);
  }
  registryCheck(registry);
  return registry;
}

/** Load the generated module at `genPath` (an absolute path), and its
 *  registry. Throws, with the line to print, when it is not there, when
 *  a file it imports is not there or no longer exports the function it
 *  names (a handler moved, renamed or deleted since the last build),
 *  or when a handler file cannot be loaded (which file and line, and why:
 *  `loadFailureText`) or the registry is refused: the original error is
 *  the thrown one's `cause`. */
export async function generatedLoad(genPath: string, module: string): Promise<SidecarRegistry> {
  if (!existsSync(genPath)) {
    throw new Error("error[handlers_unbuilt]: the project has not been built here\n" +
      `  --> ${genPath}\n` +
      "  = cause: there is no such file\n" +
      "  = help: `kissly build`, in the project's folder, writes it");
  }
  let generated: any;
  try {
    generated = await import(pathToFileURL(module).href);
  } catch (e: any) {
    const message = sourceNames(String(e?.message ?? e));
    // As the loader names it: the module's path with its links followed.
    const modulePath = realpathSync(module);
    // What the generated module itself imports is what the build bound;
    // what a handler file imports is the developer's (`loadFailureText`).
    if (e?.code === "ERR_MODULE_NOT_FOUND" &&
      message.endsWith(` imported from ${modulePath}`)) {
      throw new Error("error[handlers_stale]: a handler file was moved or deleted since the " +
        `last build\n  --> ${genPath}\n  = cause: ${message}\n` +
        "  = help: `kissly build` binds your functions as the files are now", { cause: e });
    }
    if (e instanceof SyntaxError && /does not provide an export named/.test(message) &&
      pathOf(String(e.stack).split("\n")[0].replace(/:\d+$/, "")) === modulePath) {
      throw new Error("error[handlers_stale]: a function was renamed since the last build, or " +
        `is no longer exported\n  --> ${genPath}\n  = cause: ${message}\n` +
        "  = help: `kissly build` binds your functions as the files are now", { cause: e });
    }
    throw new Error(await loadFailureText(e, realpathSync(genPath)), { cause: e });
  }
  try {
    return registryFrom(generated);
  } catch (e: any) {
    throw new Error("error[handlers_stale]: what was built here cannot be used\n" +
      `  --> ${genPath}\n  = cause: ${e?.message ?? e}\n` +
      "  = help: `kissly build` writes it again", { cause: e });
  }
}

/** The functions a CALL names, by the index the native addon
 *  gives them (`func_name_index`, native/shm.c): the three a sidecar answers. */
export const callFunctions: Record<string, number> = {
  handle_render: 4,
  route_prefetch: 5,
  submitted_prefetch: 6,
};

/** Answer one CALL: its function's index, its request id and its args
 *  (the operation's context first). The RESULT frame, in a buffer the
 *  next call writes over: copy it or send it before the next. */
export type AnswerCall = (funcIndex: number, requestId: bigint, args: Uint8Array) => Uint8Array;

/** Told why a CALL could not be answered, before the failure is sent:
 *  the reason as the RESULT carries it (cut to `failure_text_max`), and
 *  what was thrown, when something was. The live sidecar prints the
 *  reason; replay prints the whole stack. */
export type FailureReport = (reason: string, error: unknown) => void;

/** The checks a sidecar makes at load, then the function that answers
 *  its CALLs. Throws, before any CALL, on handlers the build would have
 *  refused. */
export function sidecarDispatch(registry: SidecarRegistry, report: FailureReport): AnswerCall {

const { phases, prefetchKeyMap, prefetchParams, OperationValues } = registry;

// Exactly the table the build generates for handlers it accepted: each
// operation the phases of its kind, each a function. Before anything
// else, so no check below reads a table that is not one, and every
// lookup below finds what it looks for.
registryCheck(registry);

// Every request is looked up in it: made once.
const routes = routeIndex(registry.routeTable);

// Every phase is called with the machine's clock, randomness, the
// outside and waiting withheld (ambient.ts). The bin installs the
// wrappers before it loads the handler modules; this covers a sidecar
// handed its handlers by any other road. A second install does nothing.
ambientInstall();

// The most bytes of JSON a `route` may return: what the server holds
// of a route body (`App.body_max`), checked where `route` returned it.
const bodyMax = registry.bodyMax ?? body_max_default;
if (!Number.isInteger(bodyMax) || bodyMax < 1 || bodyMax > route_body_max) {
  throw new Error(`bodyMax ${bodyMax}: it is a number of bytes from 1 to ${route_body_max}`);
}

// route, prefetch, handle and render are synchronous (synchronous.ts).
// The build refuses an `async` one; a sidecar handed handlers by any
// other road refuses it here, before it serves a request.
const asyncRefusals: Record<(typeof synchronousPhases)[number], string> = {
  route: "It reads the request and returns the id and data at once.",
  prefetch: "It declares what to read and returns it by name " +
    "(`return { order: db.query(...) }`); the server reads it.",
  handle: "Its writes and status are taken when it returns: what it does after an " +
    "`await` is lost. Work that waits belongs in a worker.",
  render: "Its answer is what it writes on page before it returns: the page is sealed then.",
};
for (const [operation, entry] of Object.entries(phases)) {
  for (const phase of synchronousPhases) {
    if (isAsyncFunction(entry[phase])) {
      throw new Error(`${operation}: ${phase} must not be async. ${asyncRefusals[phase]}`);
    }
  }
}

// A cron and an operation a worker submits are a prefetch and a handle,
// and a worker is no phase at all: the server runs none of them for a
// request, so there is nothing to route and nobody to render for
// (`registryCheck`). An operation a worker submits that has a route is
// a request too, and runs as one when a browser asks for it.
const { submitted, workerFunctions } = registry;
const kinds: Record<string, OperationKind> = Object.create(null);
for (const operation of Object.keys(phases)) kinds[operation] = operationKind(registry, operation);

// `ignoreBOM`: a U+FEFF a request's body begins with is the client's, and
// `route` is given the body as it was sent (serde.ts says it too).
const _decoder = new TextDecoder("utf-8", { ignoreBOM: true });
const _encoder = new TextEncoder();

// Every answer is built in a buffer of this size: a slot's, as the
// server sets up the region (sidecar.ts checks it when it opens one).
const FRAME_MAX = frame_max;

// Pre-computed hex lookup — avoids toString(16) + padStart per byte.

// Pre-allocated objects for handle_render hot path — reduces GC pressure.
// The writes of the handle that is running. A write checks the limits
// at the call (answer.ts, writeRecord).
const _writes: Write[] = [];
function dbExecute(sql: string, parameters: readonly unknown[], options: WriteOptions): void {
  const shape = writeRefusal("db.execute", arguments.length, parameters);
  if (shape !== null) throw thrownAt(new Error(shape), dbExecute);
  const refused = writeOptionsRefusal(options);
  if (refused !== null) throw thrownAt(new Error(`db.execute: ${refused}`), dbExecute);
  writeRecord(_writes, "db.execute", dbExecute, sql, parameters.slice(), options.rows);
}
const _emptyRows: any[] = Object.freeze([]) as any;
const _emptyParams: Record<string, string> = Object.freeze({});
// The operation's randomness, every phase's `random`: one object, given
// each CALL's seed before any phase runs (random.ts).
const _random = Object.seal(new HandlerRandom());
const _noPackNames: readonly string[] = Object.freeze([]);
// The contexts of `handle` and of `render` are one object each for the
// life of the process, their fields set again for each CALL: a field an
// action added would still be there for the next visitor's request. They
// are sealed, as `random` and `db` are, so the line that adds one throws
// (`givenNote` says what to do instead).
const _handleCtx: any = Object.seal({
  action: "", id: "", now: 0, now_us: 0, visitor: null, user: null, random: _random, call: null,
  data: {}, packs: packsNone,
  params: _emptyParams,
  rows: _emptyRows, prefetched: {},
});
const _writeDb: WriteDb = Object.freeze({ execute: dbExecute });

// A render that is not run has no items.
const _noItems: readonly RenderItem[] = Object.freeze([]);

const _renderCtx: any = Object.seal({
  action: "", id: "", now: 0, now_us: 0, visitor: null, user: null, random: _random, call: null,
  status: "", data: {},
  params: _emptyParams,
  rows: _emptyRows, prefetched: {},
});

// Reverse map: operation int value → operation name.
const reverseOpMap: Record<number, string> = {};
for (const [name, val] of Object.entries(OperationValues)) {
  reverseOpMap[val as number] = name;
}


// Each CALL is of an operation, and its args begin with the operation's
// context (answer.ts, operationContextRead): the `now`, `visitor`,
// `user` and `random` (from its seed) every phase of that operation is
// given. The rest of the args follow it.
// funcIndex: 4=handle_render (1-RT), 5=route_prefetch (2-RT first half),
// 6=submitted_prefetch (the first trip of an operation a worker submitted,
// and of a cron that takes two)
function answerCall(funcIndex: number, requestId: bigint, args: Uint8Array): Uint8Array {
  _declines.length = 0;
  try {
    if (funcIndex < 4 || funcIndex > 6) {
      return failureResult(requestId, `unknown function index ${funcIndex}`, null);
    }
    const read = operationContextRead(args);
    _random.seedSet(read.seed);
    const context: RequestContext = {
      now: read.now, now_us: read.now_us, visitor: read.visitor, user: read.user, random: _random,
      call: read.call,
    };
    const rest = args.subarray(operation_context_size);
    switch (funcIndex) {
      case 4: return dispatchHandleRender(requestId, context, rest);
      case 5: return dispatchRoutePrefetch(requestId, context, rest);
      case 6: return dispatchSubmittedPrefetch(requestId, context, rest);
      default: throw new Error(`unreachable: function index ${funcIndex}`);
    }
  } catch (e: any) {
    // Where it was thrown, for whoever reads the server's log: the
    // first line of the stack that is the project's.
    const words = textCut(_encoder.encode(String(e?.message ?? e)), failure_text_max);
    return failureResult(requestId, _decoder.decode(words), e, thrownPlace(e));
  }
}

// --- Result builder ---

// Why a CALL could not be answered. The reason goes to the server with
// the failure, with its class and its place (failure.ts): the class of
// what was thrown, or, with nothing thrown, `call_unreadable`, a CALL
// this SDK could not make sense of, before any handler ran. The text is
// cut, on a character, to what a RESULT carries of it: the server's log
// is where it is read, and the client is told only that the request
// failed. It is told to `report` too, for someone watching this
// process, with what was thrown when something was. Whatever the class,
// this process answers its next CALL as if this one had not been.
function failureResult(
  requestId: bigint, reason: string, error: unknown = null, place = "",
): Uint8Array {
  report(`${reason}${placeSaid(place)}`, error);
  const failureClass = error === null ? "call_unreadable" : failureClassOf(error);
  const length = failureDataWrite(_failureBuf, 0, failureClass, place, reason);
  return buildResult(requestId, FLAG_FAILURE, _failureBuf.subarray(0, length));
}

// A failure's data, before it is copied into the RESULT.
const _failureBuf = new Uint8Array(failure_data_max);

// The route that turned the CALL's request away, and how
// (route_request.ts, `runRoute`): at most one, as one route runs for a
// request. Emptied for each CALL.
const _declines: RouteDeclined[] = [];

// The request is refused. The answer names the action whose route turned
// it away, and how: it returned null, or nothing, or an id that is none.
// With none, no route takes this address. [decline: u8][operation: u16 BE][id_len: u16 BE][id]
function declinedResult(requestId: bigint): Uint8Array {
  assert(_declines.length <= 1, "one route runs for a request");
  const declined = _declines.length === 0 ? undefined : _declines[0];
  const id = declined === undefined ? _noBytes : declined.id;
  assert(id.length <= declined_id_max, "an id is cut where it is read");
  const operation = declined === undefined ? 0 : OperationValues[declined.operation];
  const data = new Uint8Array(1 + 2 + 2 + id.length);
  const dv = new DataView(data.buffer);
  data[0] = RouteDecline[declined === undefined ? "no_match" : declined.decline];
  dv.setUint16(1, operation, false);
  dv.setUint16(3, id.length, false);
  data.set(id, 5);
  return buildResult(requestId, FLAG_ROUTE_DECLINED, data);
}

const _noBytes = new Uint8Array(0);

// Pre-allocated response buffer — reused across calls (single-threaded).
// Layout: [tag:1][request_id:8 BE][flag:1][payload...]
const _resultBuf = new Uint8Array(FRAME_MAX);
const _resultDv = new DataView(_resultBuf.buffer);

// Pre-allocated 2-RT route_prefetch payload buffer — reused across calls.
// `dispatchRoutePrefetch` writes the route+queries+keys payload into this
// buffer, then calls `buildResult` which copies it into `_resultBuf` at
// offset 10 and returns a slice. Earlier shape allocated `new Uint8Array(
// FRAME_MAX)` on EVERY 2-RT request — a 256KB heap allocation per call,
// the largest single per-request cost in the TS sidecar. Reusing matches
// the 1-RT path's discipline (`_resultBuf` line above).
const _routePayloadBuf = new Uint8Array(FRAME_MAX - 10);
const _routePayloadDv = new DataView(_routePayloadBuf.buffer);

// RESULT flags, generated from protocol.zig's ResultFlag.
const FLAG_SUCCESS = ResultFlag.success;
const FLAG_FAILURE = ResultFlag.failure;
// No route is for the request, or the one that is refused it: it is not
// one the app accepts. The server answers it as it answers an unknown URL.
const FLAG_ROUTE_DECLINED = ResultFlag.route_declined;
// Answer to a handle_render CALL that carried the request, when its
// rows are not the ones `prefetch` asks for once `route` has run. The
// data is the operation's route_prefetch result.
const FLAG_REROUTED = ResultFlag.rerouted;

function buildResult(requestId: bigint, flag: number, data: Uint8Array): Uint8Array {
  _resultBuf[0] = 0x11; // RESULT tag
  _resultDv.setBigUint64(1, requestId, false);
  _resultBuf[9] = flag;
  if (data.length > 0) _resultBuf.set(data, 10);
  return _resultBuf.subarray(0, 10 + data.length);
}

// --- Route+Prefetch (2-RT, first half) ---
// Runs route() + prefetch() in one call. Returns route result +
// all SQL declarations. The server executes the SQL and sends
// rows back in the handle_render CALL (second half).

/// A route_prefetch CALL whose bytes after the context are not exactly
/// what its lengths say: `part` is what they do not hold.
function routePrefetchUnreadable(length: number, part: string): Error {
  return unreadableError(new Error(
    `a route_prefetch CALL of ${length} bytes after its context does not hold exactly ${part}`));
}

function dispatchRoutePrefetch(
  requestId: bigint, context: RequestContext, args: Uint8Array,
): Uint8Array {
  // A request: it has a visitor (answer.ts, operationContextRead).
  if (context.visitor === null) return failureResult(requestId, "route_prefetch: no visitor");
  // After the context: [method:1][path_len:2 BE][path][body_len:2 BE][body]
  // Every byte is accounted for. A CALL cut short would otherwise be read
  // as a shorter path or body, and answered as if it were the request.
  const dv = new DataView(args.buffer, args.byteOffset, args.byteLength);
  let pos = 0;
  if (args.length < 1 + 2) throw routePrefetchUnreadable(args.length, "its method and path");
  const method = args[pos]; pos += 1;
  const pathLen = dv.getUint16(pos, false); pos += 2;
  if (args.length < pos + pathLen + 2) throw routePrefetchUnreadable(args.length, "its path");
  const path = _decoder.decode(args.subarray(pos, pos + pathLen)); pos += pathLen;
  const bodyLen = dv.getUint16(pos, false); pos += 2;
  if (args.length !== pos + bodyLen) throw routePrefetchUnreadable(args.length, "its body");
  const body = _decoder.decode(args.subarray(pos, pos + bodyLen));

  const methodStr = methodNames[method];
  if (!methodStr) return failureResult(requestId, `route_prefetch: unknown method ${method}`);
  return routePrefetch(requestId, context, methodStr, path, body);
}

// The one route a request's address is for (routing.ts, `routeFind`):
// run it and, when it accepts, its prefetch. One that declines has
// refused the request; no other route is tried.
function routePrefetch(
  requestId: bigint, context: RequestContext, methodStr: string, path: string, body: string,
): Uint8Array {
  const route = routeFind(routes, methodStr, path);
  if (route === null) return declinedResult(requestId);
  // A route names a request, which has a route (`registryCheck`).
  const routeFn = phases[route.operation].route;
  assert(typeof routeFn === "function", `${route.operation} has a route`);
  const outcome = runRoute(route, routeFn, methodStr, path, body, context, _declines);
  if (outcome === null) return declinedResult(requestId);
  return prefetchResult(requestId, context, route.operation, outcome, FLAG_SUCCESS);
}

// Answer with a route result: the operation whose `route` accepted, the
// id and data it returned, and the queries its `prefetch` declares for
// them. The server runs the queries and sends the rows in a second CALL.
function prefetchResult(
  requestId: bigint, context: RequestContext, matchedOp: string, routeResult: RouteOutcome,
  acceptedFlag: number,
): Uint8Array {
  // What `prefetch` declares for this id and data. A prefetch that
  // breaks its contract throws, and the request fails with the reason
  // in this process's log.
  // A request, whose route accepted: it has a prefetch (`registryCheck`).
  actionRuns(matchedOp);
  const prefetch = phases[matchedOp].prefetch;
  assert(typeof prefetch === "function", `${matchedOp} has a prefetch`);
  const id = routedId(routeResult);
  const bodyJsonText = routedBodyJson(routeResult);
  const prefetchCtx = {
    action: matchedOp,
    id,
    data: JSON.parse(bodyJsonText),
    // The operation's, whatever `route` returned: the server runs the
    // queries declared here with them, and gives `handle` the same.
    now: context.now,
    now_us: context.now_us,
    visitor: context.visitor,
    user: context.user,
    random: context.random,
    call: context.call,
  };
  let captured: PrefetchCapture;
  try {
    captured = capturePrefetch(prefetch, prefetchCtx, prefetchKeyMap[matchedOp] || []);
  } catch (e: any) {
    throw phaseError("prefetch", matchedOp, e);
  }

  // Reuse the module-level payload buffer instead of allocating
  // `new Uint8Array(FRAME_MAX)` per request. See `_routePayloadBuf`
  // declaration for rationale (the largest single per-request cost
  // in the TS sidecar before this change).
  const length = routeAnswerEncode(
    _routePayloadBuf, _routePayloadDv, matchedOp, (OperationValues as any)[matchedOp], id,
    _encoder.encode(bodyJsonText), bodyMax, captured.queries, captured.keys,
  );
  return buildResult(requestId, acceptedFlag, _routePayloadBuf.subarray(0, length));
}

// --- Combined Handle+Render (1-RT) ---

// Scratch for the parameters `route`'s result calls for. The server
// sends at most this many bytes of its own (handle_render_params_max).
const _paramsScratch = new Uint8Array(1024);

// Once per operation: the fallback is correct, but it costs a round
// trip on every request, and the developer should know why.
const _prefetchRefused = new Set<string>();
function warnPrefetchRefused(opName: string): void {
  if (_prefetchRefused.has(opName)) return;
  _prefetchRefused.add(opName);
  console.warn(
    `[sidecar] ${opName}: route() returned an id or data the server could not ` +
    `predict from the request, so its prefetch queries are run a second time ` +
    `(two round trips for this action).`,
  );
}

// Handler timeout warning: if handle+render exceeds this, log a warning.
// Not a hard kill (can't abort synchronous JS), but alerts the developer.
const HANDLER_WARN_MS = 100;

// Gate `performance.now()` calls behind a debug flag — two clock reads
// per request is a syscall-class cost that always fires for a warning
// that almost never triggers. Match the cheap-by-default discipline:
// production stays fast; debug builds keep the warning.
const _handlerTimingEnabled = process.env.FRAMEWORK_HANDLER_TIMING === "1";

// Per-stage budget profiling — env-gated. Aggregates per-stage timing
// across requests and dumps a breakdown periodically. Off by default
// because each stage marker is a `performance.now()` syscall.
const _budgetProfileEnabled = process.env.FRAMEWORK_BUDGET_PROFILE === "1";
const _budgetSampleEvery = 10000; // dump every N requests
const _budget = {
  count: 0,
  parseCallNs: 0,
  handleNs: 0,
  renderNs: 0,
  buildResultNs: 0,
  totalNs: 0,
};

function _budgetReport() {
  const n = _budget.count;
  if (n === 0) return;
  const us = (ns: number) => (ns / n / 1000).toFixed(2);
  process.stderr.write(
    `[budget] ${n} reqs avg µs:` +
      ` parseCall=${us(_budget.parseCallNs)}` +
      ` handle=${us(_budget.handleNs)}` +
      ` render=${us(_budget.renderNs)}` +
      ` buildResult=${us(_budget.buildResultNs)}` +
      ` total=${us(_budget.totalNs)}\n`,
  );
}

/// A handle_render CALL holds `bytes` more at `pos`, or it cannot be read:
/// `part` is what would be missing. A CALL cut short is not read as a
/// shorter one.
function handleRenderHolds(args: Uint8Array, pos: number, bytes: number, part: string): void {
  if (pos + bytes <= args.length) return;
  throw unreadableError(new Error(
    `a handle_render CALL of ${args.length} bytes after its context ends before ${part}`));
}

function dispatchHandleRender(
  requestId: bigint, context: RequestContext, args: Uint8Array,
): Uint8Array {
  const startTime = _handlerTimingEnabled ? performance.now() : 0;
  const t0 = _budgetProfileEnabled ? performance.now() : 0;
  const dv = new DataView(args.buffer, args.byteOffset, args.byteLength);
  let pos = 0;

  // Parse, after the context: [operation:2 BE][id:16 LE][route_len:2 BE]
  //   [method:1][path][params_len:2 BE][params][body_len:2 BE][body]
  //   [packs_len:2 BE][packs][row_set_count:1][row_sets...]
  handleRenderHolds(args, pos, 2 + 16 + 2, "its action, id and route");
  const opValue = dv.getUint16(pos, false); pos += 2;
  const opName = reverseOpMap[opValue];
  if (!opName) {
    return failureResult(
      requestId, `handle_render: unknown action number ${opValue} (${args.length} bytes)`,
    );
  }
  // The one lookup of the operation's functions: an operation of the
  // project that this sidecar has no handlers for (a native one, or a
  // table older than the server's) is not answered as if it had.
  const entry = phases[opName];
  if (entry === undefined) {
    return failureResult(requestId, `action ${opName} has no handlers in this sidecar`);
  }
  if (Object.hasOwn(workerFunctions, opName)) {
    return failureResult(requestId,
      `${opName} is a worker: a worker process runs it, and nothing is handled for it`);
  }

  // 16 bytes LE → hex string, no dashes; null for zeros, which is none.
  let id = idRead(args, pos);
  pos += 16;

  // Route section. Present when the server matched the pattern itself
  // and the handler's `route` has not run: run it here, on the request
  // it would have been given on 2-RT. Absent (route_len 0) when `route`
  // already ran: id and data are final.
  const routeLen = dv.getUint16(pos, false); pos += 2;
  handleRenderHolds(args, pos, routeLen + 2, "its route and parameters");
  // A request has a visitor. A cron's run and an operation a worker
  // submitted have no browser, and no request: no route section.
  const browser = context.visitor !== null;
  const refusal = browserRefusal(opName, browser, routeLen);
  if (refusal !== null) return failureResult(requestId, `${opName}${refusal}`);
  const routeMethod = routeLen > 0 ? methodNames[args[pos]] : undefined;
  const routePath = routeLen > 0
    ? _decoder.decode(args.subarray(pos + 1, pos + routeLen)) : "";
  pos += routeLen;

  // What the server gave its own prefetch queries, having run them
  // before `route` could say what the id and data are. Empty when
  // there is no route section.
  const paramsLen = dv.getUint16(pos, false); pos += 2;
  handleRenderHolds(args, pos, paramsLen + 2, "its parameters and body");
  const serverParams = args.subarray(pos, pos + paramsLen);
  pos += paramsLen;

  const bodyLen = dv.getUint16(pos, false); pos += 2;
  handleRenderHolds(args, pos, bodyLen + 2, "its body and packed files");
  const bodyStr = bodyLen > 0 ? _decoder.decode(args.subarray(pos, pos + bodyLen)) : "";
  pos += bodyLen;

  // The fields of the body that are packed files of this server: said by
  // the server, which alone can tell (packs.ts).
  const packsLen = dv.getUint16(pos, false); pos += 2;
  handleRenderHolds(args, pos, packsLen, "its packed files");
  const packNames = packsLen > 0 ? packNamesRead(args, pos, packsLen) : _noPackNames;
  pos += packsLen;

  let body: any = {};
  if (routeLen > 0) {
    if (!routeMethod) return failureResult(requestId, `${opName}: unknown method in route`);
    // The server found the action by the address. This table must give
    // the same one: another is a server and handlers that do not agree.
    const route = routeFind(routes, routeMethod, routePath);
    if (route === null || route.operation !== opName) {
      return failureResult(requestId, `${opName}: the server sent it a request that is ` +
        (route === null ? "no action's" : `${route.operation}'s`));
    }
    const routeFn = entry.route;
    assert(typeof routeFn === "function", `${opName} has a route`);
    const outcome = runRoute(route, routeFn, routeMethod, routePath, bodyStr, context, _declines);
    if (outcome === null) return declinedResult(requestId);
    id = routedId(outcome);
    // The same limit as on two trips (`routeAnswerEncode`), though this
    // body never reaches the server.
    const bodyJsonText = routedBodyJson(outcome);
    routeBodyCheck(opName, Buffer.byteLength(bodyJsonText, "utf8"), bodyMax);
    body = JSON.parse(bodyJsonText);
    // The rows that follow are for the server's parameters. If `route`
    // calls for others (it took the id from the body, renamed a field)
    // they are the wrong rows: have the server run the queries again,
    // as declared for this id and data. Two round trips, right answer.
    const queries = prefetchParams[opName];
    if (!queries ||
      !prefetchParamsMatch(
        queries, { id, data: body, ...context }, serverParams, _paramsScratch)) {
      // Warned of once the prefetch has run: one that throws (a value
      // it gives SQL is undefined) fails the request, and is no second
      // round trip.
      const rerouted = prefetchResult(requestId, context, opName, outcome, FLAG_REROUTED);
      warnPrefetchRefused(opName);
      return rerouted;
    }
  } else if (bodyLen > 0) {
    try {
      body = JSON.parse(bodyStr);
    } catch {
      // The server's own body, after `route` ran: a CALL not read. Said
      // in numbers: the engine's words quote what a visitor sent.
      throw unreadableError(
        new Error(`${opName}: the CALL's body is not JSON: ${jsonStop(bodyStr)}`));
    }
  }

  // The rows, one row set for each of the prefetch's queries. Rows that
  // cannot be read fail the request: the handler must not run without
  // them (answer.ts, prefetchedRead).
  const prefetched = prefetchedRead(args, pos, opName, prefetchKeyMap[opName] || []);

  const ctx = _handleCtx;
  ctx.action = opName; ctx.id = id; ctx.now = context.now; ctx.now_us = context.now_us; ctx.data = body;
  ctx.visitor = context.visitor; ctx.user = context.user; ctx.call = context.call;
  ctx.prefetched = prefetched; ctx.rows = _emptyRows;
  ctx.packs = packsOf(body, packNames);
  // A cron's run and a submitted operation have no visitor: no page.
  return handleRender(requestId, opName, entry, ctx, browser, startTime, t0);
}

/// Why a handle_render of `opName` cannot be run, said after the
/// operation's name, or null. A cron's run and an operation a worker
/// submitted come with no visitor and no route section; a request with
/// a visitor. An operation a worker names that has a route is either.
function browserRefusal(opName: string, browser: boolean, routeLen: number): string | null {
  const kind = kinds[opName];
  if (kind === "cron" && routeLen > 0) return " is a cron, and the server sent it a request";
  if (kind === "cron") return browser ? ": a cron's run names a visitor" : null;
  if (browser) {
    return kind === "submitted"
      ? ": a worker submits it and it has no [route], and a request names a visitor"
      : null;
  }
  if (!submitted.has(opName)) return ": a request has no visitor";
  if (routeLen > 0) return ": a worker submits it, and the server sent it a request";
  return null;
}

// --- Submitted prefetch (the first of an operation's two trips) ---
// A worker named an operation, or failed and its failure operation is
// run: the server submits it with the id and data, and no request. Its
// `prefetch` declares what to read from them; the server reads it and
// sends a handle_render with no route section and no visitor, and
// `handle` runs. Nothing renders: nobody asked for a page. A cron whose
// prefetch the server cannot run itself (a parameter it computes) is
// sent the same, with no id and `{}` for its data.

function dispatchSubmittedPrefetch(
  requestId: bigint, context: RequestContext, args: Uint8Array,
): Uint8Array {
  // Submitted by the server for a worker: nobody is asking.
  if (context.visitor !== null || context.user !== null) {
    return failureResult(requestId, "submitted_prefetch: it names a visitor or a user");
  }
  // After the context: [operation:2 BE][id:16 LE][body_len:2 BE][body]
  const fixed = 2 + 16 + 2;
  if (args.length < fixed) {
    return failureResult(requestId, `submitted_prefetch: args of ${args.length} bytes`);
  }
  const dv = new DataView(args.buffer, args.byteOffset, args.byteLength);
  const opValue = dv.getUint16(0, false);
  const opName = reverseOpMap[opValue];
  if (opName === undefined) {
    return failureResult(requestId, `submitted_prefetch: unknown action number ${opValue}`);
  }
  if (!submitted.has(opName) && kinds[opName] !== "cron") {
    return failureResult(requestId, `submitted_prefetch: no worker names ${opName}`);
  }
  const id = idRead(args, 2);
  const bodyLen = dv.getUint16(2 + 16, false);
  if (fixed + bodyLen !== args.length) {
    return failureResult(requestId,
      `submitted_prefetch of ${opName}: a body of ${bodyLen} bytes in ${args.length} bytes ` +
      "of args");
  }
  const bodyStr = _decoder.decode(args.subarray(fixed));
  let body: unknown;
  try {
    body = JSON.parse(bodyStr);
  } catch {
    return failureResult(requestId, `submitted_prefetch of ${opName}: the body is not JSON: ` +
      `${jsonStop(bodyStr)}`);
  }
  if (body === null || typeof body !== "object" || Array.isArray(body)) {
    return failureResult(requestId, `submitted_prefetch of ${opName}: the body is not an object`);
  }
  // A submitted operation, a request a worker names, or a cron: each
  // has one.
  actionRuns(opName);
  const prefetch = phases[opName].prefetch;
  assert(typeof prefetch === "function", `${opName} has a prefetch`);
  const prefetchCtx = {
    action: opName, id, data: body,
    now: context.now, now_us: context.now_us, visitor: null, user: null, random: context.random, call: null,
  };
  let captured: PrefetchCapture;
  try {
    captured = capturePrefetch(prefetch, prefetchCtx, prefetchKeyMap[opName] || []);
  } catch (e: any) {
    throw phaseError("prefetch", opName, e);
  }
  // [query_count:1][declarations][key_count:1][keys]: a route result's
  // declarations, with nothing before them.
  const length = declarationsEncode(
    _routePayloadBuf, _routePayloadDv, 0, opName, captured.queries, captured.keys);
  return buildResult(requestId, FLAG_SUCCESS, _routePayloadBuf.subarray(0, length));
}

/// What a handler's function threw, named as the annotation names the
/// function, with the stack of the original.
/// Seals a page whose render failed, so that a call on it kept past the
/// render (a timer the guard did not stop, a reference stored) throws.
function pageSealQuiet(page: ReturnType<typeof pageMake>): void {
  try {
    pageSeal(page);
  } catch {
    // The render failed already; why the page is refused adds nothing.
  }
}

/// Why a render that returned something is refused, in the words of the
/// shape it is most likely written in.
function returnedRefusal(returned: unknown): string {
  const page = "a render writes its answer on its second parameter, page, and returns " +
    "nothing";
  if (typeof returned === "string") {
    return `render returned a string; ${page}: page.html(markup, {})`;
  }
  if (Array.isArray(returned)) {
    return `render returned a list; ${page}: html(...), signals(...) and js(...) in a list ` +
      `are page.html(...), page.sig(...) and page.run(...), called in the order the browser ` +
      `applies them`;
  }
  return `render returned ${returned === null ? "null" : typeof returned}; ${page}`;
}

/// A handler reads a field of a row that is not there: the engine names
/// the field, and this the queries that found no row, one of which it
/// was read from. A list's method (`map`) read of it was meant for a
/// `db.queryAll`. Empty for anything else thrown, and when each found one.
function rowMissingNote(e: any, prefetched: Record<string, unknown>): string {
  if (!(e instanceof TypeError) || !/^Cannot read properties of null /.test(e.message)) return "";
  const missing = Object.keys(prefetched).filter((key) => prefetched[key] === null);
  if (missing.length === 0) return "";
  const name = /\(reading '(\w+)'\)$/.exec(e.message)?.[1] ?? "";
  return `. Found no row: ${missing.map((key) => `\`${key}\``).join(", ")}${listMeant(name)}`;
}

/// An action puts a field on an object that takes none: the engine names
/// the field, and this what to write if the object is one a phase is
/// given. It may be the developer's own frozen object, which the engine's
/// words do not tell apart, so the note says "if". Empty for anything else
/// thrown, and for a field that is an index: that is a list added to (the
/// empty rows, or a list of theirs), and there is no name to pass.
function givenNote(e: any): string {
  if (!(e instanceof TypeError)) return "";
  const name = /^Cannot add property (.+), object is not extensible$/.exec(e.message)?.[1];
  if (name === undefined || /^\d+$/.test(name)) return "";
  return `. If this is \`ctx\`, \`random\` or \`db\`: what a phase is given takes no field ` +
    `of yours, because it would still be there for the next visitor's request. Pass ` +
    `\`${name}\` to the function that needs it, or work it out again from the rows`;
}

/// Run `handle` (and `render`, for a request) and build the RESULT. A
/// submitted operation's and a cron's carry no page: the server refuses
/// one.
function handleRender(
  requestId: bigint, opName: string, entry: OperationEntry, ctx: any, render: boolean,
  startTime: number, t0: number,
): Uint8Array {
  const id: string | null = ctx.id;
  // A request's, for its render.
  const body = render ? ctx.data : undefined;
  const prefetched = ctx.prefetched;
  const t1 = _budgetProfileEnabled ? performance.now() : 0;

  // Handle phase — reuse write array. What the handle dispatches
  // (`worker.<name>(...)`, from the SDK) lands in a scope that is this
  // run's alone: see worker.ts.
  actionRuns(opName);
  _writes.length = 0;
  // With no page to render, a cron's run or an operation a worker's run
  // submitted (`browserRefusal`): the latter's dispatches take that
  // run's place (`submitted_dispatches_max`).
  const scope = new DispatchScope(opName, !render && kinds[opName] !== "cron");

  let status = "ok";
  let session: SessionAnswer = { kind: "none" };
  let keep = false;
  let known = true;
  // A function, whatever the kind (`registryCheck`): the build refuses an
  // action whose handle is left out.
  const handle = entry.handle;
  assert(typeof handle === "function", `${opName}: its handle is a function`);
  let r: unknown;
  try {
    // With the clock, randomness, the outside and waiting withheld
    // (ambient.ts), as every phase is.
    r = phaseRun("handle", runHandle, scope, handle, ctx, _writeDb);
  } catch (e: any) {
    throw phaseError("handle", opName, e, rowMissingNote(e, prefetched) + givenNote(e));
  }
  // Not "ok": the request fails as if handle had thrown, and nothing
  // it wrote is sent.
  if (thenable(r)) {
    settleIgnored(r);
    throw phaseError("handle", opName, new Error(`handle returned a promise; ${notAsync}`));
  }
  try {
    status = statusRead(r);
  } catch (e: any) {
    throw phaseError("handle", opName, e);
  }
  // Its fields are the ones Kissly reads, whatever its status is.
  if (r !== null && typeof r === "object") answerFieldsCheck(opName, r);
  known = registry.statuses[opName].includes(status);
  if (known && r !== null && typeof r === "object") {
    // Only a request has a browser to sign in or out: `render` is
    // true for a request alone.
    session = sessionRead(opName, r as Record<string, unknown>, render);
    keep = keepRead(opName, r as Record<string, unknown>, status);
  }
  // A status the build did not read in the handle: no render was written
  // for it, so none is run, and nothing the handle wrote is sent. The
  // status alone goes to the server, which holds it to the same list and
  // fails the operation, its record saying so (`status_unknown`).
  if (!known) {
    status = status.slice(0, status_unknown_max);
    _writes.length = 0;
    scope.dispatches.length = 0;
    scope.deletes.length = 0;
  }
  const t2 = _budgetProfileEnabled ? performance.now() : 0;

  // Render phase — reuse pre-allocated ctx. A render that is not run
  // (a cron's, a submitted operation's) has no items.
  let items: readonly RenderItem[] = _noItems;
  if (render && known) {
    // A request's: it has a render (`registryCheck`).
    const renderFn = entry.render;
    assert(typeof renderFn === "function", `${opName} has a render`);
    const rc = _renderCtx;
    rc.action = opName; rc.id = id; rc.now = ctx.now; rc.now_us = ctx.now_us; rc.status = status;
    rc.visitor = ctx.visitor; rc.user = ctx.user; rc.call = ctx.call;
    rc.data = body; rc.prefetched = prefetched;
    // A page of its own for this CALL: what the render writes on it is
    // the answer's list, in the order written (items.ts).
    const page = pageMake();
    let returned: unknown;
    try {
      returned = phaseRun("render", renderFn, rc, page);
    } catch (e: any) {
      pageSealQuiet(page);
      throw phaseError("render", opName, e, rowMissingNote(e, prefetched) + givenNote(e));
    }
    if (thenable(returned)) {
      settleIgnored(returned);
      pageSealQuiet(page);
      throw phaseError("render", opName, new Error(`render returned a promise; ${notAsync}`));
    }
    // A render returns nothing: what it returned would be lost, and the
    // old shape (a string, a list of html, js and signals) is said so.
    if (returned !== undefined) {
      pageSealQuiet(page);
      throw phaseError("render", opName, new Error(returnedRefusal(returned)));
    }
    try {
      items = pageSeal(page);
    } catch (e: any) {
      throw phaseError("render", opName, e);
    }
  }
  const t3 = _budgetProfileEnabled ? performance.now() : 0;

  // Build RESULT directly into pre-allocated buffer.
  // Layout: [tag:1][request_id:8 BE][flag:1][status_len:2 BE][status][session:1]
  //   [user:16, sign in only][keep:1][write_count:1][writes...][dispatch_count:1]
  //   [dispatches...][delete_count:1][deletes: name_len:1, name]
  //   [item_count:1][items: kind:1, len:4 BE, bytes]
  // Dispatch: [name_len:1][name][args_len:2 BE][args], args := [id:16 LE][body JSON]
  // A page that does not fit what the writes and dispatches leave
  // throws: the request fails, and none of its writes is applied.
  _resultBuf[0] = 0x11;
  _resultDv.setBigUint64(1, requestId, false);
  _resultBuf[9] = 0x00; // success flag
  const rpos = handleAnswerEncode(
    _resultBuf, _resultDv, 10, opName, status, session, keep, _writes, scope.dispatches,
    scope.deletes, items,
  );

  // Handler timing warning — alerts developer to slow handlers that
  // could cause server-side timeouts and abandoned slots. Only when
  // FRAMEWORK_HANDLER_TIMING=1; production sidecar skips both clock reads.
  if (_handlerTimingEnabled) {
    const elapsed = performance.now() - startTime;
    if (elapsed > HANDLER_WARN_MS) {
      console.warn(`[shm] slow handler: ${opName} took ${elapsed.toFixed(1)}ms (warn threshold: ${HANDLER_WARN_MS}ms)`);
    }
  }

  if (_budgetProfileEnabled) {
    const t4 = performance.now();
    // Convert ms (performance.now) to ns for accumulation precision.
    _budget.parseCallNs += (t1 - t0) * 1e6;
    _budget.handleNs += (t2 - t1) * 1e6;
    _budget.renderNs += (t3 - t2) * 1e6;
    _budget.buildResultNs += (t4 - t3) * 1e6;
    _budget.totalNs += (t4 - t0) * 1e6;
    _budget.count++;
    if (_budget.count % _budgetSampleEvery === 0) _budgetReport();
  }

  return _resultBuf.subarray(0, rpos);
}

return answerCall;

} // end sidecarDispatch
