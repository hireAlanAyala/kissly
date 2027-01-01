// Shared memory layout primitives — the TS mirror of dte/shm_layout.zig.
//
// One source of truth, referenced by name. Every CRC TypeScript makes
// routes through `crcFrame` here: READY's frame, on the control socket
// (a frame in shared memory has no checksum). The regions' words, lengths and areas
// are read and written by the core alone (src/dte/shm_process.zig, the
// Zig library linked into the native addon), built from shm_layout.zig
// itself.
//
// Pair assertion: `selfTest` runs on module load and recomputes the
// canonical cross-language test vector. If it diverges from the Zig
// implementation the module throws. dte/shm_layout.zig's test of
// `crc_frame` asserts the same vector.

import { crc32 } from "node:zlib";

/// Length-prefix CRC convention: CRC32(LE u32 len ++ payload[0..len]).
///
/// A corrupted length produces a CRC mismatch rather than a garbage
/// read. Matches Zig's `dte/shm_layout.zig:crc_frame`.
export function crcFrame(len: number, payload: Uint8Array): number {
  if ((len >>> 0) !== len) {
    throw new Error(`crcFrame: len must be a u32, got ${len}`);
  }
  if (payload.length < len) {
    throw new Error(`crcFrame: payload.length=${payload.length} < len=${len}`);
  }
  const lenBuf = Buffer.alloc(4);
  lenBuf.writeUInt32LE(len, 0);
  return crc32(Buffer.concat([lenBuf, payload.subarray(0, len)])) >>> 0;
}

/// Region header offsets. 64 bytes of capacity metadata at offset 0
/// of every SHM region (padded to a 64 KiB block:
/// `HandoffRegion.regionHeaderSize`).
export const REGION_OFFSETS = Object.freeze({
  SLOT_COUNT: 0,      // u16 LE
  FRAME_MAX: 4,       // u32 LE
  REGION_HEADER_SIZE: 64,
});

/// Canonical cross-language CRC test vector: payload "hello" (5 bytes),
/// framed as [0x05, 0x00, 0x00, 0x00, 0x68, 0x65, 0x6c, 0x6c, 0x6f].
/// Expected CRC32 = 0x5CAC007A.
///
/// Identical vector is asserted in:
///   - dte/shm_layout.zig : test "crc_frame is a deterministic LE-len ++ payload CRC"
///
/// If either language's implementation drifts, its own check fails.
export const CROSS_LANGUAGE_VECTOR = Object.freeze({
  payload: "hello",
  expectedCrc: 0x5CAC007A,
});

/// Startup pair-assertion. Run once at module load; throws (not silent
/// return) if the CRC doesn't match, since a silent mismatch would
/// drop every SHM frame with no visible error.
function selfTest(): void {
  const payload = new TextEncoder().encode(CROSS_LANGUAGE_VECTOR.payload);
  const actual = crcFrame(payload.length, payload);
  if (actual !== CROSS_LANGUAGE_VECTOR.expectedCrc) {
    throw new Error(
      `shm_layout: CRC self-test failed. Got 0x${actual.toString(16).toUpperCase()}, ` +
      `expected 0x${CROSS_LANGUAGE_VECTOR.expectedCrc.toString(16).toUpperCase()}. ` +
      `node:zlib crc32 has diverged from the Zig contract — the server would refuse READY.`,
    );
  }
}

selfTest();
