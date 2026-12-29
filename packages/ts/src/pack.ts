// `pack` and `unpack`: a worker's files, too large for a request.
//
//   import { action, pack, unpack } from "tigerweb-node";
//
//   // [worker] .process_image
//   // timeout 2m
//   // failed .image_failed
//   export async function process_image(ctx: WorkerContext<{ url: string }>, db: ReadDb) {
//     const photo = await unpack(ctx.data.url, {});
//     const small = await resize(photo, 320, ctx.signal);
//     const thumbnail = await pack(small, { type: "image/jpeg", public: true });
//     action.image_processed(ctx.id, { thumbnail });
//   }
//
// The server is asked for an address (over the run's slot, as a query is,
// and counted as one), and the bytes go between this process and the
// store, as they do between a browser and the store: a bucket, or under
// `tiger-web dev` the server itself. The process holds no key.
//
// A store is a machine somewhere else: it is asked again when it did not
// answer, or answered that it could not. That is safe, for a name means
// the same bytes for ever: nothing is replaced, and "it is there already"
// is what a second try of the same upload is told.
//
// `pack` gives the name once the store has said that it holds the bytes,
// and not before: a name in a row is a file.
//
// (A page has a `pack` of its own, in the engine.)

import { setTimeout as delay } from "node:timers/promises";
import { runFiles, runPacked } from "./action.js";
import { handleScope } from "./worker.js";
import { limitError } from "./failure.js";
import { pack_deletes_max } from "./protocol_generated.js";
import { argumentsRefusal } from "./arguments.js";
import { plainObject } from "./items.js";

/** What a worker packs. */
export interface Packed {
  /** The content type, as `"image/jpeg"`: the name ends as it says. */
  readonly type: string;
  /** Who may see it, always said. `false`: private, shown only by an
   *  action whose render answers `page.pack`. `true`: anyone who has the
   *  name may, in a page: `<img src>`. A file kept as one never becomes
   *  the other. `false` unless anybody with the address may see it. */
  readonly public: boolean;
}

/** How long to wait before each further try. Two: a store that could not
 *  answer three times in a second and a half is down, and the run's own
 *  failure says so sooner than its timeout would. */
const again_ms = [250, 1000] as const;

/** The file of `name`, whole: at most 16 MiB. */
export async function unpack(name: string, options: Record<string, never>): Promise<Uint8Array> {
  const what = "unpack(name, options)";
  const refusal = argumentsRefusal("unpack(name, {})", arguments.length, options);
  if (refusal !== null) throw new Error(`${what}: ${refusal}`);
  if (typeof name !== "string") {
    throw new Error(`${what}: name is ${described(name)}; it is what pack(...) gave, as the row ` +
      `holds it (/kissly-pack/...)`);
  }
  optionsCheck(what, options, [], "it is {}");
  const files = runFiles("unpack");
  const at = await files.ask("unpack", [name], unpack);
  return tried<Uint8Array>("unpack", files.signal, async () => {
    const response = await fetch(at.address, { redirect: "error", signal: files.signal });
    // Read or not, so that the connection is given back.
    const bytes = new Uint8Array(await response.arrayBuffer());
    if (response.status === 404) {
      return { over: "the store has no such file. One that no action saved within an hour of " +
        "its upload is deleted" };
    }
    if (response.status !== 200) return answered(response.status);
    if (bytes.length !== at.size) {
      return { again: `the store sent ${bytes.length} of its ${at.size} bytes` };
    }
    return { done: bytes };
  });
}

/** `pack`, the function a worker calls, and `pack.delete`, a handle's. */
export interface Pack {
  (bytes: Uint8Array, packed: Packed): Promise<string>;
  /** In a handle: the file of `name` is deleted with this action's
   *  save, or not at all. `name` is the whole of a column of a row that
   *  the action's prefetch read. It is shown no more from the commit on;
   *  its bytes are erased after the days the site's owner gave
   *  (`--pack-delete-days`). A name that was deleted before changes
   *  nothing. Returns nothing. */
  delete(name: string, options: Record<string, never>): void;
}

/** A name's shape, as a row holds it (`src/framework/pack_name.zig`).
 *  Whether it is a name of this server only the server can tell. */
const nameShape =
  /^\/kissly-pack\/[pv][0-9a-f]{12}-[0-9a-f]{32}-[0-9a-f]{8}-[0-9a-f]{32}\.[a-z0-9]{3,4}$/;

function packDelete(name: string, options: Record<string, never>): void {
  const what = "pack.delete(name, options)";
  const refusal = argumentsRefusal("pack.delete(name, {})", arguments.length, options);
  if (refusal !== null) throw new Error(`${what}: ${refusal}`);
  optionsCheck(what, options, [], "it is {}");
  const scope = handleScope();
  if (scope === undefined) {
    throw new Error(
      `${what}: only a [handle] can delete a file, with what it saves. This call is not ` +
      `inside one (a worker, a render, a route and a prefetch cannot delete). A worker names ` +
      `an action, and that action's handle deletes.`);
  }
  if (!scope.open) {
    throw new Error(
      `${what}: the [handle] of .${scope.operation} has already returned. ` +
      `A handle deletes before it returns, not from a callback or a promise.`);
  }
  if (typeof name !== "string" || !nameShape.test(name)) {
    const said = typeof name === "string" ? JSON.stringify(name.slice(0, 120)) : described(name);
    throw new Error(
      `${what}: name is ${said}; it is a file's name as a row holds it (/kissly-pack/...), ` +
      `read by this action's prefetch. For a row with no file, ask first: ` +
      `if (row.photo) pack.delete(row.photo, {})`);
  }
  if (scope.deletes.includes(name)) return;
  if (scope.deletes.length >= pack_deletes_max) {
    throw limitError(new Error(
      `${what}: a handle deletes at most ${pack_deletes_max} files (pack_deletes_max). ` +
      `Delete the rest in further runs: a cron that takes ${pack_deletes_max} rows at a time`));
  }
  scope.deletes.push(name);
}

async function packBytes(bytes: Uint8Array, packed: Packed): Promise<string> {
  const what = "pack(bytes, options)";
  const example = `pack(bytes, { type: "image/jpeg", public: false })`;
  const refusal = argumentsRefusal(example, arguments.length, packed);
  if (refusal !== null) throw new Error(`${what}: ${refusal}`);
  if (!(bytes instanceof Uint8Array)) {
    throw new Error(`${what}: bytes is ${described(bytes)}; it is a Uint8Array, as a Buffer is. ` +
      `Text is given as new TextEncoder().encode(text)`);
  }
  optionsCheck(what, packed, ["type", "public"], `it is { type: "image/jpeg", public: false }`);
  if (typeof packed.type !== "string") {
    throw new Error(`${what}: type is ${described(packed.type)}; it is the file's content ` +
      `type: ${example}`);
  }
  // No default. The build says so first (`worker_pack_access_missing`)
  // where the options are written in the call, and the type everywhere.
  if (typeof packed.public !== "boolean") {
    const said = packed.public === undefined ? "" : `: public is ${described(packed.public)}`;
    throw new Error(`${what}: it is not said who may see the file${said}. Write public: false, ` +
      `for one that only an action of yours shows, or public: true, for one that anybody who ` +
      `has its address may see: ${example}`);
  }
  const files = runFiles("pack");
  // As it is now: the store is asked more than once, and the worker may
  // write over its buffer meanwhile.
  const body = bytes.slice();
  const to = await files.ask("pack", [body.length, packed.type, packed.public ? 1 : 0], pack);
  const name = await tried<string>("pack", files.signal, async () => {
    const response = await fetch(to.address, {
      method: "PUT",
      headers: {
        "content-encoding": "identity", "content-type": to.type, "if-none-match": "*",
      },
      body,
      redirect: "error",
      signal: files.signal,
    });
    await response.arrayBuffer();
    // 412: it is there already, from a try whose answer was lost. Its name
    // is this call's alone, so the bytes are too.
    if (response.status === 200 || response.status === 412) return { done: to.name as string };
    return answered(response.status);
  });
  runPacked(name);
  return name;
}

/** Keep `bytes` in the store, and give the name to save in a row. Below
 *  the function it is made of: tsx names a function where it is declared,
 *  which a frozen one refuses. */
export const pack: Pack = Object.freeze(Object.assign(packBytes, { delete: packDelete }));

type Try<T> = { done: T } | { again: string } | { over: string };

/** A store's refusal, or that it could not: 409 is S3's for two uploads
 *  of one file at once, an earlier try's that is not over. */
function answered(status: number): { again: string } | { over: string } {
  const words = `the store answered ${status}`;
  return status >= 500 || status === 408 || status === 409 || status === 429
    ? { again: words }
    : { over: words };
}

/** Until it is done, or cannot be, or the tries are used up. The address
 *  is in no message: for five minutes it opens the file to who has it. */
async function tried<T>(
  what: string, signal: AbortSignal, once: () => Promise<Try<T>>,
): Promise<T> {
  let why = "";
  for (let index = 0; index <= again_ms.length; index++) {
    try {
      if (index > 0) await delay(again_ms[index - 1], undefined, { signal });
      const result = await once();
      if ("done" in result) return result.done;
      if ("over" in result) throw new Error(`${what}: ${result.over}`);
      why = result.again;
    } catch (e: any) {
      signal.throwIfAborted();
      // fetch's own errors: no answer, or one that was cut.
      if (!(e instanceof TypeError)) throw e;
      const code = (e.cause as { code?: string } | undefined)?.code;
      why = `the store did not answer${code === undefined ? "" : ` (${code})`}`;
    }
  }
  throw new Error(`${what}: ${why}, asked ${again_ms.length + 1} times`);
}

function optionsCheck(what: string, options: unknown, keys: string[], words: string): void {
  if (!plainObject(options)) {
    throw new Error(`${what}: options is ${described(options)}; ${words}`);
  }
  for (const key of Object.keys(options)) {
    if (keys.includes(key)) continue;
    throw new Error(`${what}: options has ${JSON.stringify(key)}; ${words}`);
  }
}

function described(value: unknown): string {
  if (value === null || value === undefined) return String(value);
  if (Array.isArray(value)) return "a list";
  if (typeof value !== "object") return `a ${typeof value}`;
  const name = value.constructor?.name;
  return name === undefined || name === "Object" ? "an object" : `a value of ${name}`;
}
