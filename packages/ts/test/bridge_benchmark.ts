// Node's half of the sidecar bridge, measured by itself: a CALL taken and
// answered by the request loop's client over the real addon (ShmClient.poll,
// shm_client.ts; `take` and `finish`, native/shm.c), with a fixed page and
// no handler. What it costs beyond this is the handler's
// and the SDK's, not the bridge's.
//
// The Zig half and the server's are src/bridge_benchmark.zig, which says
// what the parts are; the sizes and the names are the same there:
//
//   bridge_node_take_<size>     from the poll's start to the handler
//   bridge_node_answer_<size>   from the handler's return to the poll's end
//
// The test plays the server, as shm_poll_test.ts does: it makes a region
// in /dev/shm, publishes a CALL in each of its slots, and times one poll,
// which takes and answers them all. Publishing is not timed.
//
// How it is timed: elapsed time (process.hrtime), since Node gives no
// processor time for a thread on the versions the SDK supports. A sample
// is several polls; of 35 samples the third fastest is reported, as
// src/dte/bench.zig does, which passes over the samples another process
// interrupted. The two parts cannot be told apart without reading the
// clock inside the handler, and a reading costs as much as a small take.
// So the whole is measured with no reading inside it, and divided by what
// a second run, one CALL a poll with readings inside, says each part's
// share is.
//
// Run: npx tsx packages/ts/test/bridge_benchmark.ts [--benchmark]
// Without --benchmark it is a smoke run: few samples, and nothing printed
// but its checks. (Linux: /dev/shm)

import { unlinkSync, writeFileSync } from "node:fs";
import { crcFrame } from "../src/shm_layout.ts";
import { ShmClient, shmAddon } from "../src/shm_client.ts";
import { buildCallFrame, frame_max, HandoffRegion } from "../src/protocol_generated.ts";

const benchmark = process.argv.includes("--benchmark");

/** The sizes of src/bridge_benchmark.zig: the CALL's args and the page. */
const sizes = [
  { name: "small", call: 200, answer: 300 },
  { name: "medium", call: 2048, answer: 4096 },
  { name: "large", call: 16384, answer: 32768 },
] as const;
type Size = (typeof sizes)[number];

const samples = benchmark ? 35 : 8;
const pollsPerSample = benchmark ? 16 : 1;
const pollsStamped = benchmark ? 4000 : 8;
const pollsWarm = benchmark ? 2000 : 2;

const slotCount = 8;
const slotSize = HandoffRegion.blockSize + frame_max * 2;
const regionSize = HandoffRegion.regionHeaderSize + slotCount * slotSize;
const mine = 0x6272_6964_6765n;
const resultPrefixSize = 10;

let failed = 0;
function check(name: string, ok: boolean, detail = ""): void {
  if (ok) return;
  failed++;
  console.error(`  ${name}: FAILED ${detail}`);
}

/** The server's side of the region, as this test plays it. */
class Server {
  readonly memory: Buffer;
  private next = HandoffRegion.assignmentFirst;
  private requestId = 1n;
  private readonly assignments: bigint[] = new Array(slotCount).fill(0n);

  constructor(readonly name: string) {
    const bytes = Buffer.alloc(regionSize);
    bytes.writeUInt16LE(slotCount, 0);
    bytes.writeUInt32LE(frame_max, 4);
    writeFileSync(`/dev/shm/${name}`, bytes);
    this.memory = shmAddon().mmapShm(`/${name}`, regionSize);
  }

  private header(slot: number): number {
    return HandoffRegion.regionHeaderSize + slot * slotSize;
  }

  /** Publish a CALL in `slot`, as the server does: the slot taken back,
   *  the frame, its length and checksum, the owner, then the assignment. */
  publish(slot: number, args: Uint8Array): void {
    const at = this.header(slot);
    this.memory.writeBigUInt64LE(0n, at + HandoffRegion.assignment);
    const request = this.memory.subarray(at + HandoffRegion.requestAreaOffset, at + slotSize);
    const length = buildCallFrame(request, this.requestId, "handle_render", args);
    this.requestId += 1n;
    this.memory.writeUInt32LE(length, at + HandoffRegion.requestLen);
    this.memory.writeUInt32LE(crcFrame(length, request), at + HandoffRegion.requestCrc);
    this.memory.writeBigUInt64LE(mine, at + HandoffRegion.owner);
    this.assignments[slot] = this.next;
    this.next += HandoffRegion.assignmentStep;
    this.memory.writeBigUInt64LE(this.assignments[slot]!, at + HandoffRegion.assignment);
  }

  /** Whether the process finished `slot`'s CALL with an answer of `length`. */
  answered(slot: number, length: number): boolean {
    const at = this.header(slot);
    return this.memory.readBigUInt64LE(at + HandoffRegion.done) === this.assignments[slot] &&
      this.memory.readUInt32LE(at + HandoffRegion.responseLen) === length;
  }

  end(): void {
    unlinkSync(`/dev/shm/${this.name}`);
  }
}

/** The third fastest: src/dte/bench.zig, `estimate`. */
function estimate(durations: bigint[]): bigint {
  if (durations.length < 8) throw new Error("too few samples for an estimate");
  const sorted = [...durations].sort((a, b) => (a < b ? -1 : a > b ? 1 : 0));
  return sorted[2]!;
}

function measure(server: Server, client: ShmClient, size: Size): { take: bigint; answer: bigint } {
  const args = new Uint8Array(size.call).fill(0x61);
  // The fixed page, in a RESULT that succeeded: [tag][request id][flag][page].
  const result = Buffer.alloc(resultPrefixSize + size.answer, 0x62);
  result[0] = 0x11;
  result[9] = 0x00;

  let entered = 0n;
  let returned = 0n;
  const plain = (_slot: number, _func: number, requestId: bigint, _args: Buffer) => {
    result.writeBigUInt64BE(requestId, 1);
    return result;
  };
  const stamped = (_slot: number, _func: number, requestId: bigint, _args: Buffer) => {
    entered = process.hrtime.bigint();
    result.writeBigUInt64BE(requestId, 1);
    returned = process.hrtime.bigint();
    return result;
  };

  /** One poll that takes and answers `count` CALLs; how long it took. */
  const poll = (count: number, handler: typeof plain): [bigint, bigint] => {
    client.setDispatchHandler(handler);
    for (let slot = 0; slot < count; slot++) server.publish(slot, args);
    const start = process.hrtime.bigint();
    const ran = client.poll();
    const end = process.hrtime.bigint();
    check(`${size.name}: every CALL was run`, ran === count, `${ran} of ${count}`);
    for (let slot = 0; slot < count; slot++) {
      check(`${size.name}: slot ${slot} answered whole`, server.answered(slot, result.length));
    }
    return [start, end];
  };

  for (let i = 0; i < pollsWarm; i++) {
    poll(slotCount, plain);
    poll(1, stamped);
  }

  // The whole, nothing read inside it.
  const durations: bigint[] = [];
  for (let sample = 0; sample < samples; sample++) {
    let sum = 0n;
    for (let i = 0; i < pollsPerSample; i++) {
      const [start, end] = poll(slotCount, plain);
      sum += end - start;
    }
    durations.push(sum);
  }
  const whole = estimate(durations) / BigInt(pollsPerSample * slotCount);

  // Each part's share, one CALL a poll.
  let take = 0n;
  let answer = 0n;
  for (let i = 0; i < pollsStamped; i++) {
    const [start, end] = poll(1, stamped);
    take += entered - start;
    answer += end - returned;
  }
  check(`${size.name}: both parts took time`, take > 0n && answer > 0n);
  const takeShare = (whole * take) / (take + answer);
  return { take: takeShare, answer: whole - takeShare };
}

if (process.platform !== "linux") {
  console.log("bridge_benchmark: skipped, the region is a file of /dev/shm");
} else {
  const server = new Server(`framework-bridge-benchmark-node-${process.pid}`);
  try {
    const client = ShmClient.open(server.name, mine);
    check("the client says the region's slots and frame",
      client.slotCount === slotCount && client.slotDataSize === frame_max);
    for (const size of sizes) {
      const parts = measure(server, client, size);
      if (benchmark && failed === 0) {
        console.error(`bridge_node_take_${size.name} = ${parts.take} ns`);
        console.error(`bridge_node_answer_${size.name} = ${parts.answer} ns`);
      }
    }
    client.close();
  } finally {
    server.end();
  }
  if (failed > 0) {
    console.error(`bridge_benchmark: ${failed} checks failed`);
    process.exitCode = 1;
  } else if (!benchmark) {
    console.log("bridge_benchmark: OK (smoke)");
  }
}
