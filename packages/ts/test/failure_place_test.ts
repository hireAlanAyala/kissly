// What a handler's failure is said to be, and where: the words and the
// developer's own line (src/place.ts), and a promise a handler left that
// fails (src/left.ts).
//
// The real bin answers the CALLs (`kissly replay` and `check` start
// it) in a project of its own, as a build leaves one: the handlers' file,
// its copy in framework/run/, and the generated module over the copy.
//
// Run: npx tsx packages/ts/test/failure_place_test.ts

import { failureSaid } from "./failure_data.ts";
import { spawnSync } from "node:child_process";
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import { projectPath, routeIdPlace, workerPlace } from "../src/place.ts";
import { left_fails_variable, replay_fd_variable } from "../src/replay.ts";
import {
  buildCallFrame, failure_text_max, operation_context_size, ResultFlag,
} from "../src/protocol_generated.ts";

let failed = 0;
function check(name: string, ok: boolean, detail = ""): void {
  console.log(`  ${name}: ${ok ? "OK" : `FAILED\n${detail}`}`);
  if (!ok) failed += 1;
}

// Line 1 is the first of this text: each handle is on the line its
// number says.
const source = `export const throws = () => { helper(undefined); };
function helper(card: any) { return card.number; }
export const throws_text = () => { throw "no card"; };
export const throws_object = () => { throw { code: 4 }; };
export const throws_cause = () => { throw new Error("fetch failed", { cause: new Error("connect ECONNREFUSED 127.0.0.1:9") }); };
export const throws_causes = () => { throw new Error("fetch failed", { cause: new AggregateError([new Error("no ::1"), new Error("no 127.0.0.1")]) }); };
export const address = () => { throw new Error("Failed to parse URL from undefined/charge"); };
export const long = () => { throw new Error("é".repeat(5000)); };
export const row = (ctx: any) => { ctx.prefetched.item.name; };
export const list = (ctx: any) => { ctx.prefetched.item.map((item: any) => item.name); };
export const sdk = (_ctx: any, db: any) => { db.execute("DELETE FROM t WHERE id = ?1", [undefined], { rows: "any" }); };
export const returns = () => ({ stat: "ok" });
export const leaves = () => { later(); return "ok"; };
async function later() { throw new Error("late"); }
export const fine = () => "ok";
export const adds = (ctx: any) => { ctx.total = 5; return "ok"; };
export const own = () => { const mine: any = Object.freeze({}); mine.total = 5; return "ok"; };
export const pushes = (ctx: any) => { ctx.rows.push(5); return "ok"; };
`;
const names = [...source.matchAll(/^export const (\w+)/gm)].map((match) => match[1]);
const OperationValues = Object.fromEntries(names.map((name, index) => [name, index + 1]));

/** A handle_render CALL frame, its route already run, with one row set of
 *  no rows: the prefetch's `item`. */
function callFrame(requestId: bigint, operation: string): Buffer {
  const args = Buffer.alloc(operation_context_size + 2 + 16 + 2 + 2 + 2 + 2 + 1 + 2 + 2 + 4 + 4);
  args.writeBigUInt64BE(1_765_000_000_123_456n, 0);
  args[8] = 0xab; // a visitor
  args.fill(0x5e, 40, 72); // the seed
  let pos = operation_context_size;
  pos = args.writeUInt16BE(OperationValues[operation], pos);
  pos += 16 + 2 + 2 + 2 + 2; // the id; no route, parameters, body, packed files
  args[pos] = 1; pos += 1;
  pos = args.writeUInt16BE(1, pos);
  pos = args.writeUInt16BE(4, pos);
  args.write("name", pos);
  const frame = new Uint8Array(11 + 13 + args.length);
  return Buffer.from(frame.subarray(0, buildCallFrame(frame, requestId, "handle_render", args)));
}

/** What the bin answers to a CALL of each of `operations`, and prints. */
function answers(
  operations: string[], environment: Record<string, string>,
): { texts: string[]; flags: number[]; stderr: string } {
  const project = mkdtempSync(join(tmpdir(), "framework-place-test-"));
  try {
    for (const directory of ["src", "framework/run/src"]) {
      mkdirSync(join(project, directory), { recursive: true });
      writeFileSync(join(project, directory, "a.ts"), source);
    }
    // A module, as a new project is (templates/ts/package.json): its
    // lines are strict, so a field put on a sealed context throws.
    writeFileSync(join(project, "package.json"), `{ "type": "module" }\n`);
    const table = "const table = (e: any) => Object.freeze(Object.assign(Object.create(null), e));";
    const here = "." + "/";
    writeFileSync(join(project, "framework/handlers.generated.ts"), `${table}
import * as a from "${here}run/src/a.ts";
const names = ${JSON.stringify(names)};
const each = (of: (name: string) => unknown) => table(Object.fromEntries(names.map((n) => [n, of(n)])));
export const routeTable = [], crons = table({}), workerFunctions = table({}), prefetchParams = table({});
export const prefetchKeyMap = each(() => [{ key: "item", mode: "query" }]);
export const OperationValues = table(${JSON.stringify(OperationValues)});
export const statuses = each(() => ["ok"]);
export const buildDigest = 1n;
export const phases = each((name) => ({
  route: () => null, prefetch: () => ({}), handle: (a as any)[name],
  render: (_ctx: any, page: any) => page.html("<p>ok</p>", {}),
}));
`);
    const input = Buffer.concat(operations.flatMap((operation, index) => {
      const frame = callFrame(BigInt(index + 1), operation);
      const length = Buffer.alloc(4);
      length.writeUInt32LE(frame.length);
      return [length, frame];
    }));
    const bin = fileURLToPath(new URL("../src/bin/framework-replay.ts", import.meta.url));
    const run = spawnSync(process.execPath, ["--import", import.meta.resolve("tsx"), bin], {
      cwd: project, input, stdio: ["pipe", "pipe", "pipe", "pipe"],
      env: { ...process.env, [replay_fd_variable]: "3", ...environment },
    });
    const output = run.output[3] as unknown as Buffer;
    const found = { texts: [] as string[], flags: [] as number[], stderr: String(run.stderr) };
    for (let pos = 4 + output.readUInt32LE(0); pos + 4 <= output.length;) {
      const length = output.readUInt32LE(pos);
      const frame = output.subarray(pos + 4, pos + 4 + length);
      found.flags.push(frame[9]);
      found.texts.push(frame[9] === ResultFlag.failure ? failureSaid(frame.subarray(10)) : "");
      pos += 4 + length;
    }
    return found;
  } finally {
    rmSync(project, { recursive: true });
  }
}

console.log("a handler that threw:");
{
  const throwing: Array<[string, string, string]> = [
    ["throws", "the first of the project's lines, in its own file",
      "Cannot read properties of undefined (reading 'number') (at src/a.ts:2:42)"],
    ["throws_text", "a value that is no Error", "threw a value that is not an Error, \"no card\": " +
      "`throw new Error(\"...\")` says where"],
    ["throws_object", "an object that is no Error", "threw a value that is not an Error, " +
      "{\"code\":4}: `throw new Error(\"...\")` says where"],
    ["throws_cause", "the cause, where Node keeps why",
      "fetch failed: connect ECONNREFUSED 127.0.0.1:9 (at src/a.ts:5:43)"],
    ["throws_causes", "a cause of several", "fetch failed: no ::1, no 127.0.0.1 (at src/a.ts:6:44)"],
    ["address", "an address with undefined in it", "Failed to parse URL from undefined/charge. A " +
      "part of the address is undefined: is an environment variable not set? (at src/a.ts:7:38)"],
    ["row", "a row that is not there: the query that found none",
      "Cannot read properties of null (reading 'name'). Found no row: `item` (at src/a.ts:9:56)"],
    ["list", "a list's method of a row that is not there: what a list needs",
      "Cannot read properties of null (reading 'map'). Found no row: `item`. db.query gives one " +
      "row, or null: for a list, write db.queryAll, its SQL ending with LIMIT and a number " +
      "(at src/a.ts:10:57)"],
    ["adds", "a field put on the context: why not, and what to write instead",
      "Cannot add property total, object is not extensible. If this is `ctx`, `random` or `db`: " +
      "what a phase is given takes no field of yours, because it would still be there for the " +
      "next visitor's request. Pass `total` to the function that needs it, or work it out again " +
      "from the rows (at src/a.ts:16:41)"],
    ["own", "a field put on the developer's own frozen object: the same words, which say if",
      "Cannot add property total, object is not extensible. If this is `ctx`, `random` or `db`: " +
      "what a phase is given takes no field of yours, because it would still be there for the " +
      "next visitor's request. Pass `total` to the function that needs it, or work it out again " +
      "from the rows (at src/a.ts:17:70)"],
    ["pushes", "a row added to the empty rows: the engine's words alone",
      "Cannot add property 0, object is not extensible (at src/a.ts:18:48)"],
  ];
  const { texts, stderr } = answers(
    [...throwing.map(([operation]) => operation), "long", "sdk", "returns"], {});
  throwing.forEach(([operation, name, words], index) => {
    check(name, texts[index] === `[handle] .${operation}: ${words}`, texts[index]);
  });
  const [long, sdk, returns] = texts.slice(throwing.length);
  const longText = Buffer.byteLength(long) - Buffer.byteLength(" (at src/a.ts:8:35)");
  check("a long message is cut, on a character, and its place is not",
    long.endsWith("é (at src/a.ts:8:35)") && longText <= failure_text_max &&
      longText > failure_text_max - 2, long.slice(-60));
  check("what the SDK refuses is at the line that called it",
    sdk.startsWith("[handle] .sdk: db.execute: ?1 is undefined") &&
      sdk.endsWith(" (at src/a.ts:11:49)"), sdk);
  check("what is refused after the handler returned has no place, and names no line of ours",
    returns.startsWith("[handle] .returns: ") && !returns.includes(" (at "), returns);
  check("the stack printed names the project's own files",
    stderr.includes("at helper (src/a.ts:2:42)") && !stderr.includes("framework/run"), stderr);
}

console.log("a promise a handler left:");
{
  const failing = answers(["fine", "leaves", "fine"], { [left_fails_variable]: "1" });
  check("under `check` it fails the action that ran, and no other",
    failing.texts.join("|") === "|[action] .leaves: a promise failed that nobody waits for: late " +
      "(at src/a.ts:14:32)|", failing.texts.join("|"));
  const live = answers(["leaves", "fine"], {});
  check("else the answer is the handler's, and the next CALL is answered",
    live.flags.length === 2 && live.flags.every((flag) => flag === ResultFlag.success),
    live.flags.join());
  check("and it is said, with its line, the action and what to do",
    live.stderr.includes("error: a promise that a handler left failed: late (at src/a.ts:14:32)\n" +
      "  = after: .leaves, the last to run\n") && live.stderr.includes("[worker]"), live.stderr);
}

console.log("the line a route returns its id at:");
{
  const project = mkdtempSync(join(tmpdir(), "framework-place-test-"));
  const back = process.cwd();
  try {
    mkdirSync(join(project, "src"));
    mkdirSync(join(project, "framework"));
    const here = "." + "/";
    writeFileSync(join(project, "framework/handlers.generated.ts"), ["one", "several", "gone", "arrow"]
      .map((name) => `import { route as route__${name} } from "${here}run/src/${name}.ts";\n`)
      .join("") + ["mail", "send"].map((name) =>
        `import { ${name} as worker__${name} } from "${here}run/src/${name}.ts";\n`).join(""));
    writeFileSync(join(project, "src/send.ts"), `// [worker] .send
// timeout 30s
// failed .send_failed

// Sends it.
/* By mail. */ /* A note
   of two lines, with a function in its words.
 */
  export const send = async (ctx: any) => { helper(ctx); };

function helper(ctx: any) { return ctx.id; }
`);
    writeFileSync(join(project, "src/mail.ts"), `// [worker] .mail_all
export async function all() {}

// [worker] .mail
// timeout 30s
// failed .mail_failed
export async function mail(ctx: any) { if (ctx.data.to !== "") action.mailed(ctx.id, {}); }
`);
    writeFileSync(join(project, "src/one.ts"), `// [route] .one_more
export function other(req: any) { return { id: 1 }; }

// [route] .one
// match POST /one/:id
export function route(req: any) {
  const parsed = { id: req.body.id };
  if (parsed === null) return null;
  return {
    id: req.params.thing_id,
    data: { kept: parsed.id },
  };
}
const after = { id: 1 };
`);
    writeFileSync(join(project, "src/several.ts"), `// [route] .several
export function route(req: any) {
  if (req.body === "") return { id: req.params.a };
  return { id: req.params.b };
}
`);
    writeFileSync(join(project, "src/arrow.ts"), `// [route] .arrow
// match POST /arrow/:id
/*
 * function of the route
 */
export const route = (req: any) => {
  return { id: req.params.id };
};

function helper() { return { id: 1 }; }
`);
    process.chdir(project);
    const arrowRoute = routeIdPlace("arrow");
    check("a route that is no `function`: its own id, not a helper's",
      arrowRoute === "src/arrow.ts:7:12", arrowRoute);
    const one = routeIdPlace("one");
    check("the one it returns", one === "src/one.ts:10:5", one);
    const several = routeIdPlace("several");
    check("of several, the function", several === "src/several.ts:2:1", several);
    check("a file that is gone says none", routeIdPlace("gone") === "", routeIdPlace("gone"));
    check("an action that is not there says none", routeIdPlace("nosuch") === "");
    const unnamed = workerPlace("mail");
    check("a worker that named none: its function", unnamed === "src/mail.ts:7:1", unnamed);
    const arrow = workerPlace("send");
    check("one that is no `function`: its own line, not a helper's", arrow === "src/send.ts:9:3",
      arrow);
    check("a worker that is not there says none", workerPlace("nosuch") === "");
  } finally {
    process.chdir(back);
    rmSync(project, { recursive: true });
  }
}

{
  // The framework's package is in the project's own folder, where the
  // link in node_modules leads: a line of it is never the developer's.
  const paths: Array<[string, string | null]> = [
    ["/p/src/a.ts", "src/a.ts"],
    ["/p/framework/run/src/a.ts", "src/a.ts"],
    ["/p/framework/node/src/bin/framework-sidecar.ts", null],
    ["/p/node_modules/tsx/index.js", null],
    ["/q/src/a.ts", null],
  ];
  for (const [path, own] of paths) {
    check(`whose file ${path} is`, projectPath(path, "/p") === own, String(projectPath(path, "/p")));
  }
}

if (failed > 0) {
  console.error(`\n${failed} failure place test(s) failed.`);
  process.exit(1);
}
console.log("\nAll failure place tests passed.");
