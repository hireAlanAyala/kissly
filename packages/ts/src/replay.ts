// Replay: the project's handlers, as they are now, given a recorded
// CALL again (docs/internal/decision-failure-record.md, "Replay").
//
// The server's `replay` command reads the record, refuses what cannot
// be replayed, and starts this process with two pipes: the recorded
// CALLs come in on standard input, and the answers go out on the file
// descriptor `TIGER_WEB_REPLAY_FD` names. Standard output and error are
// the developer's terminal: what the handlers print, and the stack of
// what they throw, appear there between the server's lines.
//
// A CALL is answered by `sidecarDispatch` (dispatch.ts), the function
// the live sidecar answers its CALLs with: the same checks at load, the
// same guard on the clock and randomness (ambient.ts), the same phases.
// Nothing here opens shared memory or a database, applies a write or
// runs a worker: the answer is bytes, compared by the server with the
// recorded ones. An operation a worker submitted is replayed as any
// other: its submitted_prefetch CALL, then its handle_render.
//
// Each frame, both ways, is [len: u32 LE][frame]. The first frame this
// process writes is a READY (the live sidecar's, `buildReadyFrame`):
// the protocol version and the registry checksum of the handlers it
// loaded, which the server checks against the record before it sends
// a CALL, and the fingerprint of its code (fingerprint.ts), which the
// server compares with the record's to say whether a different answer
// comes from changed handlers. It states the build's digest of the
// generated table too, as the live sidecar does; replay does not
// compare it (a recorded CALL is given to the handlers as they are now,
// and the registry is what must agree). Its role is a request
// process's: the CALLs it answers are the ones a request process does.

import { readSync, writeSync } from "node:fs";
import {
  buildReadyFrame, failure_text_max, frame_max, ProcessRole, ready_frame_size, registryChecksum,
  ResultFlag,
} from "./protocol_generated.js";
import { callFunctions, type AnswerCall } from "./dispatch.js";
import { failureDataWrite } from "./failure.js";
import { leftInRequests, leftWords } from "./left.js";
import { ownPaths, projectDirectory } from "./place.js";

/** The environment variable that names the descriptor answers go to. */
export const replay_fd_variable = "TIGER_WEB_REPLAY_FD";

/** Set to 1 by `tiger-web check`, and by `replay` of a record it left
 *  (cli.zig): `replayServe`, `leftFails`. */
export const left_fails_variable = "TIGERWEB_LEFT_PROMISE_FAILS";

/** The process a READY names. Replay's is never a live sidecar's: no
 *  server gives it work by this number. */
const replay_process_id = 1n;

/** A CALL frame's parts: [tag 0x10][request_id: u64 BE][name_len: u16
 *  BE][name][args]. */
export interface CallRead {
  requestId: bigint;
  /** The function by its index (`callFunctions`); -1 for one no
   *  sidecar answers, which the dispatch refuses as the native poll's
   *  index would be. */
  funcIndex: number;
  name: string;
  args: Uint8Array;
}

const call_tag = 0x10;
const call_header_size = 1 + 8 + 2;

/** Read a CALL frame, as the native poll reads one from a slot. Throws
 *  on bytes that are not one. */
export function callFrameRead(frame: Uint8Array): CallRead {
  if (frame.length < call_header_size || frame[0] !== call_tag) {
    throw new Error(`not a CALL frame (${frame.length} bytes)`);
  }
  const dv = new DataView(frame.buffer, frame.byteOffset, frame.byteLength);
  const requestId = dv.getBigUint64(1, false);
  const nameLength = dv.getUint16(9, false);
  if (call_header_size + nameLength > frame.length) {
    throw new Error(`a CALL frame of ${frame.length} bytes names a function of ${nameLength}`);
  }
  const name = new TextDecoder().decode(frame.subarray(call_header_size, call_header_size + nameLength));
  return {
    requestId,
    funcIndex: Object.hasOwn(callFunctions, name) ? callFunctions[name] : -1,
    name,
    args: frame.subarray(call_header_size + nameLength),
  };
}

/** The READY payload replay begins with: the version this SDK speaks,
 *  the checksum of the registry the handlers were loaded with, the
 *  fingerprint of the code it loaded, and the digest of the build its
 *  generated table is of (stated, not compared). */
export function replayHello(
  operationValues: Record<string, number>, buildDigest: bigint, handlersFingerprint: bigint,
): Uint8Array {
  const payload = new Uint8Array(ready_frame_size);
  buildReadyFrame(
    payload, registryChecksum(operationValues), replay_process_id, handlersFingerprint,
    buildDigest, ProcessRole.requests);
  return payload;
}

/** Answer one recorded CALL frame. */
export function replayAnswer(answer: AnswerCall, frame: Uint8Array): Uint8Array {
  const call = callFrameRead(frame);
  return answer(call.funcIndex, call.requestId, call.args);
}

/** What replay prints when a CALL fails: the reason, which names the
 *  handler's line, then the stack of what was thrown, when something was,
 *  its files named as the project's own. The live sidecar prints the
 *  reason alone, for a log. */
export function replayReport(reason: string, error: unknown): void {
  console.error(reason);
  const stack = (error as any)?.stack;
  if (typeof stack !== "string") return;
  const frames = stack.split("\n").filter((line) => /^\s+at /.test(line)).join("\n");
  if (frames !== "") console.error(ownPaths(frames, projectDirectory()));
}

/** A RESULT before its data: [tag][request_id: u64 BE][flag]. */
const result_prefix_size = 1 + 8 + 1;

/** The answer in place of one whose handler left a promise that failed
 *  (left.ts): a failure of the action's, as a throw is. */
function leftAnswer(answer: Uint8Array, reason: unknown): Uint8Array {
  const result = new Uint8Array(result_prefix_size + 1 + failure_text_max);
  // The tag and the request's id are the answer's own.
  result.set(answer.subarray(0, result_prefix_size - 1));
  result[result_prefix_size - 1] = ResultFlag.failure;
  const text = new TextEncoder().encode(leftWords(reason));
  return result.subarray(0, failureDataWrite(result, result_prefix_size, "threw", text));
}

/** Write the READY, then answer every CALL read from `input` on
 *  `output`, until `input` ends. `leftFails`: a CALL whose handler left a
 *  promise that failed is answered as one that threw (`tiger-web check`,
 *  where a test is to fail); else it is said, and the answer is the
 *  handler's, as the live sidecar does. */
export async function replayServe(
  answer: AnswerCall, hello: Uint8Array, input: number, output: number, leftFails: boolean,
): Promise<void> {
  let left: { reason: unknown } | null = null;
  if (leftFails) {
    process.on("unhandledRejection", (reason) => { left ??= { reason }; });
  } else {
    leftInRequests();
  }
  frameWrite(output, hello);
  const lengthBytes = new Uint8Array(4);
  const frame = new Uint8Array(frame_max);
  for (;;) {
    if (!readFull(input, lengthBytes)) return;
    const length = new DataView(lengthBytes.buffer).getUint32(0, true);
    if (length > frame_max) throw new Error(`a frame of ${length} bytes; the most is ${frame_max}`);
    if (!readFull(input, frame.subarray(0, length))) {
      throw new Error(`the input ended inside a frame of ${length} bytes`);
    }
    left = null;
    const answered = replayAnswer(answer, frame.subarray(0, length));
    // A turn of the loop: what the handler left runs on, and Node tells
    // of a promise that failed before the answer goes.
    await new Promise((resolve) => setImmediate(resolve));
    const found = left as { reason: unknown } | null;
    frameWrite(output, found === null ? answered : leftAnswer(answered, found.reason));
  }
}

function frameWrite(output: number, frame: Uint8Array): void {
  const length = new Uint8Array(4);
  new DataView(length.buffer).setUint32(0, frame.length, true);
  writeFull(output, length);
  writeFull(output, frame);
}

function writeFull(fd: number, bytes: Uint8Array): void {
  let done = 0;
  while (done < bytes.length) done += writeSync(fd, bytes, done, bytes.length - done);
}

/** Fill `into`; false when the input ended before its first byte. */
function readFull(fd: number, into: Uint8Array): boolean {
  let done = 0;
  while (done < into.length) {
    const read = readSync(fd, into, done, into.length - done, null);
    if (read === 0) {
      if (done === 0) return false;
      throw new Error(`the input ended after ${done} of ${into.length} bytes`);
    }
    done += read;
  }
  return true;
}
