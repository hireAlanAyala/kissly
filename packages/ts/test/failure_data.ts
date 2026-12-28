// A failure's data read back, for the tests: as the server reads it
// (src/framework/protocol.zig, `Failure`), and told on one line as its
// log and its record tell it.

import {
  FailureClass, failure_place_max, failure_text_max, RouteDecline,
} from "../src/protocol_generated.ts";

const decoder = new TextDecoder("utf-8", { fatal: true });

export interface FailureRead { class: string; place: string; text: string }

/** `[class: u8][place_len: u16 BE][place][text_len: u16 BE][text]`, every
 *  byte accounted for; anything else throws. */
export function failureRead(data: Uint8Array): FailureRead {
  const name = Object.entries(FailureClass).find(([, value]) => value === data[0]);
  if (name === undefined) throw new Error(`a failure of class ${data[0]}`);
  const parts: string[] = [];
  let pos = 1;
  for (const max of [failure_place_max, failure_text_max]) {
    const length = data[pos] * 256 + data[pos + 1];
    if (!(length <= max)) throw new Error(`a failure's part of ${length} bytes, over ${max}`);
    parts.push(decoder.decode(data.subarray(pos + 2, pos + 2 + length)));
    pos += 2 + length;
  }
  if (pos !== data.length) throw new Error(`a failure of ${data.length} bytes says ${pos}`);
  return { class: name[0], place: parts[0], text: parts[1] };
}

/** A failure's text, then its place. */
export function failureSaid(data: Uint8Array): string {
  const failure = failureRead(data);
  return failure.place === "" ? failure.text : `${failure.text} (at ${failure.place})`;
}

/** A declined route's data: `[decline: u8][operation: u16 BE]
 *  [id_len: u16 BE][id]`. */
export function declinedRead(data: Uint8Array): { decline: string; operation: number; id: string } {
  const name = Object.entries(RouteDecline).find(([, value]) => value === data[0]);
  if (name === undefined) throw new Error(`a route declined ${data[0]}`);
  const length = data[3] * 256 + data[4];
  if (data.length !== 5 + length) throw new Error(`a declined route of ${data.length} bytes`);
  return {
    decline: name[0], operation: data[1] * 256 + data[2], id: decoder.decode(data.subarray(5)),
  };
}
