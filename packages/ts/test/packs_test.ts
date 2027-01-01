// `ctx.packs` (packs.ts): the names a handle_render CALL vouches for, read
// from its section, and the fields of a handle's data that are one of
// them, each with what its name says. The names are the server's own
// (`packages/vectors/pack_name_vectors.json`), so what is read out of one
// here is what `src/dte/pack_name.zig` wrote into it.
//
// Run: npx tsx packages/ts/test/packs_test.ts

import { readFileSync } from "node:fs";
import { packNamesRead, packsNone, packsOf } from "../src/packs.ts";
import { pack } from "../src/pack.ts";
import { DispatchScope, runHandle } from "../src/worker.ts";
import { handleAnswerEncode } from "../src/answer.ts";
import { pack_deletes_max, pack_fields_max, pack_name_max } from "../src/protocol_generated.ts";
import { vectorPath } from "./vectors_folder.ts";

let passed = 0;

function check(condition: boolean, msg: string, detail: unknown = ""): void {
  if (!condition) {
    console.error(`FAIL: ${msg} ${JSON.stringify(detail)}`);
    process.exit(1);
  }
  passed += 1;
}

function throws(run: () => unknown, words: string, msg: string): void {
  try {
    run();
  } catch (e: any) {
    check(String(e?.message).includes(words), msg, e?.message);
    return;
  }
  check(false, `${msg}: it did not throw`);
}

const vectors = JSON.parse(readFileSync(
  vectorPath("pack_name_vectors.json"), "utf8"));
const known: { name: string; public: boolean; size: number; extension: string }[] = vectors.names;
check(known.length >= 4, "the vectors have names");
check(known.every((entry) => entry.name.length <= pack_name_max), "no name is longer than a name");

/** The section a CALL carries for `names`: each after its length. */
function section(names: string[]): Uint8Array {
  return Buffer.concat(names.map((name) => Buffer.concat([Buffer.from([name.length]), Buffer.from(name)])));
}

// --- The section ---
{
  const names = known.map((entry) => entry.name);
  const bytes = section(names);
  // Read from the middle of a frame, as a CALL holds it.
  const frame = Buffer.concat([Buffer.from("before"), bytes, Buffer.from("after")]);
  check(JSON.stringify(packNamesRead(frame, 6, bytes.length)) === JSON.stringify(names),
    "the names of a section, in their order");
  check(packNamesRead(frame, 6, 0).length === 0, "no bytes, no names");

  // What the server never writes is a CALL that was not read.
  throws(() => packNamesRead(bytes, 0, bytes.length - 1), "the CALL's packed files: a name of",
    "a section that is cut short");
  throws(() => packNamesRead(Buffer.from([0]), 0, 1), "a name of 0 bytes", "a name of no bytes");
  throws(() => packNamesRead(section(["/engine-pack/x"]), 0, 15), "has not the shape of a name",
    "text that has not the shape of a name");
  const one = names[0];
  throws(() => packNamesRead(section([one.toUpperCase()]), 0, 1 + one.length),
    "has not the shape of a name", "a name in capitals");
  const many = section(Array(pack_fields_max + 1).fill(one));
  throws(() => packNamesRead(many, 0, many.length), `the most is ${pack_fields_max}`,
    "more names than a call is vouched for");
  check(packNamesRead(section(Array(pack_fields_max).fill(one)), 0,
    pack_fields_max * (1 + one.length)).length === pack_fields_max, "as many as a call is vouched for");
}

// --- The fields ---
{
  for (const entry of known) {
    const packs = packsOf({ title: "a cat", file: entry.name }, [entry.name]);
    check(JSON.stringify(Object.keys(packs)) === `["file"]`, "the field that is a file, and no other");
    const file = packs.file;
    check(file.name === entry.name && file.size === entry.size && file.kind === entry.extension &&
      file.public === entry.public, "what the name says: its size, kind and who may see it", file);
    check(Object.isFrozen(file) && Object.isFrozen(packs), "nothing of it can be changed");
  }

  const [photo, scan] = known.map((entry) => entry.name);
  const data = {
    title: `see ${photo}`, // inside a longer text
    photo_1: scan,
    photo_0: photo,
    forged: photo.replace("-0123", "-9123"), // of a name's shape, and no server's
    others: [photo], // deeper
    album: { cover: photo },
    count: 2,
    nothing: null,
  };
  const packs = packsOf(data, [scan, photo]);
  check(JSON.stringify(Object.keys(packs)) === `["photo_1","photo_0"]`,
    "only a field whose whole value is a vouched name, in the data's order", Object.keys(packs));
  check(Object.values(packs).length === 2 && Object.values(packs)[0].name === scan,
    "Object.values gives them all");
  check(packs.title === undefined && packs.forged === undefined && packs.others === undefined &&
    packs.album === undefined && packs.missing === undefined,
    "a longer text, a forged name, a list, an object and no field are all absent");

  // The server's word decides, not the text's shape.
  check(packsOf({ photo }, []) === packsNone, "a name the server did not vouch for is no file");
  check(Object.keys(packsOf({ photo }, [scan])).length === 0, "nor one it vouched for elsewhere");
  // One file in two fields is each field's.
  check(Object.keys(packsOf({ a: photo, b: photo }, [photo])).join() === "a,b", "one file, two fields");
  // Inherited names are no fields: nothing answers for `constructor`.
  check((packsNone as any).constructor === undefined && (packs as any).toString === undefined,
    "it has no fields but the data's");
  // Data that is no object has no fields.
  for (const none of [null, [photo], photo, 7]) {
    check(packsOf(none, [photo]) === packsNone, "data that is no object has none", none);
  }
}

// --- `pack.delete(name, {})` (pack.ts): a handle's, recorded in its scope
// for the answer, each name once, at most `pack_deletes_max`.
{
  const [first, second] = known.map((entry) => entry.name);
  const deleting = (run: () => void): DispatchScope => {
    const scope = new DispatchScope("delete_photo");
    runHandle(scope, run, null, null);
    return scope;
  };
  let scope = deleting(() => {
    check(pack.delete(first, {}) === undefined, "pack.delete returns nothing");
    pack.delete(second, {});
    pack.delete(first, {});
  });
  check(JSON.stringify(scope.deletes) === JSON.stringify([first, second]),
    "the names, each once, in the order of the calls", scope.deletes);
  scope = deleting(() => {});
  check(scope.deletes.length === 0, "a handle that deletes nothing");

  throws(() => pack.delete(first, {}), "only a [handle] can delete a file",
    "outside a handle: refused");
  // From a promise the handle started, which keeps its scope.
  let late = "";
  deleting(() => {
    Promise.resolve().then(() => pack.delete(first, {})).catch((e) => { late = String(e?.message); });
  });
  await new Promise((resolve) => setImmediate(resolve));
  check(late.includes("the [handle] of .delete_photo has already returned"),
    "after the handle returned: refused", late);
  const refused = (run: () => void, words: string, msg: string): void => {
    throws(() => deleting(run), words, msg);
  };
  refused(() => (pack.delete as any)(first), "last argument is left out", "options left out");
  refused(() => pack.delete(first, { soon: true } as any), `options has "soon"`, "no option");
  refused(() => pack.delete(null as any, {}), "name is null; it is a file's name as a row holds it",
    "a row with no file");
  refused(() => pack.delete("/photos/cat.jpg", {}), `name is "/photos/cat.jpg"`, "no name");
  refused(() => pack.delete(`see ${first}`, {}), "it is a file's name as a row holds it",
    "a name inside a longer text");
  // The limit: as many as the server takes, and the next is refused.
  const many = Array.from({ length: pack_deletes_max + 1 }, (_, i) =>
    first.replace(/-[0-9a-f]{32}-/, `-${i.toString(16).padStart(32, "0")}-`));
  scope = deleting(() => { for (const name of many.slice(0, pack_deletes_max)) pack.delete(name, {}); });
  check(scope.deletes.length === pack_deletes_max, "as many as a handle deletes");
  refused(() => { for (const name of many) pack.delete(name, {}); },
    `a handle deletes at most ${pack_deletes_max} files`, "one more is refused");

  // In the answer: [delete_count:1] then [name_len:1][name] each, after
  // the dispatch count and before the items.
  const buf = new Uint8Array(1024);
  const dv = new DataView(buf.buffer);
  const end = handleAnswerEncode(buf, dv, 0, "op", "ok", { kind: "none" }, false, [], [],
    [first, second], []);
  // status_len(2) "ok"(2) session keep write_count dispatch_count, 1 each.
  let pos = 2 + 2 + 4;
  check(buf[pos] === 2, "the answer: the count");
  pos += 1;
  for (const name of [first, second]) {
    check(buf[pos] === name.length, "the answer: a name's length");
    check(new TextDecoder().decode(buf.subarray(pos + 1, pos + 1 + name.length)) === name,
      "the answer: the name");
    pos += 1 + name.length;
  }
  check(buf[pos] === 0 && end === pos + 1, "the answer: the items follow");
}

console.log(`packs_test: ${passed} checks passed`);
