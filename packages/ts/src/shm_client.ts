// Shared memory sidecar client — reads CALL frames from shared memory,
// writes RESULT frames back. The core (src/dte/shm_process.zig, a Zig
// library linked into the native addon) reads and writes the shared
// memory, checks the CRCs and keeps rule H, the hand-off; the addon's C
// (native/shm.c, pollRequests) calls it. JS only runs handlers.

import { createRequire } from "node:module";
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
  shmAddonLoaded ??= (() => {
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
  })();
  return shmAddonLoaded;
}

/** What is said on a machine the native code is not built for: Kissly's
 *  server is a Linux program, and so are its handlers' processes. */
export function nativeUnsupported(arch: string, platform: string): string {
  return `Kissly runs on Linux on x64 or arm64, and this is ${platform} on ${arch}: on Windows ` +
    "use WSL 2, on a Mac a Linux virtual machine";
}

/** What this JavaScript was generated for, which every open of a region
 *  gives the native code to compare with its own: JavaScript of one
 *  protocol beside native code of another is refused at the open. */
export const nativeAbout = { protocol: protocol_version, frameMax: frame_max };

/** How long without work before a poll loop backs off to a 1 ms timer.
 * Shared by the request loop (here) and the worker host (worker_host.ts). */
export const idle_after_ms = 10;

/**
 * An answer, checked before the native poll writes it to a slot of
 * `slotDataSize` bytes. The sidecar builds every answer in a buffer of
 * the slot's size, so a longer one is a bug of this SDK: thrown, and
 * the poll stops with it (the native poll would refuse it too, write
 * nothing of it, and finish the slot with nothing).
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

/**
 * The request region, as this process holds it under rule H, the
 * hand-off (packages/vectors/shm_layout.json, handoff_region): the
 * core in the native addon maps it, request areas read-only from a
 * read-only descriptor, and takes and finishes its CALLs
 * (src/dte/shm_process.zig). JS only runs the handler; what it is given
 * is a copy, never shared memory.
 */
export class ShmClient {
  private readonly handle: { slotCount: number; frameMax: number; size: number };
  /** The bytes a slot holds for a CALL, and for its answer. */
  readonly slotDataSize: number;
  readonly slotCount: number;
  /** The native poll, loaded when the first client is made. */
  private readonly addon: any = shmAddon();
  // Handler receives pre-parsed fields: (slotIndex, funcIndex, requestId, argsBuffer)
  // funcIndex: 0=route, 1=prefetch, 2=handle, 3=render, 4=handle_render
  // Must return Uint8Array with the RESULT frame payload.
  private onDispatch: ((slotIndex: number, funcIndex: number, requestId: bigint, args: Buffer) => Uint8Array) | null = null;

  private constructor(shmName: string, processId: bigint) {
    if (processId === 0n) throw new Error("ShmClient: a process id is never 0");
    const shmPath = shmName.startsWith("/") ? shmName : "/" + shmName;
    this.handle = this.addon.openRequests(shmPath, processId, nativeAbout);
    this.slotCount = this.handle.slotCount;
    this.slotDataSize = this.handle.frameMax;
    debugSay(`[shm] mapped ${shmName}: ${this.handle.size} bytes, ${this.slotCount} slots`);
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

  setDispatchHandler(handler: (slotIndex: number, funcIndex: number, requestId: bigint, args: Buffer) => Uint8Array) {
    const slotDataSize = this.slotDataSize;
    this.onDispatch = (slotIndex, funcIndex, requestId, args) =>
      answerChecked(handler(slotIndex, funcIndex, requestId, args), slotDataSize);
  }

  // Take, dispatch and finish, all in the native addon. JS only runs the handler.
  poll(): number {
    if (!this.onDispatch) return 0;
    return this.addon.pollRequests(this.handle, this.onDispatch);
  }

  startPolling(): void {
    // Adaptive polling: poll aggressively (setImmediate) when active,
    // back off to 1ms setTimeout when idle. Prevents 100% CPU at idle
    // while maintaining low latency under load.
    //
    // Transition: active → idle after `idle_after_ms` of no work, by
    // the clock. Counting loop turns instead (1000 of them) went idle
    // in well under a millisecond, and a sidecar that sees every
    // fourth request (four of them) then waited 1 ms for each: the
    // server holds the mutation turn while it waits, so orders fell
    // from 1,550 to 1,200 a second (docs/internal/concurrency-findings.md).
    // Transition: idle → active on first dispatched frame.
    let lastWork = performance.now();

    const activeTick = () => {
      const dispatched = this.poll();
      if (dispatched > 0) {
        lastWork = performance.now();
        setImmediate(activeTick);
      } else if (performance.now() - lastWork >= idle_after_ms) {
        idleTick();
      } else {
        setImmediate(activeTick);
      }
    };

    const idleTick = () => {
      const dispatched = this.poll();
      if (dispatched > 0) {
        lastWork = performance.now();
        setImmediate(activeTick);
      } else {
        setTimeout(idleTick, 1);
      }
    };

    setImmediate(activeTick);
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
