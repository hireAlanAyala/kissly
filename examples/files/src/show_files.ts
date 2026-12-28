import type { RouteRequest, PrefetchContext, PrefetchDb, RenderContext, Page } from "tigerweb-node";

// The page: a photo that anyone may see, and a contract that only the
// browser that added it may.

// [route] .show_files
// match GET /
// live
export function route(_req: RouteRequest) {
  return {};
}

// [prefetch] .show_files
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return {
    photos: db.queryAll("SELECT id, photo, small, status FROM photos ORDER BY rowid DESC LIMIT 50", []),
    contracts: db.queryAll("SELECT id FROM contracts WHERE visitor = ?1 ORDER BY rowid DESC LIMIT 50", [ctx.visitor]),
  };
}

// [handle] .show_files
export function handle() {
  return "ok";
}

// [render] .show_files
export function render(ctx: RenderContext, page: Page) {
  const photos = ctx.prefetched.photos.map((row: any) => row.status === "shrinking"
    ? `<li id="photo-${row.id}"><progress></progress></li>`
    : `<li id="photo-${row.id}"><a href="${row.photo}"><img src="${row.small ?? row.photo}" alt="A photo that somebody added"></a></li>`);
  const contracts = ctx.prefetched.contracts.map((row: any) =>
    `<li id="contract-${row.id}"><a href="/contracts/${row.id}">The contract you added</a></li>`);
  page.html(`<!DOCTYPE html>
<html lang="en">
<head><meta charset="utf-8"><title>Files</title></head>
<body>
<script type="kissly">
sig message = "";
async function add_photo(input) {
  if (input.files.length === 0) return;
  message = "Uploading…";
  await action.add_photo(genId(), { photo: pack(input.files[0], { public: true }) });
}
async function add_contract(input) {
  if (input.files.length === 0) return;
  message = "Uploading…";
  await action.add_contract(genId(), { file: pack(input.files[0], { public: false }) });
}
</script>
<label>A photo <input id="photo" type="file" accept="image/*" onchange="add_photo(this)"></label>
<label>Your contract <input id="contract" type="file" accept=".pdf" onchange="add_contract(this)"></label>
<p id="message" role="status">{{message}}</p>
<ul id="photos">${photos.join("")}</ul>
<ul id="contracts">${contracts.join("")}</ul>
</body>
</html>`, {});
}
