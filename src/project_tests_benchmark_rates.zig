//! `kissly benchmark`'s three rates on the example shop, end to end
//! (`zig build test-project`): the program's requests are kept by the
//! forwarder and played back by the sender, to the project's own server
//! with its real handlers.
//!
//! The program is a developer's: eight visitors, each signs in with
//! the code the shop made for it (`request_login_code.ts` draws it from
//! `random`; the program reads it from `DATABASE` and sends it back),
//! makes a product, and orders it over and over, looking at its orders
//! at every eighth. Played on a fresh copy of the rows, the sign-in is
//! right only when the server drew the code it drew before, which it does
//! because the benchmark gives each request its reference
//! (`dte/reference_given.zig`): a rate for the writes says so.
//!
//! With `SHARED`, every visitor orders one product, the last of fifty
//! the first visitor made. In the order the requests arrived that holds;
//! with two connections the second visitor's first order is sent while
//! the first visitor still makes products, and is refused. So the rate
//! is the one at one connection, as `at least`.
//!
//! How many requests: a rate needs a pass of a second
//! (`benchmark_rates.zig`, `pass_ns_min`), and a write is played once.
//! An order is two trips to the handlers' process. 6,000 orders took 0.9
//! seconds on the fastest machine these tests have run on, one of
//! GitHub's, and the writes then have no rate: 12,000 orders, so that a
//! machine nearly twice as fast still fills the second. Reads are played
//! again until the second is full, but in whole passes, so each one more is
//! paid at every number of connections: 1,500, and a rate takes 1,000
//! (`pass_requests_min`). With 8,000 the reads alone took two minutes on
//! GitHub's machines.
//!
//! How many visitors: writes are played with as many connections as there
//! are visitors at the most, in steps of twice as many, each step all the
//! orders again on a fresh copy. Eight are four steps, twenty were six.

const std = @import("std");
const assert = std.debug.assert;

const project_tests = @import("project_tests.zig");
const Shell = @import("shell.zig");

const program_name = "benchmark-shop.mjs";

const program =
    \\import { DatabaseSync } from "node:sqlite";
    \\const at = "http://" + process.env.ADDRESS;
    \\const shared = process.env.SHARED === "1";
    \\const database = new DatabaseSync(process.env.DATABASE, { readOnly: true });
    \\const code_of = database.prepare("SELECT code FROM login_codes WHERE email = ?");
    \\const hex = (kind, a, b) =>
    \\  (kind + a.toString(16).padStart(4, "0") + b.toString(16).padStart(8, "0")).padEnd(32, "0");
    \\async function visitor(number, turns) {
    \\  let cookie = "";
    \\  async function send(method, path, body) {
    \\    const headers = {};
    \\    if (cookie) headers.cookie = cookie;
    \\    if (body) headers["content-type"] = "application/json";
    \\    const sent = body && JSON.stringify(body);
    \\    const answer = await fetch(at + path, { method, headers, body: sent });
    \\    for (const set of answer.headers.getSetCookie()) cookie = set.split(";")[0];
    \\    await answer.text();
    \\    if (!answer.ok) throw new Error(method + " " + path + " answered " + answer.status);
    \\  }
    \\  const product = (b) => ({
    \\    id: hex("a", number, b), name: "thing", description: "", price_cents: 500,
    \\    inventory: 1000000,
    \\  });
    \\  const email = "visitor" + number + "@example.com";
    \\  await send("POST", "/login/request", { email });
    \\  await send("POST", "/login/verify", { email, code: code_of.get(email).code });
    \\  if (shared && number === 0) {
    \\    for (let other = 1; other <= 50; other++) await send("POST", "/products", product(other));
    \\  }
    \\  if (!shared || number === 0) await send("POST", "/products", product(0));
    \\  const ordered = hex("a", shared ? 0 : number, 0);
    \\  for (let turn = 0; turn < turns; turn++) {
    \\    await send("POST", "/orders", {
    \\      id: hex("b", number, turn), items: [{ product_id: ordered, quantity: 1 }],
    \\    });
    \\    if (turn % 8 === 0) await send("GET", "/orders");
    \\  }
    \\}
    \\const all = [];
    \\if (shared) await visitor(0, 1500);
    \\for (let number = shared ? 1 : 0; number < 8; number++) all.push(visitor(number, 1500));
    \\await Promise.all(all);
    \\
;

/// The line of `said` that begins with `start`, without its end.
fn line_of(said: []const u8, start: []const u8) ![]const u8 {
    var lines = std.mem.splitScalar(u8, said, '\n');
    // Bounded by what the command said.
    while (lines.next()) |line| {
        if (std.mem.startsWith(u8, line, start)) return line;
    }
    std.debug.print("\nno line begins with: {s}\n", .{start});
    return error.LineMissing;
}

fn benchmark_run(shell: *Shell, project: []const u8, shared: bool) ![]const u8 {
    var env = std.process.EnvMap.init(shell.arena.allocator());
    var variables = shell.env.iterator();
    // Bounded by the environment.
    while (variables.next()) |variable| try env.put(variable.key_ptr.*, variable.value_ptr.*);
    if (shared) try env.put("SHARED", "1");
    const result = try std.process.Child.run(.{
        .allocator = shell.arena.allocator(),
        .argv = &.{
            project_tests.cli_exe, "benchmark", "--against=none", "--rows=none",
            "--rounds=1",          "--",        "node",           program_name,
        },
        .cwd = project,
        .env_map = &env,
        .max_output_bytes = 16 * 1024 * 1024,
    });
    errdefer std.debug.print("\nbenchmark said:\n{s}{s}\n", .{ result.stdout, result.stderr });
    try std.testing.expectEqual(std.process.Child.Term{ .Exited = 0 }, result.term);
    try std.testing.expect(std.mem.indexOf(u8, result.stdout, "\nThe most this machine served, " ++
        "your program's requests played back by Kissly:\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, result.stdout, "\nThese are this machine's " ++
        "figures, with the load made on it too. Your server has its own.\n") != null);
    return result.stdout;
}

/// Every visitor with a product of its own: all three rates.
pub fn check_own(shell: *Shell, project: []const u8) !void {
    assert(std.fs.path.isAbsolute(project));
    const program_path = try shell.fmt("{s}/{s}", .{ project, program_name });
    try std.fs.cwd().writeFile(.{ .sub_path = program_path, .data = program });
    defer std.fs.cwd().deleteFile(program_path) catch {};

    const said = try benchmark_run(shell, project, false);
    errdefer std.debug.print("\nbenchmark said:\n{s}\n", .{said});
    try std.testing.expect(std.mem.indexOf(u8, said, "\nthe program: 13,528 requests a " ++
        "round from 8 visitors, ") != null);
    for ([_][]const u8{ "reads     ", "writes    ", "the mix   " }) |kind| {
        const line = try line_of(said, kind);
        errdefer std.debug.print("\nthe line: {s}\n", .{line});
        try std.testing.expect(std.mem.indexOf(u8, line, " a second") != null);
        // A rate, or one that is at least: a number of requests.
        const number = line[
            kind.len + @as(usize, if (std.mem.startsWith(
                u8,
                line[kind.len..],
                "at least ",
            )) "at least ".len else 0)
        ];
        try std.testing.expect(std.ascii.isDigit(number));
    }
    // Workers were asked for by every order, and none ran.
    try std.testing.expect(std.mem.indexOf(u8, said, "\n              workers were not " ++
        "run, and their failure actions were\n") != null);
}

/// Visitors who share a product the first made: the answers are the
/// program's at one connection alone.
pub fn check_shared(shell: *Shell, project: []const u8) !void {
    assert(std.fs.path.isAbsolute(project));
    const program_path = try shell.fmt("{s}/{s}", .{ project, program_name });
    try std.fs.cwd().writeFile(.{ .sub_path = program_path, .data = program });
    defer std.fs.cwd().deleteFile(program_path) catch {};

    const said = try benchmark_run(shell, project, true);
    errdefer std.debug.print("\nbenchmark said:\n{s}\n", .{said});
    for ([_][]const u8{ "writes    at least ", "the mix   at least " }) |start| {
        const line = try line_of(said, start);
        errdefer std.debug.print("\nthe line: {s}\n", .{line});
        try std.testing.expect(std.mem.endsWith(u8, line, " a second      at 1 connection: " ++
            "with 2, the answers were not the program's"));
    }
    try std.testing.expect(std.mem.indexOf(u8, said, "\n              create_order `ok` ") !=
        null);
    try std.testing.expect(std.mem.indexOf(u8, said, ". One visitor needs what another " ++
        "made: put it in --rows\n") != null);
    // Reads change nothing, whoever made what.
    const reads = try line_of(said, "reads     ");
    try std.testing.expect(std.mem.indexOf(u8, reads, " a second") != null);
}
