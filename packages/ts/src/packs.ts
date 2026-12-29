// `ctx.packs`: what the server knows of the packed files that came with a
// call, in a handle.
//
//   // [handle] .set_photo
//   const photo = ctx.packs.photo;
//   if (!photo || !photo.public || !["jpg", "png", "webp"].includes(photo.kind)) {
//     return "not_a_photo";
//   }
//   db.execute("UPDATE users SET photo = ?2 WHERE id = ?1", [ctx.user, photo.name]).expectRows(1);
//
// A handle is given its data as it was sent, and anybody can send a text
// that looks like a file's name. Only the server can tell: it signs each
// name with a key this process is never given. So the server reads the
// data's fields, and a handle_render CALL carries the names that are real
// (`src/framework/pack_fields.zig`). Here each field of `ctx.data` whose
// whole value is one of them becomes a field of `ctx.packs`, in the
// data's order:
//
//   name    the name, to save in a row
//   size    its bytes, as the store holds them
//   kind    its ending: "jpg", "pdf" (the kinds: docs/guide/files.md)
//   public  whether anybody with the name may see it
//
// A text that no server wrote, a name inside a longer text, a name deeper
// in the data and a field that is not there are all the same here: no
// field. So `!ctx.packs.photo` is the one check a handle makes.
//
// Several files are numbered fields of one call, `photo_0`, `photo_1`, at
// most `pack_fields_max` of them, and `Object.values(ctx.packs)` is all of
// them. Not `0`, `1`: JavaScript moves a field named by a whole number
// before the others.

import { unreadableError } from "./failure.js";
import { pack_fields_max, pack_name_max } from "./protocol_generated.js";
import type { PackKnown, Packs } from "./types.js";

const _decoder = new TextDecoder();

/** A handle's `ctx.packs` when its call came with no file: one object. */
export const packsNone: Packs = Object.freeze(Object.create(null));

// /engine-pack/<p|v><time: 12 hex>-<random: 32 hex>-<size: 8 hex>-<mac: 32 hex>.<kind>
// (`src/framework/pack_name.zig`).
const namePattern =
  /^\/engine-pack\/([pv])[0-9a-f]{12}-[0-9a-f]{32}-([0-9a-f]{8})-[0-9a-f]{32}\.([a-z0-9]{3,4})$/;

/** The names in a CALL's section of packed files, `size` bytes at `pos`:
 *  each `[name_len:1][name]`. A section that is not what the server writes
 *  is a CALL that was not read. */
export function packNamesRead(args: Uint8Array, pos: number, size: number): string[] {
  const end = pos + size;
  const names: string[] = [];
  while (pos < end) {
    const length = args[pos];
    pos += 1;
    if (length === 0 || length > pack_name_max || pos + length > end) {
      throw unreadableError(new Error(
        `the CALL's packed files: a name of ${length} bytes, ${end - pos} left`));
    }
    const name = _decoder.decode(args.subarray(pos, pos + length));
    pos += length;
    if (!namePattern.test(name)) {
      throw unreadableError(new Error(
        `the CALL's packed files: ${JSON.stringify(name)} has not the shape of a name`));
    }
    names.push(name);
  }
  if (names.length > pack_fields_max) {
    throw unreadableError(new Error(
      `the CALL's packed files: ${names.length} names; the most is ${pack_fields_max}`));
  }
  return names;
}

/** `ctx.packs` for `data`, given the names the server vouched for. */
export function packsOf(data: unknown, names: readonly string[]): Packs {
  if (names.length === 0) return packsNone;
  if (data === null || typeof data !== "object" || Array.isArray(data)) return packsNone;
  const packs: { [field: string]: PackKnown } = Object.create(null);
  for (const field of Object.keys(data)) {
    const value = (data as Record<string, unknown>)[field];
    if (typeof value !== "string" || !names.includes(value)) continue;
    const parts = namePattern.exec(value)!;
    packs[field] = Object.freeze({
      name: value,
      size: Number.parseInt(parts[2], 16),
      kind: parts[3],
      public: parts[1] === "p",
    });
  }
  return Object.freeze(packs);
}
