// A process of the handlers, for the tests in which the real server's
// bus is on the other side (src/project_tests_handoff.zig): the native
// poll (native/shm.c, pollRequests), as the sidecar loads it, on the
// region a test made, answering its CALLs. No test of its own.
//
// What a CALL's handler does is the first byte of its args:
//   e  answers with the rest of its args (an echo)
//   w  says that it runs (the file `running`), waits to be told to go on
//      (the file `go`), then answers as `e`; keeps its args and its answer
//   s  writes over everything the `w` before it kept, then answers as `e`
//   r  answers with what reached it: its args' length, how many bytes of
//      the memory behind them are not its args, and how many bytes of
//      that memory are 0xAA
//   x  answers as `e`, and the process ends
//
// An answer is `[0x11][request id: u64 BE][0x00][payload]`.
//
// Run: npx tsx packages/ts/test/handoff_process.ts <region> <process id> <folder>

import { existsSync, writeFileSync } from "node:fs";
import { HandoffRegion } from "../src/protocol_generated.ts";
import { shmAddon } from "../src/shm_client.ts";

const [regionName, processText, folder] = process.argv.slice(2);
if (!regionName || !processText || !folder) {
  console.error("usage: handoff_process.ts <region> <process id> <folder>");
  process.exit(2);
}

const addon = shmAddon();
const client = addon.openRequests(`/${regionName}`, BigInt(processText), HandoffRegion);

// What a process waits at most for its test: a test that died leaves no
// process behind for longer.
const lifeMaxMs = 120_000;
const started = Date.now();
const sleeper = new Int32Array(new SharedArrayBuffer(4));

function sleepOneMs(): void {
  Atomics.wait(sleeper, 0, 0, 1);
  if (Date.now() - started > lifeMaxMs) {
    console.error("handoff_process: its test never ended it");
    process.exit(3);
  }
}

function answerOf(requestId: bigint, payload: Uint8Array): Buffer {
  const answer = Buffer.alloc(10 + payload.length);
  answer[0] = 0x11;
  answer.writeBigUInt64BE(requestId, 1);
  answer[9] = 0;
  answer.set(payload, 10);
  return answer;
}

let kept: { args: Buffer; answer: Buffer } | null = null;
let ended = false;

function handler(_slot: number, _func: number, requestId: bigint, args: Buffer): Buffer {
  const what = String.fromCharCode(args[0]);
  const echo = (): Buffer => answerOf(requestId, args.subarray(1));
  switch (what) {
    case "e":
      return echo();
    case "w": {
      writeFileSync(`${folder}/running`, "");
      while (!existsSync(`${folder}/go`)) sleepOneMs();
      kept = { args, answer: echo() };
      return kept.answer;
    }
    case "s": {
      if (kept === null) throw new Error("handoff_process: `s` with nothing kept");
      new Uint8Array(kept.args.buffer).fill(0xee);
      new Uint8Array(kept.answer.buffer).fill(0xee);
      return echo();
    }
    case "r": {
      const behind = new Uint8Array(args.buffer);
      let marked = 0;
      for (const byte of behind) if (byte === 0xaa) marked += 1;
      const report = Buffer.alloc(12);
      report.writeUInt32BE(args.length, 0);
      report.writeUInt32BE(behind.length - args.length, 4);
      report.writeUInt32BE(marked, 8);
      return answerOf(requestId, report);
    }
    case "x":
      ended = true;
      return echo();
    default:
      throw new Error(`handoff_process: no handler '${what}'`);
  }
}

writeFileSync(`${folder}/ready`, "");
while (!ended) {
  if (addon.pollRequests(client, handler) === 0) sleepOneMs();
}
