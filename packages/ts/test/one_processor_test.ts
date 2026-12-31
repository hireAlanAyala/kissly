// The native code gives the processor up after a look that found nothing
// when the process has one processor, and never when it has more
// (src/sidecar_core.zig counts it; src/dte/processor.zig says why).
//
// The answer is read as the native code is loaded, so each case is a
// process of its own, held to its processors by taskset(1). In it the test
// plays the server, as shm_poll_test.ts and worker_slot_test.ts do, and
// counts the looks after which the processor was given up. What it is
// worth is measured on a real server: src/project_tests_one_processor.zig.
//
// Run: npx tsx packages/ts/test/one_processor_test.ts (Linux: /dev/shm)

import { spawnSync } from "node:child_process";
import { readFileSync, unlinkSync, writeFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { crcFrame } from "../src/shm_layout.ts";
import { nativeAbout, shmAddon } from "../src/shm_client.ts";
import { buildCallFrame, frame_max, HandoffRegion } from "../src/protocol_generated.ts";

const frameMax = frame_max;
const mine = 0x1111_2222_3333_4444n;
/** The request id of every CALL here. */
const requestId = 7n;

/** A region of two slots, as the server makes it, and its view of it. A
 *  process that ran the CALL in the first looks on, at the second. */
function regionMake(name: string): Buffer {
  const slotSize = HandoffRegion.blockSize + frameMax * 2;
  const bytes = Buffer.alloc(HandoffRegion.regionHeaderSize + 2 * slotSize);
  bytes.writeUInt16LE(2, 0);
  bytes.writeUInt32LE(frameMax, 4);
  writeFileSync(`/dev/shm/${name}`, bytes);
  return shmAddon().mmapShm(`/${name}`, bytes.length);
}

/** Publish a CALL of `name` to this process, as the server does. */
function publish(server: Buffer, name: string): void {
  const at = HandoffRegion.regionHeaderSize;
  const request = server.subarray(at + HandoffRegion.requestAreaOffset);
  const length = buildCallFrame(request, requestId, name, new Uint8Array([1]));
  server.writeUInt32LE(length, at + HandoffRegion.requestLen);
  server.writeUInt32LE(crcFrame(length, request), at + HandoffRegion.requestCrc);
  server.writeBigUInt64LE(mine, at + HandoffRegion.owner);
  server.writeBigUInt64LE(HandoffRegion.assignmentFirst, at + HandoffRegion.assignment);
}

/** What a process stores for its CALL: [tag][request_id: 8 BE], then
 *  zeros: a RESULT's flag, or a QUERY's id. */
function frameOf(tag: number): Buffer {
  const frame = Buffer.alloc(16);
  frame[0] = tag;
  frame.writeBigUInt64BE(requestId, 1);
  return frame;
}

/** Every look of the process, and whether each gave the processor up. */
function looks(): Record<string, number> {
  const addon = shmAddon();
  const seen: Record<string, number> = {};
  // The native code counts for each region a process opened.
  const look = (handle: unknown, name: string, f: () => void) => {
    const before = addon.processorYields(handle);
    f();
    seen[name] = addon.processorYields(handle) - before;
  };
  const name = `framework-one-processor-test-${process.pid}`;
  try {
    const requests = regionMake(name);
    const { region: handle } = addon.openRequests(`/${name}`, mine, nativeAbout);
    let ran = 0;
    // A poll, as the client's is (shm_client.ts): until none is left.
    const taken = new BigUint64Array(6);
    const poll = () => {
      while (addon.take(handle, taken) !== null) {
        ran += 1;
        addon.finish(handle, taken, frameOf(0x11));
      }
    };
    look(handle, "requests: none", poll);
    publish(requests, "handle_render");
    look(handle, "requests: a CALL", poll);
    if (ran !== 1) throw new Error("the CALL was not run");
    addon.closeRegion(handle);
    unlinkSync(`/dev/shm/${name}`);

    const region = regionMake(name);
    const { region: workers } = addon.openWorkers(`/${name}`, mine, nativeAbout);
    const call = new BigUint64Array(6);
    look(workers, "workers: no run", () => {
      if (addon.take(workers, call) !== null) throw new Error("a run no server gave");
    });
    publish(region, "charge");
    look(workers, "workers: a run", () => {
      if (addon.take(workers, call) === null) throw new Error("the run was not taken");
    });
    look(workers, "workers: no other run", () => {
      if (addon.take(workers, new BigUint64Array(6)) !== null) {
        throw new Error("a run no server gave");
      }
    });
    look(workers, "workers: a query handed over", () => {
      if (!addon.query(workers, call, frameOf(0x12))) {
        throw new Error("the run was stopped");
      }
    });
    look(workers, "workers: its answer not there yet", () => {
      if (addon.reply(workers, call) !== undefined) throw new Error("an answer none gave");
    });
    look(workers, "workers: stopped or not", () => {
      addon.stopped(workers, call);
    });
    addon.closeRegion(workers);
  } finally {
    unlinkSync(`/dev/shm/${name}`);
  }
  return seen;
}

if (process.argv[2] === "looks") {
  process.stdout.write(`${JSON.stringify(looks())}\n`);
  process.exit(0);
}

/** The processors this process may run on: "0-3,8" is five. */
function processorsAllowed(): number[] {
  const status = readFileSync("/proc/self/status", "utf8");
  const list = /^Cpus_allowed_list:\s*(\S+)$/m.exec(status)![1];
  return list.split(",").flatMap((range) => {
    const [first, last = first] = range.split("-").map(Number);
    return Array.from({ length: last - first + 1 }, (_, i) => first + i);
  });
}

function looksOn(processors: number[]): Record<string, number> {
  const child = spawnSync("taskset", [
    "-c", processors.join(","),
    process.execPath, "--import", "tsx", fileURLToPath(import.meta.url), "looks",
  ], { encoding: "utf8" });
  if (child.status !== 0) {
    throw new Error(`on processors ${processors}: ${child.error ?? child.stderr}`);
  }
  // The region's own lines come before.
  return JSON.parse(child.stdout.trim().split("\n").at(-1)!);
}

let failed = 0;
function check(name: string, seen: Record<string, number>, given_up: string[]): void {
  for (const [look, yields] of Object.entries(seen)) {
    const expected = given_up.includes(look) ? 1 : 0;
    if (yields === expected) {
      console.log(`  ${name}: ${look}: OK`);
    } else {
      failed += 1;
      console.error(`  ${name}: ${look}: FAILED: given up ${yields} times, not ${expected}`);
    }
  }
  if (Object.keys(seen).length !== 8) throw new Error("a look was not made");
}

const allowed = processorsAllowed();
check("one processor", looksOn(allowed.slice(0, 1)),
  ["requests: none", "workers: no run", "workers: no other run",
    "workers: its answer not there yet"]);
if (allowed.length > 1) check("two processors", looksOn(allowed.slice(0, 2)), []);

if (failed > 0) {
  console.error(`\n${failed} one-processor test(s) failed.`);
  process.exit(1);
}
console.log("\nAll one-processor tests passed.");
