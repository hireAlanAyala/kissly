// What the native poll does with the request region, under rule H, the
// hand-off (shm_layout.json, handoff_region). The core keeps the rule
// (src/dte/shm_process.zig), and native/shm.c is JavaScript's way to it.
//
// The test plays the server: it makes a region in /dev/shm as the server
// leaves it, writes CALLs, owners and assignment numbers into it, and
// looks at what the poll (pollRequests) ran and stored:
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

import { createRequire } from "node:module";
import { spawnSync } from "node:child_process";
import { unlinkSync, writeFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { setFlagsFromString } from "node:v8";
import { runInNewContext } from "node:vm";
import { callFunctions } from "../src/dispatch.ts";
import { crcFrame } from "../src/shm_layout.ts";
import { buildCallFrame, frame_max, HandoffRegion } from "../src/protocol_generated.ts";
import { answerChecked, nativeAbout, nativeUnsupported, ShmClient } from "../src/shm_client.ts";
import {
  processWordsDiffer, serverApply, transportCases, transportRegion, transportRegionEnd,
} from "./transport_vectors.ts";

const require_ = createRequire(import.meta.url);
const arch = ({ arm64: "aarch64", x64: "x86_64" } as Record<string, string>)[process.arch];
const platform = ({ linux: "linux", darwin: "macos" } as Record<string, string>)[process.platform];
const addon = require_(`../native/dist/${arch}-${platform}/shm.node`);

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

/** `handles`: the processes' of the region that the test opened. */
interface Region { name: string; server: Buffer; next: bigint; handles: any[] }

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
  return { name, server, next: HandoffRegion.assignmentFirst, handles: [] };
}

/** The test is done with the region: every handle on it closed. */
function regionEnd(region: Region): void {
  for (const handle of region.handles) addon.closeRegion(handle);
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

function open(region: Region, processId: bigint): any {
  const handle = addon.openRequests(`/${region.name}`, processId, nativeAbout);
  region.handles.push(handle);
  return handle;
}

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

/** One poll; the request ids it was called back for. */
function poll(
  client: any, answer: (requestId: bigint) => Uint8Array = (id) => resultOf(id),
): bigint[] {
  const ran: bigint[] = [];
  addon.pollRequests(client, (_slot: number, _func: number, requestId: bigint, _args: Buffer) => {
    ran.push(requestId);
    return answer(requestId);
  });
  return ran;
}

// --- A CALL is run by the process its slot names, and finished with done.
{
  const region = regionMake();
  const a0 = publish(region, 0, mine, 10n);
  const a1 = publish(region, 1, other, 11n);
  const a2 = publish(region, 2, mine, 12n);
  const clientMine = open(region, mine);
  const clientOther = open(region, other);
  check("the handle says the region's slots and frame",
    clientMine.slotCount === slotCount && clientMine.frameMax === frameMax);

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

// --- JavaScript generated for one protocol, or one frame size, beside an
// addon built for another: refused at the open, with both numbers.
{
  const { protocol } = nativeAbout;
  for (const role of ["openRequests", "openWorkers"]) {
    for (const [what, about] of [
      ["protocol", { protocol: protocol + 1, frameMax }],
      ["frame size", { protocol, frameMax: frameMax / 4 }],
    ] as const) {
      const region = regionMake();
      let thrown = "";
      try {
        region.handles.push(addon[role](`/${region.name}`, mine, about));
      } catch (e) {
        thrown = String((e as Error).message);
      }
      check(`an addon of another build beside this JavaScript is refused: ${role}, ${what}`,
        thrown.includes(
          `generated for protocol ${about.protocol} and frames of ${about.frameMax} bytes`) &&
          thrown.includes(`of protocol ${protocol} and frames of ${frameMax}:`) &&
          thrown.includes("run `kissly build`, which puts both in place"), thrown || "opened");
      regionEnd(region);
    }
  }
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

  addon.closeRegion(first);
  region.handles.splice(region.handles.indexOf(first), 1);
  publish(region, 0, mine, 18n);
  for (const [name, f] of [
    ["pollRequests", () => poll(first)],
    ["processorYields", () => addon.processorYields(first)],
    ["closeRegion", () => addon.closeRegion(first)],
  ] as const) {
    const thrown = thrownBy(f);
    check(`${name} on a closed handle throws`, thrown === `${name}: the region is closed`,
      thrown || "nothing thrown");
  }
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

// --- A result longer than the slot: nothing of it written, finished with nothing.
{
  const region = regionMake();
  const client = open(region, mine);
  const assignment = publish(region, 0, mine, 40n);
  let thrown = "";
  try {
    poll(client, () => new Uint8Array(frameMax + 1).fill(0x11));
  } catch (e) {
    thrown = String((e as Error).message);
  }
  check("the poll throws",
    thrown.includes(`a result of ${frameMax + 1} bytes for a slot of ${frameMax}`), thrown);
  check("the slot is finished with nothing",
    word(region, 0, HandoffRegion.done) === assignment && responseLen(region, 0) === 0);
  const answerArea = header(0) + HandoffRegion.requestAreaOffset + frameMax;
  check("the slot's answer area is untouched",
    region.server.subarray(answerArea, answerArea + frameMax).every((byte) => byte === 0));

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
    thrown === "pollRequests: a result that does not begin with the request id of its CALL " +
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
// throw's words would not be printed. The process here is killed as the
// poll returns, before Node prints anything.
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
{
  const child = spawnSync(process.execPath,
    ["--import", "tsx", fileURLToPath(import.meta.url), "wrong-id"], { encoding: "utf8" });
  check("an answer with another request's id: the cause is on standard error at the finish",
    child.signal === "SIGKILL" && child.stderr.includes(
      "pollRequests: a result that does not begin with the request id of its CALL (47)"),
    `${child.signal} ${child.stderr}`);
}

// --- A callback that throws: the slot is finished with nothing, the throw goes on.
{
  const region = regionMake();
  const client = open(region, mine);
  const assignment = publish(region, 0, mine, 50n);
  let thrown = "";
  try {
    poll(client, () => {
      throw new Error("handler threw");
    });
  } catch (e) {
    thrown = String((e as Error).message);
  }
  check("the throw reaches the poll's caller", thrown === "handler threw", thrown);
  check("the slot is finished with nothing", word(region, 0, HandoffRegion.done) === assignment);
  regionEnd(region);
}

// --- The args a handler is given are its own: not shared memory.
{
  const region = regionMake();
  const client = open(region, mine);
  publish(region, 0, mine, 60n);
  let kept: Buffer | null = null;
  addon.pollRequests(client, (_s: number, _f: number, requestId: bigint, args: Buffer) => {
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
  const keep = () => addon.pollRequests(client,
    (_slot: number, _func: number, requestId: bigint, args: Buffer) => {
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
    ["undefined", undefined],
    ["null", null],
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
    const count = addon.pollRequests(client, (_slot: number, _func: number, id: bigint) => {
      ran += 1;
      return id === bad ? returned : resultOf(id);
    });
    check(`${what} returned: not counted as answered`, ran === 2 && count === 1,
      `${ran} run, ${count} counted`);
    check(`${what} returned: its CALL is finished with nothing, and the next with its answer`,
      word(region, 0, HandoffRegion.done) === unanswered && responseLen(region, 0) === 0 &&
        word(region, 1, HandoffRegion.done) === answered && responseLen(region, 1) === 10);
  }
  check("a poll that finds no CALL counts none", addon.pollRequests(client, () => null) === 0);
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
    addon.pollRequests(client, (_slot: number, func: number, id: bigint) => {
      given.push(func);
      return resultOf(id);
    });
    check(`a CALL of ${name} is function ${expected}`, given.join() === String(expected),
      `given ${given.join()}`);
  }
  regionEnd(region);
}

// --- From inside its own poll, a region is not closed: the CALL that is
// running is finished on it. Each refusal is checked in the handler, for
// what follows a close there would be on a region that is gone.
{
  const region = regionMake();
  const client = open(region, mine);
  const assignment = publish(region, 0, mine, 110n);
  const count = addon.pollRequests(client, (_slot: number, _func: number, id: bigint) => {
    const thrown = thrownBy(() => addon.closeRegion(client));
    check("closeRegion from inside the region's own poll throws",
      thrown === "closeRegion: from inside the region's own poll", thrown || "nothing thrown");
    return resultOf(id);
  });
  check("the CALL is finished with what its handler returned", count === 1 &&
    word(region, 0, HandoffRegion.done) === assignment && responseLen(region, 0) === 10);
  publish(region, 1, mine, 111n);
  check("the handle runs the next CALL", poll(client).join() === "111");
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
    check("pollRequests from inside the region's own poll throws, and runs nothing",
      thrown === "pollRequests: from inside the region's own poll" && inner.length === 0 &&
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
// run's answer is given from inside the poll's callback, with what the
// server did while it ran played first; a run whose process never
// finishes leaves the rest of its case to the server.
{
  console.log("the hand-off's vectors:");
  const cases = transportCases("requests");
  cases.forEach((c, n) => {
    const region = transportRegion(`framework-shm-poll-vectors-${process.pid}-${n}`, addon.mmapShm);
    const clients = new Map<string, any>();
    const client = (id: string) => {
      if (!clients.has(id)) {
        clients.set(id, addon.openRequests(`/${region.name}`, BigInt(id), nativeAbout));
      }
      return clients.get(id);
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
    for (const opened of clients.values()) addon.closeRegion(opened);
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
  check("48 regions are held, and the 49th is refused", region.handles.length === held_max &&
    refused.startsWith("openRequests: ") &&
    refused.includes(`has ${held_max} cores open, the most`),
    `${region.handles.length} held; ${refused || "nothing thrown"}`);
  regionEnd(region);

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

// --- A handle is of one role: a poll takes requests, and the worker
// calls a worker's runs.
{
  const region = regionMake();
  const client = open(region, mine);
  publish(region, 0, mine, 90n);
  const taken = thrownBy(() => addon.takeWorker(client));
  check("takeWorker on a handle of openRequests throws",
    taken === "takeWorker: a handle of openRequests", taken);
  const held = thrownBy(() => addon.workerHeld(client, 0, 128n));
  check("a worker call on a handle of openRequests throws",
    held === "workerHeld: a handle of openRequests", held);
  check("and the CALL that waited is the poll's to run", poll(client).join() === "90");
  regionEnd(region);

  const workers = regionMake();
  const handle = addon.openWorkers(`/${workers.name}`, mine, nativeAbout);
  const polled = thrownBy(() => addon.pollRequests(handle, () => resultOf(1n)));
  check("pollRequests on a handle of openWorkers throws",
    polled === "pollRequests: a handle of openWorkers", polled);
  addon.closeRegion(handle);
  unlinkSync(`/dev/shm/${workers.name}`);
}

if (failed > 0) {
  console.error(`\n${failed} request poll test(s) failed.`);
  process.exit(1);
}
console.log("\nAll request poll tests passed.");
