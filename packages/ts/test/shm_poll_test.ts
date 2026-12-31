// What the request loop does with its region (ShmClient, shm_client.ts),
// under rule H, the hand-off (shm_layout.json, handoff_region): it takes a
// CALL, runs its handler and finishes it. The core keeps the rule
// (src/sidecar_core.zig), and native/shm.c is JavaScript's way to it.
//
// The test plays the server: it makes a region in /dev/shm as the server
// leaves it, writes CALLs, owners and assignment numbers into it, and
// looks at what the poll (ShmClient.poll) ran and stored:
// a CALL is run by the process its slot names, once; every assignment
// it takes is finished, last, with `done`; one given up, or unreadable,
// is finished with nothing and not run.
//
// A process holds only so many regions at once, so each handle is closed
// by hand as its test ends (`regionEnd`): when Node collects one is not
// for a test to count on. The last test drops its handles on purpose, and
// asks for the collection itself.
//
// Run: npx tsx packages/ts/test/shm_poll_test.ts (Linux: /dev/shm)

import { spawn, spawnSync } from "node:child_process";
import {
  closeSync, constants, copyFileSync, openSync, readSync, unlinkSync, writeFileSync, writeSync,
} from "node:fs";
import { createRequire } from "node:module";
import { tmpdir } from "node:os";
import { fileURLToPath, pathToFileURL } from "node:url";
import { setFlagsFromString } from "node:v8";
import { runInNewContext } from "node:vm";
import { callFunctions } from "../src/dispatch.ts";
import { crcFrame } from "../src/shm_layout.ts";
import { buildCallFrame, frame_max, HandoffRegion } from "../src/protocol_generated.ts";
import {
  addonChecked, answerChecked, nativeAbout, nativeUnsupported, ShmClient, shmAddon,
} from "../src/shm_client.ts";
import {
  processWordsDiffer, serverApply, transportCases, transportRegion, transportRegionEnd,
} from "./transport_vectors.ts";

const addon = shmAddon();
/** The same file, for a process that is not this one. */
const addonPath = fileURLToPath(new URL(
  `../native/dist/${process.arch === "arm64" ? "aarch64" : "x86_64"}-linux/shm.node`,
  import.meta.url));

let failed = 0;
function check(name: string, ok: boolean, detail = ""): void {
  if (ok) {
    console.log(`  ${name}: OK`);
  } else {
    failed++;
    console.error(`  ${name}: FAILED ${detail}`);
  }
}

// The one frame size a region can have: the native code refuses another.
const frameMax = frame_max;
const slotCount = 4;
const slotSize = HandoffRegion.blockSize + frameMax * 2;
const regionSize = HandoffRegion.regionHeaderSize + slotCount * slotSize;

const mine = 0x1111_2222_3333_4444n;
const other = 0x5555_6666_7777_8888n;

/** `opened`: what the test opened on the region, one for each process. */
interface Region {
  name: string; server: Buffer; next: bigint; opened: Array<{ close(): void }>;
}

let regions = 0;
/** A fresh region, as the server makes it, and the server's view of it. */
function regionMake(): Region {
  regions += 1;
  const name = `framework-shm-poll-test-${process.pid}-${regions}`;
  const bytes = Buffer.alloc(regionSize);
  bytes.writeUInt16LE(slotCount, 0);
  bytes.writeUInt32LE(frameMax, 4);
  writeFileSync(`/dev/shm/${name}`, bytes);
  const server: Buffer = addon.mmapShm(`/${name}`, regionSize);
  return { name, server, next: HandoffRegion.assignmentFirst, opened: [] };
}

/** The test is done with the region: every process's place in it given back. */
function regionEnd(region: Region): void {
  for (const opened of region.opened) opened.close();
  unlinkSync(`/dev/shm/${region.name}`);
}

function header(slot: number): number {
  return HandoffRegion.regionHeaderSize + slot * slotSize;
}

function word(region: Region, slot: number, offset: number): bigint {
  return region.server.readBigUInt64LE(header(slot) + offset);
}

function responseLen(region: Region, slot: number): number {
  return region.server.readUInt32LE(header(slot) + HandoffRegion.responseLen);
}

/** Publish a CALL in `slot` for `owner`, as the server does: the frame,
 *  its length and CRC, owner, then the assignment. Its number. */
function publish(
  region: Region, slot: number, owner: bigint, requestId: bigint,
  name = "handle_render", args = new Uint8Array([7]),
): bigint {
  const at = header(slot);
  const request = region.server.subarray(at + HandoffRegion.requestAreaOffset, at + slotSize);
  const length = buildCallFrame(request, requestId, name, args);
  region.server.writeUInt32LE(length, at + HandoffRegion.requestLen);
  region.server.writeUInt32LE(crcFrame(length, request), at + HandoffRegion.requestCrc);
  region.server.writeBigUInt64LE(owner, at + HandoffRegion.owner);
  const assignment = region.next;
  region.next += HandoffRegion.assignmentStep;
  region.server.writeBigUInt64LE(assignment, at + HandoffRegion.assignment);
  return assignment;
}

/** The server takes the slot back: `assignment = 0`. */
function reclaim(region: Region, slot: number): void {
  region.server.writeBigUInt64LE(0n, header(slot) + HandoffRegion.assignment);
}

function open(region: Region, processId: bigint): ShmClient {
  const client = ShmClient.open(region.name, processId);
  region.opened.push(client);
  return client;
}

/** A region of the native code's, as its calls take it, for a test of them
 *  alone. */
function handleOpen(
  region: Region, processId: bigint, role: "openRequests" | "openWorkers" = "openRequests",
): any {
  const { region: handle } = addon[role](`/${region.name}`, processId, nativeAbout);
  region.opened.push({ close: () => addon.closeRegion(handle) });
  return handle;
}

/** What `take` writes a CALL in. */
const callMake = () => new BigUint64Array(6);

/** A RESULT of `length` bytes: [tag][request_id: 8 BE], then zeros. */
function resultOf(requestId: bigint, length = 10): Uint8Array {
  const result = Buffer.alloc(length);
  result[0] = 0x11;
  result.writeBigUInt64BE(requestId, 1);
  return result;
}

/** What `f` threw, or "" if it returned. */
function thrownBy(f: () => unknown): string {
  try {
    f();
  } catch (e) {
    return String((e as Error).message);
  }
  return "";
}

type Handler = (slot: number, func: number, requestId: bigint, args: Buffer) => unknown;

/** One poll with `handler`, which may return what no handler should; how
 *  many CALLs it says were answered. */
function pollWith(client: ShmClient, handler: Handler): number {
  client.setDispatchHandler(handler as Parameters<ShmClient["setDispatchHandler"]>[0]);
  return client.poll();
}

/** One poll; the request ids its handler ran for. */
function poll(
  client: ShmClient, answer: (requestId: bigint) => Uint8Array = (id) => resultOf(id),
): bigint[] {
  const ran: bigint[] = [];
  pollWith(client, (_slot, _func, requestId) => {
    ran.push(requestId);
    return answer(requestId);
  });
  return ran;
}

// --- What this file is as a child of itself (below): a process that gives
// an answer with another request's id, and is killed as the poll returns,
// before Node prints anything.
if (process.argv[2] === "wrong-id") {
  const region = regionMake();
  const client = open(region, mine);
  publish(region, 0, mine, 47n);
  try {
    poll(client, () => resultOf(99n));
  } catch {
    // Said already.
  }
  unlinkSync(`/dev/shm/${region.name}`);
  process.kill(process.pid, "SIGKILL");
}

// --- A CALL is run by the process its slot names, and finished with done.
{
  const region = regionMake();
  const a0 = publish(region, 0, mine, 10n);
  const a1 = publish(region, 1, other, 11n);
  const a2 = publish(region, 2, mine, 12n);
  const clientMine = open(region, mine);
  const clientOther = open(region, other);
  check("the client says the region's slots and frame",
    clientMine.slotCount === slotCount && clientMine.slotDataSize === frameMax);

  const ranMine = poll(clientMine);
  check("this process runs the CALLs that name it", ranMine.join() === "10,12", ranMine.join());
  check("and finishes each, done = g",
    word(region, 0, HandoffRegion.done) === a0 && word(region, 2, HandoffRegion.done) === a2);
  check("its answer's length is stored", responseLen(region, 0) === 10);
  check("another's slot is not finished", word(region, 1, HandoffRegion.done) === 0n);

  const ranOther = poll(clientOther);
  check("another process runs its own, and not these", ranOther.join() === "11", ranOther.join());
  check("and finishes it", word(region, 1, HandoffRegion.done) === a1);
  check("once", poll(clientMine).length === 0 && poll(clientOther).length === 0);

  // A process that starts later finds these assignments standing: none
  // names it.
  check("a process that starts later runs none of them", poll(open(region, 0x9999n)).length === 0);

  // Reclaimed and published again: a new number, run.
  reclaim(region, 0);
  check("a reclaimed slot (assignment 0) runs nothing", poll(clientMine).length === 0);
  publish(region, 0, mine, 13n);
  check("the next assignment is run", poll(clientMine).join() === "13");
  regionEnd(region);
}

// --- The order of a poll: from the slot after the one served last, round
// the region, so that no slot waits behind a busy one before it.
{
  const region = regionMake();
  const client = open(region, mine);
  publish(region, 1, mine, 14n);
  check("slot 1 is served", poll(client).join() === "14");
  publish(region, 0, mine, 15n);
  publish(region, 2, mine, 16n);
  publish(region, 3, mine, 17n);
  const ran = poll(client);
  check("the next poll starts at slot 2, and comes to slot 0 last", ran.join() === "16,17,15",
    ran.join());
  regionEnd(region);
}

// --- A process always has an id.
{
  const region = regionMake();
  let threw = false;
  try {
    open(region, 0n);
  } catch {
    threw = true;
  }
  check("the id 0 is refused", threw);
  regionEnd(region);
}

// --- JavaScript generated for one protocol or one frame size, or that
// makes other calls, beside an addon built for another: refused at the
// open, with both sides' numbers.
{
  const { protocol, calls } = nativeAbout;
  for (const role of ["openRequests", "openWorkers"] as const) {
    for (const [what, about, version] of [
      ["protocol", { protocol: protocol + 1, frameMax, calls }, calls],
      ["frame size", { protocol, frameMax: frameMax / 4, calls }, calls],
      ["other calls", { protocol, frameMax, calls: calls + 1 }, calls + 1],
      ["JavaScript that names no calls", { protocol, frameMax }, -1],
    ] as const) {
      const region = regionMake();
      const thrown = thrownBy(() => {
        const { region: handle } = addon[role](`/${region.name}`, mine, about);
        region.opened.push({ close: () => addon.closeRegion(handle) });
      });
      check(`an addon of another build beside this JavaScript is refused: ${role}, ${what}`,
        thrown === `this JavaScript was generated for protocol ${about.protocol} and frames of ` +
          `${about.frameMax} bytes, and makes version ${version} of the addon's calls; the ` +
          `native addon beside it is of protocol ${protocol} and frames of ${frameMax}, and has ` +
          `version ${calls} of them: run \`kissly build\`, which puts both in place`,
        thrown || "opened");
      regionEnd(region);
    }
  }
}

// --- An addon that has none of this JavaScript's calls, whose own open
// would compare no number of them: refused as it is loaded, in the same
// words.
{
  let opens = 0;
  const open = () => { opens += 1; };
  const old = { openRequests: open, openWorkers: open, pollRequests: () => 0 };
  const thrown = thrownBy(() => addonChecked(old));
  check("an addon without this JavaScript's calls is refused before any open", opens === 0 &&
    thrown === `this JavaScript was generated for protocol ${nativeAbout.protocol} and frames ` +
      `of ${frameMax} bytes, and makes version ${nativeAbout.calls} of the addon's calls; the ` +
      "native addon beside it has another version of them: run `kissly build`, which puts both " +
      "in place", thrown || "not refused");
  check("this build's own is not", addonChecked(addon) === addon);
}

// --- A region is opened once by a process, and again once it is closed;
// two processes' ids on one region are two. A closed handle reaches
// nothing: every call on it throws.
{
  const region = regionMake();
  const first = open(region, mine);
  const twice = thrownBy(() => open(region, mine));
  check("opened twice as one process: refused", twice === `openRequests: this process has ` +
    `/${region.name} open as process ${mine} already`, twice);
  const second = open(region, other);
  check("two ids on one region: both open",
    poll(first).length === 0 && poll(second).length === 0);

  first.close();
  region.opened.splice(region.opened.indexOf(first), 1);
  publish(region, 0, mine, 18n);
  const polled = thrownBy(() => poll(first));
  check("a poll of a closed client throws", polled === "take: the region is closed", polled);
  const third = 0x7777n;
  const handle = addon.openRequests(`/${region.name}`, third, nativeAbout);
  addon.closeRegion(handle.region);
  const call = callMake();
  const calls: Array<[string, unknown[]]> = [
    ["take", [call]], ["finish", [call, null]], ["stopped", [call]],
    ["query", [call, resultOf(1n)]], ["reply", [call]], ["collected", [call]], ["waitMs", []],
    ["processorYields", []], ["closeRegion", []],
  ];
  for (const [name, args] of calls) {
    const thrown = thrownBy(() => addon[name](handle.region, ...args));
    check(`${name} on a closed region throws`, thrown === `${name}: the region is closed`,
      thrown || "nothing thrown");
  }

  // What is not a region of this addon's reaches nothing, and is not read:
  // the last is a region of another addon, a second copy of this one's file.
  const copy = `${tmpdir()}/shm-poll-test-${process.pid}.node`;
  copyFileSync(addonPath, copy);
  const elsewhere = createRequire(import.meta.url)(copy);
  unlinkSync(copy);
  const foreign = elsewhere.openRequests(`/${region.name}`, 0x8888n, nativeAbout).region;
  for (const [name, args] of calls) {
    for (const [what, forged] of [
      ["an object", {}], ["a number", 7], ["nothing", undefined],
      ["a handle, not its region", handle],
      ["another addon's region", foreign],
    ] as Array<[string, unknown]>) {
      const thrown = thrownBy(() => addon[name](forged, ...args));
      check(`${name} given ${what} throws`,
        thrown === `${name}: not a handle of openRequests or openWorkers`,
        thrown || "nothing thrown");
    }
  }
  elsewhere.closeRegion(foreign);
  check("and that is every call on a handle", Object.keys(addon).filter((name) =>
    !["controlHeld", "mmapShm", "openRequests", "openWorkers"].includes(name)).sort().join() ===
    calls.map(([name]) => name).sort().join(), Object.keys(addon).join());
  let ran: bigint[] = [];
  const refused = thrownBy(() => { ran = poll(open(region, mine)); });
  check("closed, it opens again, and runs its CALL", ran.join() === "18", refused);
  regionEnd(region);
}

// --- A CALL of request id 0, which no server gives: not run.
{
  const region = regionMake();
  const client = open(region, mine);
  const assignment = publish(region, 0, mine, 0n);
  check("a CALL of request id 0 is not run", poll(client).length === 0);
  check("it is finished with nothing",
    word(region, 0, HandoffRegion.done) === assignment && responseLen(region, 0) === 0);
  regionEnd(region);
}

// --- Given up before it ran: not run, finished with nothing.
{
  const region = regionMake();
  const client = open(region, mine);
  const assignment = publish(region, 0, mine, 20n);
  region.server.writeBigUInt64LE(assignment, header(0) + HandoffRegion.cancel);
  check("a CALL given up is not run", poll(client).length === 0);
  check("it is finished with nothing",
    word(region, 0, HandoffRegion.done) === assignment && responseLen(region, 0) === 0);
  regionEnd(region);
}

// --- An unreadable CALL: not run, finished with nothing.
{
  const region = regionMake();
  const client = open(region, mine);
  const assignment = publish(region, 0, mine, 21n);
  region.server.writeUInt32LE(0xdead_beef, header(0) + HandoffRegion.requestCrc);
  check("a CALL whose CRC does not match its copy is not run", poll(client).length === 0);
  check("it is finished with nothing", word(region, 0, HandoffRegion.done) === assignment);
  const past = publish(region, 1, mine, 22n);
  region.server.writeUInt32LE(frameMax + 1, header(1) + HandoffRegion.requestLen);
  check("nor one whose length is past the area",
    poll(client).length === 0 && word(region, 1, HandoffRegion.done) === past);
  regionEnd(region);
}

// --- The once-only guard: a request id run last on the slot is not run again.
{
  const region = regionMake();
  const client = open(region, mine);
  publish(region, 0, mine, 30n);
  check("run once", poll(client).join() === "30");
  reclaim(region, 0);
  const again = publish(region, 0, mine, 30n);
  check("the same request id, published again, is not run", poll(client).length === 0);
  check("and is finished with nothing", word(region, 0, HandoffRegion.done) === again);
  regionEnd(region);
}

// --- A result longer than the slot: nothing of it written, finished with
// nothing. The client refuses it before it is given to the native code,
// which refuses it too.
{
  const region = regionMake();
  const client = open(region, mine);
  const long = new Uint8Array(frameMax + 1).fill(0x11);
  const answerArea = header(0) + HandoffRegion.requestAreaOffset + frameMax;
  const nothingWritten = (assignment: bigint) =>
    word(region, 0, HandoffRegion.done) === assignment && responseLen(region, 0) === 0 &&
    region.server.subarray(answerArea, answerArea + frameMax).every((byte) => byte === 0);

  const assignment = publish(region, 0, mine, 40n);
  const thrown = thrownBy(() => poll(client, () => long));
  check("the poll throws", thrown ===
    `[shm] an answer of ${frameMax + 1} bytes for a slot of ${frameMax}: not written`, thrown);
  check("the slot is finished with nothing, its answer area untouched",
    nothingWritten(assignment));

  const handle = handleOpen(region, other);
  reclaim(region, 0);
  const given = publish(region, 0, other, 42n);
  const call = callMake();
  addon.take(handle, call);
  let refused: unknown = null;
  try {
    addon.finish(handle, call, long);
  } catch (e) {
    refused = e;
  }
  check("the native finish throws a RangeError", String(refused) === "RangeError: finish: a " +
    `result of ${frameMax + 1} bytes for a slot of ${frameMax}: not written`, String(refused));
  check("and finished the slot with nothing, its answer area untouched", nothingWritten(given));

  // A result that fills the slot exactly is written.
  const full = publish(region, 1, mine, 41n);
  poll(client, (requestId) => resultOf(requestId, frameMax));
  check("a result of the slot's size is written",
    responseLen(region, 1) === frameMax && word(region, 1, HandoffRegion.done) === full);
  regionEnd(region);
}

// --- An answer to another request: nothing of it written, its CALL
// finished with nothing, and a CALL that waits in another slot is not lost.
{
  const region = regionMake();
  const client = open(region, mine);
  const answered = publish(region, 0, mine, 45n);
  const waiting = publish(region, 1, mine, 46n);
  const ran: bigint[] = [];
  let thrown = "";
  try {
    poll(client, (requestId) => {
      ran.push(requestId);
      return resultOf(requestId + 1n);
    });
  } catch (e) {
    thrown = String((e as Error).message);
  }
  check("an answer with another request's id: the poll throws, naming its CALL",
    thrown === "finish: a result that does not begin with the request id of its CALL " +
      "(45): not written, and the CALL is finished with nothing", thrown);
  check("an answer with another request's id: its slot is finished with nothing",
    word(region, 0, HandoffRegion.done) === answered && responseLen(region, 0) === 0);
  check("the CALL in the next slot is not run by that poll, nor finished",
    ran.join() === "45" && word(region, 1, HandoffRegion.done) === 0n, ran.join());
  const next = poll(client);
  check("the next poll runs it, and finishes it with its answer", next.join() === "46" &&
    word(region, 1, HandoffRegion.done) === waiting && responseLen(region, 1) === 10, next.join());
  regionEnd(region);
}

// --- The cause of such an answer is on standard error before its CALL is
// finished: the server ends the process when it sees the finish, and the
// throw's words would not be printed.
{
  const child = spawnSync(process.execPath,
    ["--import", "tsx", fileURLToPath(import.meta.url), "wrong-id"], { encoding: "utf8" });
  check("an answer with another request's id: the cause is on standard error at the finish",
    child.signal === "SIGKILL" && child.stderr.includes(
      "finish: a result that does not begin with the request id of its CALL (47)"),
    `${child.signal} ${child.stderr}`);
}

// --- And before it, not only by the poll's return: a process whose
// standard error takes nothing more (a pipe, filled here) waits there to
// say the cause, and its CALL is not finished until it has. The process is
// the native code and no more: what loads TypeScript asks for a standard
// error that never waits.
{
  const region = regionMake();
  const assignment = publish(region, 0, mine, 48n);
  const pipe = `${tmpdir()}/shm-poll-test-${process.pid}`;
  spawnSync("mkfifo", [pipe]);
  const drain = openSync(pipe, constants.O_RDWR | constants.O_NONBLOCK);
  const stderr = openSync(pipe, constants.O_RDWR);
  unlinkSync(pipe);
  for (const size of [4096, 1]) {
    while (thrownBy(() => writeSync(drain, Buffer.alloc(size, 0x2e))) === "");
  }
  const child = spawn(process.execPath, ["-e", `
    const addon = require(${JSON.stringify(addonPath)});
    const about = ${JSON.stringify(nativeAbout)};
    const { region: handle } = addon.openRequests("/${region.name}", ${mine}n, about);
    const call = new BigUint64Array(6);
    addon.take(handle, call);
    require("node:fs").writeSync(1, "answering");
    addon.finish(handle, call, Buffer.alloc(10));
  `], { stdio: ["ignore", "pipe", stderr] });
  closeSync(stderr);
  const ended = new Promise((resolve) => { child.on("exit", resolve); });
  await Promise.race([new Promise((resolve) => { child.stdout!.once("data", resolve); }), ended]);
  // Time for a finish that does not wait to show itself.
  await new Promise((resolve) => setTimeout(resolve, 300));
  check("an answer with another request's id: its CALL is not finished before the cause is said",
    child.exitCode === null && child.signalCode === null &&
      word(region, 0, HandoffRegion.done) === 0n);
  // The pipe is read, and the process goes on.
  let said = "";
  const bytes = Buffer.alloc(65536);
  const drained = setInterval(() => {
    while (thrownBy(() => {
      said += bytes.toString("latin1", 0, readSync(drain, bytes));
    }) === "");
  }, 1);
  await ended;
  clearInterval(drained);
  closeSync(drain);
  check("and once it is, finished with nothing",
    said.includes("finish: a result that does not begin with the request id of its CALL (48)") &&
      word(region, 0, HandoffRegion.done) === assignment && responseLen(region, 0) === 0,
    said.replace(/^\.+/, ""));
  regionEnd(region);
}

// --- A handler that throws: the slot is finished with nothing before the
// throw leaves the poll, and a CALL that waits in another slot is the next
// poll's.
{
  const region = regionMake();
  const client = open(region, mine);
  const assignment = publish(region, 0, mine, 50n);
  const waiting = publish(region, 1, mine, 51n);
  const thrown = thrownBy(() => poll(client, () => {
    throw new Error("handler threw");
  }));
  check("the throw reaches the poll's caller", thrown === "handler threw", thrown);
  check("the slot is finished with nothing",
    word(region, 0, HandoffRegion.done) === assignment && responseLen(region, 0) === 0);
  check("the CALL in the next slot is not finished", word(region, 1, HandoffRegion.done) === 0n);
  check("and is the next poll's", poll(client).join() === "51" &&
    word(region, 1, HandoffRegion.done) === waiting && responseLen(region, 1) === 10);
  regionEnd(region);
}

// --- The args a handler is given are its own: not shared memory.
{
  const region = regionMake();
  const client = open(region, mine);
  publish(region, 0, mine, 60n);
  let kept: Buffer | null = null;
  pollWith(client, (_slot, _func, requestId, args) => {
    kept = args;
    return resultOf(requestId);
  });
  // The server writes the next CALL's bytes in the area.
  reclaim(region, 0);
  const at = header(0) + HandoffRegion.requestAreaOffset;
  region.server.fill(0xee, at, at + 64);
  check("what a handler kept of its args is unchanged",
    kept !== null && (kept as Buffer).length === 1 && (kept as Buffer)[0] === 7);
  regionEnd(region);
}

// --- Nor are they the memory that the next CALL's frame is copied into:
// each CALL's args keep their own bytes, in the poll and after it.
{
  const region = regionMake();
  const client = open(region, mine);
  const argsOf = (fill: number) => new Uint8Array(16).fill(fill);
  const holds = (args: Buffer, fill: number) => args.equals(argsOf(fill));
  const kept: Buffer[] = [];
  const keep = () => pollWith(client, (_slot, _func, requestId, args) => {
    kept.push(args);
    return resultOf(requestId);
  });
  publish(region, 0, mine, 61n, "handle_render", argsOf(0xa1));
  publish(region, 1, mine, 62n, "handle_render", argsOf(0xb2));
  check("two CALLs in one poll: both run", keep() === 2 && kept.length === 2);
  check("the first's args are unchanged by the second CALL of the same poll",
    holds(kept[0], 0xa1), kept[0].toString("hex"));
  check("the second's are its own", holds(kept[1], 0xb2), kept[1].toString("hex"));
  publish(region, 2, mine, 63n, "handle_render", argsOf(0xc3));
  check("a CALL in a later poll: run", keep() === 1 && holds(kept[2], 0xc3));
  check("the args kept from the poll before are unchanged by it",
    holds(kept[0], 0xa1) && holds(kept[1], 0xb2),
    `${kept[0].toString("hex")} ${kept[1].toString("hex")}`);
  regionEnd(region);
}

// --- What counts as answered: bytes, and at least one. Anything else a
// handler returns finishes its CALL with nothing, throws nothing, and is
// not in the number the poll returns; the CALL beside it is answered.
{
  const region = regionMake();
  const client = open(region, mine);
  let requestId = 70n;
  for (const [what, returned] of [
    ["a string", "seven bytes"],
    ["a number", 7],
    ["an object", { length: 10 }],
    ["a promise of bytes", Promise.resolve(resultOf(1n))],
    ["an empty Buffer", Buffer.alloc(0)],
    ["an empty Uint8Array", new Uint8Array(0)],
    // Its length counts elements, not bytes: it is not bytes.
    ["a Uint16Array", new Uint16Array(resultOf(1n, 16).buffer.slice(0, 16))],
  ] as Array<[string, unknown]>) {
    reclaim(region, 0);
    reclaim(region, 1);
    const bad = requestId;
    requestId += 2n;
    const unanswered = publish(region, 0, mine, bad);
    const answered = publish(region, 1, mine, bad + 1n);
    let ran = 0;
    let count = 0;
    const thrown = thrownBy(() => {
      count = pollWith(client, (_slot, _func, id) => {
        ran += 1;
        return id === bad ? returned : resultOf(id);
      });
    });
    check(`${what} returned: not counted as answered, and nothing thrown`,
      ran === 2 && count === 1 && thrown === "", `${ran} run, ${count} counted; ${thrown}`);
    check(`${what} returned: its CALL is finished with nothing, and the next with its answer`,
      word(region, 0, HandoffRegion.done) === unanswered && responseLen(region, 0) === 0 &&
        word(region, 1, HandoffRegion.done) === answered && responseLen(region, 1) === 10);
    if (thrown !== "") poll(client);
  }

  // Nothing at all has no length to check (`answerChecked`): thrown.
  for (const returned of [undefined, null]) {
    reclaim(region, 0);
    reclaim(region, 1);
    const unanswered = publish(region, 0, mine, requestId);
    requestId += 1n;
    const thrown = thrownBy(() => pollWith(client, () => returned));
    check(`${returned} returned: the poll throws`,
      thrown === `Cannot read properties of ${returned} (reading 'length')`, thrown);
    check(`${returned} returned: its CALL is finished with nothing`,
      word(region, 0, HandoffRegion.done) === unanswered && responseLen(region, 0) === 0);
  }
  check("a poll that finds no CALL counts none", pollWith(client, () => null) === 0);

  // The native code's own refusal, which a poll never meets.
  const handle = handleOpen(region, other);
  reclaim(region, 0);
  const given = publish(region, 0, other, requestId);
  const call = callMake();
  addon.take(handle, call);
  const thrown = thrownBy(() => addon.finish(handle, call, "seven bytes"));
  check("the native finish given what is not bytes: finished with nothing, and thrown",
    thrown === "finish: the answer is a Uint8Array" &&
      word(region, 0, HandoffRegion.done) === given && responseLen(region, 0) === 0, thrown);
  regionEnd(region);
}

// --- The native calls themselves: what `take` writes, the ways to finish
// with nothing, and a CALL that is not held.
{
  const region = regionMake();
  const handle = handleOpen(region, mine);
  const call = callMake().fill(9n);
  check("no CALL: null, the ticket 0, and the wait is a few milliseconds at most",
    addon.take(handle, call) === null && call[0] === 0n && call[5]! <= 1n, call.join());
  publish(region, 2, mine, 80n, "route_prefetch", new Uint8Array([5, 6]));
  const frame = addon.take(handle, call) as Buffer;
  check("a request's CALL: its args, from their first byte, and no name",
    frame.equals(Buffer.from([5, 6])), frame.toString("hex"));
  check("its ticket, request id, function, slot, no name's length, 0", call[0] !== 0n &&
    call.subarray(1).join() === "80,5,2,0,0", call.join());
  check("held, and not given up", addon.stopped(handle, call) === false);
  region.server.writeBigUInt64LE(word(region, 2, HandoffRegion.assignment),
    header(2) + HandoffRegion.cancel);
  check("given up by the server: stopped", addon.stopped(handle, call) === true);

  for (const [what, nothing] of [["null", null], ["undefined", undefined]] as const) {
    reclaim(region, 0);
    const assignment = publish(region, 0, mine, what === "null" ? 81n : 82n);
    const own = callMake();
    addon.take(handle, own);
    check(`finished with ${what}: with nothing, and nothing thrown`,
      addon.finish(handle, own, nothing) === undefined &&
        word(region, 0, HandoffRegion.done) === assignment && responseLen(region, 0) === 0);
    const before = word(region, 0, HandoffRegion.done);
    for (const [again, answer] of [
      ["nothing", null], ["an answer", resultOf(own[1]!)], ["another's answer", resultOf(99n)],
      ["too long an answer", new Uint8Array(frameMax + 1)], ["no bytes at all", "text"],
    ] as const) {
      const thrown = thrownBy(() => addon.finish(handle, own, answer));
      check(`finished again, with ${again}: throws, and stores nothing`, thrown ===
        "finish: the CALL of this ticket is not held: it was finished, or was never this " +
        "process's" && word(region, 0, HandoffRegion.done) === before &&
        responseLen(region, 0) === 0, thrown || "nothing thrown");
    }
    const asked = thrownBy(() => addon.stopped(handle, own));
    check("stopped, of a finished CALL: throws", asked === "stopped: the CALL of this ticket is " +
      "not held: it was finished, or was never this process's", asked);
  }

  // `call` is asked for as bytes: any view with room for the words, at an
  // address a word can have. The SDK gives a BigUint64Array.
  const held = word(region, 2, HandoffRegion.done);
  for (const [name, args] of [
    ["take", []], ["finish", [null]], ["stopped", []],
  ] as Array<[string, unknown[]]>) {
    const words = name === "take" ? 6 : 2;
    for (const [what, wrong] of [
      ["a BigUint64Array too short", new BigUint64Array(words - 1)],
      ["48 bytes at an odd offset", new Uint8Array(new ArrayBuffer(64), 1, 48)],
      ["a plain array", new Array(words).fill(1n)], ["an object", {}],
      ["an ArrayBuffer", new ArrayBuffer(48)], ["a number", 7], ["null", null],
    ] as Array<[string, unknown]>) {
      const thrown = thrownBy(() => addon[name](handle, wrong, ...args));
      check(`${name} with ${what} for \`call\` throws, and finishes nothing`,
        thrown === `${name}: \`call\` is a BigUint64Array of at least ${words} words` &&
          word(region, 2, HandoffRegion.done) === held, thrown || "nothing thrown");
    }
  }
  addon.finish(handle, call, null);
  regionEnd(region);
}

// --- A `call` whose request id was written over: the core goes by the
// ticket, and what is thrown names the request id the take gave, never the
// one that was written.
{
  const region = regionMake();
  const handle = handleOpen(region, mine);
  const call = callMake();
  const first = publish(region, 0, mine, 11n);
  addon.take(handle, call);
  call[1] = 99n;
  const stored = thrownBy(() => addon.finish(handle, call, resultOf(11n)));
  check("the ticket's own answer under another request id: stored, nothing thrown",
    stored === "" && word(region, 0, HandoffRegion.done) === first &&
      responseLen(region, 0) === 10, stored || `${responseLen(region, 0)} bytes`);

  const second = publish(region, 1, mine, 12n);
  addon.take(handle, call);
  call[1] = 99n;
  const refused = thrownBy(() => addon.finish(handle, call, resultOf(99n)));
  check("an answer to the request id that was written: refused by the CALL's own id",
    refused === "finish: a result that does not begin with the request id of its CALL (12): " +
      "not written, and the CALL is finished with nothing" &&
      word(region, 1, HandoffRegion.done) === second && responseLen(region, 1) === 0,
    refused || "nothing thrown");
  regionEnd(region);
}

// --- One thread of a process reaches regions, the first that loaded the
// native code. A second thread loads it all the same and renders a page
// with it, and is told so where it would open a region.
{
  const root = new URL("../src/", import.meta.url).href;
  const loader = pathToFileURL(createRequire(import.meta.url).resolve("tsx/esm/api")).href;
  // The thread asks for the TypeScript loader itself: a Worker is not given
  // the one of the thread that started it.
  const thread = `
    import { parentPort } from "node:worker_threads";
    import { register } from ${JSON.stringify(loader)};
    register();
    const { pageMake, pageSeal } = await import(${JSON.stringify(root + "items.ts")});
    const { addonChecked, nativeAbout, shmAddon } =
      await import(${JSON.stringify(root + "shm_client.ts")});
    const page = pageMake();
    page.html("<p>rendered</p>", {});
    let said = pageSeal(page)[0].text + "|";
    try {
      addonChecked(shmAddon()).openRequests("/none", 7n, nativeAbout);
      said += "opened";
    } catch (e) { said += e.message; }
    parentPort.postMessage(said);
  `;
  const threadFile = `${tmpdir()}/shm-poll-test-thread-${process.pid}.mjs`;
  writeFileSync(threadFile, thread);
  const script = `
    import { Worker } from "node:worker_threads";
    import { shmAddon } from ${JSON.stringify(root + "shm_client.ts")};
    shmAddon();
    const worker = new Worker(${JSON.stringify(threadFile)});
    worker.on("message", (said) => { process.stdout.write(said); });
  `;
  const mainFile = `${tmpdir()}/shm-poll-test-main-${process.pid}.mts`;
  writeFileSync(mainFile, script);
  const child = spawnSync(process.execPath, ["--import", "tsx", mainFile], { encoding: "utf8" });
  unlinkSync(threadFile);
  unlinkSync(mainFile);
  check("a second thread renders a page, and is refused at openRequests, in a sentence",
    child.status === 0 && child.stdout === "<p>rendered</p>|the server's shared memory is one " +
      "thread's in a process, the first that loaded Kissly's native code, and this is " +
      "another: call from that thread", `${child.status}: ${child.stdout}${child.stderr}`);
}

// --- A poll takes until no CALL is left, and at most one for each slot,
// though the server gives the next as each is finished: the process's loop
// is never held for longer.
{
  const region = regionMake();
  const client = open(region, mine);
  let requestId = 130n;
  const give = (slot: number) => {
    reclaim(region, slot);
    publish(region, slot, mine, requestId);
    requestId += 1n;
  };
  const slots: number[] = [];
  // The slot finished before this one is given its next CALL; at most ten
  // in all, so that a poll with no end ends.
  const answer: Handler = (slot, _func, id) => {
    if (slots.length > 0 && slots.length < 10) give(slots.at(-1)!);
    slots.push(slot);
    return resultOf(id);
  };
  // Idle first, so that the wait of the poll before is not 0 already.
  await new Promise((resolve) => setTimeout(resolve, 12));
  poll(client);
  check("idle before a full poll: 1 ms", client.waitMs === 1, String(client.waitMs));
  for (let slot = 0; slot < slotCount; slot++) give(slot);
  const first = pollWith(client, answer);
  check(`a poll runs ${slotCount} CALLs at most, one for each slot`, first === slotCount &&
    slots.join() === "0,1,2,3", `${first}: ${slots.join()}`);
  check("and the next poll is not waited for", client.waitMs === 0, String(client.waitMs));
  check("it goes on where the first stopped", pollWith(client, answer) === slotCount &&
    slots.join() === "0,1,2,3,0,1,2,3", slots.join());
  regionEnd(region);
}

// --- How long to wait for the next poll is the core's to say: not at all
// after a CALL, a millisecond once none came for ten.
{
  const region = regionMake();
  const client = open(region, mine);
  // Under ten milliseconds since the CALL, on a machine that may be busy:
  // one of a few tries is.
  let waited = -1;
  for (let i = 0; i < 20 && waited !== 0; i++) {
    reclaim(region, 0);
    publish(region, 0, mine, 140n + BigInt(i));
    poll(client);
    waited = client.waitMs;
  }
  check("after a CALL: no wait", waited === 0, String(waited));
  await new Promise((resolve) => setTimeout(resolve, 12));
  poll(client);
  check("after ten milliseconds without one: 1 ms", client.waitMs === 1, String(client.waitMs));
  regionEnd(region);
}

// --- The number a handler is given for its CALL's function. The three
// that JavaScript answers are held to its own table (dispatch.ts,
// callFunctions); the first four are names it answers no CALL of, and
// their numbers are written in native/shm.c (func_name_index) and here.
{
  const region = regionMake();
  const client = open(region, mine);
  const numbers: Array<[string, number]> = [
    ["route", 0], ["prefetch", 1], ["handle", 2], ["render", 3],
    ...Object.entries(callFunctions),
    ["handle_rendes", -1], ["rout", -1], ["Route", -1],
  ];
  check("the functions JavaScript answers", Object.keys(callFunctions).join() ===
    "handle_render,route_prefetch,submitted_prefetch", Object.keys(callFunctions).join());
  let requestId = 90n;
  for (const [name, expected] of numbers) {
    reclaim(region, 0);
    requestId += 1n;
    publish(region, 0, mine, requestId, name);
    const given: number[] = [];
    pollWith(client, (_slot, func, id) => {
      given.push(func);
      return resultOf(id);
    });
    check(`a CALL of ${name} is function ${expected}`, given.join() === String(expected),
      `given ${given.join()}`);
  }
  regionEnd(region);
}

// --- From inside its own poll, a client is not closed: the CALL that is
// running is finished on it. Each refusal is checked in the handler, for
// what follows a close there would be on a region that is gone.
{
  const region = regionMake();
  const client = open(region, mine);
  const assignment = publish(region, 0, mine, 110n);
  const count = pollWith(client, (_slot, _func, id) => {
    const thrown = thrownBy(() => client.close());
    check("close from inside the client's own poll throws",
      thrown === "ShmClient.close: from inside its own poll", thrown || "nothing thrown");
    return resultOf(id);
  });
  check("the CALL is finished with what its handler returned", count === 1 &&
    word(region, 0, HandoffRegion.done) === assignment && responseLen(region, 0) === 10);
  publish(region, 1, mine, 111n);
  check("the client runs the next CALL", poll(client).join() === "111");
  regionEnd(region);
}

// --- Nor is it polled again from there: a CALL that waits is the outer
// poll's to run. Another region is polled as from anywhere.
{
  const region = regionMake();
  const beside = regionMake();
  const client = open(region, mine);
  const clientBeside = open(beside, mine);
  const first = publish(region, 0, mine, 120n);
  const second = publish(region, 1, mine, 121n);
  const third = publish(beside, 0, mine, 122n);
  const ran = poll(client, (requestId) => {
    if (requestId !== 120n) return resultOf(requestId);
    let inner: bigint[] = [];
    const thrown = thrownBy(() => { inner = poll(client); });
    check("a poll from inside the client's own poll throws, and runs nothing",
      thrown === "ShmClient.poll: from inside its own poll" && inner.length === 0 &&
        word(region, 1, HandoffRegion.done) === 0n, thrown || `nothing thrown, ran ${inner}`);
    let ranBeside: bigint[] = [];
    const refused = thrownBy(() => { ranBeside = poll(clientBeside); });
    check("another region's poll from there runs its CALL, and finishes it",
      ranBeside.join() === "122" && word(beside, 0, HandoffRegion.done) === third &&
        responseLen(beside, 0) === 10, refused);
    check("the CALL that is running is not finished by it",
      word(region, 0, HandoffRegion.done) === 0n);
    return resultOf(requestId);
  });
  check("the outer poll runs both of its CALLs, and finishes each", ran.join() === "120,121" &&
    word(region, 0, HandoffRegion.done) === first && responseLen(region, 0) === 10 &&
    word(region, 1, HandoffRegion.done) === second && responseLen(region, 1) === 10, ran.join());
  regionEnd(region);
  regionEnd(beside);
}

// --- The sidecar's side: it never hands the poll such a result.
{
  let thrown = "";
  try {
    answerChecked(new Uint8Array(frameMax + 1), frameMax);
  } catch (e) {
    thrown = String((e as Error).message);
  }
  check("an answer longer than the slot is thrown before the poll sees it",
    thrown.includes(`an answer of ${frameMax + 1} bytes for a slot of ${frameMax}`), thrown);
  const fits = new Uint8Array(frameMax);
  check("an answer of the slot's size is passed on", answerChecked(fits, frameMax) === fits);
}

// --- The hand-off's vectors (transport_vectors.json): each request case's
// server steps played into a region, and this poll held to the words and
// outcomes of the reference process (src/dte/shm_process.zig). A
// run's answer is given from inside its handler, with what the
// server did while it ran played first; a run whose process never
// finishes leaves the rest of its case to the server.
{
  console.log("the hand-off's vectors:");
  const cases = transportCases("requests");
  cases.forEach((c, n) => {
    const region = transportRegion(`framework-shm-poll-vectors-${process.pid}-${n}`, addon.mmapShm);
    const clients = new Map<string, ShmClient>();
    const client = (id: string) => {
      if (!clients.has(id)) clients.set(id, ShmClient.open(region.name, BigInt(id)));
      return clients.get(id)!;
    };
    let ok = true;
    const expect = (condition: boolean, what: string) => {
      if (!condition && ok) check(`${c.name}: ${what}`, false);
      if (!condition) ok = false;
    };
    for (let i = 0; i < c.steps.length; i++) {
      const step = c.steps[i];
      if (step.by !== "process") {
        serverApply(region, step);
        continue;
      }
      expect(step.do === "take", `step ${i} is a take`);
      if (step.outcome !== "run") {
        const ran = poll(client(step.process!), () => {
          throw new Error("not to be run");
        });
        expect(ran.length === 0, `step ${i}: ${step.outcome}, not run`);
        expect(processWordsDiffer(region, step) === "", `step ${i}: ${processWordsDiffer(region, step)}`);
        continue;
      }
      const end = c.steps.findIndex((s, j) => j > i && s.by === "process" && s.process === step.process &&
        (s.do === "answer" || s.do === "finish_nothing"));
      if (end < 0) break;
      let ran: bigint[] = [];
      try {
        ran = poll(client(step.process!), (requestId) => {
          expect(processWordsDiffer(region, step) === "", `step ${i}: taken, nothing stored`);
          expect(String(requestId) === step.request_id, `step ${i}: run ${requestId}`);
          for (let j = i + 1; j < end; j++) serverApply(region, c.steps[j]);
          if (c.steps[end].do === "finish_nothing") throw new Error("finished with nothing");
          return new Uint8Array(Buffer.from(c.steps[end].response!, "hex"));
        });
      } catch (e) {
        expect(c.steps[end].do === "finish_nothing", `step ${i}: ${(e as Error).message}`);
        ran = [BigInt(step.request_id!)];
      }
      expect(ran.join() === step.request_id, `step ${i}: run once`);
      expect(processWordsDiffer(region, c.steps[end]) === "", `step ${end}: ${processWordsDiffer(region, c.steps[end])}`);
      i = end;
    }
    if (ok) check(c.name, true);
    for (const opened of clients.values()) opened.close();
    transportRegionEnd(region);
  });
  check("every request case of the vectors", cases.length >= 9, String(cases.length));
}

// --- Shared memory that is not there: what was asked for, and why.
{
  const refused = (name: string): string => {
    try {
      ShmClient.open(name, 1n);
    } catch (error) {
      return (error as Error).message;
    }
    return "opened";
  };
  const quoted = refused("$SHM");
  check("a variable no shell filled in is said to be that",
    quoted.startsWith("the server's shared memory `$SHM` cannot be opened (openRequests: ") &&
      quoted.includes("/dev/shm/$SHM: it cannot be opened: no server made it") &&
      quoted.includes(`write "$SHM" "$SOCK" in double quotes`), quoted);
  const missing = refused(`framework-none-${process.pid}`);
  check("a region no server made: who makes it",
    missing.includes("the server makes it when it starts") && !missing.includes("quotes"), missing);
}

// --- A machine the native code is not built for is told so, in a sentence.
{
  const said = nativeUnsupported("arm64", "darwin");
  check("a Mac is told that Kissly runs on Linux, and what to use",
    said.startsWith("Kissly runs on Linux") && said.includes("darwin on arm64") &&
      said.includes("a Linux virtual machine") && !said.includes("\n"), said);
}

// --- A process holds 48 regions at once, and is refused the next. A
// handle that is dropped gives its place back when Node collects it: 60
// opened one after another and never closed, each collected before the
// next, all open. Without that the 49th is refused, as when they are held.
{
  const region = regionMake();
  const held_max = 48;
  for (let n = 1; n <= held_max; n++) open(region, BigInt(n));
  const refused = thrownBy(() => open(region, BigInt(held_max + 1)));
  check("48 regions are held, and the 49th is refused", region.opened.length === held_max &&
    refused.startsWith("openRequests: ") &&
    refused.includes(`has ${held_max} cores open, the most`),
    `${region.opened.length} held; ${refused || "nothing thrown"}`);
  regionEnd(region);

  // Closed ones have given their places back, though Node has collected
  // none of them.
  const closed = regionMake();
  let last: any = null;
  const reopened = thrownBy(() => {
    for (let n = 1; n <= 2 * held_max; n++) {
      last = addon.openRequests(`/${closed.name}`, mine, nativeAbout).region;
      addon.closeRegion(last);
    }
  });
  check("96 regions opened, each closed before the next: every open succeeds", reopened === "",
    reopened);
  const told = thrownBy(() => addon.take(last, callMake()));
  check("and a closed one is still told as closed", told === "take: the region is closed", told);
  regionEnd(closed);

  setFlagsFromString("--expose-gc");
  const collect = runInNewContext("gc") as () => void;
  const dropped = regionMake();
  const opens = 60;
  let opened = 0;
  let thrown = "";
  while (opened < opens && thrown === "") {
    thrown = thrownBy(() => {
      addon.openRequests(`/${dropped.name}`, BigInt(opened + 1), nativeAbout);
    });
    if (thrown === "") opened += 1;
    collect();
    // Node closes what was collected from its event loop.
    await new Promise((resolve) => setImmediate(resolve));
  }
  check("60 handles dropped and collected, none closed by hand: every open succeeds",
    opened === opens, `${opened} opened, then: ${thrown}`);
  regionEnd(dropped);
}

// --- A handle is of one role: a request's CALL has no QUERY, no reply,
// and nobody waits for its slot to be collected.
{
  const region = regionMake();
  const handle = handleOpen(region, mine);
  const assignment = publish(region, 0, mine, 90n);
  const call = callMake();
  addon.take(handle, call);
  for (const [name, args] of [
    ["query", [resultOf(90n, 16)]], ["reply", []], ["collected", []],
  ] as Array<[string, unknown[]]>) {
    const thrown = thrownBy(() => addon[name](handle, call, ...args));
    check(`${name} on a handle of openRequests throws`,
      thrown === `${name}: a handle of openRequests`, thrown || "nothing thrown");
  }
  check("and stored nothing: the CALL is finished with its answer",
    word(region, 0, HandoffRegion.turn) === 0n && word(region, 0, HandoffRegion.done) === 0n &&
      addon.finish(handle, call, resultOf(90n)) === undefined &&
      word(region, 0, HandoffRegion.done) === assignment && responseLen(region, 0) === 10);
  regionEnd(region);
}

// --- The loop waits exactly as long as the core says: each look schedules
// the next at once when the core's wait is 0, and after the core's number
// of milliseconds when it is not. The timers are recorders here, and the
// test makes each look by hand: what is compared is what the loop asked
// for, not how long it took.
{
  const region = regionMake();
  const client = open(region, mine);
  client.setDispatchHandler((_slot, _func, requestId) => resultOf(requestId));
  const real = { setImmediate: globalThis.setImmediate, setTimeout: globalThis.setTimeout };
  const scheduled: Array<{ look: () => void; how: string }> = [];
  const wrong: string[] = [];
  /** The next look, and the wait the core said after it (-1: no look). */
  const step = (): number => {
    const next = scheduled.shift();
    if (next === undefined) return -1;
    next.look();
    const wait = client.waitMs;
    const told = wait === 0 ? "setImmediate" : `setTimeout ${wait}`;
    const how = scheduled.map((one) => one.how).join(" and ") || "nothing";
    if (how !== told) wrong.push(`the core said ${wait}, the loop scheduled ${how}`);
    return wait;
  };
  /** A CALL, and the look that finds it. */
  const answer = (requestId: bigint): { wait: number; done: boolean } => {
    reclaim(region, 0);
    const assignment = publish(region, 0, mine, requestId);
    const wait = step();
    return { wait, done: word(region, 0, HandoffRegion.done) === assignment };
  };
  try {
    Object.assign(globalThis, {
      setImmediate: (look: () => void) => { scheduled.push({ look, how: "setImmediate" }); },
      setTimeout: (look: () => void, ms: number) => {
        scheduled.push({ look, how: `setTimeout ${ms}` });
      },
    });
    client.startPolling();
    check("the loop's first look is scheduled at once",
      scheduled.map((one) => one.how).join() === "setImmediate");
    // On a busy machine the look may end ten milliseconds after its CALL:
    // one of a few tries does not.
    let busy = { wait: -1, done: false };
    for (let i = 0; i < 20 && busy.wait !== 0; i++) busy = answer(160n + BigInt(i));
    check("a look of the loop answers a CALL, and the core says no wait",
      busy.done && busy.wait === 0, String(busy.wait));
    // Past the ten milliseconds, with no turn of the event loop.
    Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, 12);
    const idle = [step(), step()];
    check("idle, the core says to wait", idle.join() === "1,1", idle.join());
    check("the look after a wait answers a CALL", answer(190n).done);
  } finally {
    Object.assign(globalThis, real);
  }
  check("after every look the loop scheduled one more, as the core said",
    wrong.length === 0, wrong.join("; "));
  regionEnd(region);
}

// --- The loop a sidecar runs: it answers what waits, sleeps when nothing
// does, and answers again. It ends with its process, so it is the last
// test here.
{
  const region = regionMake();
  const client = open(region, mine);
  client.setDispatchHandler((_slot, _func, requestId) => resultOf(requestId));
  client.startPolling();
  const answered = async (assignment: bigint): Promise<boolean> => {
    for (let i = 0; i < 5_000; i++) {
      if (word(region, 0, HandoffRegion.done) === assignment) return true;
      await new Promise((resolve) => setTimeout(resolve, 1));
    }
    return false;
  };
  check("the loop answers a CALL", await answered(publish(region, 0, mine, 150n)));
  reclaim(region, 0);
  await new Promise((resolve) => setTimeout(resolve, 50));
  check("with none for a while, it waits between looks", client.waitMs === 1,
    String(client.waitMs));
  check("and answers the next", await answered(publish(region, 0, mine, 151n)));
  unlinkSync(`/dev/shm/${region.name}`);
}

if (failed > 0) {
  console.error(`\n${failed} request poll test(s) failed.`);
  process.exit(1);
}
console.log("\nAll request poll tests passed.");
process.exit(0);
