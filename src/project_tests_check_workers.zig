//! Project tests: a worker's own code under `kissly check`
//! (`check_worker_code.zig`), end to end, on a project as `kissly new`
//! writes it, with one worker that asks a payment service by its name.
//!
//! What is held here is what only a real worker in a real held process
//! shows: that what it sends to a name or an address of the outside comes
//! to the stand-in and nowhere else, that nothing of the developer's
//! environment reaches it, the two failures, when it is run again, and the
//! words of a machine that cannot hold a process. The texts' every case is
//! in `check_worker_said.zig`, the requests' reading in
//! `check_worker_standin.zig`.
//!
//! A machine that does not let a program make a network of its own (GitHub's
//! Ubuntu, a container) says so in `check`: the first test holds that, and
//! the others are skipped there.
//!
//! In a file of its own, imported by `project_tests.zig`: it uses its
//! helpers, and so is in its binary.

const std = @import("std");
const builtin = @import("builtin");
const project_tests = @import("project_tests.zig");
const project_tests_check = @import("project_tests_check.zig");
const Shell = @import("shell.zig");

const replaced = project_tests_check.replaced;

/// An action that asks for the worker, the worker, and the three actions
/// its end runs. The worker sends the key of the job it was given, and the
/// developer's secret if it can read one.
const pay =
    \\import { worker, action } from "kissly";
    \\import type { RouteRequest, HandleContext, WriteDb } from "kissly";
    \\import type { RenderContext, Page, WorkerContext } from "kissly";
    \\
    \\// [route] .pay
    \\// match POST /pay/:id
    \\export function route(req: RouteRequest) {
    \\  return { id: req.params.id, data: JSON.parse(req.body) };
    \\}
    \\
    \\// [prefetch] .pay
    \\export function prefetch() {
    \\  return {};
    \\}
    \\
    \\// [handle] .pay
    \\export function handle(ctx: HandleContext, db: WriteDb): string {
    \\  db.execute(
    \\    "INSERT OR IGNORE INTO items (id, name, created_at) VALUES (?1, 'paying', ?2)",
    \\    [ctx.id, ctx.now], { rows: "any" },
    \\  );
    \\  worker.charge(ctx.id, { cents: Number(ctx.data.cents) || 0 });
    \\  return "ok";
    \\}
    \\
    \\// [render] .pay
    \\export function render(_ctx: RenderContext, page: Page): void {
    \\  page.sig({ message: "Paying." });
    \\}
    \\
    \\// [worker] .charge
    \\// timeout 30s
    \\// failed .charge_failed
    \\export async function charge(ctx: WorkerContext<{ cents: number }>) {
    \\  const answer = await fetch("http://pay.example.test/charges", {
    \\    method: "POST",
    \\    headers: { "content-type": "application/json", "Idempotency-Key": ctx.id },
    \\    body: JSON.stringify({ cents: ctx.data.cents, seen: process.env.PAY_KEY ?? "none" }),
    \\    signal: ctx.signal,
    \\  });
    \\  if (answer.status === 402) return action.refused(ctx.id, {});
    \\  if (!answer.ok) throw new Error(`the card company answered ${answer.status}`);
    \\  const paid = await answer.json();
    \\  action.charged(ctx.id, { charge: String(paid.id) });
    \\}
    \\
    \\// [prefetch] .charged
    \\export function charged_prefetch() {
    \\  return {};
    \\}
    \\
    \\// [handle] .charged
    \\export function charged(ctx: HandleContext, db: WriteDb): string {
    \\  db.execute("UPDATE items SET name = 'paid' WHERE id = ?1", [ctx.id], { rows: "any" });
    \\  return "ok";
    \\}
    \\
    \\// [prefetch] .refused
    \\export function refused_prefetch() {
    \\  return {};
    \\}
    \\
    \\// [handle] .refused
    \\export function refused(ctx: HandleContext, db: WriteDb): string {
    \\  db.execute("UPDATE items SET name = 'refused' WHERE id = ?1", [ctx.id], { rows: "any" });
    \\  return "ok";
    \\}
    \\
    \\// [prefetch] .charge_failed
    \\export function charge_failed_prefetch() {
    \\  return {};
    \\}
    \\
    \\// [handle] .charge_failed
    \\export function charge_failed(ctx: HandleContext, db: WriteDb): string {
    \\  db.execute("UPDATE items SET name = 'unpaid' WHERE id = ?1", [ctx.id], { rows: "any" });
    \\  return "ok";
    \\}
    \\
;

const pay_test =
    \\test: a payment is taken
    \\
    \\ann POST /pay/$order {"cents": 1250}
    \\    -> pay ok
    \\charge $order ends charged {"charge": "ch_1"}
    \\    given {"cents": 1250}
    \\    -> ok
    \\
;

/// Node compiles its reader of HTTP after a process's first request has
/// connected, on another thread, and lists that nowhere. Here it takes a
/// tenth of a second, as on a machine with no processor to spare. The
/// wait is no timer, which the test's clock would jump.
const compile_slow =
    \\const compile = WebAssembly.compile;
    \\WebAssembly.compile = async (bytes: BufferSource) => {
    \\  const word = new Int32Array(new SharedArrayBuffer(4));
    \\  await (Atomics as any).waitAsync(word, 0, 0, 100).value;
    \\  return compile(bytes);
    \\};
    \\
;

/// The list of the right worker, under the words every list begins with.
const list_right =
    \\charge  ran  as tests/pay.test gave it  {"cents": 1250}
    \\charge  sent  POST http://pay.example.test/charges
    \\charge  sent    content-type: application/json
    \\charge  sent    idempotency-key: <id>
    \\charge  sent    {"cents": 1250, "seen": "none"}
    \\charge  connection cut  -> threw "fetch failed: read ECONNRESET": `charge_failed` runs, told "threw"
    \\charge  no answer  -> stopped when its timeout passed: `charge_failed` runs, told "no_answer"
    \\charge  500  -> threw "the card company answered 500": `charge_failed` runs, told "threw"
    \\charge  400  -> threw "the card company answered 400": `charge_failed` runs, told "threw"
    \\charge  402  -> refused {}
    \\charge  empty 200  -> threw "Unexpected end of JSON input": `charge_failed` runs, told "threw"
    \\charge  two tries  sent the same
    \\
;

const ran_right = "1 worker run on its own code, against a service that fails: nothing failed " ++
    "(workers.txt)\n";
const ran_failed = "1 worker run on its own code, against a service that fails: 1 failed\n";
const note_new = "note: workers.txt is new: what each worker's own code sent, and how it ended " ++
    "when the service failed. Read it and commit it\n";
const note_changed = "note: workers.txt changed: `git diff workers.txt`\n";
const note_refused = "note: no worker's own code was run, and workers.txt is as it was: ";
const kept_run = "framework/check/workers/charge.run";

const Said = struct { exit: u8, stdout: []const u8, stderr: []const u8 };

fn check(shell: *Shell) !Said {
    return check_after(shell, "");
}

/// `before`: what stands before the command.
fn check_after(shell: *Shell, comptime before: []const u8) !Said {
    const result = try shell.exec_raw(before ++ "{cli} check", .{ .cli = project_tests.cli_exe });
    return .{
        .exit = switch (result.term) {
            .Exited => |code| code,
            else => return error.CheckDidNotExit,
        },
        .stdout = result.stdout,
        .stderr = result.stderr,
    };
}

fn holds(text: []const u8, words: []const u8) !void {
    errdefer std.debug.print("not in it: {s}\nit: {s}\n", .{ words, text });
    try std.testing.expect(std.mem.indexOf(u8, text, words) != null);
}

fn holds_not(text: []const u8, words: []const u8) !void {
    errdefer std.debug.print("in it: {s}\nit: {s}\n", .{ words, text });
    try std.testing.expect(std.mem.indexOf(u8, text, words) == null);
}

/// The list without the words every list begins with, which end at its
/// first empty line.
fn list_read(shell: *Shell, dir: std.fs.Dir) ![]const u8 {
    const text = try dir.readFileAlloc(shell.arena.allocator(), "workers.txt", 1 << 20);
    try std.testing.expect(std.mem.startsWith(u8, text, "# What each worker's own code did"));
    const at = std.mem.indexOf(u8, text, "\n\n") orelse return error.ListHasNoBeginning;
    return text[at + 2 ..];
}

/// A project with the worker and its test, and the shell in it. A secret
/// of the developer's is in the environment `check` is run from.
fn project_make(shell: *Shell) !struct { path: []const u8, dir: std.fs.Dir } {
    const project = try project_tests.project_new(shell);
    errdefer std.fs.cwd().deleteTree(project) catch {};
    var dir = try std.fs.openDirAbsolute(project, .{});
    errdefer dir.close();
    try shell.env.put("KISSLY_ZIG", project_tests.zig_exe);
    try shell.env.put("KISSLY_CACHE", try project_tests.toolchain_cache(shell));
    try shell.env.put("PAY_KEY", "sk_live_not_for_a_test");
    try dir.writeFile(.{ .sub_path = "src/pay.ts", .data = pay });
    try dir.makeDir("tests");
    try dir.writeFile(.{ .sub_path = "tests/pay.test", .data = pay_test });
    return .{ .path = project, .dir = dir };
}

/// Whether this machine lets `check` hold a process: asked of `check`
/// itself, whose first run of the project says so.
fn machine_holds(first: Said) bool {
    return std.mem.indexOf(u8, first.stderr, note_refused) == null;
}

test "scaffolded project: check runs a worker's own code against a service that fails" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    var project = try project_make(shell);
    defer std.fs.cwd().deleteTree(project.path) catch {};

    defer project.dir.close();

    const dir = project.dir;
    try shell.pushd(project.path);
    defer shell.popd();

    const first = try check(shell);
    errdefer std.debug.print("{s}\n{s}\n", .{ first.stdout, first.stderr });
    try std.testing.expectEqual(@as(u8, 0), first.exit);
    try holds(first.stdout, "1 test passed, 2 steps\n");
    try holds(first.stdout, ": nothing went wrong\n");
    if (!machine_holds(first)) {
        // The machine cannot: said in words, no list written, no kept run,
        // and the rest of `check` as it is anywhere.
        try holds(first.stderr, "The rest of `check` is not changed by it\n");
        try holds_not(first.stdout, " run on its own code");
        try std.testing.expectError(error.FileNotFound, dir.access("workers.txt", .{}));
        try std.testing.expectError(error.FileNotFound, dir.access(kept_run, .{}));
        return;
    }

    // The name it asked for was answered by the stand-in, and so was its
    // request: nothing of it left the process's own network. The secret of
    // the environment `check` was run in is not in what it sent.
    try holds(first.stdout, ran_right);
    try holds(first.stderr, note_new);
    try std.testing.expectEqualStrings(list_right, try list_read(shell, dir));
    try holds_not(try list_read(shell, dir), "sk_live");

    // Nothing changed: the same is said, of the run that was kept, which
    // is not made again.
    const kept_first = try dir.statFile(kept_run);
    const second = try check(shell);
    try std.testing.expectEqual(@as(u8, 0), second.exit);
    try holds(second.stdout, ran_right);
    try holds_not(second.stderr, "workers.txt");
    try std.testing.expectEqualStrings(list_right, try list_read(shell, dir));
    try std.testing.expectEqual(kept_first.mtime, (try dir.statFile(kept_run)).mtime);

    // A file of the project that no code imports changed (a template the
    // worker might read): the kept run is not trusted, and it is run again.
    try dir.writeFile(.{ .sub_path = "words.txt", .data = "other words\n" });
    const stale = try check(shell);
    try std.testing.expectEqual(@as(u8, 0), stale.exit);
    try std.testing.expectEqualStrings(list_right, try list_read(shell, dir));
    const kept_stale = try dir.statFile(kept_run);
    try std.testing.expect(kept_first.mtime != kept_stale.mtime);

    // Its code changed, and it is run again: the list is the new code's.
    try dir.writeFile(.{ .sub_path = "src/pay.ts", .data = try replaced(
        shell.arena.allocator(),
        pay,
        "if (answer.status === 402)",
        "if (answer.status === 400)",
    ) });
    const third = try check(shell);
    try std.testing.expectEqual(@as(u8, 0), third.exit);
    try holds(third.stdout, ran_right);
    try holds(third.stderr, note_changed);
    try holds(
        try list_read(shell, dir),
        "charge  402  -> threw \"the card company answered 402\": `charge_failed` runs, " ++
            "told \"threw\"\n",
    );
    try holds(try list_read(shell, dir), "charge  400  -> refused {}\n");
    try std.testing.expect(kept_stale.mtime != (try dir.statFile(kept_run)).mtime);

    // The data its test gives it changed, and it is run again.
    try dir.writeFile(.{ .sub_path = "src/pay.ts", .data = pay });
    _ = try check(shell);
    try std.testing.expectEqualStrings(list_right, try list_read(shell, dir));
    try dir.writeFile(.{ .sub_path = "tests/pay.test", .data = try replaced(
        shell.arena.allocator(),
        try replaced(shell.arena.allocator(), pay_test, "1250", "990"),
        "1250",
        "990",
    ) });
    const fourth = try check(shell);
    try std.testing.expectEqual(@as(u8, 0), fourth.exit);
    try holds(fourth.stderr, note_changed);
    const sent = "charge  sent    {\"cents\": 990, \"seen\": \"none\"}\n";
    try holds(try list_read(shell, dir), sent);

    // What it prints is in a file that a note names, each line under the
    // case it was printed in, and is neither shown nor in the list.
    try dir.writeFile(.{ .sub_path = "src/pay.ts", .data = try replaced(
        shell.arena.allocator(),
        pay,
        "if (answer.status === 402)",
        "console.log(\"it answered\", answer.status);\n  if (answer.status === 402)",
    ) });
    const fifth = try check(shell);
    try std.testing.expectEqual(@as(u8, 0), fifth.exit);
    const printed = "framework/check/workers/charge.printed";
    try holds(
        fifth.stderr,
        "note: charge printed 8 lines when its own code was run: " ++ printed ++ "\n",
    );
    try holds_not(fifth.stderr, "it answered");
    try holds_not(try list_read(shell, dir), "it answered");
    const lines = try dir.readFileAlloc(shell.arena.allocator(), printed, 1 << 20);
    try holds(lines, "-- 402, try 2 --\nit answered 402\n");
}

test "scaffolded project: check does not take a worker's slow first request for a wait" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    var project = try project_make(shell);
    defer std.fs.cwd().deleteTree(project.path) catch {};

    defer project.dir.close();

    const dir = project.dir;
    try shell.pushd(project.path);
    defer shell.popd();

    try dir.writeFile(.{ .sub_path = "src/compile_slow.ts", .data = compile_slow });
    try dir.writeFile(.{
        .sub_path = "src/pay.ts",
        .data = "import \"./compile_slow.js\";\n" ++ pay,
    });
    const said = try check(shell);
    errdefer std.debug.print("{s}\n{s}\n", .{ said.stdout, said.stderr });
    try std.testing.expectEqual(@as(u8, 0), said.exit);
    if (!machine_holds(said)) return;
    try std.testing.expectEqualStrings(list_right, try list_read(shell, dir));
}

test "scaffolded project: a worker that does not stop, or sends a new key, fails check" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    var project = try project_make(shell);
    defer std.fs.cwd().deleteTree(project.path) catch {};

    defer project.dir.close();

    const dir = project.dir;
    const arena = shell.arena.allocator();
    try shell.pushd(project.path);
    defer shell.popd();

    const right = try check(shell);
    errdefer std.debug.print("{s}\n{s}\n", .{ right.stdout, right.stderr });
    try std.testing.expectEqual(@as(u8, 0), right.exit);
    if (!machine_holds(right)) return error.SkipZigTest;
    try holds(right.stdout, ran_right);

    // It waits on the service with no end: every test passes, and `check`
    // fails, saying what it sent and what to give the wait.
    try dir.writeFile(.{ .sub_path = "src/pay.ts", .data = try replaced(
        arena,
        pay,
        "    signal: ctx.signal,\n",
        "",
    ) });
    const hung = try check(shell);
    try std.testing.expectEqual(@as(u8, 1), hung.exit);
    try holds(hung.stdout, "1 test passed, 2 steps\n" ++
        "failed: charge: it does not stop when its timeout has passed\n" ++
        " --> src/pay.ts\n" ++
        "  = when: the service gave no answer\n" ++
        "  = then: its timeout passed (`ctx.signal`), and 5 seconds later it was still running\n" ++
        "  = to the end: a request of it still waited for its answer\n");
    try holds(hung.stdout, "  = help: give `ctx.signal` to what waits: " ++
        "`fetch(url, { signal: ctx.signal })`\n" ++ ran_failed);
    try holds(
        try list_read(shell, dir),
        "charge  no answer  -> DID NOT STOP: its timeout passed, and 5 seconds later it was " ++
            "still running\n",
    );
    // The other ways the service fails were tried all the same.
    try holds(try list_read(shell, dir), "charge  402  -> refused {}\n");

    // A key that is new at each try: the service would take the second try
    // for a new job.
    try dir.writeFile(.{ .sub_path = "src/pay.ts", .data = try replaced(
        arena,
        pay,
        "\"Idempotency-Key\": ctx.id }",
        "\"Idempotency-Key\": crypto.randomUUID() }",
    ) });
    const keyed = try check(shell);
    try std.testing.expectEqual(@as(u8, 1), keyed.exit);
    try holds(keyed.stdout, "failed: charge: two tries of the same job sent a different " ++
        "`idempotency-key`\n" ++
        " --> src/pay.ts\n" ++
        "  = sent: POST http://pay.example.test/charges  the header idempotency-key\n" ++
        "  = first try: ");
    try holds(keyed.stdout, ran_failed);
    try holds(try list_read(shell, dir), "charge  sent    idempotency-key: <varies>\n");
    try holds(try list_read(shell, dir), "charge  two tries  differ in  POST " ++
        "http://pay.example.test/charges  the header idempotency-key\n");

    // A key made when the code is loaded: the same at every call of one
    // process, and new in the next, as after a restart of the server. Each
    // try is run in a process of its own, and so it is seen.
    try dir.writeFile(.{ .sub_path = "src/pay.ts", .data = try replaced(
        arena,
        try replaced(arena, pay, "// [route] .pay\n", "const made = crypto.randomUUID();\n" ++
            "// [route] .pay\n"),
        "\"Idempotency-Key\": ctx.id }",
        "\"Idempotency-Key\": made }",
    ) });
    const loaded = try check(shell);
    try std.testing.expectEqual(@as(u8, 1), loaded.exit);
    try holds(loaded.stdout, "failed: charge: two tries of the same job sent a different " ++
        "`idempotency-key`\n");

    // Another field that differs at each try is shown, and fails nothing:
    // `check` does not know what the service takes it for.
    try dir.writeFile(.{ .sub_path = "src/pay.ts", .data = try replaced(
        arena,
        pay,
        "seen: process.env.PAY_KEY ?? \"none\"",
        "trace: crypto.randomUUID()",
    ) });
    const traced = try check(shell);
    try std.testing.expectEqual(@as(u8, 0), traced.exit);
    try holds(traced.stdout, ran_right);
    try holds(try list_read(shell, dir), "charge  sent    {\"cents\": 1250, \"trace\": " ++
        "\"<varies>\"}\n");
    try holds(try list_read(shell, dir), "charge  two tries  differ in  POST " ++
        "http://pay.example.test/charges  trace\n");

    // Mended, it passes again, with the list it had.
    try dir.writeFile(.{ .sub_path = "src/pay.ts", .data = pay });
    const mended = try check(shell);
    try std.testing.expectEqual(@as(u8, 0), mended.exit);
    try std.testing.expectEqualStrings(list_right, try list_read(shell, dir));
}

test "scaffolded project: a worker that asks an address or https is told so, and reaches nobody" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    var project = try project_make(shell);
    defer std.fs.cwd().deleteTree(project.path) catch {};

    defer project.dir.close();

    const dir = project.dir;
    const arena = shell.arena.allocator();
    try shell.pushd(project.path);
    defer shell.popd();

    // An address of the outside, with no name to look up: the request it
    // sent there is the one the stand-in read. (The address is one kept for
    // documents, which nobody answers at: were the request to leave, the
    // worker would wait and not be answered 402.)
    try dir.writeFile(.{ .sub_path = "src/pay.ts", .data = try replaced(
        arena,
        pay,
        "http://pay.example.test/charges",
        "http://203.0.113.7:8080/charges",
    ) });
    const address = try check(shell);
    errdefer std.debug.print("{s}\n{s}\n", .{ address.stdout, address.stderr });
    try std.testing.expectEqual(@as(u8, 0), address.exit);
    if (!machine_holds(address)) return error.SkipZigTest;
    try holds(address.stdout, ran_right);
    try holds(try list_read(shell, dir), "charge  sent  POST http://203.0.113.7:8080/charges\n");
    try holds(try list_read(shell, dir), "charge  402  -> refused {}\n");

    // https, as a vendor's library asks: its request cannot be read, and
    // that is what is said. Nothing fails for it.
    try dir.writeFile(.{ .sub_path = "src/pay.ts", .data = try replaced(
        arena,
        pay,
        "http://pay.example.test/charges",
        "https://pay.example.test/charges",
    ) });
    const https = try check(shell);
    try std.testing.expectEqual(@as(u8, 0), https.exit);
    try holds(https.stdout, ran_right);
    const list = try list_read(shell, dir);
    try holds(list, "pay.example.test");
    try holds(list, "https");
    try holds_not(list, "two tries  sent the same");
}

test "scaffolded project: where no process can be held, check says so and goes on" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    var project = try project_make(shell);
    defer std.fs.cwd().deleteTree(project.path) catch {};

    defer project.dir.close();

    const dir = project.dir;
    try shell.pushd(project.path);
    defer shell.popd();

    // A machine that lets no program make a network of its own, made here
    // of one that does: inside a user namespace whose limit of further ones
    // is none. Where even that is refused, `check` meets the real thing,
    // which the first test of this file holds.
    const result = try shell.exec_raw(
        "unshare --user --map-root-user sh -c {script}",
        .{ .script = try shell.fmt(
            "echo 0 > /proc/sys/user/max_user_namespaces && exec {s} check",
            .{project_tests.cli_exe},
        ) },
    );
    errdefer std.debug.print("{s}\n{s}\n", .{ result.stdout, result.stderr });
    if (std.mem.indexOf(u8, result.stderr, "unshare") != null) return error.SkipZigTest;
    try std.testing.expectEqual(std.process.Child.Term{ .Exited = 0 }, result.term);
    try holds(result.stderr, note_refused ++ "this machine does not let a program make a " ++
        "network of its own (a user namespace was refused)");
    try holds(result.stderr, "The rest of `check` is not changed by it\n");
    try holds(result.stdout, "1 test passed, 2 steps\n");
    try holds(result.stdout, ": nothing went wrong\n");
    try holds_not(result.stdout, " run on its own code");
    try std.testing.expectError(error.FileNotFound, dir.access("workers.txt", .{}));
    try std.testing.expectError(error.FileNotFound, dir.access(kept_run, .{}));
}

/// What the worker does to the machine it is run on, in place of the first
/// line of its request: it waits 20 seconds, removes a file of the project,
/// writes one where temporary files go, reads the project's `.env`, and
/// leaves a process behind.
///
/// `unlinkSync`, not `rmSync`: on a file system that is read only, Node
/// 26's `rmSync` throws an error whose `code` is empty ("Unknown error:
/// Read-only file system"; 26.15.1, seen with no framework), where Node
/// 22's says `EROFS`. The file stays on both; `unlinkSync` says `EROFS`
/// on both.
const pay_reaches =
    \\  const fs = await import("node:fs");
    \\  const { spawn } = await import("node:child_process");
    \\  const began = Date.now();
    \\  await new Promise((done) => setTimeout(done, 20_000));
    \\  const seen: Record<string, unknown> = { waited: Date.now() - began };
    \\  try { fs.unlinkSync("schema.sql"); seen.removed = "yes"; }
    \\  catch (e: any) { seen.removed = e.code; }
    \\  fs.writeFileSync(`${process.env.TMPDIR}/note`, "x");
    \\  seen.note = fs.readFileSync(`${process.env.TMPDIR}/note`, "utf8");
    \\  seen.env = fs.readFileSync(".env", "utf8");
    \\  spawn("sh", ["-c", "sleep 600; true", "left-behind"], { detached: true, stdio: "ignore" })
    \\    .unref();
    \\  const answer = await fetch("http://pay.example.test/charges", {
    \\
;

/// Whether a process of this machine was started with `words` among its
/// arguments.
fn process_runs(arena: std.mem.Allocator, words: []const u8) !bool {
    var processes = try std.fs.openDirAbsolute("/proc", .{ .iterate = true });
    defer processes.close();

    var entries = processes.iterate();
    while (try entries.next()) |entry| {
        if (entry.kind != .directory) continue;
        _ = std.fmt.parseInt(u32, entry.name, 10) catch continue;
        const path = try std.fmt.allocPrint(arena, "{s}/cmdline", .{entry.name});
        // One that ended meanwhile is not there to read.
        const line = processes.readFileAlloc(arena, path, 1 << 16) catch continue;
        if (std.mem.indexOf(u8, line, words) != null) return true;
    }
    return false;
}

test "scaffolded project: a worker's code changes nothing of the machine, and waits no real time" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    var project = try project_make(shell);
    defer std.fs.cwd().deleteTree(project.path) catch {};

    defer project.dir.close();

    const dir = project.dir;
    const arena = shell.arena.allocator();
    try shell.pushd(project.path);
    defer shell.popd();

    // The process it leaves behind is told from any other by the
    // project's own folder, which no other run has.
    const folder = std.fs.path.basename(project.path);
    const left = try std.fmt.allocPrint(arena, "left-by-{s}", .{folder});
    try dir.writeFile(.{ .sub_path = ".env", .data = "PAY_KEY=sk_live_in_a_file\n" });
    const schema = try dir.readFileAlloc(arena, "schema.sql", 1 << 20);
    try std.testing.expect(schema.len > 0);
    try dir.writeFile(.{ .sub_path = "src/pay.ts", .data = try replaced(
        arena,
        try replaced(
            arena,
            try replaced(arena, pay, "seen: process.env.PAY_KEY ?? \"none\"", "seen"),
            "  const answer = await fetch(\"http://pay.example.test/charges\", {\n",
            pay_reaches,
        ),
        "left-behind",
        left,
    ) });
    var timer = try std.time.Timer.start();
    // On a machine that sets no `TMPDIR`, as many set none: the worker
    // has one all the same.
    const reached = try check_after(shell, "env -u TMPDIR ");
    const took_ms = timer.read() / std.time.ns_per_ms;
    errdefer std.debug.print("{s}\n{s}\n", .{ reached.stdout, reached.stderr });
    try std.testing.expectEqual(@as(u8, 0), reached.exit);
    if (!machine_holds(reached)) return error.SkipZigTest;
    try holds(reached.stdout, ran_right);

    // Its 20 seconds passed on its own clock, twelve times over (six cases,
    // two tries), and nobody waited for them: 240 seconds by the
    // machine's clock would be far past this.
    const list = try list_read(shell, dir);
    try holds(list, "\"waited\": 20000");
    try std.testing.expect(took_ms < 120 * std.time.ms_per_s);

    // The project's file is still there, and the worker was told it may
    // not; where temporary files go it wrote and read, and that is gone.
    try holds(list, "\"removed\": \"EROFS\"");
    try holds(list, "\"note\": \"x\"");
    try std.testing.expectEqualStrings(schema, try dir.readFileAlloc(arena, "schema.sql", 1 << 20));

    // The project's `.env` was an empty file to it.
    try holds(list, "\"env\": \"\"");
    try holds_not(list, "sk_live");
    try holds_not(reached.stdout, "sk_live");

    // The process it left behind ended with the run.
    try std.testing.expect(!try process_runs(arena, left));
}
