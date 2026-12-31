// The hand-off's process side, written down: what one tree's native code
// (packages/ts/native, through its shm_client.ts and worker_slot.ts)
// does with a seeded run of calls, one line a step. Two trees given the
// same seed must write the same file; `zig build scripts --
// handoff-compare` (src/scripts/handoff_compare.zig) compares them.
//
//   node --import tsx packages/ts/test/handoff_transcript.ts \
//     --tree=<root of a checkout> --seed=<n> --steps=<n> --out=<file> \
//     [--section=main|differences]
//
// Everything is one thread, and strictly in turn: a server's step (odd),
// then a process's (even), on one of the two regions. No clock and no
// Math.random: the file is a function of the seed and of the tree. The
// server is played here, on regions in /dev/shm, by the words of rule H
// (src/dte/shm_layout.zig); it reads what it decides by from the region, as
// the real one does. Two processes (A and B) hold each region, both here.
//
// A line holds the step, what the process's call returned or threw, what
// each handler was given, and for every slot of the region its ten words
// and the SHA-256 of its whole answer area. What a slot got is sorted by
// slot. The one thing that depends on which slot is looked at first is
// `order`, the slots in the order they ran, after all that is compared:
// two trees may differ there, each by its own rule, and the comparison
// checks it against `waited`, the slots that held a CALL this process
// could run (worked out here from what was published, never from what ran).
// For the same reason a poll is repeated after a throw until one returns,
// and a take until it gives nothing: at the end of a step nothing is left
// waiting, whichever slot was first.
//
// The JavaScript that names a tree's calls has one of two shapes, told
// apart when the worker region is opened (`Shape`). In the shape `runs` a
// call names its run by slot and assignment, says which of the run's
// QUERYs it is about, and asks `held`. In the shape `tickets` a call names
// its run by the ticket the take gave, the core counts the QUERYs, and
// `collected` asks the opposite. The steps are written for the second, and
// a thin adapter (`shapeRuns`) says them in the first. A line holds nothing
// that depends on the shape: a refusal is written by its name (`refusals`),
// which is one for both, and what was thrown, word for word, stands in
// `said`, always last, which the comparison does not compare.
//
// The run says how many of each step and outcome it saw, and fails when
// one of `required` was never seen: a run that did nothing must not pass.
//
// The section `differences` holds the calls where the C code and the Zig
// core are known to differ, each named by its `class` (`Class`): an answer
// that names another request, which the C code stores and the server
// refuses later, and the core refuses at once. Each is a case that
// stands alone: the slot is brought to a drawn state, the one call is
// made, and a fixed ending brings the slot back to one state, so that
// every line after it can be compared. No draw depends on what the
// process's side did. What a class's line may differ in stands in
// `judged`, and nowhere else in the line; the comparison holds each
// side's to that side's rule.
//
// Left out, because the process ends itself (the core stops it), and
// tested elsewhere (src/project_tests_handoff.zig, and the slot scenarios
// of `zig build test-transfer`, src/transfer_driver.zig):
//   - the server takes a slot back, or gives it another owner, while the
//     process holds it: `assignment` or `owner` changed before `done`,
//     found by the process's finish or its next QUERY;
//   - the server publishes again to this process in a slot it still holds,
//     found by the take;
//   - `done` already stored for the CALL the process is on: no server
//     writes that word.
// Also left out: a CALL of request id 0. The server gives none, and the
// process's record of the last id starts at 0, so it is not run
// (shm_poll_test.ts).
//
// Left out, because one of the shapes has no words for it or another
// answer to it:
//   - a QUERY of a wrong number (the same again, one skipped, the 66th
//     before its turn), and a look for the answer to another QUERY than
//     the last. The rule is gone: the call has no such argument, and
//     the core's own count is held by "a run's queries: one at a time, each
//     this run's, and no finish under one" and "a run's queries: the one
//     past the most is the last a run can hand over"
//     (src/dte/shm_process.zig);
//   - a call on a slot and an assignment that no take gave anybody: 0, a
//     number not given yet, a slot past the region, the assignment that
//     stands and was not taken, and the slot and number that sum to a held
//     run's. Of tickets it is "a ticket that is none, invented, past the
//     region or finished reaches nothing" (the same file). The ticket of
//     the other process's run is asked about here;
//   - whether the server took a slot back, asked of any run but the newest
//     this process took there. `held` refuses it. `collected` answers: true
//     of the run finished last in the slot, also while a newer one runs
//     there, and false of any other, "collected: a finished slot, once the
//     server has taken it back" (the same file);
//   - `waitMs`, which goes by the clock ("library: open, READY, one
//     processor, a worker process's idle rule, the end",
//     src/sidecar_core.zig).

import { createHash } from "node:crypto";
import { closeSync, existsSync, openSync, unlinkSync, writeFileSync, writeSync } from "node:fs";
import { join, resolve } from "node:path";
import { pathToFileURL } from "node:url";
import { crc32 } from "node:zlib";
import type { ShmClient as RequestClient } from "../src/shm_client.ts";
import type { WorkerCall, WorkerReply, WorkerSlots } from "../src/worker_slot.ts";

// ---------------------------------------------------------------------
// The arguments, and the tree's own modules.
// ---------------------------------------------------------------------

function argument(name: string, fallback?: string): string {
  const found = process.argv.find((a) => a.startsWith(`--${name}=`));
  if (found !== undefined) return found.slice(name.length + 3);
  if (fallback !== undefined) return fallback;
  throw new Error(`handoff_transcript: --${name}= is required`);
}

function whole(name: string, min: number, max: number): number {
  const value = Number(argument(name));
  if (!Number.isInteger(value) || value < min || value > max) {
    throw new Error(`handoff_transcript: --${name} is ${min} to ${max}`);
  }
  return value;
}

const tree = resolve(argument("tree"));
const seed = whole("seed", 0, 0xffff_ffff);
// More than the comparison runs, and the bound of the loop below.
const steps = whole("steps", 2, 10_000_000);
const section = argument("section", "main");
if (section !== "main" && section !== "differences") {
  throw new Error(`handoff_transcript: no section '${section}'`);
}
const out = openSync(argument("out"), "w");

// `shmAddon` looks at this path before the one the build writes: a file
// left there would be compared instead of the tree's code.
if (existsSync(join(tree, "packages/ts/native/shm.node"))) {
  throw new Error("handoff_transcript: packages/ts/native/shm.node hides the built addon");
}

const treeImport = (path: string) =>
  import(pathToFileURL(join(tree, "packages/ts/src", path)).href);
const { ShmClient, shmAddon }: typeof import("../src/shm_client.ts") =
  await treeImport("shm_client.ts");
const { workerSlotsOpen }: typeof import("../src/worker_slot.ts") =
  await treeImport("worker_slot.ts");
const { buildCallFrame, frame_max, HandoffRegion }: typeof import("../src/protocol_generated.ts") =
  await treeImport("protocol_generated.ts");

// ---------------------------------------------------------------------
// The random numbers: xoshiro128**, seeded by splitmix32.
// ---------------------------------------------------------------------

/** Room for the longest bytes made here: an answer of a block too many. */
const fillWords = new Uint32Array((frame_max + HandoffRegion.blockSize) / 4 + 1);

class Random {
  private readonly s = new Uint32Array(4);

  constructor(...from: number[]) {
    let state = 0;
    for (const part of from) state = Math.imul(state ^ part, 0x9e37_79b1) + 0x7f4a_7c15 | 0;
    for (let i = 0; i < 4; i++) {
      state = state + 0x9e37_79b9 | 0;
      let z = state;
      z = Math.imul(z ^ (z >>> 16), 0x21f0_aaad);
      z = Math.imul(z ^ (z >>> 15), 0x735a_2d97);
      this.s[i] = z ^ (z >>> 15);
    }
  }

  next(): number {
    const s = this.s;
    const five = Math.imul(s[1], 5);
    const result = Math.imul((five << 7) | (five >>> 25), 9) >>> 0;
    const t = s[1] << 9;
    s[2] ^= s[0];
    s[3] ^= s[1];
    s[1] ^= s[2];
    s[0] ^= s[3];
    s[2] ^= t;
    s[3] = (s[3] << 11) | (s[3] >>> 21);
    return result;
  }

  /** 0 to `count` - 1. */
  below(count: number): number {
    return this.next() % count;
  }

  chance(percent: number): boolean {
    return this.below(100) < percent;
  }

  /** One of the names, by its weight. */
  weighted<Name extends string>(weights: Partial<Record<Name, number>>): Name {
    const entries = Object.entries(weights) as Array<[Name, number]>;
    let at = this.below(entries.reduce((sum, [, weight]) => sum + weight, 0));
    for (const [name, weight] of entries) {
      if (at < weight) return name;
      at -= weight;
    }
    throw new Error("unreachable: the weights were summed");
  }

  /** Any u64 but 0. */
  id(): bigint {
    return ((BigInt(this.next()) << 32n) | BigInt(this.next())) || 1n;
  }

  fill(bytes: Uint8Array): void {
    const count = Math.ceil(bytes.length / 4);
    for (let i = 0; i < count; i++) fillWords[i] = this.next();
    bytes.set(new Uint8Array(fillWords.buffer, 0, bytes.length));
  }

  /** How many bytes follow a header of `overhead` in an area of
   *  `frame_max`: none, one, a few, about the block boundaries (of the
   *  frame, or of the bytes themselves), and the most that fit. */
  length(overhead: number, small = false): number {
    const most = frame_max - overhead;
    const boundary = HandoffRegion.blockSize * (1 + this.below(3)) - 1 + this.below(3);
    switch (this.weighted({ none: 10, one: 8, few: 40, block: 18, most: 9, near: 5, any: 10 })) {
      case "none": return 0;
      case "one": return 1;
      case "few": return 2 + this.below(300);
      case "block": return small ? 16 : this.chance(50) ? boundary : boundary - overhead;
      case "most": return small ? 17 : most;
      case "near": return small ? 18 : most - 1 - this.below(8);
      case "any": return this.below(small ? 64 : most);
    }
  }

  /** `length` bytes for the native code to read: half the time a view
   *  that does not begin where its memory does. */
  bytes(length: number): Uint8Array {
    const offset = this.chance(50) ? 0 : 3;
    const bytes = new Uint8Array(length + offset).subarray(offset);
    this.fill(bytes);
    return bytes;
  }
}

const random = new Random(seed);

// ---------------------------------------------------------------------
// What was seen, and what must be.
// ---------------------------------------------------------------------

const counts = new Map<string, number>();
function saw(key: string): void {
  counts.set(key, (counts.get(key) ?? 0) + 1);
}

/** How a tree's JavaScript names a run (this file's header). */
type Shape = "runs" | "tickets";
let shape: Shape;

type WorkerCallName =
  | "take" | "cancelled" | "query" | "reply" | "finish" | "finishNothing" | "collected";
type CallName = "poll" | WorkerCallName;

interface Refusal {
  name: string;
  /** The calls that may be refused so. */
  by: CallName[];
  /** All that is thrown, kind and words, by the shape. A group in it is
   *  written beside the name, and so compared: only of what both say. */
  says: Record<Shape, RegExp>;
}

/** The same words in both shapes: this SDK's, or the handler's own. */
const alike = (words: RegExp): Refusal["says"] => ({ runs: words, tickets: words });

/** Every refusal the run may meet, by one name in both shapes. */
const refusals: Refusal[] = [
  {
    name: "not_held", by: ["cancelled", "query", "reply", "finish", "finishNothing"],
    says: {
      runs: new RegExp("^Error: worker(?:Cancelled|Query|Reply|Finish|FinishNothing): slot \\d+ " +
        "is not held under assignment \\d+: its run has finished, or was never this process's$"),
      tickets: new RegExp("^Error: (?:stopped|query|reply|finish): the CALL of this ticket is " +
        "not held: it was finished, or was never this process's$"),
    },
  },
  {
    name: "finish_while_query_stands", by: ["finish", "finishNothing"],
    says: {
      runs: new RegExp("^Error: workerFinish(?:Nothing)?: QUERY \\d+ of this run stands " +
        "unanswered: the answer area is the server's until its reply, and nothing was stored$"),
      tickets: new RegExp("^Error: finish: a QUERY of this run stands unanswered: the answer " +
        "area is the server's until its reply, and nothing was stored$"),
    },
  },
  {
    name: "query_stands", by: ["query"],
    says: {
      runs: new RegExp("^Error: workerQuery: QUERY \\d+ is not this run's to hand over: the " +
        "last handed over is \\d+, its reply not taken; one stands at a time, each after the " +
        "reply to the one before is taken$"),
      tickets: new RegExp("^Error: query: a QUERY is not this run's to hand over: the last " +
        "handed over has its reply not taken; one stands at a time, each after the reply to the " +
        "one before is taken$"),
    },
  },
  {
    name: "queries_spent", by: ["query"],
    says: {
      runs: /^RangeError: workerQuery: k is 1 to 65$/,
      tickets: new RegExp("^Error: query: a QUERY is not this run's to hand over: it has handed " +
        "over the most a run may$"),
    },
  },
  {
    name: "query_length", by: ["query"],
    says: {
      runs: /^RangeError: workerQuery: a QUERY of 1 byte to the slot's area$/,
      tickets: /^RangeError: query: a QUERY of 1 byte to the slot's area$/,
    },
  },
  {
    name: "query_wrong_id", by: ["query"],
    says: {
      runs: new RegExp("^Error: workerQuery: a QUERY that does not begin with the request id of " +
        "its run: nothing was stored$"),
      tickets: new RegExp("^Error: query: a QUERY that does not begin with the request id of " +
        "its run: nothing was stored$"),
    },
  },
  {
    name: "no_query_stands", by: ["reply"],
    says: {
      runs: new RegExp("^Error: workerReply: no QUERY \\d+ of this run stands unanswered " +
        "\\(the last handed over is \\d+\\)$"),
      tickets: /^Error: reply: no QUERY of this run stands unanswered$/,
    },
  },
  {
    // Too long, or empty: one sentence of the shape `runs` says both.
    name: "result_length", by: ["finish"],
    says: {
      runs: new RegExp("^RangeError: workerFinish: a RESULT of 1 byte to the slot's area: " +
        "finished with nothing$"),
      tickets: new RegExp("^RangeError: finish: (?:a RESULT of 1 byte to the slot's area: " +
        "finished with nothing|a result of \\d+ bytes for a slot of \\d+: not written)$"),
    },
  },
  {
    name: "result_wrong_id", by: ["finish"],
    says: {
      runs: new RegExp("^Error: workerFinish: a RESULT that does not begin with the request id " +
        "of its run: not written, and the run is finished with nothing$"),
      tickets: new RegExp("^Error: finish: a result that does not begin with the request id of " +
        "its CALL \\(\\d+\\): not written, and the CALL is finished with nothing$"),
    },
  },
  {
    name: "answer_wrong_id", by: ["poll"],
    says: {
      runs: new RegExp("^Error: pollRequests: a result that does not begin with the request id " +
        "of its CALL \\((\\d+)\\): not written, and the CALL is finished with nothing$"),
      tickets: new RegExp("^Error: finish: a result that does not begin with the request id of " +
        "its CALL \\((\\d+)\\): not written, and the CALL is finished with nothing$"),
    },
  },
  {
    name: "answer_too_long_native", by: ["poll"],
    says: {
      runs: new RegExp("^RangeError: pollRequests: a result of (\\d+) bytes for a slot of " +
        "(\\d+): not written$"),
      tickets: new RegExp("^RangeError: finish: a result of (\\d+) bytes for a slot of " +
        "(\\d+): not written$"),
    },
  },
  {
    name: "answer_too_long", by: ["poll"],
    says: alike(/^Error: \[shm\] an answer of (\d+) bytes for a slot of (\d+): not written$/),
  },
  {
    name: "answer_undefined", by: ["poll"],
    says: alike(/^TypeError: Cannot read properties of undefined \(reading 'length'\)$/),
  },
  { name: "handler_threw", by: ["poll"], says: alike(/^Error: the handler threw for (\d+)$/) },
];

/** What was thrown since the last line, word for word. */
let said: string[] = [];

/** The name of the refusal `call` threw, counted. What is in no row of
 *  `refusals` ends the run: no name is made up for it. */
function thrown(call: CallName, error: unknown): string {
  if (!(error instanceof Error)) throw error;
  const words = `${error.name}: ${error.message}`;
  for (const { name, by, says } of refusals) {
    const found = by.includes(call) ? says[shape].exec(words) : null;
    if (found === null) continue;
    saw(`threw ${name}`);
    said.push(words);
    return [name, ...found.slice(1)].join(" ");
  }
  throw new Error(`handoff_transcript: a ${call} threw what is no refusal of the shape ` +
    `${shape}: ${words}`, { cause: error });
}

const requiredMain = [
  // The server's steps.
  "requests server publish", "requests server cancel_waiting", "requests server cancel_finished",
  "requests server reclaim", "requests server leave",
  "workers server publish", "workers server cancel_waiting", "workers server cancel_running",
  "workers server cancel_query_standing", "workers server cancel_query_answered",
  "workers server cancel_finished", "workers server reclaim", "workers server leave",
  ...["requests", "workers"].flatMap((region) => [
    "crc", "length", "length_most", "tag", "header_cut", "name_past_end",
  ].map((spoil) => `${region} CALL unreadable ${spoil}`)),
  ...["requests", "workers"].flatMap((region) => [
    "CALL request id again", "CALL short after long", "CALL args 0", "CALL args 1",
    "CALL args most", "CALL frame of whole blocks", "CALL args of whole blocks",
    "several waited", "another's CALL looked at", "finished CALL left in place looked at",
  ].map((what) => `${region} ${what}`)),
  ...["well", "query_id", "request_id", "crc", "length", "short", "tag"]
    .map((kind) => `workers server answer ${kind}`),
  // The request poll.
  ...["route", "prefetch", "handle", "render", "handle_render", "route_prefetch",
    "submitted_prefetch", "unknown"].map((name) => `ran ${name}`),
  ...["well", "throw", "undefined", "not_bytes", "too_long", "too_long_unsaid"]
    .map((what) => `handler ${what}`),
  "handler cancelled as it ran", "answer payload 0", "answer payload most",
  "poll ran nothing", "poll finished one with nothing unrun",
  // The worker's calls.
  "take one", "take none", "take finished one with nothing unrun",
  "cancelled yes", "cancelled no", "collected yes", "collected no",
  "query stood", "query stopped", "query 65 stood", "query 66 after 65", "query most stood",
  "reply waiting", "reply stopped", "reply broken", "reply answer", "reply answer most",
  "finish stored", "finish stored most", "finish stored, stopped and a QUERY standing",
  "finishNothing done", "finishNothing done, stopped and a QUERY standing",
  "query of no bytes", "query too long", "finish of no bytes", "finish too long",
  ...["finished", "another's"].flatMap((whose) =>
    ["cancelled", "query", "reply", "finish", "finishNothing"]
      .map((call) => `${call} on ${whose} call`)),
  "collected on finished call",
  ...refusals.filter(({ name }) => !name.endsWith("_wrong_id")).map(({ name }) => `threw ${name}`),
];

/** The named differences, and the ways each is met. */
const classes = {
  /** A poll whose handler answers with another request's id, or with too
   *  few bytes to hold one. */
  request_wrong_id: ["other_id", "short"],
  /** The same of a worker's RESULT. */
  worker_finish_wrong_id: ["other_id", "short"],
  /** The same of its QUERY, which holds its own id after the request's. */
  worker_query_wrong_id: ["other_id", "short", "short_query_id"],
} as const;
type Class = keyof typeof classes;

/** Each of a class's ways at least this often: enough lengths, states and
 *  slots of each that one of them is not all that was tried. */
const differencesMin = 20;
const requiredDifferences = Object.entries(classes)
  .flatMap(([name, ways]) => ways.map((way) => `${name} ${way}`));

// ---------------------------------------------------------------------
// The regions, and the server's side of them.
// ---------------------------------------------------------------------

const H = HandoffRegion;
const slotSize = H.requestAreaOffset + 2 * frame_max;
const tag = { result: 0x11, query: 0x12, queryResult: 0x13 };
const sha = (bytes: Uint8Array): string => createHash("sha256").update(bytes).digest("hex");
const json = (value: unknown): string =>
  JSON.stringify(value, (_, v) => typeof v === "bigint" ? v.toString() : v);

/** A frame's checksum: of its length, u32 LE, and then its bytes. */
function frameCrc(frame: Uint8Array): number {
  const length = Buffer.alloc(4);
  length.writeUInt32LE(frame.length);
  return crc32(frame, crc32(length));
}

type Spoil = "none" | "crc" | "length" | "length_most" | "tag" | "header_cut" | "name_past_end";

/** What the server published in a slot last. */
interface Published { requestId: bigint; readable: boolean; frameLength: number; deep: boolean }

/** A process, as this file knows it: what it has looked at and run, by
 *  rule H's words, so that `waited` owes nothing to the code under test. */
class Process {
  readonly seen: bigint[];
  readonly ran: bigint[];
  /** What it was given last in each slot, and its hash as it was left:
   *  looked at once more at its next step. The bytes are its own. */
  kept = new Map<number, Array<{ bytes: Uint8Array; hash: string }>>();

  constructor(readonly name: "A" | "B", readonly id: bigint, slotCount: number) {
    this.seen = new Array(slotCount).fill(0n);
    this.ran = new Array(slotCount).fill(0n);
  }

  keep(slot: number, bytes: Uint8Array): void {
    this.kept.set(slot, [...this.kept.get(slot) ?? [], { bytes, hash: sha(bytes) }]);
  }

  /** The slots whose bytes changed after the step that gave them. */
  keptChanged(kept: Process["kept"]): number[] {
    return [...kept].filter(([, all]) => all.some((k) => sha(k.bytes) !== k.hash))
      .map(([slot]) => slot).sort((a, b) => a - b);
  }
}

class Region {
  readonly buf: Buffer;
  readonly path: string;
  readonly published: Array<Published | null>;
  readonly processes: [Process, Process];
  private assignmentNext: bigint;
  private publishes = 0;
  private readonly areas: Array<{ bytes: Buffer; hash: string }> = [];

  constructor(readonly name: "requests" | "workers", readonly slotCount: number) {
    this.path = `framework-handoff-transcript-${process.pid}-${name}`;
    const bytes = Buffer.alloc(H.regionHeaderSize + slotCount * slotSize);
    bytes.writeUInt16LE(slotCount, 0);
    bytes.writeUInt32LE(frame_max, 4);
    writeFileSync(`/dev/shm/${this.path}`, bytes);
    this.buf = shmAddon().mmapShm(`/${this.path}`, bytes.length);
    this.published = new Array(slotCount).fill(null);
    this.processes = [
      new Process("A", 0x1111_2222_3333_4444n, slotCount),
      new Process("B", 0xd555_6666_7777_8888n, slotCount),
    ];
    // By the seed: a server's first number; one no double holds; one with
    // its highest bit; and one just under the most a server gives (it stops
    // below 2^63: `assignment_limit`, src/dte/shm_layout.zig). A number
    // that passed through a double or lost its high bits would be another.
    // The room under the limit: at most 4 publishes a step (the slots), each
    // number 128 apart. 20,000 steps leave 80,001 numbers, 10,240,128 below
    // 2^63.
    const room = BigInt(4 * steps + 1) * H.assignmentStep;
    this.assignmentNext =
      [0n, 1n << 55n, 1n << 62n, (1n << 63n) - room - H.assignmentFirst][seed % 4] +
      H.assignmentFirst;
    for (let slot = 0; slot < slotCount; slot++) {
      this.areas.push({ bytes: Buffer.alloc(frame_max), hash: sha(Buffer.alloc(frame_max)) });
    }
  }

  header(slot: number): number {
    return H.regionHeaderSize + slot * slotSize;
  }

  word(slot: number, offset: number): bigint {
    return this.buf.readBigUInt64LE(this.header(slot) + offset);
  }

  store(slot: number, offset: number, value: bigint): void {
    this.buf.writeBigUInt64LE(value, this.header(slot) + offset);
  }

  half(slot: number, offset: number): number {
    return this.buf.readUInt32LE(this.header(slot) + offset);
  }

  requestWrite(slot: number, frame: Uint8Array): void {
    const at = this.header(slot);
    this.buf.set(frame, at + H.requestAreaOffset);
    this.buf.writeUInt32LE(frame.length, at + H.requestLen);
    this.buf.writeUInt32LE(frameCrc(frame), at + H.requestCrc);
  }

  /** The slot's answer area, as it stands. */
  area(slot: number): Buffer {
    const at = this.header(slot) + H.requestAreaOffset + frame_max;
    return this.buf.subarray(at, at + frame_max);
  }

  /** The CALL of the slot's assignment is finished, or there is none. */
  finished(slot: number): boolean {
    return this.word(slot, H.done) === this.word(slot, H.assignment);
  }

  /** Every slot's words and the hash of its answer area. A hash is made
   *  again only when the bytes, all compared, are no longer the same. */
  slots(): unknown[] {
    return this.areas.map((area, slot) => {
      const now = this.area(slot);
      if (!now.equals(area.bytes)) {
        area.bytes.set(now);
        area.hash = sha(area.bytes);
      }
      return [
        ...[H.assignment, H.owner, H.cancel, H.reply, H.done, H.turn]
          .map((offset) => this.word(slot, offset)),
        ...[H.requestLen, H.requestCrc, H.responseLen, H.responseCrc]
          .map((offset) => this.half(slot, offset)),
        area.hash,
      ];
    });
  }

  /** The slots that hold a CALL `of` is to run, as rule H says it: a new
   *  assignment, its own, readable, not of the id it ran last there, not
   *  cancelled. Called once at the start of a poll or a take. */
  waited(of: Process): number[] {
    const waited: number[] = [];
    for (let slot = 0; slot < this.slotCount; slot++) {
      const assignment = this.word(slot, H.assignment);
      const own = this.word(slot, H.owner) === of.id;
      if (assignment === 0n) continue;
      if (assignment === of.seen[slot]) {
        if (own && this.finished(slot)) saw(`${this.name} finished CALL left in place looked at`);
        continue;
      }
      of.seen[slot] = assignment;
      const call = this.published[slot]!;
      if (!own) {
        saw(`${this.name} another's CALL looked at`);
        continue;
      }
      const again = call.requestId === of.ran[slot];
      if (call.readable) of.ran[slot] = call.requestId;
      if (!call.readable || again || this.word(slot, H.cancel) === assignment) {
        saw(`${this.name === "requests" ? "poll" : "take"} finished one with nothing unrun`);
        continue;
      }
      waited.push(slot);
    }
    if (waited.length > 1) saw(`${this.name} several waited`);
    return waited;
  }

  /** A new CALL in a free slot, for A or B: the frame, its length and
   *  CRC, `owner`, then `assignment`, last. With `plain`, for that
   *  process, readable and of an id not used before. */
  publish(slot: number, plain?: Process): unknown {
    this.publishes += 1;
    // A run of every query a run has, and one more: 65 exchanges that a
    // random walk never strings together.
    const deep = plain === undefined && this.name === "workers" && this.publishes % 90 === 0;
    // Often the process another CALL waits for already, so that a poll or a
    // take finds several.
    const waiting = this.processes.find((p) => this.published.some((_, other) =>
      this.word(other, H.assignment) !== 0n && this.word(other, H.owner) === p.id &&
      this.word(other, H.assignment) !== p.seen[other]));
    const of = plain ?? (waiting !== undefined && random.chance(this.name === "workers" ? 80 : 40) ?
      waiting :
      this.processes[random.below(2)]);
    const before = this.published[slot];
    const again = plain === undefined && !deep && before !== null && random.chance(8);
    const requestId = again ? before.requestId : random.id();
    const well = plain !== undefined || deep || random.chance(82);
    const spoil: Spoil = well ? "none" : random.weighted({
      crc: 2, length: 2, length_most: 1, tag: 1, header_cut: 1, name_past_end: 1,
    });
    const name = callName(this.name);
    const args = new Uint8Array(random.length(11 + Buffer.byteLength(name), deep));
    random.fill(args);
    const whole = new Uint8Array(frame_max);
    let length = buildCallFrame(whole, requestId, name, args);
    if (spoil === "tag") whole[0] = tag.queryResult;
    if (spoil === "header_cut") length = random.below(11);
    if (spoil === "name_past_end") new DataView(whole.buffer).setUint16(9, 0xffff);
    if (spoil === "name_past_end") length = Math.min(length, 0xffff);
    this.requestWrite(slot, whole.subarray(0, length));
    const at = this.header(slot);
    if (spoil === "crc") {
      this.buf.writeUInt32LE((this.half(slot, H.requestCrc) ^ 1) >>> 0, at + H.requestCrc);
    }
    if (spoil === "length") this.buf.writeUInt32LE(frame_max + 1, at + H.requestLen);
    if (spoil === "length_most") this.buf.writeUInt32LE(0xffff_ffff, at + H.requestLen);
    this.store(slot, H.owner, of.id);
    const assignment = this.assignmentNext;
    this.assignmentNext += H.assignmentStep;
    this.store(slot, H.assignment, assignment);

    this.published[slot] = { requestId, readable: spoil === "none", frameLength: length, deep };
    if (spoil !== "none") saw(`${this.name} CALL unreadable ${spoil}`);
    else {
      if (again) saw(`${this.name} CALL request id again`);
      if (before !== null && before.frameLength > H.blockSize && length < H.blockSize) {
        saw(`${this.name} CALL short after long`);
      }
      if (args.length <= 1) saw(`${this.name} CALL args ${args.length}`);
      if (length === frame_max) saw(`${this.name} CALL args most`);
      if (length < frame_max && length % H.blockSize === 0) {
        saw(`${this.name} CALL frame of whole blocks`);
      }
      if (args.length > 0 && args.length % H.blockSize === 0) {
        saw(`${this.name} CALL args of whole blocks`);
      }
    }
    return {
      do: "publish", slot, for: of.name, assignment, request_id: requestId, again, name,
      args_len: args.length, spoil,
    };
  }

  /** The server's step: at each slot, by what the slot's words say. */
  serverStep(): unknown[] {
    const actions: unknown[] = [];
    for (let slot = 0; slot < this.slotCount; slot++) {
      const assignment = this.word(slot, H.assignment);
      if (assignment === 0n) {
        if (random.chance(60)) actions.push(this.publish(slot));
        continue;
      }
      const cancelled = this.word(slot, H.cancel) === assignment;
      const of = this.processes.find((p) => p.id === this.word(slot, H.owner))!;
      const turn = this.word(slot, H.turn);
      const replied = this.word(slot, H.reply) === turn;
      if (this.finished(slot)) {
        // Read, and the slot taken back; or a stop that came too late.
        if (random.chance(55)) {
          this.store(slot, H.assignment, 0n);
          actions.push({ do: "reclaim", slot });
        } else if (!cancelled && random.chance(10)) {
          actions.push(this.cancel(slot, "finished"));
        }
      } else if (of.seen[slot] !== assignment) {
        if (!cancelled && !this.published[slot]!.deep && random.chance(8)) {
          actions.push(this.cancel(slot, "waiting"));
        }
      } else if (!cancelled) {
        // A worker's run: its QUERY answered, or the run stopped. After a
        // stop the server answers nothing.
        const standing = turn > assignment && turn < assignment + H.assignmentStep;
        const deep = this.published[slot]!.deep;
        if (standing && !replied && random.chance(deep ? 95 : 60)) {
          actions.push(this.answer(slot, turn, deep));
        } else if (!deep && random.chance(standing && !replied ? 20 : 5)) {
          actions.push(this.cancel(slot, !standing ? "running" :
            replied ? "query_answered" : "query_standing"));
        }
      }
    }
    if (actions.length === 0) actions.push({ do: "leave" });
    for (const action of actions as Array<{ do: string; when?: string; kind?: string }>) {
      saw(`${this.name} server ${action.do}${action.when ? `_${action.when}` : ""}` +
        `${action.kind ? ` ${action.kind}` : ""}`);
    }
    return actions;
  }

  cancel(slot: number, when: string): unknown {
    this.store(slot, H.cancel, this.word(slot, H.assignment));
    return { do: "cancel", slot, when };
  }

  /** The QUERY_RESULT of the QUERY that stands, or a frame that is not
   *  its: written in the request area, then `reply = turn`. */
  answer(slot: number, turn: bigint, deep: boolean, well = deep): unknown {
    const kind = well ? "well" : random.weighted({
      well: 64, query_id: 7, request_id: 7, crc: 7, length: 5, short: 5, tag: 5,
    });
    const queryId = Number(turn - this.word(slot, H.assignment)) - 1;
    const rows = random.length(12, deep);
    const frame = Buffer.alloc(12 + rows);
    random.fill(frame);
    frame[0] = kind === "tag" ? tag.result : tag.queryResult;
    const requestId = this.published[slot]!.requestId;
    frame.writeBigUInt64BE(kind === "request_id" ? requestId ^ 1n : requestId, 1);
    // Another query's: the one before it, whose answer it may be, or the next.
    const other = queryId === 0 || random.chance(50) ? queryId + 1 : queryId - 1;
    frame.writeUInt16BE(kind === "query_id" ? other : queryId, 9);
    frame[11] = 0;
    this.requestWrite(slot, kind === "short" ? frame.subarray(0, random.below(12)) : frame);
    const at = this.header(slot);
    if (kind === "crc") {
      this.buf.writeUInt32LE((this.half(slot, H.requestCrc) ^ 1) >>> 0, at + H.requestCrc);
    }
    if (kind === "length") this.buf.writeUInt32LE(frame_max + 1, at + H.requestLen);
    this.store(slot, H.reply, turn);
    return { do: "answer", slot, kind, k: queryId + 1, rows };
  }
}

/** The end of a case of the section `differences`: the slot as it was
 *  before its first CALL, but for the words that only grow. The
 *  transcript's own, so that the lines after a difference can be compared:
 *  no server writes `turn` or the answer area, its length or its CRC. */
function scrub(region: Region, slot: number): void {
  const at = region.header(slot);
  region.store(slot, H.assignment, 0n);
  region.store(slot, H.turn, 0n);
  region.buf.writeUInt32LE(0, at + H.responseLen);
  region.buf.writeUInt32LE(0, at + H.responseCrc);
  region.area(slot).fill(0);
}

const functions = [
  "route", "prefetch", "handle", "render", "handle_render", "route_prefetch", "submitted_prefetch",
];
/** Names of no function, close to one: cut, longer, the same length, none. */
const functionsUnknown = ["", "rout", "routes", "handld", "submitted_prefetcH", "x".repeat(300)];

function callName(region: Region["name"]): string {
  if (region === "workers") return ["charge_payment", "w", "", "n".repeat(64)][random.below(4)];
  if (random.chance(90)) return functions[random.below(functions.length)];
  return functionsUnknown[random.below(functionsUnknown.length)];
}

/** How many bytes a view's own memory holds beside the view that are not
 *  0: bytes a handler reaches through `.buffer`, of nothing it was given.
 *  The memory may be the slot's CALL, its name and then its args, and
 *  nothing else: a handler was given both. */
function behind(view: Uint8Array, region: Region, slot: number): number {
  if (view.buffer.byteLength === view.byteLength) return 0;
  const all = new Uint8Array(view.buffer);
  const from = region.header(slot) + H.requestAreaOffset;
  const call = region.buf.subarray(from + 11, from + region.published[slot]!.frameLength);
  if (call.equals(all)) {
    saw("CALL given in one memory, its name before its args");
    return 0;
  }
  const inside = (i: number) => i >= view.byteOffset && i < view.byteOffset + view.byteLength;
  return all.reduce((count, byte, i) => count + (byte !== 0 && !inside(i) ? 1 : 0), 0);
}

// ---------------------------------------------------------------------
// The request region's process: a poll, and handlers that do anything.
// ---------------------------------------------------------------------

type Handled = "well" | "throw" | "undefined" | "not_bytes" | "too_long" | "too_long_unsaid";

interface Ran { slot: number; threw?: string; [field: string]: unknown }

interface Polled { ran: Ran[]; waited: number[]; order: number[]; [field: string]: unknown }

/** A poll. With `given`, every handler answers with those bytes. */
function poll(region: Region, of: Process, client: RequestClient, given?: Uint8Array): Polled {
  const waited = region.waited(of);
  const kept = of.kept;
  of.kept = new Map();
  const ran: Ran[] = [];
  let bytesReturned = 0;
  client.setDispatchHandler((slot, func, requestId, args) => {
    // Drawn from the CALL alone, so that it is the same whichever ran first.
    const assignment = region.word(slot, H.assignment);
    const draw = new Random(seed, Number(assignment >> 32n), Number(assignment & 0xffff_ffffn));
    const does = draw.weighted<Handled>({
      well: 70, throw: 6, undefined: 4, not_bytes: 6, too_long: 4, too_long_unsaid: 3,
    });
    const run: Ran = {
      slot, func, request_id: requestId, args_len: args.length, args: sha(args),
      behind: behind(args, region, slot), done_already: region.finished(slot),
      does: given === undefined ? does : "given",
    };
    ran.push(run);
    saw(`ran ${functions[func] ?? "unknown"}`);
    // The args are the handler's own: written over, they change nothing.
    if (draw.chance(50)) args.fill(0xee);
    of.keep(slot, args);
    if (given !== undefined) {
      bytesReturned += 1;
      return given;
    }
    saw(`handler ${does}`);
    if (draw.chance(6)) {
      region.cancel(slot, "running");
      run.cancelled = true;
      saw("handler cancelled as it ran");
    }
    if (does === "throw") throw new Error(`the handler threw for ${requestId}`);
    if (does === "undefined") return undefined as unknown as Uint8Array;
    if (does === "not_bytes") return [{}, "text", 7, true][draw.below(4)] as unknown as Uint8Array;
    const length = does.startsWith("too_long") ? frame_max + 1 - 10 : draw.length(10);
    const answer = draw.bytes(10 + length);
    answer[0] = tag.result;
    new DataView(answer.buffer, answer.byteOffset)
      .setBigUint64(1, requestId);
    run.answer_len = answer.length;
    if (does === "too_long_unsaid") {
      // A length that is not its own passes the SDK's check
      // (`answerChecked`), and only the native code's stands.
      Object.defineProperty(answer, "length", { value: 0 });
    }
    if (does === "well" && length === 0) saw("answer payload 0");
    if (does === "well" && answer.length === frame_max) saw("answer payload most");
    if (!does.startsWith("too_long")) bytesReturned += 1;
    return answer;
  });

  // How far the counts the polls returned are from the answers given.
  // The count of a poll that threw is lost, so those are not counted.
  let countOff = 0;
  const threwUnrun: string[] = [];
  let returned = false;
  for (let polls = 0; !returned && polls <= region.slotCount; polls++) {
    const ranBefore = ran.length;
    bytesReturned = 0;
    try {
      countOff += client.poll() - bytesReturned;
      returned = true;
    } catch (error) {
      const says = thrown("poll", error);
      if (ran.length > ranBefore) ran[ran.length - 1].threw = says;
      else threwUnrun.push(says);
    }
  }
  if (ran.length === 0) saw("poll ran nothing");
  for (const { slot } of ran) {
    saw(`answer ${region.half(slot, H.responseLen) > 0 ? "stored" : "none"}`);
  }
  return {
    do: "poll", returned, count_off: countOff, threw: threwUnrun,
    kept_changed: of.keptChanged(kept),
    ran: [...ran].sort((a, b) => a.slot - b.slot), waited, order: ran.map((r) => r.slot),
  };
}

// ---------------------------------------------------------------------
// The worker region's process: every call of `WorkerSlots`, in order and
// out of it.
// ---------------------------------------------------------------------

/** A CALL a worker process took: what the tree's take gave of it, and the
 *  assignment its slot held then, which only a call of one shape has. */
interface Taken {
  slot: number; assignment: bigint; requestId: bigint; name: Uint8Array; args: Uint8Array;
  call: WorkerCall;
}

/** A region's slots in the shape `runs`. */
interface SlotsOfRuns {
  take(): CallOfRun | null;
  cancelled(call: CallOfRun): boolean;
  query(call: CallOfRun, k: number, query: Uint8Array): boolean;
  reply(call: CallOfRun, k: number, queryId: number): WorkerReply;
  finish(call: CallOfRun, result: Uint8Array): void;
  finishNothing(call: CallOfRun): void;
  held(call: CallOfRun): boolean;
}
interface CallOfRun {
  slot: number; assignment: bigint; requestId: bigint; name: Uint8Array; args: Uint8Array;
}

/** What this file calls of a worker region's slots. */
type Slots = Pick<WorkerSlots, WorkerCallName>;

/** The slots of the shape `runs`, called as those of the shape `tickets`
 *  are. The number of a QUERY is always the right one: the run's next, and
 *  for a reply the last handed over (1 when none was). A `WorkerCall` given
 *  out here is the tree's own call: nothing here reads its ticket. */
function shapeRuns(slots: SlotsOfRuns): Slots {
  const handed = new WeakMap<CallOfRun, number>();
  const own = (call: WorkerCall): CallOfRun => call as unknown as CallOfRun;
  const count = (call: WorkerCall): number => handed.get(own(call)) ?? 0;
  return {
    take: () => slots.take() as unknown as WorkerCall | null,
    cancelled: (call) => slots.cancelled(own(call)),
    query: (call, query) => {
      const stood = slots.query(own(call), count(call) + 1, query);
      if (stood) handed.set(own(call), count(call) + 1);
      return stood;
    },
    reply: (call) => {
      const k = Math.max(count(call), 1);
      return slots.reply(own(call), k, k - 1);
    },
    finish: (call, result) => slots.finish(own(call), result),
    finishNothing: (call) => slots.finishNothing(own(call)),
    collected: (call) => !slots.held(own(call)),
  };
}

/** The worker region opened for a process, and its tree's shape learned. */
function slotsOpen(path: string, processId: bigint): Slots {
  const slots = workerSlotsOpen(path, processId) as object;
  if ("collected" in slots) {
    shape = "tickets";
    return slots as WorkerSlots;
  }
  if (!("held" in slots)) throw new Error("handoff_transcript: worker slots of no shape it knows");
  shape = "runs";
  return shapeRuns(slots as SlotsOfRuns);
}

/** A run this process is on, as its host would know it. */
interface Run { call: Taken; handed: number; replied: boolean; deep: boolean }

/** A worker's call and what came of it. */
interface Did { returned?: unknown; threw?: string; [field: string]: unknown }

class WorkerProcess {
  readonly runs = new Map<number, Run>();
  /** Calls whose run has finished: what a function that goes on holds. */
  readonly over: Taken[] = [];
  /** By slot, the assignment of the run it took there last. */
  readonly newest = new Map<number, bigint>();

  constructor(readonly region: Region, readonly of: Process, readonly slots: Slots) {}

  /** Its runs by slot: which was taken first must not decide a step. */
  running(): Run[] {
    return [...this.runs.values()].sort((a, b) => a.call.slot - b.call.slot);
  }

  take(): { calls: Array<{ slot: number }>; [field: string]: unknown } {
    const waited = this.region.waited(this.of);
    const calls: Array<{ slot: number }> = [];
    let ended = false;
    for (let takes = 0; !ended && takes <= this.region.slotCount; takes++) {
      const given = this.slots.take();
      if (given === null) {
        ended = true;
        break;
      }
      const { slot, requestId, name, args } = given;
      const assignment = this.region.word(slot, H.assignment);
      const call: Taken = { slot, assignment, requestId, name, args, call: given };
      saw("take one");
      calls.push({
        slot: call.slot, assignment: call.assignment, request_id: call.requestId,
        name: Buffer.from(call.name).toString("latin1"), args_len: call.args.length,
        args: sha(call.args),
        behind: behind(args, this.region, slot) + behind(name, this.region, slot),
        done_already: this.region.finished(call.slot),
      } as { slot: number });
      this.of.keep(call.slot, call.args);
      this.newest.set(call.slot, call.assignment);
      this.runs.set(call.slot, {
        call, handed: 0, replied: false, deep: this.region.published[call.slot]!.deep,
      });
    }
    if (calls.length === 0) saw("take none");
    return {
      do: "take", ended, calls: [...calls].sort((a, b) => a.slot - b.slot),
      waited, order: calls.map((c) => c.slot),
    };
  }

  /** One call, whatever is due: its name, what it was given, and what
   *  it returned or threw. */
  step(other: WorkerProcess): object {
    const run = this.running();
    const deep = run.find((r) => r.deep);
    if (deep !== undefined && random.chance(85)) return this.deepStep(deep);
    const waiting = [...Array(this.region.slotCount).keys()].some((slot) =>
      this.region.word(slot, H.assignment) !== this.of.seen[slot] &&
      this.region.word(slot, H.owner) === this.of.id);
    if (run.length === 0 ? random.chance(waiting ? 45 : 10) : random.chance(waiting ? 25 : 3)) {
      return this.take();
    }
    // A run of many queries is never ended by a call drawn at random.
    const short = run.filter((r) => !r.deep);
    const chosen = short[random.below(Math.max(short.length, 1))];
    if (chosen === undefined || random.chance(12)) return this.stale(other);
    return this.live(chosen);
  }

  private deepStep(run: Run): object {
    if (run.handed > 0 && !run.replied) return this.reply(run.call, run);
    if (run.handed < 65 || random.chance(80)) return this.query(run.call, run);
    return this.finish(run.call, "well", run);
  }

  /** A call on a run this process is on, right or out of turn. */
  private live(run: Run): object {
    const { call, handed } = run;
    if (handed > 0 && !run.replied) {
      switch (random.weighted({
        reply: 48, query: 10, finish: 10, finish_long: 2, finish_empty: 2, finish_nothing: 6,
        cancelled: 8, collected: 5,
      })) {
        case "reply": return this.reply(call, run);
        case "query": return this.query(call, run);
        case "finish": return this.finish(call, "well", run);
        case "finish_long": return this.finish(call, "long", run);
        case "finish_empty": return this.finish(call, "empty", run);
        case "finish_nothing": return this.finishNothing(call, run);
        case "cancelled": return this.cancelled(call);
        case "collected": return this.collected(call);
      }
    }
    switch (random.weighted({
      query: 47, query_length: 3, reply: 5, finish: 16, finish_long: 2, finish_empty: 2,
      finish_nothing: 5, cancelled: 9, collected: 5,
    })) {
      case "query": return this.query(call, run);
      case "query_length": return this.query(call, run, random.chance(50) ? 0 : frame_max + 1);
      case "reply": return this.reply(call, run);
      case "finish": return this.finish(call, "well", run);
      case "finish_long": return this.finish(call, "long", run);
      case "finish_empty": return this.finish(call, "empty", run);
      case "finish_nothing": return this.finishNothing(call, run);
      case "cancelled": return this.cancelled(call);
      case "collected": return this.collected(call);
    }
  }

  /** A call on a run that is not this process's to touch: finished, or
   *  the other process's. */
  private stale(other: WorkerProcess): object {
    const whose = random.weighted({ finished: 5, "another's": 3 });
    const others = other.running();
    const call = whose === "finished" ? this.over[random.below(Math.max(this.over.length, 1))] :
      others[random.below(Math.max(others.length, 1))]?.call;
    if (call === undefined) return this.take();
    // `collected` is asked of the newest run it took in the slot alone (this
    // file's header).
    const newest = whose === "finished" && this.newest.get(call.slot) === call.assignment;
    const does = random.weighted({
      cancelled: 1, query: 2, reply: 2, finish: 2, finishNothing: 1,
      collected: newest ? 5 : 0,
    });
    saw(`${does} on ${whose} call`);
    switch (does) {
      case "cancelled": return this.cancelled(call);
      case "query": return this.query(call);
      case "reply": return this.reply(call);
      case "finish": return this.finish(call, "well");
      case "finishNothing": return this.finishNothing(call);
      case "collected": return this.collected(call);
    }
  }

  private cancelled(call: Taken): object {
    return this.did("cancelled", call, {}, () => {
      const is = this.slots.cancelled(call.call);
      saw(`cancelled ${is ? "yes" : "no"}`);
      return is;
    });
  }

  private collected(call: Taken): object {
    return this.did("collected", call, {}, () => {
      const is = this.slots.collected(call.call);
      saw(`collected ${is ? "yes" : "no"}`);
      return is;
    });
  }

  /** [tag][request id][query id][SQL length][SQL][mode][parameter count]
   *  [parameters], as worker_host.ts writes one (`queryEncode`): the bytes
   *  past what one text holds are parameters of up to 65,535 bytes. */
  queryFrame(call: Taken, k: number, small: boolean): Uint8Array {
    const overhead = 1 + 8 + 2 + 2 + 1 + 1;
    const body = random.length(overhead, small);
    const frame = random.bytes(overhead + body);
    const view = new DataView(frame.buffer, frame.byteOffset, frame.length);
    frame[0] = tag.query;
    view.setBigUint64(1, call.requestId);
    view.setUint16(9, k - 1);
    // A parameter is [type: text][length: u16 BE][bytes]. As few as hold
    // the rest, of about one size, so that each has room for its header.
    const sqlMost = Math.min(body, 4096);
    const parameter = 3 + 0xffff;
    const parameters = Math.ceil((body - sqlMost) / parameter);
    const inParameters = parameters === 0 ? 0 : Math.max(body - sqlMost, 3 * parameters);
    const sql = body - inParameters;
    view.setUint16(11, sql);
    let at = 13 + sql;
    frame[at++] = 0;
    frame[at++] = parameters;
    for (let left = inParameters, count = parameters; count > 0; count--) {
      const size = Math.ceil(left / count);
      frame[at] = 3;
      view.setUint16(at + 1, size - 3);
      at += size;
      left -= size;
    }
    return frame;
  }

  /** The run's next QUERY, whether one may be handed over or not. `k` is
   *  its number by this file's count, for the line alone. */
  query(call: Taken, run?: Run, length?: number): object {
    const k = (run?.handed ?? 0) + 1;
    const frame = length === undefined ? this.queryFrame(call, k, run?.deep ?? false) :
      random.bytes(length);
    if (length !== undefined) saw(length === 0 ? "query of no bytes" : "query too long");
    if (k === 66) saw("query 66 after 65");
    return this.did("query", call, { k, len: frame.length }, () => {
      const stood = this.slots.query(call.call, frame);
      saw(`query ${stood ? "stood" : "stopped"}`);
      if (stood && k === 65) saw("query 65 stood");
      if (stood && frame.length === frame_max) saw("query most stood");
      if (stood && run !== undefined) {
        run.handed = k;
        run.replied = false;
      }
      return stood;
    });
  }

  reply(call: Taken, run?: Run): object {
    return this.did("reply", call, { k: run?.handed ?? 0 }, () => {
      const found = this.slots.reply(call.call);
      saw(`reply ${found.kind}`);
      if (run !== undefined && (found.kind === "answer" || found.kind === "broken")) {
        run.replied = true;
      }
      if (found.kind !== "answer") return found.kind;
      const { frame } = found;
      if (frame.length === frame_max) saw("reply answer most");
      this.of.keep(call.slot, frame);
      return {
        len: frame.length, frame: sha(frame), behind: behind(frame, this.region, call.slot),
      };
    });
  }

  finish(call: Taken, how: "well" | "long" | "empty", run?: Run): object {
    const length = how === "well" ? 10 + random.length(10, run?.deep) :
      how === "long" ? frame_max + 1 + random.below(2) * (H.blockSize - 1) : 0;
    if (how !== "well") saw(how === "long" ? "finish too long" : "finish of no bytes");
    const result = random.bytes(length);
    if (how !== "empty") {
      result[0] = tag.result;
      new DataView(result.buffer, result.byteOffset)
        .setBigUint64(1, call.requestId);
    }
    return this.did("finish", call, { len: length }, () => {
      this.slots.finish(call.call, result);
      const stored = this.region.half(call.slot, H.responseLen) === length;
      saw(`finish ${stored ? "stored" : "not stored"}`);
      if (stored && length === frame_max) saw("finish stored most");
      if (stored && run !== undefined && run.handed > 0 && !run.replied) {
        saw("finish stored, stopped and a QUERY standing");
      }
      return "nothing";
    });
  }

  finishNothing(call: Taken, run?: Run): Did {
    return this.did("finishNothing", call, {}, () => {
      this.slots.finishNothing(call.call);
      saw("finishNothing done");
      if (run !== undefined && run.handed > 0 && !run.replied) {
        saw("finishNothing done, stopped and a QUERY standing");
      }
      return "nothing";
    });
  }

  did(name: WorkerCallName, call: Taken, given: object, f: () => unknown): Did {
    const line: Did = {
      do: name, slot: call.slot, assignment: call.assignment, ...given,
    };
    try {
      line.returned = f();
    } catch (error) {
      line.threw = thrown(name, error);
    }
    // Finished is what the slot says, not what the call did: a refusal
    // may finish the slot too.
    const run = this.runs.get(call.slot);
    if (run !== undefined && this.region.word(call.slot, H.done) === run.call.assignment) {
      this.runs.delete(call.slot);
      this.over.push(run.call);
      if (this.over.length > 8) this.over.shift();
    }
    return line;
  }
}

// ---------------------------------------------------------------------
// The run.
// ---------------------------------------------------------------------

const requests = new Region("requests", 4);
const workers = new Region("workers", 2);
let clients: RequestClient[];
let workerProcesses: WorkerProcess[];
try {
  clients = requests.processes.map((of) => ShmClient.open(requests.path, of.id));
  workerProcesses = workers.processes.map((of) =>
    new WorkerProcess(workers, of, slotsOpen(workers.path, of.id)));
} finally {
  // Every map is made: the names go now, so that nothing is left in
  // /dev/shm however this process ends.
  for (const region of [requests, workers]) unlinkSync(`/dev/shm/${region.path}`);
}

/** One line: the step, and every slot of the region after it. */
function write(step: number, region: Region, by: string, line: object): void {
  const { slots, waited, order, judged, ...rest } = line as {
    slots?: unknown[]; waited?: number[]; order?: number[]; judged?: object;
  };
  writeSync(out, json({
    step, region: region.name, by, ...rest, slots: slots ?? region.slots(),
    ...(order === undefined ? {} : { slot_count: region.slotCount, waited, order }),
    ...(judged === undefined ? {} : { judged }), said,
  }) + "\n");
  said = [];
}

/** A worker process's step, and whether what it was given before is still
 *  as it was. */
function workerStep<Line extends object>(of: Process, step: () => Line): Line {
  const kept = of.kept;
  of.kept = new Map();
  const line = step();
  return { kept_changed: of.keptChanged(kept), ...line };
}

function mainRun(): void {
  let region = requests;
  for (let step = 1; step <= steps; step++) {
    if (step % 2 === 1) {
      const deep = workerProcesses.some((p) => p.running().some((run) => run.deep));
      region = random.chance(deep ? 75 : 55) ? workers : requests;
      write(step, region, "server", { do: "serve", actions: region.serverStep() });
      continue;
    }
    // A run of many queries is one process's: it is looked at more often.
    const deep = workerProcesses.findIndex((p) => p.running().some((run) => run.deep));
    const index = region === workers && deep >= 0 && random.chance(70) ? deep : random.below(2);
    const of = region.processes[index];
    write(step, region, of.name, region === requests ? poll(region, of, clients[index]) :
      workerStep(of, () => workerProcesses[index].step(workerProcesses[1 - index])));
  }
}

// ---------------------------------------------------------------------
// The section `differences`.
// ---------------------------------------------------------------------

/** What `Region.slots` gives of a slot, by place. */
const at = { assignment: 0, done: 4, turn: 5, response_len: 8, response_crc: 9, area: 10 };
type Row = Array<bigint | number | string>;

/** The words a class's rule speaks of: they stand in `judged` alone. */
const judgedWords: Record<Class, Array<keyof typeof at>> = {
  request_wrong_id: ["response_len", "response_crc", "area"],
  worker_finish_wrong_id: ["response_len", "response_crc", "area"],
  worker_query_wrong_id: ["turn", "response_len", "response_crc", "area"],
};

/** Bytes that do not begin as an answer to `requestId` does: another id,
 *  or cut before the id's end (or a QUERY's, before its query id's). */
function wrongId(bytes: Uint8Array, requestId: bigint, way: string): Uint8Array {
  if (way === "short") return bytes.subarray(0, 1 + random.below(8));
  if (way === "short_query_id") return bytes.subarray(0, 9 + random.below(2));
  const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.length);
  // One bit off at either end, or its bytes the other way round.
  const how = random.below(3);
  view.setBigUint64(1, how === 0 ? requestId ^ 1n : requestId ^ (1n << 63n));
  if (how === 2) view.setBigUint64(1, requestId, true);
  if (view.getBigUint64(1) === requestId) view.setBigUint64(1, requestId ^ 1n);
  return bytes;
}

let differencesStep = 0;
function writeNext(region: Region, by: string, line: object): void {
  differencesStep += 1;
  write(differencesStep, region, by, line);
}

/** The one call of a case, and its line. `bytes`, what the process hands
 *  over, is given as the answer area would hold it over what it holds. */
function named(
  region: Region, slot: number, by: string, name: Class, way: string,
  bytes: Uint8Array, call: () => { line: object; returned?: unknown; threw?: string },
): void {
  saw(`${name} ${way}`);
  const row = (rows: unknown[]): Row => rows[slot] as Row;
  const words = (of: Row) => ({
    turn: of[at.turn], response_len: of[at.response_len], response_crc: of[at.response_crc],
    area: of[at.area],
  });
  const before = words(row(region.slots()));
  const area = Buffer.from(region.area(slot));
  area.set(bytes);
  const given = { len: bytes.length, crc: frameCrc(bytes), area: sha(area) };
  const { line, returned, threw } = call();
  const slots = region.slots();
  const after = [...row(slots)];
  for (const word of judgedWords[name]) row(slots)[at[word]] = "judged";
  writeNext(region, by, {
    class: name, way, ...line, given, before, slots,
    judged: {
      returned: returned === undefined ? null : String(returned), threw: threw ?? null,
      assignment: after[at.assignment], done: after[at.done], ...words(after),
    },
  });
}

/** The CALL a case publishes, as it was published. */
interface CaseCall { slot: number; assignment: bigint; requestId: bigint }
function published(region: Region, slot: number, of: Process): CaseCall {
  writeNext(region, "server", { do: "serve", actions: [region.publish(slot, of)] });
  return {
    slot, assignment: region.word(slot, H.assignment),
    requestId: region.published[slot]!.requestId,
  };
}

/** Said, not gone on from: the next CALL in this slot would end the
 *  process, or not run. */
function finishedOrStop(region: Region, call: CaseCall, finished: boolean): void {
  if (finished) return;
  throw new Error(`handoff_transcript: step ${differencesStep}: slot ${call.slot} of the region ` +
    `${region.name} is still held under ${call.assignment} at the end of its case`);
}

function requestCase(): void {
  const slot = random.below(requests.slotCount);
  const index = random.below(2);
  const of = requests.processes[index];
  const call = published(requests, slot, of);
  const way = classes.request_wrong_id[random.below(2)];
  const bytes = random.bytes(10 + random.length(10));
  bytes[0] = tag.result;
  const answer = wrongId(bytes, call.requestId, way);
  named(requests, slot, of.name, "request_wrong_id", way, answer, () => {
    // One CALL waited, so no order is to be told.
    const { ran, waited, order, ...line } = poll(requests, of, clients[index], answer);
    const threw = ran.find((run) => run.threw !== undefined)?.threw;
    return {
      line: { ...line, request_id: call.requestId, ran: ran.map(({ threw: _, ...run }) => run) },
      returned: threw === undefined ? "nothing" : undefined, threw,
    };
  });
  // The ending: nothing is left to run, and the server takes the slot back.
  const { ran } = poll(requests, of, clients[index]);
  const finished = requests.finished(slot);
  scrub(requests, slot);
  writeNext(requests, "ending", { do: "ending", slot, ran: ran.length, finished });
  finishedOrStop(requests, call, finished);
}

/** A worker's case ends as it would for a run the server gave up: stopped,
 *  its process finishes with nothing what it still holds (or is refused,
 *  having finished), and the slot is taken back. */
function workerEnding(of: WorkerProcess, call: Taken): void {
  workers.store(call.slot, H.cancel, call.assignment);
  const line = workerStep(of.of, () => {
    const taken = of.take().calls.length;
    return { do: "ending", slot: call.slot, taken, finish_nothing: of.finishNothing(call) };
  });
  const finished = workers.word(call.slot, H.done) === call.assignment;
  scrub(workers, call.slot);
  writeNext(workers, "ending", { ...line, finished });
  finishedOrStop(workers, call, finished);
}

function workerWrongIdCase(name: "worker_finish_wrong_id" | "worker_query_wrong_id"): void {
  const slot = random.below(workers.slotCount);
  const process = workerProcesses[random.below(2)];
  const of = process.of;
  const step = (f: () => object) => writeNext(workers, of.name, workerStep(of, f));
  const { assignment, requestId } = published(workers, slot, of);
  step(() => process.take());
  const run = process.runs.get(slot);
  if (run === undefined || run.call.assignment !== assignment) {
    throw new Error(`handoff_transcript: step ${differencesStep}: the CALL was not taken`);
  }
  const { call } = run;

  // Up to three queries, each answered; and for a RESULT, a run stopped,
  // perhaps with one more that stands, which a stop lets it finish under.
  const queries = random.below(4);
  for (let k = 1; k <= queries; k++) {
    step(() => process.query(call, run));
    const turn = call.assignment + BigInt(k);
    writeNext(workers, "server", {
      do: "serve", actions: [workers.answer(slot, turn, false, true)],
    });
    step(() => process.reply(call, run));
  }
  const way = classes[name][random.below(classes[name].length)];
  if (name === "worker_query_wrong_id") {
    const k = queries + 1;
    const frame = wrongId(process.queryFrame(call, k, false), requestId, way);
    named(workers, slot, of.name, name, way, frame, () => {
      const { returned, threw, ...line } = workerStep(of, () =>
        process.did("query", call, { k }, () => process.slots.query(call.call, frame)));
      return { line, returned, threw };
    });
  } else {
    const state = random.weighted({ running: 60, stopped: 20, stopped_standing: 20 });
    if (state === "stopped_standing") step(() => process.query(call, run));
    if (state !== "running") {
      writeNext(workers, "server", { do: "serve", actions: [workers.cancel(slot, state)] });
    }
    const bytes = random.bytes(10 + random.length(10));
    bytes[0] = tag.result;
    const result = wrongId(bytes, requestId, way);
    named(workers, slot, of.name, name, way, result, () => {
      const { returned, threw, ...line } = workerStep(of, () =>
        process.did("finish", call, { state }, () => {
          process.slots.finish(call.call, result);
          return "nothing";
        }));
      return { line, returned, threw };
    });
  }
  workerEnding(process, call);
}

/** Whole cases, until there are `steps` lines. */
function differencesRun(): void {
  while (differencesStep < steps) {
    const name = random.weighted<Class>({
      request_wrong_id: 25, worker_finish_wrong_id: 20, worker_query_wrong_id: 25,
    });
    switch (name) {
      case "request_wrong_id": requestCase(); break;
      case "worker_finish_wrong_id":
      case "worker_query_wrong_id": workerWrongIdCase(name); break;
    }
  }
}

if (section === "main") mainRun();
else differencesRun();
closeSync(out);

for (const key of [...counts.keys()].sort()) console.log(`count ${counts.get(key)} ${key}`);
const required = section === "main" ? requiredMain : requiredDifferences;
const least = section === "main" ? 1 : differencesMin;
const missing = required.filter((key) => (counts.get(key) ?? 0) < least);
if (missing.length > 0) {
  console.error(`handoff_transcript: seed ${seed}, ${steps} steps of the section ${section}, ` +
    `seen less than ${least} times: ${missing.join("; ")}`);
  process.exit(1);
}
