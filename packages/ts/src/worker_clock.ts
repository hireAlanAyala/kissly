// The clock of a worker's own code as `kissly check` runs it
// (worker_run.ts): the test's, and one that nobody waits for.
//
// A worker waits: for a service that never answers until its own limit
// is up (`AbortSignal.timeout(10_000)`), between two tries
// (`setTimeout`), for its `// timeout`. Waited out for real, one worker
// takes minutes; cut short, a right worker is said to hang. So time in
// the worker's process is ours:
//
// - `Date`, `performance.now()` and `process.hrtime` read one clock, the
//   test's time at its step. It stands still while code runs and moves
//   only when a timer fires, to that timer's time: two runs of the same
//   code read the same times, and a duration a worker measures is the
//   same in every run.
// - `setTimeout`, `setInterval`, their `clear`s, `node:timers`,
//   `node:timers/promises`, `scheduler.wait` and `AbortSignal.timeout`
//   keep their timers here. A timer fires when its time has come by the
//   machine's clock (`driverArm`), as it always did, or sooner: when the
//   worker only waits, `clockJump` moves the clock to the next timer at
//   once. Whether the worker only waits is the runner's to say
//   (worker_run.ts, `idleNow`), with the stand-in.
//
// What is not reached: a timer Node keeps for itself (a socket's own
// timeout, `node:http`'s `timeout`), and anything that is not a timer (a
// child process, a file). Those take the time they take, and the clock
// here does not jump past them: a timer of ours still fires at its real
// time at the latest.
//
// Node's fetch (undici) calls the global `setTimeout`, so its limits (300
// seconds for an answer's headers) are on this clock too.

import { createRequire, syncBuiltinESMExports } from "node:module";
import { invariant as assert } from "./types.js";

const RealDate = globalThis.Date;
const realSetTimeout = globalThis.setTimeout;
const realClearTimeout = globalThis.clearTimeout;
const realQueueMicrotask = globalThis.queueMicrotask;
const realPerformanceNow = globalThis.performance.now.bind(globalThis.performance);

/** Node's longest timer: a longer one fires after 1 ms, as Node's does. */
const delay_max_ms = 2 ** 31 - 1;

/** The clock, in milliseconds since 1970. */
let now_ms = RealDate.now();
/** The machine's clock (`performance.now`) when ours last moved. */
let moved_real_ms = realPerformanceNow();
/** `performance.now()`: what passed on our clock since it was installed. */
let performance_ms = 0;
let installed = false;

/** Goes up with every timer made, cleared, refreshed and fired: whoever
 *  asks twice and reads the same has seen no timer change between. */
let epoch = 0;
let order_next = 1;
const pending = new Map<number, VirtualTimer>();
let driver: ReturnType<typeof realSetTimeout> | null = null;
/** Told of each timer a worker makes (`clockWatch`). */
let watcher: ((delay_ms: number) => void) | null = null;

class VirtualTimer {
  readonly id: number;
  due_ms = 0;
  /** Among timers of one time: the first made fires first. */
  order = 0;
  refed = true;
  cleared = false;

  constructor(
    readonly callback: (...values: unknown[]) => void,
    readonly values: unknown[],
    readonly delay_ms: number,
    readonly repeat: boolean,
  ) {
    this.id = order_next;
    this.arm();
  }

  arm(): void {
    assert(!this.cleared, "a timer that was cleared is not armed again");
    this.due_ms = now_ms + this.delay_ms;
    this.order = order_next++;
    pending.set(this.id, this);
    epoch += 1;
    driverArm();
  }

  ref(): this { this.refed = true; return this; }
  unref(): this { this.refed = false; return this; }
  hasRef(): boolean { return this.refed; }
  /** As Node's: from now, also after it fired; not after it was cleared. */
  refresh(): this { if (!this.cleared) this.arm(); return this; }
  close(): this { timerClear(this); return this; }
  [Symbol.toPrimitive](): number { return this.id; }
  [Symbol.dispose](): void { timerClear(this); }
}

function delayOf(delay: unknown): number {
  const ms = Number(delay);
  return ms >= 1 && ms <= delay_max_ms ? Math.trunc(ms) : 1;
}

function timerMake(repeat: boolean, callback: unknown, delay: unknown, values: unknown[]) {
  if (typeof callback !== "function") {
    const error = new TypeError('The "callback" argument must be of type function');
    (error as { code?: string }).code = "ERR_INVALID_ARG_TYPE";
    throw error;
  }
  const timer = new VirtualTimer(callback as VirtualTimer["callback"], values, delayOf(delay),
    repeat);
  if (watcher !== null) {
    const told = watcher;
    // After the line that made it: `setTimeout(tick, 500).unref()` is
    // a library's own, and no wait of the worker's.
    realQueueMicrotask(() => { if (timer.refed && !timer.cleared) told(timer.delay_ms); });
  }
  return timer;
}

function timerClear(timer: unknown): void {
  const found = timer instanceof VirtualTimer ? timer :
    (typeof timer === "number" || typeof timer === "string") ? pending.get(Number(timer)) :
    undefined;
  if (found === undefined) {
    // One of the machine's, made before this was installed.
    if (timer !== null && typeof timer === "object") realClearTimeout(timer as never);
    return;
  }
  found.cleared = true;
  if (pending.delete(found.id)) {
    epoch += 1;
    driverArm();
  }
}

function head(): VirtualTimer | null {
  let first: VirtualTimer | null = null;
  for (const timer of pending.values()) {
    if (first === null || timer.due_ms < first.due_ms ||
      (timer.due_ms === first.due_ms && timer.order < first.order)) first = timer;
  }
  return first;
}

/** The machine's timer that fires our next one when its time has come
 *  for real. It keeps no process running and is no work of the worker's
 *  (`unref`). */
function driverArm(): void {
  if (driver !== null) realClearTimeout(driver);
  driver = null;
  const next = head();
  if (next === null) return;
  const passed_ms = realPerformanceNow() - moved_real_ms;
  const left_ms = Math.max(0, next.due_ms - now_ms - passed_ms);
  driver = realSetTimeout(fire, left_ms);
  driver.unref();
}

/** Move the clock to the next timer and fire it: one timer, and what it
 *  calls. A callback that throws ends the process, as in Node. */
function fire(): void {
  const timer = head();
  if (timer === null) return;
  pending.delete(timer.id);
  moveTo(Math.max(now_ms, timer.due_ms));
  epoch += 1;
  if (timer.repeat) timer.arm(); else driverArm();
  timer.callback(...timer.values);
}

function moveTo(to_ms: number): void {
  assert(to_ms >= now_ms, "the clock does not go back between two timers");
  performance_ms += to_ms - now_ms;
  now_ms = to_ms;
  moved_real_ms = realPerformanceNow();
}

// --- For the runner ---

/** The clock reads `to_ms` now. Timers that wait keep the time they
 *  have left. */
export function clockSet(to_ms: number): void {
  assert(Number.isSafeInteger(to_ms) && to_ms >= 0, "a time is milliseconds since 1970");
  const by_ms = to_ms - now_ms;
  for (const timer of pending.values()) timer.due_ms += by_ms;
  now_ms = to_ms;
  moved_real_ms = realPerformanceNow();
  epoch += 1;
  driverArm();
}

export function clockNow(): number {
  return now_ms;
}

export function clockEpoch(): number {
  return epoch;
}

/** Whether a timer waits. */
export function clockWaits(): boolean {
  return pending.size > 0;
}

/** The worker only waits: the next timer's time is now. */
export function clockJump(): void {
  fire();
}

/** A timer of the runner's own, on the worker's clock: the run's
 *  `// timeout`. Returns what cancels it. */
export function clockAfter(delay_ms: number, callback: () => void): () => void {
  const timer = new VirtualTimer(callback, [], delayOf(delay_ms), false);
  timer.unref();
  return () => timerClear(timer);
}

/** Tell `watch` of each timer made from now on that is a wait of the
 *  worker's (it keeps the process running); null to stop. */
export function clockWatch(watch: ((delay_ms: number) => void) | null): void {
  watcher = watch;
}

// --- What the worker's code calls ---

function abortError(signal: AbortSignal): Error {
  const error = new Error("The operation was aborted", { cause: signal.reason });
  error.name = "AbortError";
  (error as { code?: string }).code = "ABORT_ERR";
  return error;
}

type WaitOptions = { signal?: AbortSignal; ref?: boolean } | undefined;

/** `node:timers/promises`' `setTimeout`. */
function wait<T>(delay?: number, value?: T, options?: WaitOptions): Promise<T> {
  const signal = options?.signal;
  if (signal?.aborted) return Promise.reject(abortError(signal));
  return new Promise<T>((resolve, reject) => {
    const timer = timerMake(false, () => {
      signal?.removeEventListener("abort", stop);
      resolve(value as T);
    }, delay, []);
    if (options?.ref === false) timer.unref();
    function stop(): void {
      timerClear(timer);
      reject(abortError(signal!));
    }
    signal?.addEventListener("abort", stop, { once: true });
  });
}

/** `node:timers/promises`' `setInterval`: a value after each wait. */
async function* waitEach<T>(delay?: number, value?: T, options?: WaitOptions) {
  while (true) {
    await wait(delay, undefined, options);
    yield value as T;
  }
}

/** `AbortSignal.timeout`: Node keeps that timer for itself. */
function signalAfter(delay: number): AbortSignal {
  if (typeof delay !== "number" || !(delay >= 0)) {
    throw new RangeError('The "delay" argument must be a number that is not negative');
  }
  const controller = new AbortController();
  timerMake(false, () => {
    controller.abort(new DOMException("The operation was aborted due to timeout",
      "TimeoutError"));
  }, delay, []).unref();
  return controller.signal;
}

/**
 * Put this clock in place of the machine's, for everything loaded after:
 * before the handler modules load and before `ambientInstall`, which
 * wraps what is put here. `start_ms` is the time the clock reads until a
 * run sets it; without one it is the machine's time now.
 */
export function clockInstall(start_ms?: number): void {
  assert(!installed, "clockInstall: once");
  assert(globalThis.Date === RealDate, "clockInstall: before anything wraps `Date`");
  installed = true;
  if (start_ms !== undefined) clockSet(start_ms);

  function TestDate(this: unknown, ...values: unknown[]) {
    if (new.target === undefined) return new RealDate(now_ms).toString();
    const given = values.length === 0 ? [now_ms] : values;
    return Reflect.construct(RealDate, given, new.target);
  }
  // The same prototype: a date is a `Date` to `instanceof`, whoever made it.
  TestDate.prototype = RealDate.prototype;
  Object.setPrototypeOf(TestDate, RealDate);
  TestDate.now = () => now_ms;
  globalThis.Date = TestDate as unknown as DateConstructor;

  // `performance.now` is the prototype's (ambient.ts wraps it there).
  Object.getPrototypeOf(globalThis.performance).now = () => performance_ms;
  const hrtime = ((before?: [number, number]): [number, number] => {
    const seconds = Math.floor(performance_ms / 1000);
    const nanoseconds = Math.round((performance_ms - seconds * 1000) * 1e6);
    if (before === undefined) return [seconds, nanoseconds];
    const borrow = nanoseconds < before[1] ? 1 : 0;
    return [seconds - before[0] - borrow, nanoseconds - before[1] + borrow * 1e9];
  }) as typeof process.hrtime;
  hrtime.bigint = () => BigInt(Math.round(performance_ms * 1e6));
  process.hrtime = hrtime;

  const setTimeoutOurs = (callback: unknown, delay?: unknown, ...values: unknown[]) =>
    timerMake(false, callback, delay, values);
  const setIntervalOurs = (callback: unknown, delay?: unknown, ...values: unknown[]) =>
    timerMake(true, callback, delay, values);
  // `util.promisify(setTimeout)`.
  Object.defineProperty(setTimeoutOurs, Symbol.for("nodejs.util.promisify.custom"), {
    value: wait,
  });
  const ours = {
    setTimeout: setTimeoutOurs, setInterval: setIntervalOurs,
    clearTimeout: timerClear, clearInterval: timerClear,
  };
  Object.assign(globalThis, ours);
  const require = createRequire(import.meta.url);
  Object.assign(require("node:timers"), ours);
  const promises = require("node:timers/promises");
  promises.setTimeout = wait;
  promises.setInterval = waitEach;
  promises.scheduler.wait = (delay: number, options?: WaitOptions) =>
    wait(delay, undefined, options);
  // `import { setTimeout } from "node:timers"` is the one put here.
  syncBuiltinESMExports();
  AbortSignal.timeout = signalAfter;
}
