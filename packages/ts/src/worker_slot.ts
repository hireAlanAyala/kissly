// The worker region, as a worker process holds its slots under rule H,
// the hand-off (packages/vectors/shm_layout.json, handoff_region).
//
// TypeScript reads and writes no word of the region: every step below is
// the core's (src/sidecar_core.zig, a Zig library linked into the native
// addon, called by native/shm.c), the same steps the request loop takes,
// so that the region has one reader, in Zig. The server owns a worker's
// state; a worker process runs what it is given (worker_host.ts):
//
//   take       a CALL is this process's to run when its slot holds a new
//              assignment and names this process; the process holds the
//              slot from then until it finishes, by the CALL's ticket;
//   cancelled  the server stopped the run (`cancel = g`): it asks, and
//              takes nothing away, so the run's function is told and the
//              process finishes when it returns;
//   query      the run's k-th QUERY hands the turn to the server
//              (`turn = g + k`); the answer comes back with
//              `reply = g + k` (`reply`);
//   finish     the RESULT, or nothing, then `done = g`, the process's
//              last store for the run;
//   collected  the server took the slot back.
//
// A ticket is a number that names one CALL of one core, from its take to
// its finish, and is never given twice in a process. The core keeps what
// the process holds under it: the slot and its assignment, how many
// QUERYs the run handed over, and whose turn it is. A call by the ticket
// of a run that has finished (or was never this process's), a QUERY
// handed over while another stands, or a look for an answer when no QUERY
// stands, throws, and reaches nothing of the slot, whoever has it by then.
//
// What follows from it, without this process knowing anything else: a
// worker that finished is not run again by a process that starts later
// (its number is not new); a worker given to another process is not run
// here as well; and a run the server gave up on (its timeout passed) is
// told so by the one clock that decided it, the server's.

import { callNumbers, CallWord, nativeAbout, shmAddon } from "./shm_client.js";

/** A CALL this process took. `name` and `args` are copies, never shared
 *  memory. */
export interface WorkerCall {
  /** What the core knows the CALL by, given with every call that follows:
   *  its ticket, and its request id. */
  ticket: BigUint64Array;
  slot: number;
  requestId: bigint;
  name: Uint8Array;
  args: Uint8Array;
}

/** What one look at a QUERY's answer finds. */
export type WorkerReply =
  | { kind: "waiting" }
  | { kind: "stopped" }
  | { kind: "broken" }
  /** The QUERY_RESULT, a copy: [tag][request_id][query_id][row set]. */
  | { kind: "answer"; frame: Uint8Array };

/** The worker region's slots, as this process holds them. */
export interface WorkerSlots {
  readonly slotCount: number;
  readonly frameMax: number;
  /** The first CALL that is this process's to run, or null. */
  take(): WorkerCall | null;
  cancelled(call: WorkerCall): boolean;
  /** Its next QUERY handed over: false when the run was stopped, and
   *  nothing was stored. Throws, and stores nothing, while one stands, and
   *  past the most a run may ask. */
  query(call: WorkerCall, query: Uint8Array): boolean;
  /** One look for the answer to the QUERY that stands. Throws when none
   *  does (never handed over, or answered already). */
  reply(call: WorkerCall): WorkerReply;
  /** Finished with its RESULT. One that does not fit, or is not this
   *  CALL's, finishes it with nothing, and throws. */
  finish(call: WorkerCall, result: Uint8Array): void;
  finishNothing(call: WorkerCall): void;
  /** The server took back the slot of `call`, the run this process
   *  finished last in that slot. False until it does, and for a run that
   *  is not finished. */
  collected(call: WorkerCall): boolean;
  /** How many milliseconds to wait before the next look, 0 for none: the
   *  core's idle rule (`idle_ms`, src/sidecar_core.zig), as of now. */
  waitMs(): number;
  /** Give the region back now, and not when the slots are collected: a
   *  process holds only so many regions at once, which a test that opens
   *  one after another would pass. Every call after it throws. */
  close(): void;
}

/** Open the worker region `name` (with or without its leading "/") for
 *  the process `processId`: request areas mapped read-only, from a
 *  descriptor opened read-only. */
export function workerSlotsOpen(name: string, processId: bigint): WorkerSlots {
  if (processId === 0n) throw new Error("workerSlotsOpen: a process id is never 0");
  const addon = shmAddon();
  const path = name.startsWith("/") ? name : "/" + name;
  const { region, slotCount, frameMax }: { region: unknown; slotCount: number; frameMax: number } =
    addon.openWorkers(path, processId, nativeAbout);
  // What `take` writes; each CALL is given its own copy of its ticket,
  // since a run goes on while the process looks for the server's stop.
  const taken = new BigUint64Array(CallWord.count);
  const number = callNumbers(taken);
  return {
    slotCount,
    frameMax,
    take: () => {
      const frame: Buffer | null = addon.take(region, taken);
      if (frame === null) return null;
      const nameLength = number[2 * CallWord.nameLength]!;
      return {
        ticket: taken.slice(CallWord.ticket, CallWord.requestId + 1),
        slot: number[2 * CallWord.slot]!,
        requestId: taken[CallWord.requestId]!,
        name: frame.subarray(0, nameLength),
        args: frame.subarray(nameLength),
      };
    },
    cancelled: (call) => addon.stopped(region, call.ticket),
    query: (call, query) => addon.query(region, call.ticket, query),
    reply: (call) => {
      const found = addon.reply(region, call.ticket);
      if (found === undefined) return { kind: "waiting" };
      if (found === null) return { kind: "stopped" };
      if (found === false) return { kind: "broken" };
      return { kind: "answer", frame: found };
    },
    finish: (call, result) => addon.finish(region, call.ticket, result),
    finishNothing: (call) => addon.finish(region, call.ticket, null),
    collected: (call) => addon.collected(region, call.ticket),
    waitMs: () => addon.waitMs(region),
    close: () => addon.closeRegion(region),
  };
}
