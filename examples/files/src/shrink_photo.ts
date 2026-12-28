import type { WorkerContext } from "tigerweb-node";
import { action, pack, unpack } from "tigerweb-node";
import { resize } from "./resize.js";

// [worker] .shrink_photo
// timeout 2m
// failed .photo_failed
export async function shrink_photo(ctx: WorkerContext) {
  const photo = await unpack(ctx.data.photo, {});
  const small = await resize(photo, 320);
  const name = await pack(small, { type: "image/jpeg", public: true });
  action.photo_ready(ctx.id, { small: name });
}
