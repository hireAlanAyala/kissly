// A failure, as a RESULT with the failure flag carries it (protocol 28,
// src/framework/protocol.zig, `Failure`):
//
//   [class: u8][place_len: u16 BE][place][text_len: u16 BE][text]
//
// The place is the line of the project's to open (`src/a.ts:14:22`), and
// empty when none is known. The class says why a phase, or a worker's
// run, failed, in every language:
//
//   threw            the handler's code failed in any way but the SDK's
//                    assert: a throw of any type
//   assertion        the SDK's `assert` (assert.ts) was not given true
//   limit            the SDK refused something at a call, a limit of the
//                    wire's; the text names it
//   call_unreadable  the SDK could not read the CALL, and ran no handler
//
// An error is `threw` unless the SDK made it and marked it here, where it
// threw it: what a handler throws itself, of any type, is a throw. The
// mark is the error object's (a WeakMap), not its message or its type:
// a handler cannot make an error of another class by naming it so.
// None of the classes costs the process: it answers its next CALL as if
// this one had not been (src/framework/server.zig; the adapters'
// contract, 2.7).

import { FailureClass, failure_place_max, failure_text_max } from "./protocol_generated.js";
import { placeCarry, thrownWords } from "./place.js";

export type FailureClassName = keyof typeof FailureClass;

const marks = new WeakMap<object, Exclude<FailureClassName, "threw">>();

/** `error`, marked as what a failed `assert` threw (assert.ts, the one
 *  caller). */
export function assertionError<E extends Error>(error: E): E {
  marks.set(error, "assertion");
  return error;
}

/** `error`, marked as the SDK's refusal of a limit at a call. */
export function limitError<E extends Error>(error: E): E {
  marks.set(error, "limit");
  return error;
}

/** `error`, marked as a CALL this SDK could not read. */
export function unreadableError<E extends Error>(error: E): E {
  marks.set(error, "call_unreadable");
  return error;
}

/** The class of what a phase or a run threw: its mark, or `threw`. */
export function failureClassOf(thrown: unknown): FailureClassName {
  if (thrown === null || (typeof thrown !== "object" && typeof thrown !== "function")) {
    return "threw";
  }
  return marks.get(thrown) ?? "threw";
}

/** `to`, given the class of `from` (an error made again around another:
 *  a phase's name before its message). */
export function failureClassCarry<E extends Error>(to: E, from: unknown): E {
  const mark = failureClassOf(from);
  if (mark !== "threw") marks.set(to, mark);
  return to;
}

/** What a phase of `operation` threw, both named before its words
 *  (`[handle] .create_order: ...`), with its stack and its class. `note`
 *  is what the SDK knows of it beside. */
export function phaseError(phase: string, operation: string, e: unknown, note = ""): Error {
  const error = new Error(`[${phase}] .${operation}: ${thrownWords(e)}${note}`);
  // The place said is that of what was thrown: a value that is no Error
  // has none, and this line is not it.
  const stack = (e as any)?.stack;
  const frames = typeof stack === "string"
    ? stack.split("\n").filter((line) => /^\s+at /.test(line)) : [];
  error.stack = [error.message, ...frames].join("\n");
  placeCarry(error, e);
  // What it was: an assertion, a limit refused at the call, or a throw.
  return failureClassCarry(error, e);
}

/** `text` in at most `max` bytes, cut on a character: no UTF-8 sequence
 *  is left half. */
export function textCut(text: Uint8Array, max: number): Uint8Array {
  if (text.length <= max) return text;
  let end = max;
  // A continuation byte (10xxxxxx) at the cut belongs to the character
  // before it: cut before that character's first byte.
  while (end > 0 && (text[end] & 0xc0) === 0x80) end -= 1;
  return text.subarray(0, end);
}

/** The end of `place` in at most `failure_place_max` bytes, on a
 *  character: its line, and as much of its path as there is room for. */
function placeCut(place: Uint8Array): Uint8Array {
  if (place.length <= failure_place_max) return place;
  let start = place.length - failure_place_max;
  while (start < place.length && (place[start] & 0xc0) === 0x80) start += 1;
  return place.subarray(start);
}

/** The most bytes of a failure's data. */
export const failure_data_max = 1 + 2 + failure_place_max + 2 + failure_text_max;

const encoder = new TextEncoder();

/** A failure's data at `start` in `buf`, which has room for
 *  `failure_data_max`: its class, its place, and its text, cut on a
 *  character to `failure_text_max` bytes. The server refuses one that is
 *  longer, so both are cut here. Returns where it ends. */
export function failureDataWrite(
  buf: Uint8Array, start: number, failureClass: FailureClassName, place: string, text: string,
): number {
  let pos = start;
  buf[pos] = FailureClass[failureClass]; pos += 1;
  const placed = placeCut(encoder.encode(place));
  const cut = textCut(encoder.encode(text), failure_text_max);
  for (const part of [placed, cut]) {
    buf[pos] = part.length >> 8;
    buf[pos + 1] = part.length & 0xff;
    buf.set(part, pos + 2);
    pos += 2 + part.length;
  }
  return pos;
}
