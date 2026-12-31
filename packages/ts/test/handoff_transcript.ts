// The hand-off's process side, written down: what one tree's native code
// (packages/ts/native, through its shm_client.ts and worker_slot.ts)
// does with a seeded run of calls, one line a step. Two trees given the
// same seed must write the same file; `zig build scripts --
// handoff-compare` (src/scripts/handoff_compare.zig) compares them.
//
//   node --import tsx packages/ts/test/handoff_transcript.ts \
//     --tree=<root of a checkout> --seed=<n> --steps=<n> --out=<file> \
//     [--section=main|wrong_id]
//
// Everything is one thread, and strictly in turn: a server's step (odd),
// then a process's (even), on one of the two regions. No clock and no
// Math.random: the file is a function of the seed and of the tree. The
// server is played here, on regions in /dev/shm, by the words of rule H
// (native/shm_handoff.h); it reads what it decides by from the region, as
// the real one does. Two processes (A and B) hold each region, both here.
//
// A line holds the step, what the process's call returned or threw, what
// each handler was given, and for every slot of the region its ten words
// and the SHA-256 of its whole answer area. What a slot got is sorted by
// slot. The one thing that depends on which slot is looked at first is
// `order`, the slots in the order they ran, last in its line: two trees
// may differ there, each by its own rule, and the comparison checks it
// against `waited`, the slots that held a CALL this process could run
// (worked out here from what was published, never from what ran). For the
// same reason a poll is repeated after a throw until one returns, and a
// take until it gives nothing: at the end of a step nothing is left
// waiting, whichever slot was first.
//
// The run says how many of each step and outcome it saw, and fails when
// one of `required` was never seen: a run that did nothing must not pass.
//
// The section `wrong_id` adds answers, RESULTs and QUERYs that name
// another request, or are too short to name one. There the C code stores
// what it is given and the server refuses it later, and the Zig core
// refuses it at once, so its files are not required to be equal.
//
// Left out, because the process ends itself (shm_handoff.h aborts), and
// tested elsewhere (src/project_tests_handoff.zig, handoff_worker_tsan.c):
//   - the server takes a slot back, or gives it another owner, while the
//     process holds it: `assignment` or `owner` changed before `done`,
//     found by the process's finish or its next QUERY;
//   - the server publishes again to this process in a slot it still holds,
//     found by the take;
//   - `done` already stored for the CALL the process is on: no server
//     writes that word.
// Also left out: a CALL of request id 0. The server gives none, and the
// process's record of the last id starts at 0, so it would not be run.

import { createHash } from "node:crypto";
import { closeSync, existsSync, openSync, unlinkSync, writeFileSync, writeSync } from "node:fs";
import { join, resolve } from "node:path";
import { pathToFileURL } from "node:url";
import { crc32 } from "node:zlib";
import type { ShmClient as RequestClient } from "../src/shm_client.ts";
import type { WorkerCall, WorkerSlots } from "../src/worker_slot.ts";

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
if (section !== "main" && section !== "wrong_id") {
  throw new Error(`handoff_transcript: no section '${section}'`);
}
const wrongId = section === "wrong_id";
const out = openSync(argument("out"), "w");

// `shmAddon` looks at this path before the one the build writes: a file
// left there would be compared instead of the tree's code.
if (existsSync(join(tree, "packages/ts/native/shm.node"))) {
  throw new Error("handoff_transcript: packages/ts/native/shm.node hides the built addon");
}

const treeImport = (path: string) => import(pathToFileURL(join(tree, "packages/ts/src", path)).href);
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

/** The process's refusals, by a part of their words. */
const refusals: Array<[string, string]> = [
  ["is not held under assignment", "not_held"],
  ["of this run stands unanswered: the answer area", "finish_while_query_stands"],
  ["of this run stands unanswered (the last", "no_such_query_stands"],
  ["is not this run's to hand over", "query_out_of_turn"],
  ["workerQuery: k is 1 to 65", "query_k_out_of_range"],
  ["workerReply: k 1 to 65", "reply_k_out_of_range"],
  ["workerQuery: a QUERY of 1 byte", "query_length"],
  ["workerFinish: a RESULT of 1 byte", "result_length"],
  ["a worker slot past the region", "slot_past_region"],
  ["an assignment is a BigInt", "assignment_zero"],
  ["[shm] an answer of", "answer_too_long"],
  ["pollRequests: a result of", "answer_too_long_native"],
  ["Cannot read properties of", "answer_undefined"],
  ["the handler threw", "handler_threw"],
];

/** What an error says, with its kind; counted by class. */
function thrown(error: unknown): string {
  if (!(error instanceof Error)) throw error;
  const found = refusals.find(([words]) => error.message.includes(words));
  saw(`threw ${found?.[1] ?? "in other words"}`);
  return `${error.name}: ${error.message}`;
}

const required = [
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
  "cancelled yes", "cancelled no", "held yes", "held no",
  "query stood", "query stopped", "query 65 stood", "query 66 after 65", "query most stood",
  "reply waiting", "reply stopped", "reply broken", "reply answer", "reply answer most",
  "finish stored", "finish stored most", "finish stored, stopped and a QUERY standing",
  "finishNothing done", "finishNothing done, stopped and a QUERY standing",
  ...["finished", "invented", "another's"].flatMap((whose) =>
    ["cancelled", "query", "reply", "finish", "finishNothing", "held"]
      .map((call) => `${call} on ${whose} call`)),
  ...refusals.map(([, name]) => `threw ${name}`),
  ...(wrongId ? ["handler other_id", "handler too_short", "query other id", "finish other id"] : []),
];

// ---------------------------------------------------------------------
// The regions, and the server's side of them.
// ---------------------------------------------------------------------

const H = HandoffRegion;
const slotSize = H.requestAreaOffset + 2 * frame_max;
const tag = { result: 0x11, query: 0x12, queryResult: 0x13 };
const sha = (bytes: Uint8Array): string => createHash("sha256").update(bytes).digest("hex");
const json = (value: unknown): string =>
  JSON.stringify(value, (_, v) => typeof v === "bigint" ? v.toString() : v);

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
    // A server's first number, or one no double holds, or one with the
    // top bit: a number that passed through either would be another.
    this.assignmentNext = H.assignmentFirst + [0n, 1n << 55n, 1n << 63n][random.below(3)];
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
    const length = Buffer.alloc(4);
    length.writeUInt32LE(frame.length);
    this.buf.writeUInt32LE(frame.length, at + H.requestLen);
    this.buf.writeUInt32LE(crc32(frame, crc32(length)), at + H.requestCrc);
  }

  /** The CALL of the slot's assignment is finished, or there is none. */
  finished(slot: number): boolean {
    return this.word(slot, H.done) === this.word(slot, H.assignment);
  }

  /** Every slot's words and the hash of its answer area. A hash is made
   *  again only when the bytes, all compared, are no longer the same. */
  slots(): unknown[] {
    return this.areas.map((area, slot) => {
      const at = this.header(slot) + H.requestAreaOffset + frame_max;
      const now = this.buf.subarray(at, at + frame_max);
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
   *  CRC, `owner`, then `assignment`, last. */
  publish(slot: number): unknown {
    this.publishes += 1;
    // A run of every query a run has, and one more: 65 exchanges that a
    // random walk never strings together.
    const deep = this.name === "workers" && this.publishes % 90 === 0;
    // Often the process another CALL waits for already, so that a poll or a
    // take finds several.
    const waiting = this.processes.find((p) => this.published.some((_, other) =>
      this.word(other, H.assignment) !== 0n && this.word(other, H.owner) === p.id &&
      this.word(other, H.assignment) !== p.seen[other]));
    const of = waiting !== undefined && random.chance(this.name === "workers" ? 80 : 40) ?
      waiting :
      this.processes[random.below(2)];
    const before = this.published[slot];
    const again = !deep && before !== null && random.chance(8);
    const requestId = again ? before.requestId : random.id();
    const spoil: Spoil = deep || random.chance(82) ? "none" : random.weighted({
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
  answer(slot: number, turn: bigint, deep: boolean): unknown {
    const kind = deep ? "well" : random.weighted({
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
 *  0: bytes a handler reaches through `.buffer`, of nothing it was given. */
function behind(view: Uint8Array): number {
  if (view.buffer.byteLength === view.byteLength) return 0;
  const all = new Uint8Array(view.buffer);
  const inside = (i: number) => i >= view.byteOffset && i < view.byteOffset + view.byteLength;
  return all.reduce((count, byte, i) => count + (byte !== 0 && !inside(i) ? 1 : 0), 0);
}

// ---------------------------------------------------------------------
// The request region's process: a poll, and handlers that do anything.
// ---------------------------------------------------------------------

type Handled = "well" | "throw" | "undefined" | "not_bytes" | "too_long" | "too_long_unsaid" |
  "other_id" | "too_short";

interface Ran { slot: number; [field: string]: unknown }

function poll(region: Region, of: Process, client: RequestClient): object {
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
      ...(wrongId ? { other_id: 40, too_short: 20 } : {}),
    });
    const run: Ran = {
      slot, func, request_id: requestId, args_len: args.length, args: sha(args),
      behind: behind(args), done_already: region.finished(slot), does,
    };
    ran.push(run);
    saw(`ran ${functions[func] ?? "unknown"}`);
    saw(`handler ${does}`);
    // The args are the handler's own: written over, they change nothing.
    if (draw.chance(50)) args.fill(0xee);
    of.keep(slot, args);
    if (draw.chance(6)) {
      region.cancel(slot, "running");
      run.cancelled = true;
      saw("handler cancelled as it ran");
    }
    if (does === "throw") throw new Error(`the handler threw for ${requestId}`);
    if (does === "undefined") return undefined as unknown as Uint8Array;
    if (does === "not_bytes") return [{}, "text", 7, true][draw.below(4)] as unknown as Uint8Array;
    if (does === "too_short") {
      bytesReturned += 1;
      return draw.bytes(draw.below(9));
    }
    const length = does.startsWith("too_long") ? frame_max + 1 - 10 : draw.length(10);
    const answer = draw.bytes(10 + length);
    answer[0] = tag.result;
    new DataView(answer.buffer, answer.byteOffset)
      .setBigUint64(1, does === "other_id" ? requestId ^ 1n : requestId);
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
      const says = thrown(error);
      if (ran.length > ranBefore) ran[ran.length - 1].threw = says;
      else threwUnrun.push(says);
    }
  }
  if (ran.length === 0) saw("poll ran nothing");
  for (const { slot } of ran) saw(`answer ${region.half(slot, H.responseLen) > 0 ? "stored" : "none"}`);
  return {
    do: "poll", returned, count_off: countOff, threw: threwUnrun, kept_changed: of.keptChanged(kept),
    ran: [...ran].sort((a, b) => a.slot - b.slot), waited, order: ran.map((r) => r.slot),
  };
}

// ---------------------------------------------------------------------
// The worker region's process: every call of `WorkerSlots`, in order and
// out of it.
// ---------------------------------------------------------------------

/** A run this process is on, as its host would know it. */
interface Run { call: WorkerCall; handed: number; replied: boolean; deep: boolean }

class WorkerProcess {
  readonly runs = new Map<number, Run>();
  /** Calls whose run has finished: what a function that goes on holds. */
  readonly over: WorkerCall[] = [];

  constructor(readonly region: Region, readonly of: Process, readonly slots: WorkerSlots) {}

  /** Its runs by slot: which was taken first must not decide a step. */
  running(): Run[] {
    return [...this.runs.values()].sort((a, b) => a.call.slot - b.call.slot);
  }

  take(): object {
    const waited = this.region.waited(this.of);
    const calls: Array<{ slot: number }> = [];
    let ended = false;
    for (let takes = 0; !ended && takes <= this.region.slotCount; takes++) {
      const call = this.slots.take();
      if (call === null) {
        ended = true;
        break;
      }
      saw("take one");
      calls.push({
        slot: call.slot, assignment: call.assignment, request_id: call.requestId,
        name: Buffer.from(call.name).toString("latin1"), args_len: call.args.length,
        args: sha(call.args), behind: behind(call.args) + behind(call.name),
        done_already: this.region.finished(call.slot),
      } as { slot: number });
      this.of.keep(call.slot, call.args);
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
    if (run.handed > 0 && !run.replied) return this.reply(run.call, run.handed, run);
    if (run.handed < 65) return this.query(run.call, run.handed + 1, run);
    if (random.chance(80)) return this.query(run.call, 66, run);
    return this.finish(run.call, "well", run);
  }

  /** A call on a run this process is on, right or out of turn. */
  private live(run: Run): object {
    const { call, handed } = run;
    if (handed > 0 && !run.replied) {
      switch (random.weighted({
        reply: 45, reply_other: 5, query_next: 6, query_again: 4, finish: 10, finish_long: 2,
        finish_empty: 2, finish_nothing: 6, cancelled: 8, held: 5,
      })) {
        case "reply": return this.reply(call, handed, run);
        case "reply_other":
          return this.reply(call, [0, handed - 1, handed + 1, 66][random.below(4)], run);
        case "query_next": return this.query(call, handed + 1, run);
        case "query_again": return this.query(call, handed, run);
        case "finish": return this.finish(call, "well", run);
        case "finish_long": return this.finish(call, "long", run);
        case "finish_empty": return this.finish(call, "empty", run);
        case "finish_nothing": return this.finishNothing(call, run);
        case "cancelled": return this.cancelled(call);
        case "held": return this.held(call);
      }
    }
    switch (random.weighted({
      query: 42, query_skipped: 4, query_again: 4, query_66: 2, query_length: 3, reply: 5,
      finish: 16, finish_long: 2, finish_empty: 2, finish_nothing: 5, cancelled: 9, held: 5,
    })) {
      case "query": return this.query(call, handed + 1, run);
      case "query_skipped": return this.query(call, handed + 2, run);
      case "query_again": return this.query(call, handed, run);
      case "query_66": return this.query(call, 66, run);
      case "query_length":
        return this.query(call, handed + 1, run, random.chance(50) ? 0 : frame_max + 1);
      case "reply": return this.reply(call, [0, handed, handed + 1, 66][random.below(4)], run);
      case "finish": return this.finish(call, "well", run);
      case "finish_long": return this.finish(call, "long", run);
      case "finish_empty": return this.finish(call, "empty", run);
      case "finish_nothing": return this.finishNothing(call, run);
      case "cancelled": return this.cancelled(call);
      case "held": return this.held(call);
    }
  }

  /** A call on a run that is not this process's to touch: finished, the
   *  other process's, or one that never was. */
  private stale(other: WorkerProcess): object {
    const whose = random.weighted({ finished: 5, "another's": 3, invented: 4 });
    const others = other.running();
    const call = whose === "finished" ? this.over[random.below(Math.max(this.over.length, 1))] :
      whose === "another's" ? others[random.below(Math.max(others.length, 1))]?.call :
      this.invented();
    if (call === undefined) return this.take();
    const does = random.weighted({
      cancelled: 1, query: 2, reply: 2, finish: 2, finishNothing: 1, held: 2,
    });
    saw(`${does} on ${whose} call`);
    const k = 1 + random.below(2);
    switch (does) {
      case "cancelled": return this.cancelled(call);
      case "query": return this.query(call, k);
      case "reply": return this.reply(call, k);
      case "finish": return this.finish(call, "well");
      case "finishNothing": return this.finishNothing(call);
      case "held": return this.held(call);
    }
  }

  /** A slot and an assignment no take gave this process: 0, a number the
   *  server has not come to, a slot past the region, the assignment that
   *  stands but was not taken here, and a held run's number and one, given
   *  with the slot before its: a number that packs the two would mix them. */
  private invented(): WorkerCall {
    const slot = random.below(this.region.slotCount);
    const run = this.running()[0];
    const stands = this.region.word(slot, H.assignment);
    const mine = this.runs.get(slot)?.call.assignment === stands;
    const call = (at: number, assignment: bigint): WorkerCall => ({
      slot: at, assignment, requestId: random.id(), name: new Uint8Array(), args: new Uint8Array(),
    });
    switch (random.weighted({ zero: 2, later: 2, past: 2, stands: 3, mixed: 3 })) {
      case "zero": return call(slot, 0n);
      case "later": return call(slot, stands + 1024n * H.assignmentStep);
      case "past": return call([this.region.slotCount, 32, 128][random.below(3)], stands || 128n);
      case "stands": return call(slot, stands === 0n || mine ? 128n * 3n + 5n : stands);
      case "mixed": return run === undefined ? call(slot, 5n) :
        call((run.call.slot + 1) % this.region.slotCount, run.call.assignment +
          BigInt(run.call.slot === 0 ? 127 : run.call.slot));
    }
  }

  private cancelled(call: WorkerCall): object {
    return this.did("cancelled", call, {}, () => {
      const is = this.slots.cancelled(call);
      saw(`cancelled ${is ? "yes" : "no"}`);
      return is;
    });
  }

  private held(call: WorkerCall): object {
    return this.did("held", call, {}, () => {
      const is = this.slots.held(call);
      saw(`held ${is ? "yes" : "no"}`);
      return is;
    });
  }

  /** [tag][request id][query id][SQL length][SQL][mode][parameter count]
   *  [parameters], as worker_host.ts writes one (`queryEncode`): the bytes
   *  past what one text holds are parameters of up to 65,535 bytes. */
  private queryFrame(call: WorkerCall, k: number, small: boolean, other: boolean): Uint8Array {
    const overhead = 1 + 8 + 2 + 2 + 1 + 1;
    const body = random.length(overhead, small);
    const frame = random.bytes(overhead + body);
    const view = new DataView(frame.buffer, frame.byteOffset, frame.length);
    frame[0] = tag.query;
    view.setBigUint64(1, other ? call.requestId ^ 1n : call.requestId);
    view.setUint16(9, Math.max(k - 1, 0));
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

  private query(call: WorkerCall, k: number, run?: Run, length?: number): object {
    const other = wrongId && run !== undefined && !run.deep && random.chance(30);
    const frame = length === undefined ? this.queryFrame(call, k, run?.deep ?? false, other) :
      random.bytes(length);
    if (other) saw("query other id");
    if (k === 66 && run?.handed === 65) saw("query 66 after 65");
    return this.did("query", call, { k, len: frame.length, other_id: other }, () => {
      const stood = this.slots.query(call, k, frame);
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

  private reply(call: WorkerCall, k: number, run?: Run): object {
    return this.did("reply", call, { k }, () => {
      const found = this.slots.reply(call, k, Math.max(k - 1, 0));
      saw(`reply ${found.kind}`);
      if (run !== undefined && (found.kind === "answer" || found.kind === "broken")) {
        run.replied = true;
      }
      if (found.kind !== "answer") return found.kind;
      if (found.frame.length === frame_max) saw("reply answer most");
      this.of.keep(call.slot, found.frame);
      return { len: found.frame.length, frame: sha(found.frame), behind: behind(found.frame) };
    });
  }

  private finish(call: WorkerCall, how: "well" | "long" | "empty", run?: Run): object {
    const other = wrongId && how === "well" && run !== undefined && random.chance(40);
    const length = how === "well" ? 10 + random.length(10, run?.deep) :
      how === "long" ? frame_max + 1 + random.below(2) * (H.blockSize - 1) : 0;
    const result = random.bytes(length);
    if (how !== "empty") {
      result[0] = tag.result;
      new DataView(result.buffer, result.byteOffset)
        .setBigUint64(1, other ? call.requestId ^ 1n : call.requestId);
    }
    if (other) saw("finish other id");
    return this.did("finish", call, { len: length, other_id: other }, () => {
      this.slots.finish(call, result);
      const stored = this.region.half(call.slot, H.responseLen) === length;
      saw(`finish ${stored ? "stored" : "not stored"}`);
      if (stored && length === frame_max) saw("finish stored most");
      if (stored && run !== undefined && run.handed > 0 && !run.replied) {
        saw("finish stored, stopped and a QUERY standing");
      }
      return "nothing";
    });
  }

  private finishNothing(call: WorkerCall, run?: Run): object {
    return this.did("finishNothing", call, {}, () => {
      this.slots.finishNothing(call);
      saw("finishNothing done");
      if (run !== undefined && run.handed > 0 && !run.replied) {
        saw("finishNothing done, stopped and a QUERY standing");
      }
      return "nothing";
    });
  }

  private did(name: string, call: WorkerCall, given: object, f: () => unknown): object {
    const line: Record<string, unknown> = {
      do: name, slot: call.slot, assignment: call.assignment, ...given,
    };
    try {
      line.returned = f();
    } catch (error) {
      line.threw = thrown(error);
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
    new WorkerProcess(workers, of, workerSlotsOpen(workers.path, of.id)));
} finally {
  // Every map is made: the names go now, so that nothing is left in
  // /dev/shm however this process ends.
  for (const region of [requests, workers]) unlinkSync(`/dev/shm/${region.path}`);
}

let region = requests;
for (let step = 1; step <= steps; step++) {
  let line: object;
  let by = "server";
  if (step % 2 === 1) {
    const deep = workerProcesses.some((p) => p.running().some((run) => run.deep));
    region = random.chance(deep ? 75 : 55) ? workers : requests;
    line = { do: "serve", actions: region.serverStep() };
  } else {
    // A run of many queries is one process's: it is looked at more often.
    const deep = workerProcesses.findIndex((p) => p.running().some((run) => run.deep));
    const index = region === workers && deep >= 0 && random.chance(70) ? deep : random.below(2);
    const of = region.processes[index];
    by = of.name;
    if (region === requests) line = poll(region, of, clients[index]);
    else {
      const kept = of.kept;
      of.kept = new Map();
      line = {
        kept_changed: [] as number[], ...workerProcesses[index].step(workerProcesses[1 - index]),
      };
      (line as { kept_changed: number[] }).kept_changed = of.keptChanged(kept);
    }
  }
  const { waited, order, ...rest } = line as { waited?: number[]; order?: number[] };
  writeSync(out, json({
    step, region: region.name, by, ...rest, slots: region.slots(),
    ...(order === undefined ? {} : { slot_count: region.slotCount, waited, order }),
  }) + "\n");
}
closeSync(out);

for (const key of [...counts.keys()].sort()) console.log(`count ${counts.get(key)} ${key}`);
const missing = required.filter((key) => !counts.has(key));
if (missing.length > 0) {
  console.error(`handoff_transcript: seed ${seed}, ${steps} steps, never seen: ${missing.join("; ")}`);
  process.exit(1);
}
