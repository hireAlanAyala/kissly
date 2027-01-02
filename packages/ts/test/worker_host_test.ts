// worker_host.ts: a worker process runs the CALL of a slot assigned to
// it, one run at a time, and finishes it with a RESULT that says what the
// run did. A run the server stops is told so, and finishes with nothing.
//
// The region here is one the test makes in /dev/shm as the server makes
// the worker region (worker_dispatch.zig), and the test plays the
// server under rule H, the hand-off: a CALL, its length, the
// owner, then `assignment = g`; the answer read when `done = g`, then the
// slot reclaimed (`assignment = 0`); each QUERY answered on the server's
// turn (`turn = g + k`) with its QUERY_RESULT and `reply = g + k`; a stop
// as `cancel = g`. The host reaches the region only through the native
// code (worker_slot.ts, native/shm.c): this is the process's
// half, up to the point where it is spent and its loop exits. What the
// server makes of a RESULT is tested in the simulation.
//
// Run: npx tsx packages/ts/test/worker_host_test.ts (Linux: /dev/shm)

import { failureRead, failureSaid } from "./failure_data.ts";
import { AsyncResource } from "node:async_hooks";
import { createServer, type IncomingMessage, type ServerResponse } from "node:http";
import type { AddressInfo } from "node:net";
import { spawnSync } from "node:child_process";
import { linkSync, unlinkSync, writeFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { createWorkerHost, WorkerHost } from "../src/worker_host.ts";
import { workerSlotsOpen, type WorkerSlots } from "../src/worker_slot.ts";
import { action } from "../src/action.ts";
import { pack, unpack } from "../src/pack.ts";
import { assert } from "../src/assert.ts";
import { shmAddon } from "../src/shm_client.ts";
import {
  buildCallFrame, FailureClass, failure_text_max, frame_max, HandoffRegion, ResultFlag, SqlFault,
  worker_queries_max, worker_result_max, WorkerQueryMode,
} from "../src/protocol_generated.ts";

let failed = 0;
function check(name: string, ok: boolean, detail = ""): void {
  if (ok) {
    console.log(`  ${name}: OK`);
  } else {
    failed += 1;
    console.error(`  ${name}: FAILED ${detail}`);
  }
}

/** A slot's area, with room for the largest RESULT. */
const frameMax = frame_max;
const slotCount = 2;
const slotSize = HandoffRegion.blockSize + frameMax * 2;
const regionSize = HandoffRegion.regionHeaderSize + slotCount * slotSize;

const mine = 0x1111_2222_3333_4444n;
const other = 0x5555_6666_7777_8888n;
const decoder = new TextDecoder();
const encoder = new TextEncoder();

/** The id a CALL's args begin with, as a worker's ctx.id gives it. */
const idHex = "0102030405060708090a0b0c0d0e0f10";
const idLittleEndian = Uint8Array.from([16, 15, 14, 13, 12, 11, 10, 9, 8, 7, 6, 5, 4, 3, 2, 1]);

/** What the tests' workers saw, and a way to hold one open. */
const seen: Record<string, unknown> = {};
let release: () => void = () => {};
const held = () => new Promise<void>((resolve) => { release = resolve; });

/** A library's queue, set up before any run: what it runs has lost the
 *  run's scope (action.ts). */
const pool = new AsyncResource("pool");

const workerFunctions: Record<string, any> = Object.assign(Object.create(null), {
  send_note: {
    fn: async (ctx: any) => {
      seen.ctx = { id: ctx.id, data: ctx.data, aborted: ctx.signal.aborted };
      await Promise.resolve();
      action.note_sent(ctx.id, { at: ctx.data.at });
    },
    timeout_ms: 30_000, failed: "note_failed", operations: ["note_sent"],
  },
  quiet: { fn: async () => {}, timeout_ms: 30_000, failed: "note_failed", operations: [] },
  lost: {
    fn: async (ctx: any) => {
      await Promise.resolve();
      pool.runInAsyncScope(() => {
        try { action.note_sent(ctx.id, {}); } catch { /* the callback swallows it */ }
      });
    },
    timeout_ms: 30_000, failed: "note_failed", operations: ["note_sent"],
  },
  boom: {
    fn: async () => { throw new Error("the provider is down"); },
    timeout_ms: 30_000, failed: "note_failed", operations: [],
  },
  asserts: {
    fn: async (ctx: any) => {
      try { assert(ctx.data.amount > 0); } catch { /* the worker goes on */ }
      action.note_sent(ctx.id, {});
    },
    timeout_ms: 30_000, failed: "note_failed", operations: ["note_sent"],
  },
  too_much: {
    fn: async (ctx: any) => { action.note_sent(ctx.id, { text: "x".repeat(worker_result_max) }); },
    timeout_ms: 30_000, failed: "note_failed", operations: ["note_sent"],
  },
  returns: {
    fn: async () => ({ sent: true }), timeout_ms: 30_000, failed: "note_failed", operations: [],
  },
  reads: {
    fn: async (ctx: any, db: any) => {
      seen.row = await db.query("SELECT n FROM t WHERE id = ?1", [5]);
      seen.rows = await db.queryAll("SELECT n FROM t", []);
      try {
        await db.query("SELECT n FROM t WHERE x", []);
      } catch (e: any) {
        seen.refused = e.message;
      }
      action.note_sent(ctx.id, {});
    },
    timeout_ms: 30_000, failed: "note_failed", operations: ["note_sent"],
  },
  misspelt: {
    fn: async (ctx: any, db: any) => {
      await db.query("SELECT n FROM t WHERE id = ?1", [ctx.data.idd]);
    },
    timeout_ms: 30_000, failed: "note_failed", operations: [],
  },
  longer_rows: {
    fn: async (_ctx: any, db: any) => { seen.longer = await db.query("SELECT n FROM longer", []); },
  },
  huge_row: {
    fn: async (_ctx: any, db: any) => { seen.huge = await db.query("SELECT n FROM huge", []); },
    timeout_ms: 30_000, failed: "note_failed", operations: [],
  },
  misspelt_column: {
    fn: async (_ctx: any, db: any) => {
      for (const row of await db.queryAll("SELECT n FROM t", [])) seen.column = row.nn;
    },
    timeout_ms: 30_000, failed: "note_failed", operations: [],
  },
  misspelt_line: {
    fn: async (ctx: any, db: any) => {
      try {
        await db.queryAll("SELECT n FROM t WHERE id = ?1", [ctx.data.idd]);
      } catch (e: any) {
        seen.line = String(e.stack).split("\n")[1];
      }
    },
    timeout_ms: 30_000, failed: "note_failed", operations: [],
  },
  names_undefined: {
    fn: async (ctx: any) => { action.note_sent(ctx.id, { at: ctx.data.att }); },
    timeout_ms: 30_000, failed: "note_failed", operations: ["note_sent"],
  },
  many: {
    fn: async (_ctx: any, db: any) => {
      for (let i = 0; i < worker_queries_max; i++) await db.queryAll("SELECT 1", []);
      try {
        await db.queryAll("SELECT 1", []);
      } catch (e: any) {
        seen.past = e.message;
      }
    },
    timeout_ms: 30_000, failed: "note_failed", operations: [],
  },
  files: {
    fn: async () => {
      const make = seen.files as () => Promise<unknown>;
      try {
        seen.made = await make();
      } catch (e: any) {
        seen.made = e;
      }
    },
    timeout_ms: 30_000, failed: "note_failed", operations: ["note_sent"],
  },
  waits: {
    fn: async (ctx: any, db: any) => {
      await held();
      seen.aborted = ctx.signal.aborted;
      seen.reason = String(ctx.signal.reason?.message);
      try {
        await db.query("SELECT 1", []);
      } catch (e: any) {
        seen.afterStop = e.message;
      }
    },
    timeout_ms: 30_000, failed: "note_failed", operations: [],
  },
});
const OperationValues = Object.freeze(Object.assign(Object.create(null), {
  root: 0, note_sent: 3, note_failed: 4,
}));

const reported: string[] = [];

/** The store the tests' files are in: it answers each request by the next
 *  of `storeAnswers`, a status and a body, or by hanging up. */
type Stored = { status: number; body?: string } | "hang up";
let storeAnswers: Stored[] = [];
let storeRefuses = false;
const storeAsked: { method: string; headers: IncomingMessage["headers"]; body: string }[] = [];
const store = createServer(async (request: IncomingMessage, response: ServerResponse) => {
  const parts: Buffer[] = [];
  for await (const part of request) parts.push(part as Buffer);
  storeAsked.push({
    method: request.method!, headers: request.headers, body: Buffer.concat(parts).toString(),
  });
  const answer = storeAnswers.shift();
  if (answer === undefined || answer === "hang up") return void request.socket.destroy();
  response.writeHead(answer.status);
  response.end(answer.body ?? "");
});
await new Promise<void>((resolve) => { store.listen(0, "127.0.0.1", resolve); });
const storePort = (store.address() as AddressInfo).port;

/** The server's view of a region: its bytes, and its own record of each
 *  slot's standing assignment and of the queries it answered; and the
 *  slots of the host over it, for the region's end. */
interface Region {
  name: string;
  slots: WorkerSlots;
  buf: Buffer;
  next: bigint;
  assignments: bigint[];
  answered: number[];
}

let regions = 0;

/** A fresh region, as the server makes it, and a host of process `mine`
 *  over it. */
function regionWithHost(): { region: Region; host: WorkerHost } {
  regions += 1;
  const name = `framework-worker-host-test-${process.pid}-${regions}`;
  const bytes = Buffer.alloc(regionSize);
  bytes.writeUInt16LE(slotCount, 0);
  bytes.writeUInt32LE(frameMax, 4);
  writeFileSync(`/dev/shm/${name}`, bytes);
  const buf: Buffer = shmAddon().mmapShm(`/${name}`, regionSize);
  const slots = workerSlotsOpen(name, mine);
  const region: Region = {
    name, slots, buf, next: HandoffRegion.assignmentFirst, assignments: [0n, 0n],
    answered: [0, 0],
  };
  const host = new WorkerHost(slots, { workerFunctions, OperationValues },
    (line) => reported.push(line));
  return { region, host };
}

/** The test is done with the region: its slots closed by hand, since a
 *  process holds only so many regions at once, and when Node collects one
 *  is not for a test to count on. */
function regionEnd(region: Region): void {
  region.slots.close();
  unlinkSync(`/dev/shm/${region.name}`);
}

const headerOf = (slot: number) => HandoffRegion.regionHeaderSize + slot * slotSize;
const word = (region: Region, slot: number, offset: number) =>
  region.buf.readBigUInt64LE(headerOf(slot) + offset);
const wordSet = (region: Region, slot: number, offset: number, value: bigint) =>
  region.buf.writeBigUInt64LE(value, headerOf(slot) + offset);

/** The server's frame in a slot's request area, and its length. */
function requestWrite(region: Region, slot: number, frame: Uint8Array): void {
  const header = headerOf(slot);
  region.buf.set(frame, header + HandoffRegion.requestAreaOffset);
  region.buf.writeUInt32LE(frame.length, header + HandoffRegion.requestLen);
}

/** Publish the worker `name` to `owner` in `slot`, as the server does:
 *  the slot reclaimed first if its last run finished; the frame, its
 *  length, `owner`, then `assignment = g`. */
function dispatch(
  region: Region, slot: number, owner: bigint, requestId: bigint, name: string, data: string,
): bigint {
  if (region.assignments[slot] !== 0n) reclaim(region, slot);
  const dataBytes = encoder.encode(data);
  const args = new Uint8Array(16 + dataBytes.length);
  args.set(idLittleEndian, 0);
  args.set(dataBytes, 16);
  const frame = new Uint8Array(frameMax);
  const length = buildCallFrame(frame, requestId, name, args);
  requestWrite(region, slot, frame.subarray(0, length));
  wordSet(region, slot, HandoffRegion.owner, owner);
  const assignment = region.next;
  region.next += HandoffRegion.assignmentStep;
  region.assignments[slot] = assignment;
  region.answered[slot] = 0;
  wordSet(region, slot, HandoffRegion.assignment, assignment);
  return assignment;
}

/** The slot is the server's again: `assignment = 0`, once its process
 *  has finished. */
function reclaim(region: Region, slot: number): void {
  const g = region.assignments[slot];
  if (g === 0n) return;
  if (word(region, slot, HandoffRegion.done) !== g) {
    throw new Error(`the test reclaims slot ${slot} before its process finished`);
  }
  region.assignments[slot] = 0n;
  wordSet(region, slot, HandoffRegion.assignment, 0n);
}

/** The server stops the run in `slot`: `cancel = g`, one store. */
function stop(region: Region, slot: number): void {
  wordSet(region, slot, HandoffRegion.cancel, region.assignments[slot]);
}

/** The process finished the slot's run (`done = g`): its answer, as the
 *  server reads it then (empty: finished with nothing), or null. */
function answerOf(region: Region, slot: number): Buffer | null {
  const g = region.assignments[slot];
  if (g === 0n || word(region, slot, HandoffRegion.done) !== g) return null;
  const header = headerOf(slot);
  const length = region.buf.readUInt32LE(header + HandoffRegion.responseLen);
  const at = header + HandoffRegion.requestAreaOffset + frameMax;
  return region.buf.subarray(at, at + length);
}

/** A row set of one column `n`, an integer, one row per value. */
function rowSet(values: (number | bigint)[]): Buffer {
  const set = Buffer.alloc(2 + 2 + 1 + 4 + values.length * 9);
  let pos = set.writeUInt16BE(1, 0);
  pos = set.writeUInt16BE(1, pos);
  pos += set.write("n", pos);
  pos = set.writeUInt32BE(values.length, pos);
  for (const value of values) {
    set[pos] = 0x01; pos += 1;
    pos = set.writeBigInt64LE(BigInt(value), pos);
  }
  return set;
}

/** What the server says of a file: a row of an address, a type, and a
 *  name or a size. The address is the test's store's. */
function fileRow(third: string | number): Buffer {
  const text = (value: string) => {
    const bytes = Buffer.from(value);
    const out = Buffer.alloc(3 + bytes.length);
    out[0] = 0x03;
    out.writeUInt16BE(bytes.length, 1);
    bytes.copy(out, 3);
    return out;
  };
  const names = ["address", "type", typeof third === "string" ? "name" : "size"];
  const head = Buffer.alloc(2);
  head.writeUInt16BE(names.length, 0);
  const count = Buffer.alloc(4);
  count.writeUInt32BE(1, 0);
  const size = Buffer.alloc(9);
  size[0] = 0x01;
  if (typeof third === "number") size.writeBigInt64LE(BigInt(third), 1);
  return Buffer.concat([
    head,
    ...names.map((name) => Buffer.concat([Buffer.from([0, name.length]), Buffer.from(name)])),
    count,
    text(`http://127.0.0.1:${storePort}/file?signature=secret`), text("image/jpeg"),
    typeof third === "string" ? text(third) : size,
  ]);
}

/** Play the server for a slot, on its turn (`turn = g + k`, the next k):
 *  answer the QUERY with a row set of the query's one integer parameter
 *  (or none), with why there is none for SQL with a `WHERE x`, or with 2^53 + 1
 *  for SQL that names `huge`; add its SQL
 *  to `queries`; then `reply = g + k`. */
function serverAnswer(region: Region, slot: number, queries: string[]): void {
  const g = region.assignments[slot];
  if (g === 0n) return;
  const k = BigInt(region.answered[slot] + 1);
  if (word(region, slot, HandoffRegion.turn) !== g + k) return;
  const header = headerOf(slot);
  const length = region.buf.readUInt32LE(header + HandoffRegion.responseLen);
  const at = header + HandoffRegion.requestAreaOffset + frameMax;
  const frame = Buffer.from(region.buf.subarray(at, at + length));
  if (frame[0] !== 0x12) throw new Error("a turn handed over with no QUERY");
  const requestId = frame.readBigUInt64BE(1);
  const queryId = frame.readUInt16BE(9);
  const sqlLength = frame.readUInt16BE(11);
  const sql = decoder.decode(frame.subarray(13, 13 + sqlLength));
  const paramCount = frame[13 + sqlLength + 1];
  const param = paramCount === 1 ? Number(frame.readBigInt64LE(13 + sqlLength + 3)) : 1;
  queries.push(sql);
  const mode = frame[13 + sqlLength];
  if (mode >= WorkerQueryMode.pack) queries.push(frame.subarray(13 + sqlLength).toString("hex"));
  const fails = sql.includes("WHERE x") || storeRefuses;
  const resultHeader = Buffer.alloc(1 + 8 + 2 + 1);
  resultHeader[0] = 0x13;
  resultHeader.writeBigUInt64BE(requestId, 1);
  resultHeader.writeUInt16BE(queryId, 9);
  resultHeader[11] = fails ? SqlFault.sql : 0;
  const rows = fails ? Buffer.from("\0\x11no such column: x")
    : mode === WorkerQueryMode.pack ? fileRow("/engine-pack/the-name")
    : mode === WorkerQueryMode.unpack ? fileRow(5)
    : sql.includes("huge") ? rowSet([2n ** 53n + 1n])
    : sql.includes("longer") ? Buffer.concat([rowSet([5]), Buffer.alloc(3)])
    : rowSet([param, param + 1]);
  requestWrite(region, slot, Buffer.concat([resultHeader, rows]));
  region.answered[slot] += 1;
  wordSet(region, slot, HandoffRegion.reply, g + k);
}

/** Poll, as the host's loop does, and let the run go on, until `done`
 *  says so; playing the server's side of a slot's queries. */
async function pump(host: WorkerHost, done: () => boolean, serve?: { region: Region;
  slot: number; queries: string[]; }): Promise<boolean> {
  for (let i = 0; i < 10_000; i++) {
    if (serve !== undefined) serverAnswer(serve.region, serve.slot, serve.queries);
    host.poll();
    if (done()) return true;
    await new Promise((resolve) => setImmediate(resolve));
  }
  return false;
}

/** The RESULT payload after [tag][request_id]: from the flag on. */
function resultOf(region: Region, slot: number, requestId: bigint): Buffer | null {
  const frame = answerOf(region, slot);
  if (frame === null || frame.length < 9 || frame[0] !== 0x11) return null;
  if (frame.readBigUInt64BE(1) !== requestId) return null;
  return frame.subarray(9);
}

// --- A run that names an operation: its RESULT is the operation, the
// id and the data, and the run's ctx is the CALL's id and data.
{
  console.log("a run that names an operation:");
  const { region, host } = regionWithHost();
  dispatch(region, 1, mine, 41n, "send_note", "{\"at\":7}");
  const answered = await pump(host, () => !host.running && answerOf(region, 1) !== null);
  const result = resultOf(region, 1, 41n);
  check("answered, in its own slot", answered && result !== null && answerOf(region, 0) === null);
  check("its ctx: the id as hex, the data, a signal not aborted",
    JSON.stringify(seen.ctx) === JSON.stringify({ id: idHex, data: { at: 7 }, aborted: false }),
    JSON.stringify(seen.ctx));
  check("success, and the operation's value, u16 big-endian",
    result !== null && result[0] === ResultFlag.success && result.readUInt16BE(1) === 3);
  check("then the id, 16 bytes little-endian", result !== null &&
    Buffer.from(result.subarray(3, 19)).equals(Buffer.from(idLittleEndian)));
  check("then the data", result !== null && decoder.decode(result.subarray(19)) === "{\"at\":7}",
    result === null ? "" : decoder.decode(result.subarray(19)));
  check("done = g, and nothing more: no turn, the slot's assignment still the server's",
    word(region, 1, HandoffRegion.turn) === 0n &&
    word(region, 1, HandoffRegion.assignment) === region.assignments[1]);
  regionEnd(region);
}

// --- What else a run can end as: nothing named, a throw, a value
// returned. A run that ended, failed or not, leaves its process to run
// the next (`a process after a run that failed`, below); here each is
// on a process of its own. A failure's RESULT is [flag][class][text].
{
  console.log("other ends of a run:");
  const { region, host } = regionWithHost();
  dispatch(region, 0, mine, 42n, "quiet", "{}");
  await pump(host, () => !host.running && answerOf(region, 0) !== null);
  const none = resultOf(region, 0, 42n);
  const none_read = none === null ? null : failureRead(none.subarray(1));
  check("named nothing: failed, as one that threw", none !== null &&
    none[0] === ResultFlag.failure && none_read!.class === "threw" &&
    none_read!.text === "returned without naming an action", String(none?.toString("hex")));
  check("named nothing: the process runs the next run", !host.spent);
  dispatch(region, 0, mine, 47n, "send_note", "{\"at\":8}");
  await pump(host, () => !host.running && resultOf(region, 0, 47n) !== null);
  const named = resultOf(region, 0, 47n);
  check("and it does", named !== null && named[0] === ResultFlag.success &&
    named.readUInt16BE(1) === 3 && !host.spent);

  // The words, then the line of the worker's that threw.
  const placed = (text: string, words: string) => text.startsWith(`${words} (at `) &&
    /^\(at packages\/ts\/test\/worker_host_test\.ts:\d+:\d+\)$/.test(text.slice(words.length + 1));
  type Class = keyof typeof FailureClass;
  const failures: Array<[string, bigint, string, string, Class, (text: string) => boolean]> = [
    ["threw: failure, class threw, then what it threw", 43n, "boom", "{}", "threw",
      (text) => placed(text, "the provider is down")],
    ["returned a value: a failure", 44n, "returns", "{}", "threw",
      (text) => text.includes("a worker returns nothing")],
    ["a CALL that ends at its id, cut short: not read, and not run with no data", 56n, "quiet",
      "", "call_unreadable", (text) => text.includes("the CALL of .quiet ends at its id")],
    ["data cut short: a CALL not read", 57n, "quiet", "{\"a\":", "call_unreadable",
      (text) => placed(text, "the CALL of .quiet has data that is not JSON: it ends too early, " +
        "at byte 5")],
    ["data that is no JSON: where it stops, and none of it", 79n, "quiet", "{\"a\":Ann}",
      "call_unreadable", (text) => !text.includes("Ann") && placed(text,
        "the CALL of .quiet has data that is not JSON: at byte 5 of 9")],
    ["data that is not an object: a CALL not read", 45n, "quiet", "[1]", "call_unreadable",
      (text) => placed(text, "the CALL of .quiet has data that is not an object")],
    ["a query given undefined: a failure, naming the value and the SQL", 49n, "misspelt",
      "{\"id\":5}", "threw", (text) => placed(text, "db.query: ?1 is undefined, as a misspelt " +
        "name is; write null if empty is meant. The SQL: SELECT n FROM t WHERE id = ?1")],
    ["a query given a whole number that may be rounded: a limit", 54n, "misspelt",
      "{\"idd\":9007199254740994}", "limit", (text) => placed(text, "db.query: ?1 is " +
        "9007199254740994, a whole number past 9007199254740991 (Number.MAX_SAFE_INTEGER), " +
        "where JavaScript rounds: it may not be the one meant; give a bigint, made from text " +
        "or from other bigints. The SQL: SELECT n FROM t WHERE id = ?1")],
    ["an action named with undefined in its data: a failure", 50n, "names_undefined",
      "{\"at\":5}", "threw", (text) => placed(text, "action.note_sent: the data's at is undefined, " +
        "which JSON cannot carry; write null if empty is meant")],
    ["a call that lost the run's scope, swallowed: a failure, not none", 48n, "lost", "{}",
      "threw", (text) => text.startsWith("action.note_sent: the worker .lost is running, but " +
        "this call lost its run")],
    ["a failed assertion it caught: class assertion, naming the line, and no action", 52n,
      "asserts", "{\"amount\":0}", "assertion",
      (text) => placed(text, "assertion failed")],
    ["an action's data past its limit: class limit, the limit named", 53n, "too_much", "{}",
      "limit", (text) => text.includes("(worker_result_max)")],
  ];
  for (const [what, requestId, name, data, failureClass, textOk] of failures) {
    const { region, host } = regionWithHost();
    dispatch(region, 0, mine, requestId, name, data);
    await pump(host, () => !host.running && resultOf(region, 0, requestId) !== null);
    const result = resultOf(region, 0, requestId);
    const text = result === null ? "" : failureSaid(result.subarray(1));
    check(what, result !== null && result[0] === ResultFlag.failure &&
      result[1] === FailureClass[failureClass] && textOk(text),
      `${result?.[1]} ${text}`);
    regionEnd(region);
  }
  {
    const { region, host } = regionWithHost();
    dispatch(region, 0, mine, 51n, "misspelt_line", "{}");
    await pump(host, () => !host.running && answerOf(region, 0) !== null);
    check("a refused query's stack starts at the worker's line",
      String(seen.line).includes("worker_host_test.ts"), String(seen.line));
    regionEnd(region);
  }
  check("and none is printed: the server, which has it, says it in its log",
    !reported.some((line) => line.includes("failed (")), String(reported.at(-1)));
  regionEnd(region);
}

// --- A run that failed, of any class, costs its process nothing: the
// same process takes the next run, in the same slot or another, and is
// never spent (the adapters' contract, 2.7). Only a run the server
// stopped spends it (below).
{
  console.log("a process after a run that failed:");
  const { region, host } = regionWithHost();
  const ends: Array<[string, string, string, Class]> = [
    ["a throw", "boom", "{}", "threw"],
    ["an assertion", "asserts", "{\"amount\":0}", "assertion"],
    ["a limit", "too_much", "{}", "limit"],
    ["a CALL it could not read", "quiet", "[1]", "call_unreadable"],
  ];
  let requestId = 80n;
  for (const [what, name, data, failureClass] of ends) {
    dispatch(region, 0, mine, requestId, name, data);
    await pump(host, () => !host.running && resultOf(region, 0, requestId) !== null);
    const failure = resultOf(region, 0, requestId);
    check(`${what}: failed, class ${failureClass}`, failure !== null &&
      failure[0] === ResultFlag.failure && failure[1] === FailureClass[failureClass]);
    check(`${what}: not spent`, !host.spent);
    reclaim(region, 0);
    check(`${what}: not spent once the slot is reclaimed`, !host.spent);
    // The next run, in the other slot: the same process answers it.
    dispatch(region, 1, mine, requestId + 1n, "send_note", "{\"at\":9}");
    await pump(host, () => !host.running && resultOf(region, 1, requestId + 1n) !== null);
    const next = resultOf(region, 1, requestId + 1n);
    check(`${what}: the same process answers the next run`, next !== null &&
      next[0] === ResultFlag.success && next.readUInt16BE(1) === 3 && !host.spent,
      String(next?.toString("hex")));
    reclaim(region, 1);
    requestId += 2n;
  }
  regionEnd(region);
}

// --- The end of a run is told, once its slot is finished: the process
// looks for its next at once.
{
  const { region, host } = regionWithHost();
  const freed: boolean[] = [];
  host.freed = () => freed.push(!host.running && resultOf(region, 0, 45n) !== null);
  dispatch(region, 0, mine, 45n, "quiet", "{}");
  await pump(host, () => !host.running && resultOf(region, 0, 45n) !== null);
  check("a run that ended is told, once, its slot finished", JSON.stringify(freed) === "[true]",
    JSON.stringify(freed));
  regionEnd(region);
}

// --- A failure's text is cut to what a RESULT carries.
{
  const { region, host } = regionWithHost();
  workerFunctions.long = {
    fn: async () => { throw new Error("x".repeat(worker_result_max * 2)); },
    timeout_ms: 30_000, failed: "note_failed", operations: [],
  };
  dispatch(region, 0, mine, 46n, "long", "{}");
  await pump(host, () => !host.running && resultOf(region, 0, 46n) !== null);
  const cut = resultOf(region, 0, 46n);
  const read = cut === null ? null : failureRead(cut.subarray(1));
  check("a long failure is cut to what the record holds, and not its place",
    read !== null && read.text === "x".repeat(failure_text_max) &&
      /^packages\/ts\/test\/worker_host_test\.ts:\d+:\d+$/.test(read.place),
    String(cut?.length));
  regionEnd(region);
}

// --- A run's queries go over its slot, in turns: a QUERY under
// turn = g + k, the server's QUERY_RESULT under reply = g + k, a row or
// rows; a query the server could not run rejects.
{
  console.log("a run's queries:");
  const { region, host } = regionWithHost();
  const queries: string[] = [];
  const g = dispatch(region, 1, mine, 50n, "reads", "{}");
  const ended = await pump(host, () => !host.running && resultOf(region, 1, 50n) !== null,
    { region, slot: 1, queries });
  const result = resultOf(region, 1, 50n);
  check("the run ended, and named its action", ended && result !== null &&
    result[0] === ResultFlag.success && result.readUInt16BE(1) === 3,
    String(result && decoder.decode(result)));
  check("three QUERYs, in order", queries.join("|") ===
    "SELECT n FROM t WHERE id = ?1|SELECT n FROM t|SELECT n FROM t WHERE x", queries.join("|"));
  check("each on its own turn: the last g + 3", word(region, 1, HandoffRegion.turn) === g + 3n &&
    word(region, 1, HandoffRegion.reply) === g + 3n);
  check("query: the first row, with its parameter", JSON.stringify(seen.row) === "{\"n\":5}",
    JSON.stringify(seen.row));
  check("queryAll: every row", JSON.stringify(seen.rows) === "[{\"n\":1},{\"n\":2}]",
    JSON.stringify(seen.rows));
  check("a query the server could not run rejects, with the reason and the SQL",
    seen.refused === "db.query: no such column: x: SELECT n FROM t WHERE x",
    String(seen.refused));
  check("and, caught, it is printed once, with the line that asked", reported.at(-1)?.startsWith(
    "[worker] .reads went on after a query failed: db.query: no such column: x: " +
    "SELECT n FROM t WHERE x (at ") === true, String(reported.at(-1)));
  regionEnd(region);
}

// --- A query's answer with bytes after its rows: not read, and the run
// fails as a CALL not read does.
{
  const { region, host } = regionWithHost();
  dispatch(region, 1, mine, 58n, "longer_rows", "{}");
  await pump(host, () => !host.running && resultOf(region, 1, 58n) !== null,
    { region, slot: 1, queries: [] });
  const result = resultOf(region, 1, 58n);
  const text = result === null ? "" : failureSaid(result.subarray(1));
  check("a query's answer with bytes left after its rows cannot be read",
    result !== null && result[0] === ResultFlag.failure &&
      result[1] === FailureClass.call_unreadable &&
      text.includes("3 bytes are left after its rows") && seen.longer === undefined,
    `${result?.[1]} ${text} ${JSON.stringify(seen.longer)}`);
  regionEnd(region);
}

// --- A row's whole number a JS number does not hold exactly: the query
// is refused, class limit, and the worker is given nothing.
{
  const { region, host } = regionWithHost();
  dispatch(region, 1, mine, 55n, "huge_row", "{}");
  await pump(host, () => !host.running && resultOf(region, 1, 55n) !== null,
    { region, slot: 1, queries: [] });
  const result = resultOf(region, 1, 55n);
  const text = result === null ? "" : failureSaid(result.subarray(1));
  check("a whole number it would round fails the run, naming the query, column and value",
    result !== null && result[0] === ResultFlag.failure && result[1] === FailureClass.limit &&
      text.startsWith("db.query: a row of `SELECT n FROM huge` has 9007199254740993 in column " +
        '"n": a JavaScript number holds a whole number exactly only up to 9007199254740991 '),
    text);
  check("and nothing was read", seen.huge === undefined, String(seen.huge));
  regionEnd(region);
}

// --- A column the query did not return: the run fails, as it threw.
{
  const { region, host } = regionWithHost();
  dispatch(region, 1, mine, 52n, "misspelt_column", "{}");
  await pump(host, () => !host.running && resultOf(region, 1, 52n) !== null,
    { region, slot: 1, queries: [] });
  const result = resultOf(region, 1, 52n);
  const text = result === null ? "" : failureSaid(result.subarray(1));
  check("a column the query did not return fails the run, naming the query",
    result !== null && result[0] === ResultFlag.failure && result[1] === FailureClass.threw &&
      text.startsWith('a row of `SELECT n FROM t` has no column "nn"; it has n (at packages/'), text);
  regionEnd(region);
}

// --- Queries asked at once (`Promise.all`) are handed over one at a
// time, each once the one before has its answer: a run has one QUERY
// standing, in the order it asked them. One refused before it is sent
// takes no turn.
{
  console.log("queries asked at once:");
  const { region, host } = regionWithHost();
  const queries: string[] = [];
  workerFunctions.at_once = {
    fn: async (ctx: any, db: any) => {
      const refused = db.query("", [1]).then(
        () => "answered", (e: any) => e.message);
      seen.atOnce = await Promise.all([
        db.query("SELECT n FROM t WHERE id = ?1", [7]),
        db.queryAll("SELECT n FROM t WHERE id = ?1", [8]),
        refused,
        db.query("SELECT n FROM t WHERE id = ?1", [9]),
      ]);
      seen.oldForm = await db.query("SELECT n FROM t WHERE id = ?1", 7).then(
        () => "answered", (e: any) => String(e.stack));
      action.note_sent(ctx.id, {});
    },
    timeout_ms: 30_000, failed: "note_failed", operations: ["note_sent"],
  };
  // The server, checked at each of its turns: the k-th QUERY's id is
  // k - 1, and no QUERY is handed over before the last one's answer was
  // taken (the native code refuses it: the run would throw).
  const g = dispatch(region, 0, mine, 52n, "at_once", "{}");
  const ended = await pump(host, () => !host.running && resultOf(region, 0, 52n) !== null,
    { region, slot: 0, queries });
  const result = resultOf(region, 0, 52n);
  check("the run ended, and named its action", ended && result !== null &&
    result[0] === ResultFlag.success, String(result && decoder.decode(result)));
  check("three QUERYs handed over, in the order asked", queries.length === 3 &&
    queries.every((sql) => sql === "SELECT n FROM t WHERE id = ?1"), queries.join("|"));
  check("each on its own turn, the last g + 3", word(region, 0, HandoffRegion.turn) === g + 3n &&
    word(region, 0, HandoffRegion.reply) === g + 3n);
  const answers = seen.atOnce as unknown[];
  const oldForm = String(seen.oldForm);
  check("a value on its own is no list of parameters, and nothing is sent", oldForm.includes(
    "db.query(sql, parameters): its parameters are a number. The parameters are one list, ?1 its " +
    "first value: db.query(sql, [value]), or db.query(sql, []) with none"), oldForm);
  check("refused from the worker's own line",
    (oldForm.split("\n")[1] ?? "").includes("worker_host_test.ts"), oldForm);
  check("each answered with its own rows", JSON.stringify(answers?.[0]) === "{\"n\":7}" &&
    JSON.stringify(answers?.[1]) === "[{\"n\":8},{\"n\":9}]" &&
    JSON.stringify(answers?.[3]) === "{\"n\":9}", JSON.stringify(answers));
  check("the one refused before it was sent took no turn", typeof answers?.[2] === "string" &&
    String(answers?.[2]).startsWith("db.query:"), String(answers?.[2]));
  regionEnd(region);
}

// --- Queries the run did not wait for: the one handed over before its
// function returned is answered before the finish (the answer area is
// the server's until its reply), one queued behind it is refused, and
// nothing of the slot is looked at after `done`.
{
  const { region, host } = regionWithHost();
  const queries: string[] = [];
  workerFunctions.forgets = {
    fn: async (ctx: any, db: any) => {
      seen.forgotten = [
        db.queryAll("SELECT 1", []).then(() => "answered", (e: any) => e.message),
        db.queryAll("SELECT 2", []).then(() => "answered", (e: any) => e.message),
      ];
      action.note_sent(ctx.id, {});
    },
    timeout_ms: 30_000, failed: "note_failed", operations: ["note_sent"],
  };
  let after = 0;
  const g = dispatch(region, 1, mine, 53n, "forgets", "{}");
  // Count every look at the slot made after `done`.
  const slots = (host as any).slots;
  const reply = slots.reply;
  slots.reply = (call: any) => {
    if (word(region, 1, HandoffRegion.done) === g) after += 1;
    return reply(call);
  };
  await pump(host, () => word(region, 1, HandoffRegion.turn) === g + 1n);
  for (let i = 0; i < 50; i++) {
    host.poll();
    await new Promise((resolve) => setImmediate(resolve));
  }
  check("its function returned, its QUERY standing: not finished", host.running &&
    word(region, 1, HandoffRegion.done) === 0n);
  // The run is still the host's, and yet it may send nothing more. Asked
  // of the host itself: a worker's query waits in the run's queue until
  // the run is finished, and is refused by that as well.
  const late = await (host as any).queryNow((host as any).run, "SELECT 3", [], "query", null)
    .then(() => "answered", (e: any) => e.message);
  check("nor may it send another query", late ===
    "db.query: the worker .forgets has already ended", late);
  const ended = await pump(host, () => !host.running && answerOf(region, 1) !== null,
    { region, slot: 1, queries });
  const finished = resultOf(region, 1, 53n);
  reclaim(region, 1);
  for (let i = 0; i < 200; i++) await new Promise((resolve) => setImmediate(resolve));
  slots.reply = reply;
  check("finished once answered, after the one QUERY", ended &&
    word(region, 1, HandoffRegion.done) === g && queries.join("|") === "SELECT 1" &&
    finished !== null && finished[0] === ResultFlag.success, queries.join("|"));
  check("no look at the slot after done", after === 0, String(after));
  const [first, second] = await Promise.all(seen.forgotten as Promise<string>[]);
  check("the one handed over is answered", first === "answered", first);
  check("the one queued behind it is refused", second ===
    "db.queryAll: the worker .forgets has already ended", second);
  regionEnd(region);
}

// --- A run makes at most worker_queries_max queries; the next is
// refused here, before it is sent.
{
  const { region, host } = regionWithHost();
  const queries: string[] = [];
  dispatch(region, 0, mine, 51n, "many", "{}");
  await pump(host, () => !host.running && resultOf(region, 0, 51n) !== null,
    { region, slot: 0, queries });
  check(`${worker_queries_max} queries sent, and no more`, queries.length === worker_queries_max,
    String(queries.length));
  check("the one past them is refused", String(seen.past) ===
    `db.queryAll: a worker may make ${worker_queries_max} queries (worker_queries_max), and ` +
    "this one has",
    String(seen.past));
  regionEnd(region);
}

// --- A process is spent by the slot of the run it finished alone,
// whatever the server did with that slot by the time it is asked: not
// taken back yet, taken back, or given to the next run, this process's or
// another's. The question is always answered, and never throws. The host
// takes no run after one the server stopped, so the run it asks about
// stays the newest it took in the slot.
{
  console.log("the slot of the run that ended:");
  for (const [what, next, expected] of [
    ["not taken back yet", null, "false"],
    ["taken back", null, "true"],
    ["taken back and given to this process's next run", mine, "true"],
    ["taken back and given to another process's run", other, "true"],
  ] as const) {
    const { region, host } = regionWithHost();
    const spent = (): string => {
      try {
        return String(host.spent);
      } catch (e: any) {
        return `threw: ${e?.message}`;
      }
    };
    dispatch(region, 0, mine, 65n, "waits", "{}");
    await pump(host, () => host.running);
    stop(region, 0);
    host.poll();
    release();
    await pump(host, () => !host.running);
    if (expected === "true") reclaim(region, 0);
    if (next !== null) dispatch(region, 0, next, 66n, "quiet", "{}");
    const first = spent();
    check(`${what}: spent is ${expected}`, first === expected, first);
    const looked = host.poll();
    const again = spent();
    check(`${what}: another look takes nothing, and the answer stays`, !looked &&
      !host.running && again === expected &&
      (next === null || word(region, 0, HandoffRegion.done) !== region.assignments[0]), again);
    regionEnd(region);
  }
}

// --- The stop: the server stores cancel = g. The run's signal is
// aborted, its queries are refused, and once its function settles the
// slot is finished with nothing.
{
  console.log("a run the server stops:");
  const { region, host } = regionWithHost();
  dispatch(region, 0, mine, 60n, "waits", "{}");
  await pump(host, () => host.running);
  stop(region, 0);
  host.poll();
  release();
  const settled = await pump(host, () => !host.running);
  const ended = "the run of .waits has ended: its timeout passed, or it made too many queries";
  check("its signal is aborted, saying why", settled && seen.aborted === true &&
    seen.reason === ended, `${seen.aborted} ${seen.reason}`);
  check("a query after the stop is refused, and hands nothing over",
    seen.afterStop === `db.query: ${ended}` && word(region, 0, HandoffRegion.turn) === 0n,
    String(seen.afterStop));
  const answer = answerOf(region, 0);
  check("finished with nothing: zero bytes, done = g",
    answer !== null && answer.length === 0, String(answer?.length));
  check("and it is reported", reported.at(-1)?.startsWith(
    "[worker] .waits ended after the server stopped its run") === true, String(reported.at(-1)));
  check("not spent until the server takes the slot back", !host.spent);
  reclaim(region, 0);
  check("then spent", host.spent);
  dispatch(region, 1, mine, 62n, "quiet", "{}");
  check("and runs nothing more", !host.poll() && !host.running && answerOf(region, 1) === null);
  regionEnd(region);
}

// --- A run stopped while its QUERY waits: the wait ends on cancel, the
// query rejects, and the run finishes with nothing.
{
  const { region, host } = regionWithHost();
  workerFunctions.asks_once = {
    fn: async (_ctx: any, db: any) => {
      try {
        await db.query("SELECT n FROM t WHERE id = ?1", [1]);
      } catch (e: any) {
        seen.waited = e.message;
      }
    },
    timeout_ms: 30_000, failed: "note_failed", operations: [],
  };
  const g = dispatch(region, 0, mine, 63n, "asks_once", "{}");
  await pump(host, () => word(region, 0, HandoffRegion.turn) === g + 1n);
  stop(region, 0);
  await pump(host, () => !host.running && answerOf(region, 0) !== null);
  check("its QUERY's wait ends stopped", String(seen.waited).endsWith(
    "the run of .asks_once has ended: its timeout passed, or it made too many queries"),
    String(seen.waited));
  check("and the run finishes with nothing", answerOf(region, 0)?.length === 0);
  regionEnd(region);
}

// --- A run that fails after the stop: the server gets nothing of it, so
// the process prints it, before its last line.
{
  const { region, host } = regionWithHost();
  workerFunctions.fails_late = {
    fn: async (_ctx: any, db: any) => {
      await db.query("SELECT n FROM t WHERE id = ?1", [1]);
    },
    timeout_ms: 30_000, failed: "note_failed", operations: [],
  };
  const g = dispatch(region, 0, mine, 64n, "fails_late", "{}");
  await pump(host, () => word(region, 0, HandoffRegion.turn) === g + 1n);
  stop(region, 0);
  await pump(host, () => !host.running && answerOf(region, 0) !== null);
  check("a failure the server is not sent is printed, with its class",
    reported.at(-2)?.startsWith("[worker] .fails_late failed (threw): db.query: ") === true,
    String(reported.at(-2)));
  regionEnd(region);
}

// --- The native code refuses a QUERY_RESULT that is not the query's.
{
  const { region, host } = regionWithHost();
  workerFunctions.asks_broken = {
    fn: async (_ctx: any, db: any) => {
      try {
        await db.query("SELECT n FROM t", []);
      } catch (e: any) {
        seen.broken = e.message;
      }
    },
    timeout_ms: 30_000, failed: "note_failed", operations: [],
  };
  const g = dispatch(region, 0, mine, 64n, "asks_broken", "{}");
  await pump(host, () => word(region, 0, HandoffRegion.turn) === g + 1n);
  // Another query's id.
  const frame = Buffer.alloc(1 + 8 + 2 + 1);
  frame[0] = 0x13;
  frame.writeBigUInt64BE(64n, 1);
  frame.writeUInt16BE(7, 9);
  requestWrite(region, 0, frame);
  wordSet(region, 0, HandoffRegion.reply, g + 1n);
  await pump(host, () => !host.running && answerOf(region, 0) !== null);
  check("a QUERY_RESULT of another query rejects the query",
    seen.broken === "db.query: the server's answer is not this query's", String(seen.broken));
  regionEnd(region);
}

// --- A slot whose area cannot hold the largest RESULT is refused.
{
  let thrown = "";
  try {
    const slots = { slotCount: 1, frameMax: worker_result_max } as unknown as WorkerSlots;
    new WorkerHost(slots, { workerFunctions, OperationValues }, () => {});
  } catch (e: any) {
    thrown = String(e?.message ?? e);
  }
  check("a slot area smaller than the largest RESULT is refused",
    thrown.includes("a slot's area holds the largest RESULT"), thrown);
}

// --- Only the CALLs assigned to this process are run.
{
  console.log("which CALLs are this process's:");
  const { region, host } = regionWithHost();
  dispatch(region, 0, other, 70n, "quiet", "{}");
  host.poll();
  check("a CALL for another process is not run, nor finished",
    !host.running && word(region, 0, HandoffRegion.done) === 0n);
  // One cancelled before this process took it: finished with nothing as
  // it is taken, not run.
  const g = dispatch(region, 1, mine, 73n, "quiet", "{}");
  stop(region, 1);
  host.poll();
  check("a CALL cancelled before it is taken is finished with nothing, not run",
    !host.running && word(region, 1, HandoffRegion.done) === g && answerOf(region, 1)?.length === 0);
  regionEnd(region);
}

// --- One run at a time: a second CALL for this process while a run is
// on breaks the rule the server keeps, and the process ends.
{
  const { region, host } = regionWithHost();
  dispatch(region, 0, mine, 71n, "waits", "{}");
  await pump(host, () => host.running);
  dispatch(region, 1, mine, 72n, "quiet", "{}");
  let thrown = "";
  try {
    host.poll();
  } catch (e: any) {
    thrown = String(e?.message ?? e);
  }
  check("a second run while one is on throws", thrown.startsWith(
    "[worker] the server gave this process a second run (slot 1, request 72) while slot 0 " +
    "runs one"), thrown);
  // The server ends both runs: the first one is stopped.
  stop(region, 0);
  host.poll();
  release();
  await pump(host, () => !host.running);
  regionEnd(region);
}

// --- What a process is, the server says in FRAMEWORK_ROLE. The bin
// refuses to start without it, naming it, rather than run as a request
// process; ROLE, a name a developer's wrapper may use, is not read.
{
  console.log("the role, in the environment:");
  const bin = fileURLToPath(new URL("../src/bin/framework-sidecar.ts", import.meta.url));
  const start = (role: Record<string, string>) => {
    const env: Record<string, string | undefined> = { ...process.env, ...role };
    if (!("FRAMEWORK_ROLE" in role)) delete env.FRAMEWORK_ROLE;
    if (!("FRAMEWORK_PROCESS" in role)) delete env.FRAMEWORK_PROCESS;
    return spawnSync(process.execPath, ["--import", "tsx", bin, "framework-test", ""],
      { env, encoding: "utf8", timeout: 30_000 });
  };
  const unset = start({ ROLE: "worker" });
  check("unset: an error that names it, and the process exits", unset.status === 1 &&
    unset.stderr.includes("error: FRAMEWORK_ROLE is not set"), `${unset.status} ${unset.stderr}`);
  const wrong = start({ FRAMEWORK_ROLE: "workers" });
  check("a value that is no role: an error", wrong.status === 1 &&
    wrong.stderr.includes("error: FRAMEWORK_ROLE is \"workers\"; it is \"requests\" or \"worker\""),
    `${wrong.status} ${wrong.stderr}`);
  // The id the server started it with: a worker process is started
  // only so, and an id that is none is refused.
  const unsetId = start({ FRAMEWORK_ROLE: "worker" });
  check("a worker process with no FRAMEWORK_PROCESS: an error that names it", unsetId.status === 1 &&
    unsetId.stderr.includes("error: FRAMEWORK_PROCESS is not set"),
    `${unsetId.status} ${unsetId.stderr}`);
  for (const text of ["0", "01", "x1", "18446744073709551616", ""]) {
    const noId = start({ FRAMEWORK_ROLE: "requests", FRAMEWORK_PROCESS: text });
    check(`FRAMEWORK_PROCESS ${JSON.stringify(text)}: an error`, noId.status === 1 &&
      noId.stderr.includes(`error: FRAMEWORK_PROCESS is ${JSON.stringify(text)}`),
      `${noId.status} ${noId.stderr}`);
  }
}

// --- A run's files (pack.ts): the server gives the address, and the bytes
// go between this process and the store. A store that could not answer is
// asked again; one that refuses is not; no message holds the address.
{
  console.log("a run's files:");
  const filesRun = async (
    make: () => Promise<unknown>, answers: Stored[], stops = false,
  ): Promise<{ made: any; queries: string[]; asked: typeof storeAsked }> => {
    const { region, host } = regionWithHost();
    storeAnswers = answers;
    storeAsked.length = 0;
    seen.files = make;
    seen.made = undefined;
    const queries: string[] = [];
    dispatch(region, 0, mine, 80n, "files", "{}");
    const until = Date.now() + 20_000;
    while (answerOf(region, 0) === null && Date.now() < until) {
      serverAnswer(region, 0, queries);
      host.poll();
      if (stops && storeAsked.length > 0) stop(region, 0);
      await new Promise((resolve) => setTimeout(resolve, 1));
    }
    regionEnd(region);
    return { made: seen.made, queries, asked: [...storeAsked] };
  };
  const messageOf = (made: any): string => made instanceof Error ? made.message : String(made);
  const name = "/engine-pack/p";
  const bytes = encoder.encode("bytes");
  const jpeg = { type: "image/jpeg", public: true };

  let run = await filesRun(() => unpack(name, {}), [{ status: 200, body: "hello" }]);
  check("unpack: the bytes", run.made instanceof Uint8Array && decoder.decode(run.made) === "hello",
    messageOf(run.made));
  check("unpack: asks the server its one parameter, the name, with no SQL",
    run.queries.at(-1) === Buffer.concat([
      Buffer.from([WorkerQueryMode.unpack, 1, 0x03, 0, name.length]), Buffer.from(name),
    ]).toString("hex"), run.queries.at(-1));
  run = await filesRun(() => pack(bytes, jpeg), [{ status: 200 }]);
  check("pack: the name", run.made === "/engine-pack/the-name", messageOf(run.made));
  check("pack: the bytes, once, with what the address was signed for", run.asked.length === 1 &&
    run.asked[0].method === "PUT" && run.asked[0].body === "bytes" &&
    run.asked[0].headers["content-type"] === "image/jpeg" &&
    run.asked[0].headers["content-encoding"] === "identity" &&
    run.asked[0].headers["if-none-match"] === "*" &&
    run.asked[0].headers["content-length"] === "5", JSON.stringify(run.asked));
  check("pack: public is asked for as 1", run.queries.at(-1)!.endsWith("010100000000000000"),
    run.queries.at(-1));
  run = await filesRun(() => pack(bytes, { type: "image/jpeg", public: false }),
    [{ status: 200 }]);
  check("pack: private is asked for as 0", run.queries.at(-1)!.endsWith("010000000000000000"),
    run.queries.at(-1));

  // A buffer the worker writes over while the store is asked again.
  const reused = encoder.encode("first");
  run = await filesRun(() => {
    const packed = pack(reused, jpeg);
    reused.fill(0x78);
    return packed;
  }, ["hang up", { status: 503 }, { status: 412 }]);
  check("pack: asked again after no answer and a 503; there already is there",
    run.made === "/engine-pack/the-name" && run.asked.length === 3, messageOf(run.made));
  check("pack: the same bytes each time", run.asked.every((one) => one.body === "first"));
  run = await filesRun(() => unpack(name, {}),
    [{ status: 200, body: "hell" }, { status: 200, body: "hello" }]);
  check("unpack: a part is not the file", run.made instanceof Uint8Array &&
    decoder.decode(run.made) === "hello" && run.asked.length === 2, messageOf(run.made));

  const refusals: Array<[string, () => Promise<unknown>, Stored[], number, RegExp]> = [
    ["unpack: no such file", () => unpack(name, {}), [{ status: 404 }], 1, /has no such file/],
    ["unpack: a redirect is not followed", () => unpack(name, {}),
      [{ status: 302 }, { status: 302 }, { status: 302 }], 3, /did not answer|answered 302/],
    ["pack: refused is refused", () => pack(bytes, jpeg), [{ status: 403 }], 1, /answered 403/],
    ["pack: down is down", () => pack(bytes, jpeg), [], 3, /did not answer.*asked 3 times/],
    ["pack: text is no bytes", () => pack("text" as any, jpeg), [], 0, /bytes is a string/],
    ["pack: options left out", () => (pack as any)(bytes), [], 0, /last argument is left out/],
    ["pack: a type is given", () => pack(bytes, {} as any), [], 0, /type is undefined/],
    ["pack: who may see it is said", () => pack(bytes, { type: "a" } as any), [], 0,
      /not said who may see the file\. Write public: false, .* or public: true, /],
    ["pack: public is a boolean", () => pack(bytes, { type: "a", public: "no" } as any), [], 0,
      /not said who may see the file: public is a string/],
    ["pack: no other option", () => pack(bytes, { type: "a", private: true } as any), [], 0,
      /options has "private"/],
    ["unpack: options left out", () => (unpack as any)(name), [], 0, /last argument is left out/],
    ["unpack: no options", () => unpack(name, { type: "a" } as any), [], 0, /options has "type"/],
    ["unpack: a name", () => unpack(null as any, {}), [], 0, /name is null/],
  ];
  for (const [what, make, answers, asked, words] of refusals) {
    run = await filesRun(make, answers);
    check(what, run.made instanceof Error && words.test(run.made.message) &&
      run.asked.length === asked && !/secret|signature/.test(run.made.message),
      `${run.asked.length} ${messageOf(run.made)}`);
  }
  storeRefuses = true;
  run = await filesRun(() => pack(bytes, jpeg), []);
  storeRefuses = false;
  check("pack: the server's refusal, and the store is not asked",
    messageOf(run.made) === "pack: no such column: x" && run.asked.length === 0,
    messageOf(run.made));

  run = await filesRun(() => pack(bytes, jpeg), ["hang up", "hang up", "hang up"], true);
  check("a run the server stops asks no more, and says why", run.asked.length === 1 &&
    /the run of \.files has ended/.test(messageOf(run.made)), messageOf(run.made));
  // The name a run packed is a field of its action's data (action.ts).
  run = await filesRun(async () => {
    action.note_sent("0102030405060708090a0b0c0d0e0f10", { photos: [await pack(bytes, jpeg)] });
  }, [{ status: 200 }]);
  check("a packed name in a list of the action's data: refused at the call",
    /a packed file is a field of the data/.test(messageOf(run.made)), messageOf(run.made));
  const outside = await pack(bytes, jpeg).catch((e) => e);
  check("outside a worker: refused", /only a \[worker\] can call it/.test(messageOf(outside)),
    messageOf(outside));
}

// --- The process's loop waits exactly as long as the core says: each look
// schedules the next at once when the core's wait is 0, and after the
// core's number of milliseconds when it is not. A run's end does not wait
// for the next look: it makes it. The timers are recorders here, and the
// test makes each look by hand: what is compared is what the loop asked
// for, not how long it took.
{
  const { region } = regionWithHost();
  // The loop opens the worker region by the server's name for it, and is
  // the process `other` there: `mine` is the host above's.
  const path = `/dev/shm/${region.name}`;
  linkSync(path, `${path}-workers`);
  const holds = { fn: held, timeout_ms: 30_000, failed: "note_failed", operations: [] };
  const registry = { workerFunctions: { holds }, OperationValues } as any;

  // What the core said, as the loop asked it; `says` stands in for it.
  const addon = shmAddon();
  const coreWaitMs = addon.waitMs;
  let says: number | null = null;
  let said: number[] = [];
  let opened: unknown = null;
  const { setImmediate, setTimeout, clearTimeout } = globalThis;
  let scheduled: Array<{ look: () => void; how: string }> = [];
  const how = () => scheduled.map((one) => one.how).join(" and ") || "nothing";
  const wrong: string[] = [];
  /** The next look, and the wait the core said in it (-1: not asked once). */
  const step = (): number => {
    said = [];
    scheduled.shift()?.look();
    const wait = said.length === 1 ? said[0] : -1;
    const told = wait === 0 ? "setImmediate" : `setTimeout ${wait}`;
    if (how() !== told) wrong.push(`the core said ${wait}, the loop scheduled ${how()}`);
    return wait;
  };
  /** Let what was promised settle: a real turn of the event loop. */
  const settle = () => new Promise<void>((resolve) => { setImmediate(resolve); });
  const isDone = () => word(region, 0, HandoffRegion.done) === region.assignments[0];
  try {
    addon.waitMs = (handle: unknown) => {
      opened = handle;
      said.push(says ?? coreWaitMs(handle));
      return said.at(-1);
    };
    Object.assign(globalThis, {
      setImmediate: (look: () => void) => { scheduled.push({ look, how: "setImmediate" }); },
      setTimeout: (look: () => void, ms: number) => {
        const timer = { look, how: `setTimeout ${ms}` };
        scheduled.push(timer);
        return timer;
      },
      clearTimeout: (timer: unknown) => {
        scheduled = scheduled.filter((one) => one !== timer);
      },
    });
    createWorkerHost(region.name, "", registry, 0n, other);
    check("the loop's first look is scheduled at once", how() === "setImmediate", how());

    // On a busy machine the look may come ten milliseconds after the run's
    // end: one of a few tries does not.
    let after = -1;
    for (let i = 0; i < 20 && after !== 0; i++) {
      dispatch(region, 0, other, 60n + BigInt(i), "holds", "{}");
      const on = [step(), step()];
      if (i === 0) check("a run on: the core says 1 ms", on.join() === "1,1", on.join());
      release();
      await settle();
      if (i === 0) {
        check("a run's end: the look that waited is made at once, and no other",
          isDone() && how() === "setImmediate", how());
      }
      after = step();
    }
    check("just after a run: the core says no wait", after === 0, String(after));
    // Past the ten milliseconds, with no turn of the event loop.
    Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, 12);
    const idle = [step(), step()];
    check("idle, the core says to wait", idle.every((wait) => wait > 0), idle.join());

    // The core's 5 ms comes after a second without a run: said for it here.
    says = 5;
    check("idle for long: the core's 5 ms", step() === 5, how());
    // No wait with a run on, which the core never says: no timer to end.
    says = 0;
    dispatch(region, 0, other, 90n, "holds", "{}");
    step();
    release();
    await settle();
    check("a run's end with a look on its way: no second one",
      isDone() && how() === "setImmediate", how());
  } finally {
    Object.assign(globalThis, { setImmediate, setTimeout, clearTimeout });
    addon.waitMs = coreWaitMs;
  }
  check("after every look the loop scheduled one more, as the core said",
    wrong.length === 0, wrong.join("; "));
  if (opened !== null) addon.closeRegion(opened);
  unlinkSync(`${path}-workers`);
  regionEnd(region);
}

if (failed > 0) {
  console.error(`worker_host_test: ${failed} failed`);
  process.exit(1);
}
console.log("worker_host_test: all passed");
process.exit(0);
