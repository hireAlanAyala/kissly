// The request loop of a handlers' process: take a CALL, run its handler,
// finish it with the answer (ShmClient.poll). The core (src/sidecar_core.zig,
// a Zig library linked into the native addon) reads and writes the shared
// memory, checks the CRCs and keeps rule H, the hand-off; the addon's C
// (native/shm.c, `take` and `finish`) calls it. JavaScript holds a CALL by
// its ticket, and never an address in the shared memory.

import { createRequire } from "node:module";
import { types } from "node:util";
import { frame_max, protocol_version } from "./protocol_generated.js";

// Native addon must use require — Node.js doesn't support import for .node files.
// Platform detection follows TigerBeetle's index.ts pattern:
// The kissly CLI extracts to native/shm.node (flat path), npm distribution
// uses native/dist/{arch}-{os}/shm.node (platform subdirectory).
//
// Loaded at the first use, not at import: a module that imports this
// one for a constant, or a test of the worker host on a region in
// memory, needs no native code. One loader for the package: the
// request loop's and the worker host's (worker_host.ts).
const require_ = createRequire(import.meta.url);
let shmAddonLoaded: any = null;
export function shmAddon(): any {
  shmAddonLoaded ??= addonChecked((() => {
    try {
      // The CLI extracts the correct platform binary to this flat path.
      return require_("../native/shm.node");
    } catch {
      // npm distribution: platform-specific subdirectory.
      const archMap: Record<string, string> = { "arm64": "aarch64", "x64": "x86_64" };
      const arch = archMap[process.arch];
      if (!arch || process.platform !== "linux") {
        throw new Error(nativeUnsupported(process.arch, process.platform));
      }
      return require_(`../native/dist/${arch}-linux/shm.node`);
    }
  })());
  return shmAddonLoaded;
}

/** `addon`, when it has the calls of this file. One without them cannot
 *  say so itself: it is refused here, in the words of the open that
 *  compares `nativeAbout` (native/shm.c), before a region is opened. */
export function addonChecked(addon: any): any {
  if (typeof addon.take === "function") return addon;
  const { protocol, frameMax, calls } = nativeAbout;
  throw new Error(
    `this JavaScript was generated for protocol ${protocol} and frames of ${frameMax} bytes, ` +
    `and makes version ${calls} of the addon's calls; the native addon beside it has another ` +
    "version of them: run `kissly build`, which puts both in place");
}

/** What is said on a machine the native code is not built for: Kissly's
 *  server is a Linux program, and so are its handlers' processes. */
export function nativeUnsupported(arch: string, platform: string): string {
  return `Kissly runs on Linux on x64 or arm64, and this is ${platform} on ${arch}: on Windows ` +
    "use WSL 2, on a Mac a Linux virtual machine";
}

/** What this JavaScript was generated for, which every open of a region
 *  gives the native code to compare with its own: JavaScript of one
 *  protocol beside native code of another is refused at the open. `calls`
 *  is the version of the addon's calls that this file and worker_slot.ts
 *  make (`CALLS_VERSION`, native/shm.c). */
export const nativeAbout = { protocol: protocol_version, frameMax: frame_max, calls: 2 };

/** What the addon's `take` writes of a CALL, in the BigUint64Array its
 *  caller keeps and gives with every call on that CALL (native/shm.c).
 *  The ticket and the request id are 64-bit numbers. The others fit in 32
 *  bits, and are read as such (`callNumbers`): a BigInt is an object, and
 *  a CALL is to make none it does not need. */
export const CallWord = {
  ticket: 0, requestId: 1, function: 2, slot: 3, nameLength: 4, idleMs: 5, count: 6,
} as const;

/** The words of `call` as 32-bit numbers: word `n` is at `2 * n`, its low
 *  half (x64 and arm64 Linux are little-endian). */
export function callNumbers(call: BigUint64Array): Uint32Array {
  return new Uint32Array(call.buffer, call.byteOffset, call.length * 2);
}

/** The function's number for a name that is none of a request's. */
const function_unknown = 255;

/**
 * An answer, checked before it is given to a slot of `slotDataSize`
 * bytes. The sidecar builds every answer in a buffer of the slot's size,
 * so a longer one is a bug of this SDK: thrown, and the poll stops with
 * it, the slot finished with nothing (the addon's `finish` would refuse
 * it too, and write nothing of it).
 */
export function answerChecked(answer: Uint8Array, slotDataSize: number): Uint8Array {
  if (answer.length > slotDataSize) {
    throw new Error(
      `[shm] an answer of ${answer.length} bytes for a slot of ${slotDataSize}: not written`);
  }
  return answer;
}

/** What a process says of itself as it starts: for who looks into the
 *  server, so only when the server logs at `debug`, which sets the variable
 *  (`sidecar_env_init`, main.zig). What the project's own code prints is
 *  printed at every level. */
export function debugSay(line: string): void {
  if (process.env.FRAMEWORK_LOG === "debug") console.log(line);
}

/** What answers a CALL: (slotIndex, funcIndex, requestId, args) to the
 *  RESULT frame. funcIndex: 0=route, 1=prefetch, 2=handle, 3=render,
 *  4=handle_render, 5=route_prefetch, 6=submitted_prefetch, -1=unknown. */
type DispatchHandler =
  (slotIndex: number, funcIndex: number, requestId: bigint, args: Buffer) => Uint8Array;

/**
 * The request region, as this process holds it under rule H, the
 * hand-off (packages/vectors/shm_layout.json, handoff_region): the
 * core in the native addon maps it, request areas read-only from a
 * read-only descriptor, and takes and finishes its CALLs
 * (src/sidecar_core.zig). What a handler is given is a copy, never shared
 * memory.
 */
export class ShmClient {
  /** The bytes a slot holds for a CALL, and for its answer. */
  readonly slotDataSize: number;
  readonly slotCount: number;
  /** The native addon, loaded when the first client is made. */
  private readonly addon: any = shmAddon();
  /** The open region, as every call of the addon's takes it. */
  private readonly region: unknown;
  /** The CALL that is taken, as `take` wrote it: one is held at a time. */
  private readonly call = new BigUint64Array(CallWord.count);
  private readonly callNumber = callNumbers(this.call);
  private onDispatch: DispatchHandler | null = null;
  /** A handler is running. */
  private dispatching = false;
  private idleMs = 0;

  private constructor(shmName: string, processId: bigint) {
    if (processId === 0n) throw new Error("ShmClient: a process id is never 0");
    const shmPath = shmName.startsWith("/") ? shmName : "/" + shmName;
    const handle: { region: unknown; slotCount: number; frameMax: number; size: number } =
      this.addon.openRequests(shmPath, processId, nativeAbout);
    this.region = handle.region;
    this.slotCount = handle.slotCount;
    this.slotDataSize = handle.frameMax;
    debugSay(`[shm] mapped ${shmName}: ${handle.size} bytes, ${this.slotCount} slots`);
  }

  /// Open the request region: the server wrote slot_count and frame_max
  /// in its header at init, and the native addon reads and checks them
  /// (slot_count 1 to 32, frame_max a multiple of the block).
  static open(shmName: string, processId: bigint): ShmClient {
    try {
      return new ShmClient(shmName, processId);
    } catch (error) {
      const reason = error instanceof Error ? error.message : String(error);
      if (!reason.includes(region_missing)) throw error;
      throw new Error(sharedMemoryMissing(shmName, reason));
    }
  }

  setDispatchHandler(handler: DispatchHandler) {
    const slotDataSize = this.slotDataSize;
    this.onDispatch = (slotIndex, funcIndex, requestId, args) =>
      answerChecked(handler(slotIndex, funcIndex, requestId, args), slotDataSize);
  }

  /**
   * Take CALLs until none is left, at most one for each slot (a poll never
   * runs for longer than the region is wide), and finish each with what
   * its handler returned: how many were answered, with bytes.
   *
   * A CALL whose handler throws, or returns bytes that are not its answer
   * or do not fit, is finished with nothing at once, and the throw goes to
   * the poll's caller: the server's request fails then, and waits for no
   * time limit. One whose handler returns what is not bytes, or none, is
   * finished with nothing, and the poll goes on: only its request fails.
   * A CALL that waits in another slot is not taken by that poll, and is
   * the next one's.
   */
  poll(): number {
    const { onDispatch, addon, region, call, callNumber } = this;
    if (onDispatch === null) return 0;
    if (this.dispatching) throw new Error("ShmClient.poll: from inside its own poll");
    this.idleMs = 0;
    let answered = 0;
    for (let taken = 0; taken < this.slotCount; taken++) {
      const args: Buffer | null = addon.take(region, call);
      if (args === null) {
        this.idleMs = callNumber[2 * CallWord.idleMs]!;
        break;
      }
      const number = callNumber[2 * CallWord.function]!;
      let answer: Uint8Array | null = null;
      this.dispatching = true;
      try {
        const returned: unknown = onDispatch(callNumber[2 * CallWord.slot]!,
          number === function_unknown ? -1 : number, call[CallWord.requestId]!, args);
        if (types.isUint8Array(returned)) answer = returned;
      } finally {
        this.dispatching = false;
        addon.finish(region, call, answer);
      }
      if (answer !== null && answer.length > 0) answered += 1;
    }
    return answered;
  }

  /** How many milliseconds to wait before the next poll, 0 for none, as
   *  the last one was told by the core, which alone keeps the idle rule
   *  (`idle_ms`, src/sidecar_core.zig). */
  get waitMs(): number {
    return this.idleMs;
  }

  /** Poll for the life of the process: again at once while there is work,
   *  and after a wait once there is none, so that an idle process costs
   *  the machine next to nothing. */
  startPolling(): void {
    const look = () => {
      this.poll();
      if (this.idleMs === 0) setImmediate(look);
      else setTimeout(look, this.idleMs);
    };
    setImmediate(look);
  }

  /** Give the region back at once, and not when the client is collected:
   *  a process holds only so many regions at once, which a test that opens
   *  one after another would pass. Every poll after it throws. */
  close(): void {
    if (this.dispatching) throw new Error("ShmClient.close: from inside its own poll");
    this.addon.closeRegion(this.region);
  }
}

/** The core's words for a region that is not there (`sidecar_core.zig`,
 *  `region_open`), by which that refusal is told from the others. */
const region_missing = "it cannot be opened";

/** What is said when the shared memory a process was told of cannot be
 *  opened. The server makes it, and gives its name in SHM: a name with a
 *  dollar sign is the variable itself, which no shell put a value for. */
export function sharedMemoryMissing(shmName: string, reason: string): string {
  const help = shmName.includes("$")
    ? "the command that starts this process names the variable in single quotes, or no shell " +
      `runs it: write "$SHM" "$SOCK" in double quotes`
    : "the server makes it when it starts, and starts this process itself: run the server, " +
      "with `kissly start --address=<ip> --data=<folder>`";
  return `the server's shared memory \`${shmName}\` cannot be opened (${reason})\n` +
    `  = help: ${help}`;
}
