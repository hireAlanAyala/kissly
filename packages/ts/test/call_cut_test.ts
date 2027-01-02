// A CALL is exactly as long as its fields say
// (docs/internal/sidecar-protocol.md): one that is shorter, or has bytes
// left over, cannot be read. Each CALL of a request, the first of two
// trips and the second, is given whole, then cut at every byte of its
// args, then with a byte left over. Whole, it is answered. Cut or longer,
// it is refused as a CALL that cannot be read, never answered.
//
// The second CALL's rows hold every type of value, and a longer CALL is
// given before each cut one, so that what is past the end of a cut CALL
// is an earlier frame's bytes wherever frames share a buffer: a reader
// that goes by the buffer's end and not the CALL's would read them.
//
// The real bin answers (`kissly replay` starts it), in a project of its
// own, as a build leaves one.
//
// Then CALLs whose body is not JSON: refused, with its size and where it
// stops being JSON, and no word of it in the answer or in what the
// process prints, since a visitor sent it.
//
// Run: npx tsx packages/ts/test/call_cut_test.ts

import { failureRead } from "./failure_data.ts";
import { spawnSync } from "node:child_process";
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import { replay_fd_variable } from "../src/replay.ts";
import {
  buildCallFrame, operation_context_size, ResultFlag, TypeTag,
} from "../src/protocol_generated.ts";

let failed = 0;
function check(name: string, ok: boolean, detail = ""): void {
  console.log(`  ${name}: ${ok ? "OK" : `FAILED\n${detail}`}`);
  if (!ok) failed += 1;
}

const source = `export const route = (req: any) => ({ data: { name: JSON.parse(req.body).name } });
export const prefetch = (_ctx: any, db: any) => ({ items: db.queryAll("SELECT * FROM t LIMIT 5", []) });
export const handle = () => "ok";
export const render = (ctx: any, page: any) => {
  page.html("<p>" + ctx.data.name + " " + ctx.prefetched.items.length + "</p>", {});
};
`;

const body = Buffer.from(`{"name":"the request's own"}`);

/** The operation's context: a time, a visitor, no user, a seed. */
function contextWrite(args: Buffer): void {
  args.writeBigUInt64BE(1_765_000_000_123_456n, 0);
  args[8] = 0xab;
  args.fill(0x5e, 40, 72);
}

/** The args of a route_prefetch CALL: `[context][method][path][body]`. */
function routePrefetchArgs(): Buffer {
  const path = Buffer.from("/show");
  const args = Buffer.alloc(operation_context_size + 1 + 2 + path.length + 2 + body.length);
  contextWrite(args);
  let pos = operation_context_size;
  args[pos] = 2; pos += 1; // POST
  pos = args.writeUInt16BE(path.length, pos);
  pos += path.copy(args, pos);
  pos = args.writeUInt16BE(body.length, pos);
  pos += body.copy(args, pos);
  if (pos !== args.length) throw new Error("the test's own CALL is not its length");
  return args;
}

/** One row set of two rows, each with a value of every type. The last
 *  value of all is a text or a blob: cut inside it, nothing after it is
 *  missing, so only its own length says the CALL was cut. */
function rowSet(last: "text" | "blob"): Buffer {
  const parts: Buffer[] = [];
  const u16 = (value: number) => { const b = Buffer.alloc(2); b.writeUInt16BE(value); return b; };
  const sized = (bytes: Buffer) => [u16(bytes.length), bytes];
  const columns = last === "text"
    ? ["whole", "float", "none", "blob", "text"] : ["whole", "float", "none", "text", "blob"];
  parts.push(u16(columns.length));
  for (const column of columns) parts.push(...sized(Buffer.from(column)));
  const count = Buffer.alloc(4);
  count.writeUInt32BE(2);
  parts.push(count);
  for (const text of ["é", "a row's text, long enough to be cut in"]) {
    const whole = Buffer.alloc(9);
    whole[0] = TypeTag.integer;
    whole.writeBigInt64LE(123_456_789n, 1);
    const float = Buffer.alloc(9);
    float[0] = TypeTag.float;
    float.writeDoubleLE(2.5, 1);
    const textValue = [Buffer.from([TypeTag.text]), ...sized(Buffer.from(text))];
    const blobValue = [Buffer.from([TypeTag.blob]), ...sized(Buffer.from([1, 2, 3, 4, 5, 6, 7]))];
    parts.push(whole, float, Buffer.from([TypeTag.null]));
    parts.push(...(last === "text" ? [...blobValue, ...textValue] : [...textValue, ...blobValue]));
  }
  return Buffer.concat(parts);
}

/** The args of a handle_render CALL whose route already ran:
 *  `[context][operation][id][no route][no parameters][body][no packed
 *  files][1 row set]`. */
function handleRenderArgs(last: "text" | "blob", body: Buffer): Buffer {
  const rows = rowSet(last);
  const fixed = Buffer.alloc(operation_context_size + 2 + 16 + 2 + 2 + 2 + body.length + 2 + 1);
  contextWrite(fixed);
  let pos = operation_context_size;
  pos = fixed.writeUInt16BE(1, pos); // the operation `show`
  pos += 16 + 2 + 2; // no id, no route, no parameters
  pos = fixed.writeUInt16BE(body.length, pos);
  pos += body.copy(fixed, pos);
  pos += 2; // no packed files
  fixed[pos] = 1; pos += 1;
  if (pos !== fixed.length) throw new Error("the test's own CALL is not its length");
  return Buffer.concat([fixed, rows]);
}

function callFrame(requestId: bigint, name: string, args: Uint8Array): Buffer {
  const frame = new Uint8Array(11 + name.length + args.length);
  return Buffer.from(frame.subarray(0, buildCallFrame(frame, requestId, name, args)));
}

/** The args of a submitted_prefetch CALL of the cron `nightly`:
 *  `[context][operation][no id][body]`. */
function submittedPrefetchArgs(body: Buffer): Buffer {
  const fixed = Buffer.alloc(operation_context_size + 2 + 16 + 2);
  contextWrite(fixed);
  fixed.fill(0, 8, 40); // nobody asks
  fixed.writeUInt16BE(2, operation_context_size); // the operation `nightly`
  fixed.writeUInt16BE(body.length, operation_context_size + 2 + 16);
  return Buffer.concat([fixed, body]);
}

interface Answer { flag: number; class: string; text: string }

/** What the bin answers to each of `frames`, in order, and what it
 *  printed. */
function answers(frames: Buffer[]): { found: Answer[]; printed: string } {
  const project = mkdtempSync(join(tmpdir(), "framework-cut-test-"));
  try {
    for (const directory of ["src", "framework/run/src"]) {
      mkdirSync(join(project, directory), { recursive: true });
      writeFileSync(join(project, directory, "a.ts"), source);
    }
    writeFileSync(join(project, "package.json"), `{ "type": "module" }\n`);
    const table = "const table = (e: any) => Object.freeze(Object.assign(Object.create(null), e));";
    const here = "." + "/";
    writeFileSync(join(project, "framework/handlers.generated.ts"), `${table}
import * as a from "${here}run/src/a.ts";
export const routeTable = [{ operation: "show", method: "post", pattern: "/show", query_params: [] }];
export const crons = table({ nightly: 1000 }), workerFunctions = table({});
export const prefetchParams = table({ show: [{ params: [] }], nightly: [] });
export const prefetchKeyMap = table({ show: [{ key: "items", mode: "queryAll" }], nightly: [] });
export const OperationValues = table({ show: 1, nightly: 2 });
export const statuses = table({ show: ["ok"], nightly: ["ok"] });
export const buildDigest = 1n;
export const phases = table({ show: a, nightly: { prefetch: () => ({}), handle: () => "ok" } });
`);
    const input = Buffer.concat(frames.flatMap((frame) => {
      const length = Buffer.alloc(4);
      length.writeUInt32LE(frame.length);
      return [length, frame];
    }));
    const bin = fileURLToPath(new URL("../src/bin/framework-replay.ts", import.meta.url));
    const run = spawnSync(process.execPath, ["--import", import.meta.resolve("tsx"), bin], {
      cwd: project, input, stdio: ["pipe", "pipe", "pipe", "pipe"],
      env: { ...process.env, [replay_fd_variable]: "3" }, maxBuffer: 64 * 1024 * 1024,
    });
    const output = run.output[3] as unknown as Buffer;
    if (output.length < 4) throw new Error(`it answered nothing:\n${run.stderr}`);
    const found: Answer[] = [];
    for (let pos = 4 + output.readUInt32LE(0); pos + 4 <= output.length;) {
      const length = output.readUInt32LE(pos);
      const frame = output.subarray(pos + 4, pos + 4 + length);
      const flag = frame[9];
      const failure = flag === ResultFlag.failure ? failureRead(frame.subarray(10)) : null;
      found.push({ flag, class: failure?.class ?? "", text: failure?.text ?? "" });
      pos += 4 + length;
    }
    if (found.length !== frames.length) {
      throw new Error(`${frames.length} CALLs, ${found.length} answers:\n${run.stderr}`);
    }
    return { found, printed: `${run.stdout}${run.stderr}` };
  } finally {
    rmSync(project, { recursive: true });
  }
}

for (const [what, name, args] of [
  ["a route_prefetch CALL", "route_prefetch", routePrefetchArgs()],
  ["a handle_render CALL, its last value a text", "handle_render", handleRenderArgs("text", body)],
  ["a handle_render CALL, its last value a blob", "handle_render", handleRenderArgs("blob", body)],
] as Array<[string, string, Buffer]>) {
  console.log(`${what}:`);
  // The whole CALL with bytes after it, sent before each cut one: what an
  // earlier frame leaves where frames share a buffer.
  const longer = callFrame(1n, name, Buffer.concat([args, Buffer.alloc(64, 0x41)]));
  const frames = [callFrame(1n, name, args), callFrame(1n, name, Buffer.concat([args, Buffer.alloc(1)]))];
  for (let length = 0; length < args.length; length += 1) {
    frames.push(longer, callFrame(1n, name, args.subarray(0, length)));
  }
  const { found } = answers(frames);
  check("whole, it is answered", found[0].flag === ResultFlag.success, JSON.stringify(found[0]));
  const unreadable = (answer: Answer) =>
    answer.flag === ResultFlag.failure && answer.class === "call_unreadable";
  check("with one byte left over, it cannot be read", unreadable(found[1]), JSON.stringify(found[1]));
  const longerRead: string[] = [];
  const wrong: string[] = [];
  for (let length = 0; length < args.length; length += 1) {
    if (!unreadable(found[2 + 2 * length])) longerRead.push(`before cut ${length}`);
    const answer = found[3 + 2 * length];
    if (!unreadable(answer)) wrong.push(`cut to ${length} of ${args.length}: ${JSON.stringify(answer)}`);
  }
  check("with 64 bytes left over, each time, it cannot be read", longerRead.length === 0,
    `${longerRead.length} were read`);
  check(`cut at each of its ${args.length} bytes, it cannot be read`, wrong.length === 0,
    `${wrong.length} were read; the first:\n${wrong.slice(0, 12).join("\n")}`);
}

{
  console.log("a body that is not JSON:");
  const not_json = Buffer.from(`{"name":Ann Example}`);
  const { found, printed } = answers([
    callFrame(1n, "handle_render", handleRenderArgs("text", not_json)),
    callFrame(2n, "submitted_prefetch", submittedPrefetchArgs(not_json)),
  ]);
  const wanted = [
    "show: the CALL's body is not JSON: at byte 8 of 20",
    "submitted_prefetch of nightly: the body is not JSON: at byte 8 of 20",
  ];
  for (const [index, words] of wanted.entries()) {
    check(words, found[index].flag === ResultFlag.failure && found[index].text === words,
      JSON.stringify(found[index]));
  }
  check("none of it is printed", !printed.includes("Ann") && !printed.includes("Example"), printed);
}

if (failed > 0) {
  console.error(`\n${failed} cut CALL test(s) failed.`);
  process.exitCode = 1;
} else {
  console.log("\nAll cut CALL tests passed.");
}
