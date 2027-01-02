// `action`: what a worker's run did.
//
//   import { action } from "kissly";
//
//   // [worker] .charge_payment
//   // timeout 30s
//   // failed .payment_failed
//   export async function charge_payment(ctx: WorkerContext, db: ReadDb) {
//     const charge = await provider.charge(ctx.data.amount, { signal: ctx.signal });
//     action.payment_charged(ctx.id, { charge_id: charge.id });
//   }
//
// The call runs nothing. It records which action the server is to
// run for this run, with what id and data, and the worker host sends
// that in the run's RESULT once the function has returned
// (worker_host.ts). Every run ends by naming one action, on every path:
// one that returned without has failed, as if it threw (`runWorker`),
// and its `// failed` action says so.
//
// `action` itself holds nothing, as `worker` holds nothing
// (worker.ts): which run a call belongs to is the execution it is made
// in. The worker host runs each function inside a scope of its own
// (`runWorker`), and a call finds the scope it is running in. A call
// made anywhere else (in a handle, at import) finds none and throws; a
// call from a callback that outlives its run finds that run's scope
// closed and throws. A worker process runs one run at a time
// (docs/internal/lifecycles.md), so a scope that is still open is the
// one run of this process, and a call that finds no scope while a run
// is open is that run's, made from a callback that lost its scope.
//
// A call that breaks a rule (a second call, an action the worker's
// body does not name, an id or data that is not one, a call that lost
// its run's scope) throws, and marks the run: the run fails with that
// error whatever the function does with the throw. A worker that
// catches it and goes on must fail with what was refused, and not with
// having named nothing.

import { limitError } from "./failure.js";
import { argumentsRefusal } from "./arguments.js";
import { AsyncLocalStorage } from "node:async_hooks";
import { pack_fields_max, worker_result_max } from "./protocol_generated.js";
import { placeSet, workerPlace } from "./place.js";
import { bodyJson, idBytes, idPattern } from "./worker.js";
import { invariant as assert, type Actions } from "./types.js";

/** One `action.<name>(id, data)` call, in wire form. */
export interface OperationCall {
  /** The action's name, for what is said of the call. */
  name: string;
  /** The action's value (`OperationValues`): what the RESULT carries.
   *  Never 0, which is no action. */
  operation: number;
  /** 16 bytes, little-endian: the encoding of a CALL's id. */
  id: Uint8Array;
  /** JSON, 2 to `worker_result_max` bytes. */
  data: Uint8Array;
}

/** What a run asks the server about its files (pack.ts): where to fetch
 *  one or send one, over the run's slot (worker_host.ts). */
export interface RunFiles {
  signal: AbortSignal;
  /** The one row of the answer. `call` is the function the worker
   *  called, whose line a refusal carries. */
  ask(what: "pack" | "unpack", parameters: unknown[], call: Function): Promise<any>;
}

/** The run of one worker function: what it may name, and what it named. */
export class RunScope {
  readonly worker: string;
  /** The actions the worker's body names (the generated table's
   *  `operations`): the only ones it may call. */
  readonly operations: ReadonlySet<string>;
  /** Every action of the project, by name: the value a call is
   *  sent as. */
  readonly operationValues: Readonly<Record<string, number>>;
  /** False once the worker's function has settled. */
  open = true;
  call: OperationCall | null = null;
  /** Set by the first refused call or failed assertion; the run fails
   *  with it whatever it catches. */
  refused: Error | null = null;
  /** Given by the worker host. */
  files: RunFiles | null = null;
  /** The names of the files this run packed (pack.ts): what its action
   *  is given as `ctx.packs` when they are fields of the data. */
  readonly packed = new Set<string>();

  constructor(
    worker: string, operations: ReadonlySet<string>,
    operationValues: Readonly<Record<string, number>>,
  ) {
    this.worker = worker;
    this.operations = operations;
    this.operationValues = operationValues;
  }
}

// One store for the process, not one per copy of this module, for the
// reason worker.ts gives for its own: a project loaded as CommonJS has a
// second copy of this file beside the one the worker host loaded.
const scopes_key = Symbol.for("sdk.operation.scopes");
const scopes_holder = globalThis as { [scopes_key]?: AsyncLocalStorage<RunScope> };
const scopes = (scopes_holder[scopes_key] ??= new AsyncLocalStorage<RunScope>());

// The run that is open in this process, if any, beside the store and
// shared the same way. A process runs one run at a time, so a call that
// finds no scope while a run is open is that run's: its execution lost
// the scope on the way (a library that runs a callback from a queue or
// a pool it set up outside the run). Such a call is refused, and the
// run is marked: a worker that swallows the throw in that callback must
// not fail as one that named nothing, which would not say why.
const open_key = Symbol.for("sdk.operation.open");
const open_holder = globalThis as { [open_key]?: { scope: RunScope | null } };
const open = (open_holder[open_key] ??= { scope: null });

/** Why a run that returned and named no action has failed: the server's
 *  words too (`protocol.zig`, `worker_named_none_text`), and every
 *  SDK's. */
export const worker_named_none_text = "returned without naming an action";

/**
 * Run the worker `fn` in `scope`, for the worker host. Resolves with
 * what the run named, which `scope.call` holds.
 * Rejects with what `fn` threw; with the refusal of a call that broke a
 * rule or of a failed assertion, whatever `fn` did after it; or when
 * `fn` returned a value: a worker returns nothing, and a worker written
 * to return its result must fail, not do nothing; or when `fn` named no
 * action. The scope is closed when `fn` settles, so
 * a call that comes later (from a callback it left behind) is refused.
 */
export async function runWorker<C, D>(
  scope: RunScope, fn: (ctx: C, db: D) => unknown, ctx: C, db: D,
): Promise<OperationCall> {
  assert(scope.open && scope.call === null && scope.refused === null,
    "runWorker: a scope serves one run of one worker");
  assert(open.scope === null, "runWorker: a process runs one worker's run at a time");
  open.scope = scope;
  let returned: unknown = undefined;
  let threw = false;
  let thrown: unknown = null;
  try {
    returned = await scopes.run(scope, fn, ctx, db);
  } catch (e) {
    threw = true;
    thrown = e;
  } finally {
    assert(open.scope === scope, "runWorker: the open run is this one until it settles");
    open.scope = null;
    scope.open = false;
  }
  if (scope.refused !== null) throw scope.refused;
  if (threw) throw thrown;
  if (returned !== undefined) {
    throw new Error(
      `the worker .${scope.worker} returned a value; a worker returns nothing: what it did ` +
      `is the action it names, action.<name>(id, data)`);
  }
  // Set by the function's calls, which the checker cannot see.
  const named = scope.call as OperationCall | null;
  if (named === null) {
    throw placeSet(new Error(worker_named_none_text), workerPlace(scope.worker));
  }
  assert(named.operation !== 0, "a call names an action");
  return named;
}

/**
 * Keep `error` as the failure of the worker's run it happened in, unless
 * the run has one: `runWorker` throws the first again, whatever the
 * function does with it. For a failed assertion (assert.ts). The run is
 * found as a call's is (`call`, below): by its scope, or, for a callback
 * that lost its scope, as the one run that is open. A callback that
 * outlives its run fails nothing but itself. False when there is no run.
 */
export function runFail(error: Error): boolean {
  const scope = scopes.getStore() ?? open.scope;
  if (scope === null || !scope.open) return false;
  if (scope.refused === null) scope.refused = error;
  return true;
}

/**
 * The files of the run that `what` (`pack` or `unpack`) is called in.
 * Throws where there is none. A run whose call is refused is not marked,
 * as one whose `action` is: a worker that catches this has no name and no
 * bytes to go on with, and one that does not has thrown.
 */
export function runFiles(what: string): RunFiles {
  const scope = scopes.getStore();
  if (scope === undefined) {
    if (open.scope === null) {
      throw new Error(
        `${what}: only a [worker] can call it. A handler phase reads no file and sends none: a ` +
        `handle asks a worker to, worker.<name>(id, data), and a page packs its own`);
    }
    throw new Error(
      `${what}: the worker .${open.scope.worker} is running, but this call lost its run: it was ` +
      `made from a callback that a library ran outside the run's execution. Call it from the ` +
      `worker's own code, after an await of that callback's result`);
  }
  if (!scope.open) {
    throw new Error(`${what}: the worker .${scope.worker} has already ended`);
  }
  assert(scope.files !== null, "the worker host gives a run its files");
  return scope.files!;
}

/**
 * Keep `name` as a file that the run `pack` was called in has packed. A
 * run that has ended meanwhile names nothing any more.
 */
export function runPacked(name: string): void {
  const scope = scopes.getStore();
  if (scope !== undefined && scope.open) scope.packed.add(name);
}

/**
 * Why `data` cannot name the files this run packed, or null. The action
 * is told of a file by its field (`ctx.packs.small`), so a file is a
 * field of the data, and there are at most `pack_fields_max`: as a page's
 * call is held (packages/client/src/pack.js).
 */
function packedRefusal(data: Record<string, unknown>, packed: ReadonlySet<string>): string | null {
  if (packed.size === 0) return null;
  let fields = 0;
  for (const value of Object.values(data)) {
    if (typeof value === "string") {
      if (packed.has(value)) fields += 1;
    } else if (packedInside(value, packed)) {
      return "a packed file is a field of the data, not inside a list or an object in it. " +
        "Give several files numbered fields: { small_0: a, small_1: b }; the action reads " +
        "them as Object.values(ctx.packs)";
    }
  }
  if (fields > pack_fields_max) {
    return `the data names ${fields} packed files; a call takes at most ${pack_fields_max}. ` +
      `Name the rest in rows of your own, or pack fewer in one run`;
  }
  return null;
}

/** Whether a name of `packed` is a value anywhere in `value`: JSON's
 *  lists and objects, which `bodyJson` has checked it is. */
function packedInside(value: unknown, packed: ReadonlySet<string>): boolean {
  if (typeof value === "string") return packed.has(value);
  if (value === null || typeof value !== "object") return false;
  for (const inner of Object.values(value)) {
    if (packedInside(inner, packed)) return true;
  }
  return false;
}

const encoder = new TextEncoder();

function call(name: string, id: unknown, data: unknown, given: number): void {
  const scope = scopes.getStore();
  if (scope === undefined) {
    const lost = open.scope;
    if (lost === null) {
      throw new Error(
        `action.${name}: only a worker can name an action. This call is not inside a ` +
        `[worker]'s run (a handle, a prefetch, a route, a render and code run at import cannot).`);
    }
    assert(lost.open, "the open run's scope is open until it settles");
    const error = new Error(
      `action.${name}: the worker .${lost.worker} is running, but this call lost its run: ` +
      `it was made from a callback that a library ran outside the run's execution. Name the ` +
      `action from the worker's own code, after an await of that callback's result.`);
    if (lost.refused === null) lost.refused = error;
    throw error;
  }
  if (!scope.open) {
    throw new Error(
      `action.${name}: the worker .${scope.worker} has already ended. A worker names its ` +
      `action before it returns, not from a callback that outlives its run.`);
  }
  const refuse = (reason: string, limit = false): never => {
    const made = new Error(`action.${name}: ${reason}`);
    const error = limit ? limitError(made) : made;
    if (scope.refused === null) scope.refused = error;
    throw error;
  };
  if (scope.call !== null) {
    refuse(`a run names one action, and .${scope.worker} has named .${scope.call.name}`);
  }
  if (!scope.operations.has(name)) {
    refuse(`.${scope.worker}'s body does not name .${name}: a worker may name only the ` +
      `actions written in its own body, action.${name}(id, data)`);
  }
  const value = Object.hasOwn(scope.operationValues, name) ? scope.operationValues[name] : 0;
  if (!Number.isInteger(value) || value <= 0) {
    refuse(`.${name} is not an action of this project's build`);
  }
  const shape = argumentsRefusal(`action.${name}(id, {})`, given, data);
  if (shape !== null) refuse(shape);
  if (typeof id !== "string" || !idPattern.test(id)) {
    refuse(`the first argument is the id, 32 hex characters, not all zero; ` +
      `got ${JSON.stringify(id)}`);
  }
  const checked = bodyJson(data, "the data", "the action's ctx.data");
  if ("refused" in checked) return refuse(checked.refused);
  const packedShape = packedRefusal(data as Record<string, unknown>, scope.packed);
  if (packedShape !== null) refuse(packedShape);
  const dataBytes = encoder.encode(checked.json);
  if (dataBytes.length > worker_result_max) {
    refuse(`the data is ${dataBytes.length} bytes of JSON; the most is ${worker_result_max} ` +
      "(worker_result_max)", true);
  }
  scope.call = { name, operation: value, id: idBytes(id as string), data: dataBytes };
}

/**
 * `action.<name>(id, data)`: name the action the server runs for
 * this worker's run, with this id and data, once the worker returns.
 * Returns nothing.
 */
export const action: Actions = new Proxy(Object.freeze({}) as Actions, {
  get(_target, name) {
    if (typeof name !== "string") return undefined;
    const named: Actions[string] = function (id, data) {
      call(name, id, data, arguments.length);
    };
    return named;
  },
  set() {
    throw new Error("action: nothing can be assigned to it");
  },
});
