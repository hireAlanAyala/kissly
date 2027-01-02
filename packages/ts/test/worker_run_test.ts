// worker_run.ts: a worker's own code as `kissly check` runs it. The
// stand-in's side is played here: each command is given to `runner`, and
// what it says is read back. That the process has no network is the
// kernel's, and tested where the process is made
// (src/check_worker_code.zig).
//
// Run: npx tsx packages/ts/test/worker_run_test.ts

import { connect, createServer, type AddressInfo } from "node:net";
import { setTimeout as sleep } from "node:timers/promises";
import { action } from "../src/action.ts";
import {
  clockInstall, clockSet, runner, unsaid_looks_max, unsaidYet, type Said,
} from "../src/worker_run.ts";

const realNow = performance.now.bind(performance);
// The clock's own timer keeps no process running (the workers' process is
// kept by the pipe its commands come on): this one keeps the test's.
setInterval(() => {}, 1000);

let failed = 0;
function check(name: string, ok: boolean, detail = ""): void {
  if (ok) {
    console.log(`  ${name}: OK`);
  } else {
    failed += 1;
    console.error(`  ${name}: FAILED ${detail}`);
  }
}

const turn = () => new Promise<void>((resolve) => setImmediate(resolve));
async function until(done: () => boolean): Promise<void> {
  const began = realNow();
  while (!done() && realNow() - began < 5000) await turn();
}

// --- The clock: the test's, and it moves only with a timer ---
{
  const RealDate = Date;
  const machine = RealDate.now();
  clockInstall();
  check("the clock is the machine's until a run sets it", Math.abs(Date.now() - machine) < 1000);
  const january = 1767225600000;
  clockSet(january);
  const now = Date.now();
  check("Date.now() is the test's time", now === january, String(now));
  const made = new Date();
  check("new Date() is the test's time", made.getTime() === january, made.toISOString());
  // To the day: as text it is in the machine's zone.
  check("Date() is the test's time", (Date as unknown as () => string)().slice(0, 15) ===
    new RealDate(january).toString().slice(0, 15));
  check("a date made of a value is that value", new Date(5).getTime() === 5);
  check("a date is a Date, whoever made it",
    new Date() instanceof RealDate && new RealDate() instanceof Date);
  check("Date.UTC and Date.parse are the machine's", Date.UTC(2026, 0, 1) === january &&
    Date.parse("2026-01-01T00:00:00Z") === january);
  const measured = performance.now();
  const began = realNow();
  for (let spin = 0; spin < 3e6; spin++);
  check("it stands still while code runs", Date.now() === january &&
    performance.now() === measured);
  await new Promise((resolve) => setTimeout(resolve, 20));
  // Nobody says the process only waits: the timer fires at its real time.
  check("a timer fires at its time by the machine's clock when nothing jumps",
    realNow() - began >= 15, String(realNow() - began));
  check("the clock is then at the timer's time, to the millisecond",
    Date.now() === january + 20 && performance.now() === measured + 20,
    String(Date.now() - january));
  let fired = "";
  const second = setTimeout(() => { fired += "b"; }, 10);
  setTimeout(() => { fired += "a"; }, 10);
  const cleared = setTimeout(() => { fired += "c"; }, 5);
  clearTimeout(cleared);
  second.refresh();
  const ticks = setInterval(() => { fired += "i"; }, 4);
  await sleep(11);
  clearInterval(Number(ticks));
  await sleep(5);
  check("timers fire in the order of their times, a cleared one never, an interval again",
    fired === "iiab", fired);
  let reason = "";
  AbortSignal.timeout(7).addEventListener("abort", (event) => {
    reason = (event.target as AbortSignal).reason.name;
  });
  await sleep(8);
  check("AbortSignal.timeout is on this clock", reason === "TimeoutError", reason);
  const stopped = await sleep(1000, "x", { signal: AbortSignal.timeout(3) }).catch((e) => e.name);
  check("a wait given a signal ends with it", stopped === "AbortError", String(stopped));
}

// --- Runs ---

const id = "0102030405060708090a0b0c0d0e0f10";
const registry = {
  OperationValues: { root: 0, charged: 7, refused: 8, other: 9 },
  workerFunctions: {
    names: {
      operations: ["charged", "refused"],
      fn: async (ctx: any) => {
        action.charged(ctx.id, { amount: ctx.data.amount, year: new Date().getUTCFullYear() });
      },
    },
    nothing: { operations: [], fn: async () => {} },
    throws: { operations: [], fn: async () => { throw new Error("the bank said nothing"); } },
    reads: {
      operations: ["charged"],
      fn: async (ctx: any, db: any) => {
        const row = await db.query("SELECT total FROM orders WHERE id = ?1", [ctx.id]);
        if (row === null) throw new Error("no such order");
        action.charged(ctx.id, {});
      },
    },
    waits: {
      operations: [],
      fn: (ctx: any) => new Promise<void>((_, reject) => {
        ctx.signal.addEventListener("abort", () => reject(ctx.signal.reason));
      }),
    },
    sleeps: {
      operations: ["charged"],
      fn: async (ctx: any) => {
        const began = Date.now();
        await sleep(ctx.data.ms);
        action.charged(ctx.id, { waited: Date.now() - began });
      },
    },
    own_limit: {
      operations: [],
      fn: (ctx: any) => new Promise<void>((_, reject) => {
        const limit = AbortSignal.timeout(10_000);
        limit.addEventListener("abort", () => reject(limit.reason));
      }),
    },
    goes_on: {
      operations: [],
      fn: async (ctx: any) => {
        await new Promise<void>((resolve) => ctx.signal.addEventListener("abort", resolve));
        await new Promise((resolve) => setTimeout(resolve, 40));
      },
    },
    names_another: {
      operations: ["charged"],
      fn: async (ctx: any) => { (action as any).other(ctx.id, {}); },
    },
  },
} as any;

/** The stand-in's side. `quiet`: what it says when the worker says it
 *  only waits (its activity so far); null says nothing, as a stand-in
 *  that still reads a request does. What was asked is not in the list:
 *  `asked` counts it, and goes on after the run's end, when the process
 *  asks whether anything is still on its way. `asked_to_end` is the
 *  count at the end: how long after it this side looks is the
 *  machine's to say. */
async function play(
  worker: string,
  data: string,
  answers: (said: Said, give: (line: string) => void) => void = () => {},
  quiet: (() => number) | null = null,
  timeout = 30_000,
): Promise<Said[] & { asked: number; asked_to_end: number }> {
  const said = Object.assign([] as Said[], { asked: 0, asked_to_end: 0 });
  let take: (line: string) => void = () => {};
  take = runner(registry, (one) => {
    if ("idle" in one) {
      said.asked += 1;
      if (quiet !== null) {
        take(JSON.stringify({ quiet: { question: one.idle, activity: quiet() } }));
      }
      return;
    }
    if ("end" in one) said.asked_to_end = said.asked;
    said.push(one);
    answers(one, take);
  }, (run) => !run.asks);
  take(JSON.stringify({ run: { worker, id, data, now: 1767225600000, timeout } }));
  await until(() => said.some((one) => "end" in one));
  return said;
}

// A worker is given its whole time, and nobody waits for it.
{
  const began = realNow();
  const said = await play("sleeps", '{"ms": 60000}', undefined, () => 7, 120_000);
  check("a worker that waits a minute ends at once, a minute later by its clock",
    JSON.stringify(said) ===
      '[{"end":{"kind":"named","action":"charged","data":"{\\"waited\\":60000}"}}]' &&
    realNow() - began < 5000, `${JSON.stringify(said)} ${realNow() - began}`);
  check("the clock jumps only when told twice that nothing is on its way",
    said.asked_to_end === 2, String(said.asked_to_end));
}
{
  // The stand-in read something between the two answers: asked again.
  let activity = 0;
  const said = await play("sleeps", '{"ms": 60000}', undefined,
    () => (activity < 3 ? ++activity : activity), 120_000);
  check("no jump while the stand-in's count still moves", said.asked_to_end === 4,
    String(said.asked_to_end));
}
{
  const began = realNow();
  const said = await play("sleeps", '{"ms": 30}', undefined, null);
  check("a stand-in that does not say so: the wait is waited", realNow() - began >= 25 &&
    said.asked >= 1 && said.length === 1, `${realNow() - began} ${said.asked}`);
}
{
  const said = await play("own_limit", "{}", undefined, () => 0, 60_000);
  check("a worker's own limit of 10 seconds is reached before its timeout of a minute",
    JSON.stringify(said) === '[{"end":{"kind":"threw","text":' +
      '"The operation was aborted due to timeout"}}]', JSON.stringify(said));
}
{
  const said = await play("waits", "{}", undefined, () => 0, 60_000);
  check("a worker that waits for ever is told when its timeout has passed",
    JSON.stringify(said) === '[{"aborted":true},{"end":{"kind":"threw","text":' +
      '"the run of .waits has ended: its timeout passed"}}]', JSON.stringify(said));
}
{
  const began = realNow();
  const said = await play("goes_on", "{}", undefined, () => 0, 60_000);
  check("after its timeout the clock is the machine's, and a wait it begins is said",
    JSON.stringify(said) === '[{"aborted":true},{"waits":40},' +
      '{"end":{"kind":"threw","text":"returned without naming an action"}}]' &&
    realNow() - began >= 35, `${JSON.stringify(said)} ${realNow() - began}`);
}

// After its end the process says when nothing more of the run is on its
// way: asked twice of the stand-in, as a jump is, and no jump made.
{
  const said = await play("names", '{"amount": 3998}', undefined, () => 3);
  await until(() => said.some((one) => "settled" in one));
  check("a run that ended is said to be settled, after its end, told twice that nothing comes",
    said.length === 2 && "end" in said[0]! && said.asked === 2,
    `${JSON.stringify(said)} ${said.asked}`);
}
{
  const said = await play("names", '{"amount": 3998}', undefined, null);
  // Asked first, then the wait: a machine that stands still for the 30 ms
  // has not let it ask.
  await until(() => said.asked >= 1);
  const began = realNow();
  await until(() => realNow() - began > 30);
  check("nothing is said to be settled when the stand-in does not say that nothing comes",
    said.length === 1 && said.asked >= 1, `${JSON.stringify(said)} ${said.asked}`);
}

{
  const said = await play("names", '{"amount": 3998}');
  check("a run that names an action says its name and its data", said.length === 1 &&
    JSON.stringify(said[0]) ===
      '{"end":{"kind":"named","action":"charged","data":"{\\"amount\\":3998,\\"year\\":2026}"}}',
  JSON.stringify(said));
}
{
  const said = await play("nothing", "{}");
  const none = JSON.stringify(said);
  check("a run that names none fails, in the server's words", none ===
    '[{"end":{"kind":"threw","text":"returned without naming an action"}}]', none);
}
{
  const said = await play("throws", "{}");
  check("a run that throws says what", JSON.stringify(said) ===
    '[{"end":{"kind":"threw","text":"the bank said nothing"}}]', JSON.stringify(said));
}
{
  const said = await play("no_such", "{}");
  check("a worker the project has not is no run", "end" in said[0] && said[0].end.kind === "threw");
}
{
  const said = await play("names_another", "{}");
  check("an action that is not the worker's fails the run, as on a server",
    "end" in said[0] && said[0].end.kind === "threw", JSON.stringify(said));
}
{
  // The stand-in answers with no row, then the run ends as its code says.
  const said = await play("reads", "{}", (one, give) => {
    if ("query" in one) give(JSON.stringify({ answer: { ok: true, rows: "000000000000" } }));
  });
  const query = said[0] as Extract<Said, { query: unknown }>;
  check("a query is asked of the stand-in, with its parameters", "query" in query &&
    query.query.mode === "query" && query.query.sql === "SELECT total FROM orders WHERE id = ?1" &&
    query.query.count === 1 && query.query.params.length > 0, JSON.stringify(said));
  check("an answer of no row is null to the worker", JSON.stringify(said[1]) ===
    '{"end":{"kind":"threw","text":"no such order"}}', JSON.stringify(said));
}
for (const [what, rows] of [
  ["a byte after them", "00000000000000"],
  ["a digit that is not hex after them", "000000000000zz"],
] as const) {
  // No row, as above, and something more: not exactly a row set.
  const said = await play("reads", "{}", (one, give) => {
    if ("query" in one) give(JSON.stringify({ answer: { ok: true, rows } }));
  });
  const end = said[1] as Extract<Said, { end: unknown }>;
  check(`rows with ${what} are not read`, end.end.kind === "threw" &&
    /are not exactly a row set/.test((end.end as any).text), JSON.stringify(said));
}
{
  const said = await play("reads", "{}", (one, give) => {
    const refused = { answer: { ok: false, text: "no such table: orders" } };
    if ("query" in one) give(JSON.stringify(refused));
  });
  const end = said[1] as Extract<Said, { end: unknown }>;
  check("a query the database refused throws in the worker", end.end.kind === "threw" &&
    /db\.query: no such table: orders/.test((end.end as any).text), JSON.stringify(said));
}
{
  // Its time is up while it waits for an answer: the query is refused.
  const said = await play("reads", "{}", (one, give) => {
    if ("query" in one) give(JSON.stringify({ abort: true }));
  });
  const end = said[1] as Extract<Said, { end: unknown }>;
  check("a query that waits when the time is up is refused", end.end.kind === "threw" &&
    /timeout passed/.test((end.end as any).text), JSON.stringify(said));
}
{
  const said: Said[] = [];
  const take = runner(registry, (one) => { if (!("idle" in one)) said.push(one); });
  take(JSON.stringify({ run: { worker: "waits", id, data: "{}", now: 0, timeout: 30_000 } }));
  await turn();
  check("a run that waits has said nothing", said.length === 0);
  take(JSON.stringify({ abort: true }));
  await until(() => said.length > 0);
  check("told its time is up, its signal says so", JSON.stringify(said) ===
    '[{"end":{"kind":"threw","text":"the run of .waits has ended: its timeout passed"}}]',
  JSON.stringify(said));
  // The next run is taken: the process is one a server would keep.
  take(JSON.stringify({ run: { worker: "nothing", id, data: "{}", now: 0, timeout: 30_000 } }));
  await until(() => said.length > 1);
  check("the next run is taken after it", JSON.stringify(said[1]) ===
    '{"end":{"kind":"threw","text":"returned without naming an action"}}');
}
{
  let threw = "";
  try {
    runner(registry, () => {})('{"sing": true}');
  } catch (e: any) {
    threw = String(e?.message);
  }
  check("what is no command is refused", /no command/.test(threw), threw);
}

// --- A connection that has carried nothing yet ---
{
  const server = createServer(() => {});
  await new Promise<void>((resolve) => server.listen(0, "127.0.0.1", resolve));
  const { port } = server.address() as AddressInfo;
  const open = async () => {
    const socket = connect(port, "127.0.0.1");
    await new Promise<void>((resolve) => socket.once("connect", resolve));
    return socket;
  };
  const quiet = await open();
  const handles = [server, process.stdin, quiet];
  let looks = 0;
  while (looks <= unsaid_looks_max && unsaidYet(handles)) looks += 1;
  check("a connection that carried nothing is work for so many looks, and then a wait",
    looks === unsaid_looks_max && !unsaidYet(handles), String(looks));
  const said = await open();
  check("another has looks of its own", unsaidYet([quiet, said]));
  said.write("x");
  check("one that carried something only waits", !unsaidYet([server, process.stdin, quiet, said]));
  check("nothing open is no work", !unsaidYet([server, process.stdin]));
  quiet.destroy();
  said.destroy();
  server.close();
}

if (failed > 0) {
  console.error(`worker_run_test: ${failed} failed`);
  process.exit(1);
}
console.log("worker_run_test: all passed");
process.exit(0);
