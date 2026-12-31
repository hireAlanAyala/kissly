// worker_slot.ts: a worker process holds its slots under rule H, the
// hand-off, through the native code (native/shm.c, over the core that keeps
// the rule, src/sidecar_core.zig):
// it takes a CALL assigned to it and no other, hands the turn over with
// each QUERY and takes it back with the server's reply, sees a stop,
// and finishes with `done`, last.
//
// The test plays the server: it makes a region in /dev/shm as the server
// makes the worker region (worker_dispatch.zig) and stores its words as
// the server does. What the server does with them (publish, read on
// done, the turns, the stop) is tested in Zig; this is the process's
// half, the one TypeScript has, and it is the core's.
//
// A process holds only so many regions at once, so each is closed by hand
// as its test ends (`regionEnd`): when Node collects one is not for a test
// to count on.
//
// Run: npx tsx packages/ts/test/worker_slot_test.ts (Linux: /dev/shm)

import { spawnSync } from "node:child_process";
import { unlinkSync, writeFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { workerSlotsOpen, type WorkerCall, type WorkerSlots } from "../src/worker_slot.ts";
import {
  processWordsDiffer, serverApply, transportCases, transportRegion, transportRegionEnd,
} from "./transport_vectors.ts";
import { crcFrame } from "../src/shm_layout.ts";
import { nativeAbout, shmAddon } from "../src/shm_client.ts";
import {
  buildCallFrame, frame_max, HandoffRegion, worker_processes_max, worker_queries_max,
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

const frameMax = frame_max;
const slotSize = HandoffRegion.blockSize + frameMax * 2;
const decoder = new TextDecoder();
const mine = 0x1111_2222_3333_4444n;
const other = 0x5555_6666_7777_8888n;

/** `slots`: what the test opened on the region, one for each process. */
interface Region { name: string; buf: Buffer; next: bigint; slots: WorkerSlots[] }
let made = 0;

function regionMake(slotCount = 2): Region {
  const name = `framework-worker-slot-test-${process.pid}-${made}`;
  const bytes = Buffer.alloc(HandoffRegion.regionHeaderSize + slotCount * slotSize);
  bytes.writeUInt16LE(slotCount, 0);
  bytes.writeUInt32LE(frameMax, 4);
  writeFileSync(`/dev/shm/${name}`, bytes);
  made += 1;
  const buf = shmAddon().mmapShm(`/${name}`, bytes.length);
  return { name, buf, next: HandoffRegion.assignmentFirst, slots: [] };
}

function slotsOpen(region: Region, processId: bigint): WorkerSlots {
  const slots = workerSlotsOpen(region.name, processId);
  region.slots.push(slots);
  return slots;
}

/** The test is done with the region: every process's slots closed. */
function regionEnd(region: Region): void {
  for (const slots of region.slots) slots.close();
  unlinkSync(`/dev/shm/${region.name}`);
}

const headerOf = (slot: number) => HandoffRegion.regionHeaderSize + slot * slotSize;
const word = (region: Region, slot: number, offset: number) =>
  region.buf.readBigUInt64LE(headerOf(slot) + offset);
const wordSet = (region: Region, slot: number, offset: number, value: bigint) =>
  region.buf.writeBigUInt64LE(value, headerOf(slot) + offset);
const responseLen = (region: Region, slot: number) =>
  region.buf.readUInt32LE(headerOf(slot) + HandoffRegion.responseLen);

function requestWrite(region: Region, slot: number, frame: Uint8Array): void {
  const header = headerOf(slot);
  region.buf.set(frame, header + HandoffRegion.requestAreaOffset);
  region.buf.writeUInt32LE(frame.length, header + HandoffRegion.requestLen);
  region.buf.writeUInt32LE(crcFrame(frame.length, frame), header + HandoffRegion.requestCrc);
}

/** The server's publish: the CALL, its length and CRC, owner, then
 *  assignment = g. Its number. */
function publish(region: Region, slot: number, owner: bigint, requestId: bigint, name: string): bigint {
  const frame = new Uint8Array(256);
  const length = buildCallFrame(frame, requestId, name, new Uint8Array([1, 2, 3, 4]));
  requestWrite(region, slot, frame.subarray(0, length));
  wordSet(region, slot, HandoffRegion.owner, owner);
  const g = region.next;
  region.next += HandoffRegion.assignmentStep;
  wordSet(region, slot, HandoffRegion.assignment, g);
  return g;
}

/** What `f` threw, or "" if it returned. */
function thrownBy(f: () => unknown): string {
  try {
    f();
  } catch (e: any) {
    return String(e?.message);
  }
  return "";
}

/** What a QUERY is refused with while one stands. */
const stands = "query: a QUERY is not this run's to hand over: the last handed over has its " +
  "reply not taken; one stands at a time, each after the reply to the one before is taken";
/** What `call` is refused with for a run that finished, or was never this
 *  process's. */
const notHeld = (call: string) => `${call}: the CALL of this ticket is not held: it was ` +
  "finished, or was never this process's";

// The query ran (outcome 0), and `rows` stand for its row set: the
// slots look at no more than the header.
function queryResult(requestId: bigint, queryId: number, rows: number[]): Buffer {
  const frame = Buffer.alloc(12 + rows.length);
  frame[0] = 0x13;
  frame.writeBigUInt64BE(requestId, 1);
  frame.writeUInt16BE(queryId, 9);
  Buffer.from(rows).copy(frame, 12);
  return frame;
}

// --- A CALL assigned to this process is taken, once, as a copy.
{
  console.log("the take:");
  const region = regionMake();
  const slots = slotsOpen(region, mine);
  check("the region's slots and area", slots.slotCount === 2 && slots.frameMax === frameMax);
  check("an empty slot gives nothing", slots.take() === null);
  publish(region, 1, mine, 77n, "charge_payment");
  const call = slots.take();
  check("a slot assigned to this process gives its CALL", call !== null && call.slot === 1 &&
    call.requestId === 77n && call.ticket.length === 2 && call.ticket[1] === 77n);
  check("its name and args, copies", call !== null &&
    decoder.decode(call.name) === "charge_payment" &&
    Buffer.from(call.args).equals(Buffer.from([1, 2, 3, 4])));
  check("taken once", slots.take() === null);
  check("nothing stored by the take", word(region, 1, HandoffRegion.done) === 0n);
  check("the slot held: not collected", call !== null && !slots.collected(call));
  // The copy is the process's: the server's bytes may change under it
  // (they do not, under the rule; a test may).
  region.buf.fill(0xAA, headerOf(1) + HandoffRegion.requestAreaOffset,
    headerOf(1) + HandoffRegion.requestAreaOffset + 32);
  check("the copy stays as taken", call !== null && decoder.decode(call.name) === "charge_payment");
  regionEnd(region);
}

// --- One run, one process: of two that look at a slot, the owner alone
// takes it.
{
  const region = regionMake();
  const a = slotsOpen(region, mine);
  const b = slotsOpen(region, other);
  publish(region, 0, other, 5n, "w");
  check("not this process's: not taken, not finished", a.take() === null &&
    word(region, 0, HandoffRegion.done) === 0n);
  check("the process it names takes it", b.take()?.requestId === 5n);
  regionEnd(region);
}

// --- Finished as taken, with nothing: a CALL that was cancelled, or that
// is not whole.
{
  console.log("finished at the take:");
  const region = regionMake();
  const slots = slotsOpen(region, mine);
  const g0 = publish(region, 0, mine, 10n, "w");
  wordSet(region, 0, HandoffRegion.cancel, g0);
  check("cancelled before it was taken: not given, finished with nothing",
    slots.take() === null && word(region, 0, HandoffRegion.done) === g0 &&
    responseLen(region, 0) === 0);
  wordSet(region, 0, HandoffRegion.assignment, 0n);
  for (const [what, spoil] of [
    ["a CRC that does not match", (r: Region) =>
      r.buf.writeUInt32LE(0xdeadbeef, headerOf(0) + HandoffRegion.requestCrc)],
    ["a length past the area", (r: Region) =>
      r.buf.writeUInt32LE(frameMax + 1, headerOf(0) + HandoffRegion.requestLen)],
    ["not a CALL", (r: Region) => requestWrite(r, 0, queryResult(11n, 0, []))],
  ] as Array<[string, (r: Region) => void]>) {
    wordSet(region, 0, HandoffRegion.assignment, 0n);
    publish(region, 0, mine, 11n, "w");
    wordSet(region, 0, HandoffRegion.assignment, 0n);
    spoil(region);
    const g = region.next;
    region.next += HandoffRegion.assignmentStep;
    wordSet(region, 0, HandoffRegion.assignment, g);
    check(`${what}: not given, finished with nothing`, slots.take() === null &&
      word(region, 0, HandoffRegion.done) === g && responseLen(region, 0) === 0);
  }
  regionEnd(region);
}

// --- A run's turns: the QUERY hands over, the reply hands back.
{
  console.log("a run's queries:");
  const region = regionMake();
  const slots = slotsOpen(region, mine);
  const g = publish(region, 0, mine, 20n, "w");
  const call = slots.take() as WorkerCall;
  const query = Buffer.from([0x12, 0, 0, 0, 0, 0, 0, 0, 20, 0, 0, 0, 1, 0x41, 0, 0]);
  const unanswered = "reply: no QUERY of this run stands unanswered";
  check("no reply looked for before a QUERY stands",
    thrownBy(() => slots.reply(call)) === unanswered);
  check("the first QUERY stands", slots.query(call, query));
  check("turn = g + 1", word(region, 0, HandoffRegion.turn) === g + 1n);
  const at = headerOf(0) + HandoffRegion.requestAreaOffset + frameMax;
  check("in the answer area, with its length and CRC", responseLen(region, 0) === query.length &&
    region.buf.subarray(at, at + query.length).equals(query) &&
    region.buf.readUInt32LE(headerOf(0) + HandoffRegion.responseCrc) ===
      crcFrame(query.length, query));
  check("still waiting", slots.reply(call).kind === "waiting");
  // The server's turn: its QUERY_RESULT, then reply = g + 1.
  requestWrite(region, 0, queryResult(20n, 0, [9, 8]));
  wordSet(region, 0, HandoffRegion.reply, g + 1n);
  const reply = slots.reply(call);
  check("the answer: a copy of the QUERY_RESULT", reply.kind === "answer" &&
    Buffer.from(reply.frame).equals(queryResult(20n, 0, [9, 8])));
  check("an answer is taken once",
    thrownBy(() => slots.reply(call)) === unanswered);
  // The second, of query id 1: its own exchange, g + 2.
  query.writeUInt16BE(1, 9);
  check("the second QUERY stands at g + 2", slots.query(call, query) &&
    word(region, 0, HandoffRegion.turn) === g + 2n);
  check("a reply of the first is not the second's", slots.reply(call).kind === "waiting");
  // The stop, with an answer standing: cancel is looked at first.
  requestWrite(region, 0, queryResult(20n, 1, []));
  wordSet(region, 0, HandoffRegion.reply, g + 2n);
  check("not cancelled", !slots.cancelled(call));
  wordSet(region, 0, HandoffRegion.cancel, g);
  check("cancelled", slots.cancelled(call));
  check("a stop and an answer both standing: stopped", slots.reply(call).kind === "stopped");
  const turn = word(region, 0, HandoffRegion.turn);
  check("no QUERY after one whose answer was not taken, nothing stored",
    thrownBy(() => slots.query(call, query)) === stands &&
    word(region, 0, HandoffRegion.turn) === turn);
  slots.finishNothing(call);
  check("finished with nothing: done = g, no bytes", word(region, 0, HandoffRegion.done) === g &&
    responseLen(region, 0) === 0);
  check("not collected until the server takes it back", !slots.collected(call));
  wordSet(region, 0, HandoffRegion.assignment, 0n);
  check("then it is", slots.collected(call));
  regionEnd(region);
}

// --- An answer is the run's own bytes: not the memory that the next
// answer's frame, or the next CALL's, is copied into.
{
  const region = regionMake();
  const slots = slotsOpen(region, mine);
  const g = publish(region, 0, mine, 22n, "w");
  const call = slots.take() as WorkerCall;
  const query = Buffer.from([0x12, 0, 0, 0, 0, 0, 0, 0, 22, 0, 0, 0, 1, 0x41, 0, 0]);
  const answerTo = (k: number, frame: Buffer): Uint8Array => {
    query.writeUInt16BE(k - 1, 9);
    slots.query(call, query);
    requestWrite(region, 0, frame);
    wordSet(region, 0, HandoffRegion.reply, g + BigInt(k));
    const reply = slots.reply(call);
    return reply.kind === "answer" ? reply.frame : new Uint8Array(0);
  };
  const frame1 = queryResult(22n, 0, [1, 1, 1, 1, 1, 1, 1, 1]);
  const frame2 = queryResult(22n, 1, [2, 2, 2, 2, 2, 2, 2, 2]);
  const kept1 = answerTo(1, frame1);
  check("the first answer is given", frame1.equals(kept1));
  const kept2 = answerTo(2, frame2);
  check("the second answer is given", frame2.equals(kept2));
  check("the first, kept, is unchanged by the second", frame1.equals(kept1),
    Buffer.from(kept1).toString("hex"));
  publish(region, 1, mine, 23n, "another_worker");
  const callNext = slots.take();
  check("another run's CALL is taken", callNext?.requestId === 23n);
  check("both answers, kept, are unchanged by that CALL",
    frame1.equals(kept1) && frame2.equals(kept2), Buffer.from(kept2).toString("hex"));
  slots.finishNothing(call);
  if (callNext !== null) slots.finishNothing(callNext);
  regionEnd(region);
}

// --- A stop with no QUERY standing: the next is refused, nothing stored.
{
  const region = regionMake();
  const slots = slotsOpen(region, mine);
  const g = publish(region, 0, mine, 25n, "w");
  const call = slots.take() as WorkerCall;
  const query = Buffer.from([0x12, 0, 0, 0, 0, 0, 0, 0, 25, 0, 0, 0, 1, 0x41, 0, 0]);
  check("a stop, and no QUERY stands: the first refused, nothing stored", (() => {
    wordSet(region, 0, HandoffRegion.cancel, g);
    return !slots.query(call, query) && word(region, 0, HandoffRegion.turn) === 0n;
  })());
  slots.finishNothing(call);
  regionEnd(region);
}

// --- A QUERY_RESULT that is not the query's: broken, and the turn the
// process's again. Each in a run of its own: an answer is taken once.
{
  const region = regionMake();
  const slots = slotsOpen(region, mine);
  const query = Buffer.from([0x12, 0, 0, 0, 0, 0, 0, 0, 20, 0, 0, 0, 1, 0x41, 0, 0]);
  let requestId = 60n;
  for (const [what, frame, spoil] of [
    ["another query's id", queryResult(20n, 7, []), () => {}],
    ["another request's id", queryResult(21n, 0, []), () => {}],
    ["another tag", Buffer.from([0x11, 0, 0, 0, 0, 0, 0, 0, 20, 0, 0, 0]), () => {}],
    ["no outcome (protocol 27)", queryResult(20n, 0, []).subarray(0, 11), () => {}],
    ["a CRC that does not match", queryResult(20n, 0, []), () =>
      region.buf.writeUInt32LE(0, headerOf(0) + HandoffRegion.requestCrc)],
  ] as Array<[string, Buffer, () => void]>) {
    wordSet(region, 0, HandoffRegion.assignment, 0n);
    requestId += 1n;
    const g = publish(region, 0, mine, requestId, "w");
    const call = slots.take() as WorkerCall;
    query.writeBigUInt64BE(call.requestId, 1);
    slots.query(call, query);
    frame.writeBigUInt64BE(what === "another request's id" ? call.requestId + 1n : call.requestId,
      1);
    requestWrite(region, 0, frame);
    spoil();
    wordSet(region, 0, HandoffRegion.reply, g + 1n);
    check(`${what}: broken`, slots.reply(call).kind === "broken");
    check(`${what}: the turn the process's again`, slots.query(call, query) &&
      word(region, 0, HandoffRegion.turn) === g + 2n);
    wordSet(region, 0, HandoffRegion.cancel, g);
    slots.finishNothing(call);
  }
  regionEnd(region);
}

// --- One QUERY stands at a time: another is refused, and nothing is
// stored (rule H: the answer area is the server's from `turn = g + k` to
// `reply = g + k`).
{
  console.log("a QUERY out of turn:");
  const region = regionMake();
  const slots = slotsOpen(region, mine);
  const g = publish(region, 0, mine, 40n, "w");
  const call = slots.take() as WorkerCall;
  const query = Buffer.from([0x12, 0, 0, 0, 0, 0, 0, 0, 40, 0, 0, 0, 1, 0x41, 0, 0]);
  const other = Buffer.from([0x12, 0, 0, 0, 0, 0, 0, 0, 40, 0, 1, 0, 1, 0x42, 0, 0]);
  const at = headerOf(0) + HandoffRegion.requestAreaOffset + frameMax;
  const unchanged = (turn: bigint, bytes: Buffer) => word(region, 0, HandoffRegion.turn) === turn &&
    region.buf.subarray(at, at + bytes.length).equals(bytes);
  check("the first stands", slots.query(call, query));
  check("the second while the first stands: refused, nothing stored",
    thrownBy(() => slots.query(call, other)) === stands && unchanged(g + 1n, query));
  // Answered by the server, and the answer not yet taken: still the
  // first's turn.
  requestWrite(region, 0, queryResult(40n, 0, []));
  wordSet(region, 0, HandoffRegion.reply, g + 1n);
  check("the second, the first answered and its answer not taken: refused",
    thrownBy(() => slots.query(call, other)) === stands && unchanged(g + 1n, query));
  check("the first's answer taken", slots.reply(call).kind === "answer");
  check("the second, next: stands", slots.query(call, other) && unchanged(g + 2n, other));
  // The answer area is the server's until the reply: no RESULT, and no
  // finish with nothing, while a QUERY stands and the run goes on.
  const result = Buffer.from([0x11, 0, 0, 0, 0, 0, 0, 0, 40, 0, 0, 0]);
  const another = Buffer.from([0x11, 0, 0, 0, 0, 0, 0, 0, 41, 0, 0, 0]);
  const finishes: Array<[string, () => void]> = [
    ["a finish", () => slots.finish(call, result)],
    ["a finish with nothing", () => slots.finishNothing(call)],
    ["a finish with another request's RESULT", () => slots.finish(call, another)],
    ["a finish with too long a RESULT", () => slots.finish(call, new Uint8Array(frameMax + 1))],
  ];
  for (const [what, finish] of finishes) {
    const thrown = thrownBy(finish);
    check(`${what} while a QUERY stands: refused, nothing stored`, thrown === "finish: a QUERY " +
      "of this run stands unanswered: the answer area is the server's until its reply, and " +
      "nothing was stored" && unchanged(g + 2n, other) &&
      word(region, 0, HandoffRegion.done) === 0n, thrown);
  }
  requestWrite(region, 0, queryResult(40n, 1, [3]));
  wordSet(region, 0, HandoffRegion.reply, g + 2n);
  check("and the run goes on: it takes its answer", slots.reply(call).kind === "answer");
  other.writeUInt16BE(2, 9);
  check("and hands over the third", slots.query(call, other) && unchanged(g + 3n, other));
  // Once stopped, the server reads only `done`: the finish goes.
  wordSet(region, 0, HandoffRegion.cancel, g);
  slots.finishNothing(call);
  check("stopped, a QUERY standing: finished with nothing",
    word(region, 0, HandoffRegion.done) === g && responseLen(region, 0) === 0);
  regionEnd(region);
}

// --- The most QUERYs of a run (`exchanges_max`, shm_layout.zig): one more
// than the server answers, so that it sees the run that asks too many. The
// next is refused, and nothing is stored. Nor is one that is no QUERY.
{
  const region = regionMake();
  const slots = slotsOpen(region, mine);
  const g = publish(region, 0, mine, 41n, "w");
  const call = slots.take() as WorkerCall;
  const query = Buffer.from([0x12, 0, 0, 0, 0, 0, 0, 0, 41, 0, 0, 0, 1, 0x41, 0, 0]);
  for (const [what, bytes, words] of [
    ["one past the area", new Uint8Array(frameMax + 1),
      "query: a QUERY of 1 byte to the slot's area"],
    ["no bytes", new Uint8Array(0), "query: a QUERY of 1 byte to the slot's area"],
    ["text", "SELECT 1", "query: the QUERY is a Uint8Array"],
  ] as Array<[string, any, string]>) {
    const thrown = thrownBy(() => slots.query(call, bytes));
    check(`a QUERY of ${what}: refused, nothing stored`, thrown === words &&
      word(region, 0, HandoffRegion.turn) === 0n && responseLen(region, 0) === 0, thrown);
  }
  let answered = 0;
  for (let k = 1; k <= worker_queries_max + 1; k++) {
    query.writeUInt16BE(k - 1, 9);
    if (!slots.query(call, query)) break;
    requestWrite(region, 0, queryResult(41n, k - 1, []));
    wordSet(region, 0, HandoffRegion.reply, g + BigInt(k));
    if (slots.reply(call).kind === "answer") answered += 1;
  }
  const last = BigInt(worker_queries_max + 1);
  check("the most a run may ask: each stood, and was answered", BigInt(answered) === last &&
    word(region, 0, HandoffRegion.turn) === g + last, String(answered));
  const thrown = thrownBy(() => slots.query(call, query));
  check("the next: refused, nothing stored", thrown === "query: a QUERY is not this run's to " +
    "hand over: it has handed over the most a run may" &&
    word(region, 0, HandoffRegion.turn) === g + last, thrown);
  slots.finishNothing(call);
  regionEnd(region);
}

// --- After `done`, the run reaches nothing of its slot: each call
// throws, and nothing is stored or loaded but by `collected`.
{
  console.log("after the finish:");
  const region = regionMake();
  const slots = slotsOpen(region, mine);
  const g = publish(region, 0, mine, 50n, "w");
  const call = slots.take() as WorkerCall;
  const query = Buffer.from([0x12, 0, 0, 0, 0, 0, 0, 0, 50, 0, 0, 0, 1, 0x41, 0, 0]);
  check("a QUERY stands", slots.query(call, query));
  requestWrite(region, 0, queryResult(50n, 0, [7]));
  wordSet(region, 0, HandoffRegion.reply, g + 1n);
  check("its answer taken", slots.reply(call).kind === "answer");
  const result = Buffer.from([0x11, 0, 0, 0, 0, 0, 0, 0, 50, 0, 0, 0]);
  slots.finish(call, result);
  check("done = g", word(region, 0, HandoffRegion.done) === g);
  const after = (): string => [
    word(region, 0, HandoffRegion.turn), word(region, 0, HandoffRegion.done), responseLen(region, 0),
  ].join(",");
  const before = after();
  const refused = (what: string, name: string, f: () => unknown) =>
    check(`${what} after done: refused, nothing stored`,
      thrownBy(f) === notHeld(name) && after() === before);
  refused("a reply", "reply", () => slots.reply(call));
  refused("the next QUERY", "query", () => slots.query(call, query));
  refused("a look at cancel", "stopped", () => slots.cancelled(call));
  refused("a second finish", "finish", () => slots.finish(call, Buffer.from([0x11, 0xff])));
  refused("a finish with nothing", "finish", () => slots.finishNothing(call));
  check("the RESULT stays as finished", region.buf.subarray(
    headerOf(0) + HandoffRegion.requestAreaOffset + frameMax,
    headerOf(0) + HandoffRegion.requestAreaOffset + frameMax + result.length).equals(result));
  check("not collected, as the server has not taken it back", !slots.collected(call));
  // Reclaimed, and given to another process: the old call still reaches
  // nothing, though the request area holds a frame.
  wordSet(region, 0, HandoffRegion.assignment, 0n);
  const g2 = publish(region, 0, other, 51n, "w");
  requestWrite(region, 0, queryResult(50n, 0, [7]));
  wordSet(region, 0, HandoffRegion.reply, g + 1n);
  refused("a reply, the slot another's", "reply", () => slots.reply(call));
  check("the slot another's: collected", slots.collected(call) &&
    word(region, 0, HandoffRegion.assignment) === g2);
  regionEnd(region);
}

// --- A run given up on, which goes on (docs/plans/sidecar-core.md, step
// 2): stopped while its function runs, and finished with nothing by its
// host. The slot is then the same process's next run. Whatever the old
// run's function still calls is refused and stores nothing, and what it
// was given is its own: the next run's QUERY and RESULT are, as the
// server reads them, that run's to the byte.
{
  console.log("a run given up on, which goes on:");
  const region = regionMake();
  const slots = slotsOpen(region, mine);
  const gA = publish(region, 0, mine, 70n, "w");
  const callA = slots.take() as WorkerCall;
  wordSet(region, 0, HandoffRegion.cancel, gA);
  check("the run is stopped", slots.cancelled(callA));
  slots.finishNothing(callA);
  check("its host finishes it with nothing", word(region, 0, HandoffRegion.done) === gA &&
    responseLen(region, 0) === 0);
  wordSet(region, 0, HandoffRegion.assignment, 0n);
  const gB = publish(region, 0, mine, 71n, "w");
  check("given to the next run, and that not taken yet: the old run's slot is collected",
    slots.collected(callA));
  const callB = slots.take() as WorkerCall;
  check("the slot is the same process's next run", callB.slot === 0 &&
    callB.requestId === 71n);

  // Everything of the slot the server reads, or a process stores.
  const answerAt = headerOf(0) + HandoffRegion.requestAreaOffset + frameMax;
  const stored = (): string => [
    word(region, 0, HandoffRegion.turn), word(region, 0, HandoffRegion.done),
    word(region, 0, HandoffRegion.assignment), responseLen(region, 0),
    region.buf.readUInt32LE(headerOf(0) + HandoffRegion.responseCrc),
    region.buf.subarray(answerAt, answerAt + frameMax).toString("hex"),
  ].join(",");
  const queryA = Buffer.from([0x12, 0, 0, 0, 0, 0, 0, 0, 70, 0, 0, 0, 1, 0x41, 0, 0]);
  const resultA = Buffer.from([0x11, 0, 0, 0, 0, 0, 0, 0, 70, 0, 0x11, 0x11]);
  // What the old run's function can still do: each call, and a write
  // over all it was given.
  const oldRunGoesOn = (when: string, newest = true): void => {
    const before = stored();
    const refused = (what: string, name: string, f: () => unknown) =>
      check(`${when}: the old run's ${what}: refused, nothing stored`,
        thrownBy(f) === notHeld(name) && stored() === before);
    refused("QUERY", "query", () => slots.query(callA, queryA));
    refused("look for a reply", "reply", () => slots.reply(callA));
    refused("look at cancel", "stopped", () => slots.cancelled(callA));
    refused("RESULT", "finish", () => slots.finish(callA, resultA));
    refused("finish with nothing", "finish", () => slots.finishNothing(callA));
    callA.name.fill(0xee);
    callA.args.fill(0xee);
    check(`${when}: the old run's writes over its name and args: nothing stored, and the next ` +
      "run's are its own", stored() === before && decoder.decode(callB.name) === "w" &&
      Buffer.from(callB.args).equals(Buffer.from([1, 2, 3, 4])));
    // The process keeps the run it finished last in each slot: of an
    // earlier one it cannot say. A worker host asks this of the run it
    // finished last, and takes none after it.
    check(`${when}: the old run's slot is ${newest ? "collected" : "one it cannot tell of"}`,
      slots.collected(callA) === newest && stored() === before);
  };

  oldRunGoesOn("before the next run stored anything");
  const queryB = Buffer.from([0x12, 0, 0, 0, 0, 0, 0, 0, 71, 0, 0, 0, 1, 0x42, 0, 0]);
  check("the next run's QUERY stands", slots.query(callB, queryB));
  const queryRead = (): boolean => word(region, 0, HandoffRegion.turn) === gB + 1n &&
    responseLen(region, 0) === queryB.length &&
    region.buf.subarray(answerAt, answerAt + queryB.length).equals(queryB) &&
    region.buf.readUInt32LE(headerOf(0) + HandoffRegion.responseCrc) ===
      crcFrame(queryB.length, queryB);
  check("as the server reads it: its own, with its length and CRC", queryRead());
  oldRunGoesOn("while the next run's QUERY stands");
  check("still its own", queryRead());

  requestWrite(region, 0, queryResult(71n, 0, [9]));
  wordSet(region, 0, HandoffRegion.reply, gB + 1n);
  oldRunGoesOn("while the next run's answer waits");
  const reply = slots.reply(callB);
  check("the next run takes its answer", reply.kind === "answer" &&
    Buffer.from(reply.frame).equals(queryResult(71n, 0, [9])));

  const resultB = Buffer.from([0x11, 0, 0, 0, 0, 0, 0, 0, 71, 0, 0x22, 0x22]);
  slots.finish(callB, resultB);
  const resultRead = (): boolean => word(region, 0, HandoffRegion.done) === gB &&
    responseLen(region, 0) === resultB.length &&
    region.buf.subarray(answerAt, answerAt + resultB.length).equals(resultB) &&
    region.buf.readUInt32LE(headerOf(0) + HandoffRegion.responseCrc) ===
      crcFrame(resultB.length, resultB);
  check("the next run's RESULT, as the server reads it: its own", resultRead());
  oldRunGoesOn("after the next run finished", false);
  check("still its own", resultRead());
  regionEnd(region);
}

// --- No byte past a CALL's end, or a reply's, reaches a run: after a long
// one, a short one is its own bytes and no more. The native code copies
// every CALL and every reply through one buffer of its own.
{
  console.log("a short CALL after a long one, a short reply after a long one:");
  const region = regionMake();
  const slots = slotsOpen(region, mine);
  const marked = (bytes: Uint8Array): number => {
    let count = 0;
    for (const byte of new Uint8Array(bytes.buffer)) if (byte === 0xaa) count += 1;
    return count;
  };

  // A CALL that fills the request area, every byte of its args 0xAA.
  const longArgs = new Uint8Array(frameMax - (1 + 8 + 2 + 1)).fill(0xaa);
  const longFrame = new Uint8Array(frameMax);
  const longLength = buildCallFrame(longFrame, 80n, "w", longArgs);
  check("the long CALL fills the area", longLength === frameMax);
  requestWrite(region, 0, longFrame);
  wordSet(region, 0, HandoffRegion.owner, mine);
  const gLong = region.next;
  region.next += HandoffRegion.assignmentStep;
  wordSet(region, 0, HandoffRegion.assignment, gLong);
  const callLong = slots.take() as WorkerCall;
  check("the long CALL's args, whole", Buffer.from(callLong.args).equals(Buffer.from(longArgs)));
  slots.finishNothing(callLong);
  wordSet(region, 0, HandoffRegion.assignment, 0n);

  // The short one, in the same slot and in the other.
  for (const slot of [0, 1]) {
    const g = publish(region, slot, mine, 81n + BigInt(slot), "w");
    const call = slots.take() as WorkerCall;
    check(`slot ${slot}: the short CALL's args and name are its own, to the byte`,
      call !== null && call.slot === slot &&
      Buffer.from(call.args).equals(Buffer.from([1, 2, 3, 4])) && decoder.decode(call.name) === "w");
    check(`slot ${slot}: and the memory behind them holds no byte of the long one`,
      marked(call.args) === 0 && marked(call.name) === 0,
      `${marked(call.args)} in the args, ${marked(call.name)} in the name`);

    // A reply that fills the area, then a short one.
    const query = Buffer.from([0x12, 0, 0, 0, 0, 0, 0, 0, 81 + slot, 0, 0, 0, 1, 0x41, 0, 0]);
    check(`slot ${slot}: a QUERY stands`, slots.query(call, query));
    const longReply = queryResult(call.requestId, 0, new Array(frameMax - 12).fill(0xaa));
    requestWrite(region, slot, longReply);
    wordSet(region, slot, HandoffRegion.reply, g + 1n);
    const first = slots.reply(call);
    check(`slot ${slot}: the long reply, whole`, first.kind === "answer" &&
      Buffer.from(first.frame).equals(longReply));
    query.writeUInt16BE(1, 9);
    check(`slot ${slot}: the second QUERY stands`, slots.query(call, query));
    requestWrite(region, slot, queryResult(call.requestId, 1, [7]));
    wordSet(region, slot, HandoffRegion.reply, g + 2n);
    const second = slots.reply(call);
    check(`slot ${slot}: the short reply is its own, to the byte`, second.kind === "answer" &&
      Buffer.from(second.frame).equals(queryResult(call.requestId, 1, [7])));
    check(`slot ${slot}: and the memory behind it holds no byte of the long one`,
      second.kind === "answer" && marked(second.frame) === 0);
    slots.finishNothing(call);
  }
  regionEnd(region);
}

// --- The finish: the RESULT, its length and CRC, then done = g.
{
  console.log("the finish:");
  const region = regionMake();
  const slots = slotsOpen(region, mine);
  const g = publish(region, 1, mine, 30n, "w");
  const call = slots.take() as WorkerCall;
  const result = Buffer.from([0x11, 0, 0, 0, 0, 0, 0, 0, 30, 0, 0, 0]);
  slots.finish(call, result);
  const at = headerOf(1) + HandoffRegion.requestAreaOffset + frameMax;
  check("done = g, after the RESULT and its CRC", word(region, 1, HandoffRegion.done) === g &&
    responseLen(region, 1) === result.length &&
    region.buf.subarray(at, at + result.length).equals(result) &&
    region.buf.readUInt32LE(headerOf(1) + HandoffRegion.responseCrc) ===
      crcFrame(result.length, result));
  // A RESULT past the area is not written: finished with nothing, and
  // the call throws.
  wordSet(region, 1, HandoffRegion.assignment, 0n);
  const g2 = publish(region, 1, mine, 31n, "w");
  const call2 = slots.take() as WorkerCall;
  const thrown = thrownBy(() => slots.finish(call2, new Uint8Array(frameMax + 1)));
  check("a RESULT past the area: finished with nothing, and thrown",
    thrown === `finish: a result of ${frameMax + 1} bytes for a slot of ${frameMax}: not ` +
      "written" && word(region, 1, HandoffRegion.done) === g2 &&
    responseLen(region, 1) === 0, thrown);
  regionEnd(region);
}

// --- A RESULT of no bytes is none: its run is finished with nothing, and
// the call throws.
{
  const region = regionMake();
  const slots = slotsOpen(region, mine);
  const g = publish(region, 0, mine, 37n, "w");
  const call = slots.take() as WorkerCall;
  let thrown: unknown = null;
  try {
    slots.finish(call, new Uint8Array(0));
  } catch (e) {
    thrown = e;
  }
  check("an empty RESULT: finished with nothing, and thrown", String(thrown) === "RangeError: " +
    "finish: a RESULT of 1 byte to the slot's area: finished with nothing" &&
    word(region, 0, HandoffRegion.done) === g && responseLen(region, 0) === 0, String(thrown));
  regionEnd(region);
}

// --- A RESULT of another request: not written, its run finished with
// nothing, and the next run, in another slot, is not lost.
{
  console.log("an answer with another request's id:");
  const region = regionMake();
  const slots = slotsOpen(region, mine);
  const g = publish(region, 0, mine, 32n, "w");
  const call = slots.take() as WorkerCall;
  const g2 = publish(region, 1, mine, 33n, "w");
  const result = Buffer.from([0x11, 0, 0, 0, 0, 0, 0, 0, 33, 0, 0, 0]);
  const thrown = thrownBy(() => slots.finish(call, result));
  check("a RESULT with another request's id: thrown", thrown === "finish: a result that " +
    "does not begin with the request id of its CALL (32): not written, and the CALL is finished " +
    "with nothing", thrown);
  const at = headerOf(0) + HandoffRegion.requestAreaOffset + frameMax;
  check("a RESULT with another request's id: finished with nothing, and none of it written",
    word(region, 0, HandoffRegion.done) === g && responseLen(region, 0) === 0 &&
    region.buf.subarray(at, at + result.length).every((byte) => byte === 0));
  const next = slots.take();
  check("the next run, in the other slot, is taken", next !== null && next.slot === 1 &&
    next.requestId === 33n);
  if (next !== null) slots.finish(next, result);
  check("and finished with its RESULT", word(region, 1, HandoffRegion.done) === g2 &&
    responseLen(region, 1) === result.length);
  regionEnd(region);
}

// --- The throw alone says it: the server does not end a worker's process
// for such a RESULT, as it does a request's, and nothing is printed.
{
  const region = regionMake();
  const g = publish(region, 0, mine, 38n, "w");
  const arch = process.arch === "arm64" ? "aarch64" : "x86_64";
  const path = fileURLToPath(new URL(`../native/dist/${arch}-linux/shm.node`, import.meta.url));
  const child = spawnSync(process.execPath, ["-e", `
    const addon = require(${JSON.stringify(path)});
    const about = ${JSON.stringify(nativeAbout)};
    const { region: handle } = addon.openWorkers("/${region.name}", ${mine}n, about);
    const call = new BigUint64Array(6);
    addon.take(handle, call);
    try { addon.finish(handle, call, Buffer.alloc(10)); } catch (e) { console.log(e.message); }
  `], { encoding: "utf8" });
  check("a RESULT with another request's id: thrown, and nothing on standard error",
    child.stdout.startsWith("finish: a result that does not begin with the request id of its " +
      "CALL (38)") && child.stderr === "" && word(region, 0, HandoffRegion.done) === g &&
      responseLen(region, 0) === 0, `${child.stdout} | ${child.stderr}`);
  regionEnd(region);
}

// --- A QUERY of another request: nothing stored, and the run's first
// QUERY is still to hand over.
{
  const region = regionMake();
  const slots = slotsOpen(region, mine);
  const g = publish(region, 0, mine, 34n, "w");
  const call = slots.take() as WorkerCall;
  const query = Buffer.from([0x12, 0, 0, 0, 0, 0, 0, 0, 35, 0, 0, 0, 1, 0x41, 0, 0]);
  const at = headerOf(0) + HandoffRegion.requestAreaOffset + frameMax;
  const thrown = thrownBy(() => slots.query(call, query));
  check("a QUERY with another request's id: thrown", thrown === "query: a QUERY that does " +
    "not begin with the request id of its run: nothing was stored", thrown);
  check("a QUERY with another request's id: nothing stored",
    word(region, 0, HandoffRegion.turn) === 0n && word(region, 0, HandoffRegion.reply) === 0n &&
    word(region, 0, HandoffRegion.done) === 0n && responseLen(region, 0) === 0 &&
    region.buf.subarray(at, at + query.length).every((byte) => byte === 0));
  query.writeBigUInt64BE(34n, 1);
  let stood = false;
  const refused = thrownBy(() => { stood = slots.query(call, query); });
  check("the same run then hands over its first QUERY", stood &&
    word(region, 0, HandoffRegion.turn) === g + 1n, refused);
  requestWrite(region, 0, queryResult(34n, 0, [5]));
  wordSet(region, 0, HandoffRegion.reply, g + 1n);
  let answer = "";
  const unanswered = thrownBy(() => { answer = slots.reply(call).kind; });
  check("and is answered", answer === "answer", unanswered || answer);
  regionEnd(region);
}

// --- A region is opened once by a process, and again once it is closed;
// two processes' ids on one region are two.
{
  console.log("a region opened twice:");
  const region = regionMake();
  const first = slotsOpen(region, mine);
  const thrown = thrownBy(() => slotsOpen(region, mine));
  check("opened twice as one process: refused", thrown === `openWorkers: this process has ` +
    `/${region.name} open as process ${mine} already`, thrown);
  const second = slotsOpen(region, other);
  check("two ids on one region: both open", first.take() === null && second.take() === null);
  first.close();
  region.slots.splice(region.slots.indexOf(first), 1);
  let again: WorkerSlots | null = null;
  const refused = thrownBy(() => { again = slotsOpen(region, mine); });
  publish(region, 0, mine, 36n, "w");
  check("closed, it opens again, and takes its run",
    (again as WorkerSlots | null)?.take()?.requestId === 36n, refused);
  regionEnd(region);
}

// --- A ticket is one the core gave: one made up, or another process's,
// reaches nothing, whatever slot and request the call beside it names. Of
// neither is a slot collected.
{
  console.log("a ticket this process never had:");
  const region = regionMake();
  const slots = slotsOpen(region, mine);
  const others = slotsOpen(region, other);
  publish(region, 0, other, 90n, "w");
  check("another process's CALL is not taken", slots.take() === null);
  const callOther = others.take() as WorkerCall;
  const query = Buffer.from([0x12, 0, 0, 0, 0, 0, 0, 0, 90, 0, 0, 0, 1, 0x41, 0, 0]);
  const result = Buffer.from([0x11, 0, 0, 0, 0, 0, 0, 0, 90, 0, 0, 0]);
  for (const [what, ticket] of [
    ["another process's", callOther.ticket], ["none", BigUint64Array.of(0n, 90n)],
    ["one made up", BigUint64Array.of(0xffff_ffff_ffff_ff00n, 90n)],
  ] as const) {
    const call: WorkerCall = { ...callOther, ticket };
    for (const [name, f] of [
      ["stopped", () => slots.cancelled(call)], ["query", () => slots.query(call, query)],
      ["reply", () => slots.reply(call)], ["finish", () => slots.finish(call, result)],
      ["finish", () => slots.finishNothing(call)],
    ] as Array<[string, () => unknown]>) {
      const thrown = thrownBy(f);
      check(`the ticket ${what}: ${name} throws`, thrown === notHeld(name), thrown);
    }
    check(`the ticket ${what}: not collected`, slots.collected(call) === false);
  }
  check("and nothing of the slot was stored", word(region, 0, HandoffRegion.turn) === 0n &&
    word(region, 0, HandoffRegion.done) === 0n && responseLen(region, 0) === 0);
  others.finish(callOther, result);
  check("its own process finishes it", responseLen(region, 0) === result.length);
  regionEnd(region);
}

// --- How long to wait between looks is the core's to say: with no run,
// longer the longer it has had none; with one, a millisecond, for the
// server's stop is all there is to see.
{
  console.log("the wait between looks:");
  const region = regionMake();
  const slots = slotsOpen(region, mine);
  const sleep = (ms: number) => new Promise((resolve) => setTimeout(resolve, ms));
  let requestId = 100n;
  const runEnd = () => {
    wordSet(region, 0, HandoffRegion.assignment, 0n);
    publish(region, 0, mine, requestId++, "w");
    const call = slots.take() as WorkerCall;
    const running = slots.waitMs();
    slots.finishNothing(call);
    return running;
  };
  // A machine that is busy may take longer over a step than the step's
  // own bound: one of a few tries does not.
  const tried = async (name: string, wait: number, f: () => Promise<number>) => {
    let seen = -1;
    for (let i = 0; i < 20 && seen !== wait; i++) seen = await f();
    check(name, seen === wait, String(seen));
  };
  await tried("a run on: 1 ms", 1, async () => runEnd());
  await tried("just after a run: none", 0, async () => { runEnd(); return slots.waitMs(); });
  await tried("ten milliseconds after: 1 ms", 1, async () => {
    runEnd();
    await sleep(12);
    return slots.waitMs();
  });
  await tried("a second after: 5 ms", 5, async () => {
    await sleep(1_001);
    return slots.waitMs();
  });
  regionEnd(region);
}

// --- What the native code refuses at the open.
{
  console.log("the open:");
  const region = regionMake(worker_processes_max + 1);
  let thrown = "";
  try {
    slotsOpen(region, mine);
  } catch (e: any) {
    thrown = String(e?.message);
  }
  check("more slots than a worker region has", thrown.startsWith("openWorkers: ") &&
    thrown.includes("it has no slots, or more than this build knows"), thrown);
  const fine = regionMake();
  thrown = "";
  try {
    fine.buf.writeUInt32LE(frameMax / 4, 4);
    slotsOpen(fine, mine);
  } catch (e: any) {
    thrown = String(e?.message);
  }
  check("slots of another size than this build's", thrown.startsWith("openWorkers: ") &&
    thrown.includes("its slots are not the size this build's are"), thrown);
  thrown = "";
  try {
    slotsOpen(fine, 0n);
  } catch (e: any) {
    thrown = String(e?.message);
  }
  check("the id 0", thrown.includes("a process id is never 0"), thrown);
  regionEnd(region);
  regionEnd(fine);
}

// --- The hand-off's vectors (transport_vectors.json): each worker case's
// server steps played into a region, and these slots held to the words
// and outcomes of the reference process (src/dte/shm_process.zig).
{
  console.log("the hand-off's vectors:");
  const cases = transportCases("workers");
  cases.forEach((c, n) => {
    const region = transportRegion(`framework-worker-slot-vectors-${process.pid}-${n}`,
      (path, size) => shmAddon().mmapShm(path, size));
    const slots = new Map<string, WorkerSlots>();
    const slotsOf = (id: string) => {
      if (!slots.has(id)) slots.set(id, workerSlotsOpen(region.name, BigInt(id)));
      return slots.get(id)!;
    };
    let call: WorkerCall | null = null;
    let ok = true;
    for (const [i, step] of c.steps.entries()) {
      if (step.by !== "process") {
        serverApply(region, step);
        continue;
      }
      const worker = slotsOf(step.process!);
      let outcome = "";
      switch (step.do) {
        case "take": {
          // Nothing to run, whatever the reason (the words tell them apart).
          const taken = worker.take();
          if (taken !== null) call = taken;
          if (taken === null) outcome = step.outcome === "run" ? "nothing" : step.outcome!;
          else outcome = String(taken.requestId) === step.request_id ? "run" : "another";
          break;
        }
        case "query":
          outcome = worker.query(call!, Buffer.from(step.query!, "hex")) ? "stood" : "stopped";
          break;
        case "reply": {
          const reply = worker.reply(call!);
          outcome = reply.kind === "answer" && Buffer.from(reply.frame).toString("hex") !== step.answer ?
            "another answer" : reply.kind;
          break;
        }
        case "answer":
          worker.finish(call!, Buffer.from(step.response!, "hex"));
          break;
        case "finish_nothing":
          worker.finishNothing(call!);
          break;
      }
      const words = processWordsDiffer(region, step);
      if ((step.outcome !== undefined && outcome !== step.outcome) || words !== "") {
        check(`${c.name}: step ${i} (${step.do})`, false, `${outcome}, the vector's ${step.outcome}; ${words}`);
        ok = false;
        break;
      }
    }
    if (ok) check(c.name, true);
    for (const opened of slots.values()) opened.close();
    transportRegionEnd(region);
  });
  check("every worker case of the vectors", cases.length >= 6, String(cases.length));
}

if (failed > 0) {
  console.error(`\n${failed} worker slot test(s) failed.`);
  process.exit(1);
}
console.log("\nAll worker slot tests passed.");
