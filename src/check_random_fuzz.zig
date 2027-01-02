//! Fuzzer of the steps `kissly check` makes up
//! (`check_random_steps.zig`): runs of them, against a stand-in for a
//! project whose rows, worker and server-made codes are written here.
//!
//! What is held of every run:
//!
//! - It is a written test: printed, it parses, prints the same again,
//!   and is refused nothing (`check_before.zig`), so that a run that
//!   finds a mistake can be kept.
//! - The same seed gives the same steps.
//! - Played again with other codes and ids made by the server, each
//!   step does what it did: no step says a value that only that run had,
//!   and each `let` finds its one row.
//! - With any of its steps left out, what `check_random_less.zig` leaves
//!   is a written test still.
//!
//! Follows TigerBeetle's fuzz pattern: library called by fuzz_tests.zig.

const std = @import("std");
const assert = std.debug.assert;
const check_before = @import("check_before.zig");
const check_random_endings = @import("check_random_endings.zig");
const check_random_inputs = @import("check_random_inputs.zig");
const check_random_less = @import("check_random_less.zig");
const check_random_steps = @import("check_random_steps.zig");
const check_random_tables = @import("check_random_tables.zig");
const check_refusal = @import("check_refusal.zig");
const check_run = @import("check_run.zig");
const check_steps = @import("check_steps.zig");
const http = @import("dte/http.zig");
const project_shapes = @import("dte/project.zig");
const paths = @import("dte/testing/paths.zig");
const route_table = @import("dte/route_table.zig");
const sqlite = @import("dte/sqlite.zig");
const FuzzArgs = @import("fuzz_lib.zig").FuzzArgs;
const stdx = @import("stdx");
const c = sqlite.c;

const json = std.json;
const PRNG = stdx.PRNG;
const Step = check_steps.Step;

const log = std.log.scoped(.fuzz);

/// The turns of a run, each a request or a worker's end: enough for rows
/// to be made, used and lost, few enough for a run to take milliseconds.
const turns_usual = 60;

/// Those of one run in twenty: more than `check` makes, so that the
/// `$names` of a test are used up.
const turns_long = 400;

/// The runs of one `check`, whose workers' ends are dealt among them.
const runs_count = 32;

/// What the stand-in has of a project.
const Project = struct {
    pub const Operation = enum(u16) {
        make_lamp = 0,
        get_lamp = 1,
        drop_lamp = 2,
        place_order = 3,
        open_receipt = 4,
        search_lamps = 5,
        charge = 6,
        charged = 7,
        charge_failed = 8,
        tidy = 9,

        pub fn is_worker(operation: Operation) bool {
            return operation == .charge;
        }
    };
    pub const Status = enum { ok };
    const operations_named = project_shapes.EnumOperationsType(Operation);
    pub const operations = operations_named.operations;
    pub const operation_name = operations_named.operation_name;
    pub const operation_from_name = operations_named.operation_from_name;
    pub fn status_name(status: Status) []const u8 {
        return @tagName(status);
    }
    pub const Route = struct { operation: Operation, method: http.Method, pattern: []const u8 };
    pub fn route_find(method: http.Method, path: []const u8) ?route_table.Found {
        return route_table.find(routes_said, method, path);
    }
    pub fn routes() []const Route {
        return routes_said;
    }
    const routes_said: []const Route = &.{
        .{ .operation = .make_lamp, .method = .post, .pattern = "/lamps" },
        .{ .operation = .get_lamp, .method = .get, .pattern = "/lamps/:id" },
        .{ .operation = .drop_lamp, .method = .delete, .pattern = "/lamps/:id" },
        .{ .operation = .place_order, .method = .post, .pattern = "/orders" },
        .{ .operation = .open_receipt, .method = .post, .pattern = "/receipts/:id/open" },
        .{ .operation = .search_lamps, .method = .get, .pattern = "/lamps" },
    };
    pub fn operation_statuses() []const []const Status {
        return &operation_statuses_said;
    }
    const operation_statuses_said = [_][]const Status{
        &.{.ok}, &.{.ok}, &.{.ok}, &.{.ok}, &.{.ok}, &.{.ok}, &.{}, &.{.ok}, &.{.ok}, &.{.ok},
    };
    pub fn worker_failures() []const ?Operation {
        return &worker_failures_said;
    }
    const worker_failures_said = [_]?Operation{
        null, null, null, null, null, null, .charge_failed, null, null, null,
    };
    pub fn worker_operations() []const []const Operation {
        return &worker_operations_said;
    }
    const worker_operations_said = [_][]const Operation{
        &.{}, &.{}, &.{}, &.{}, &.{}, &.{}, &.{.charged}, &.{}, &.{}, &.{},
    };
    /// One cron, which a run may make late: the stand-in runs none.
    pub fn cron_intervals_ms() []const ?u32 {
        return &cron_intervals_ms_said;
    }
    const cron_intervals_ms_said = [_]?u32{
        null, null, null, null, null, null, null, null, null, 60 * std.time.ms_per_s,
    };
    pub fn request_body_max() u32 {
        return 4096;
    }
    pub fn uses_pack() bool {
        return true;
    }
};

/// `receipts` are the server's: an id, and a code, that no step names.
/// All are of one shop, which therefore says nothing of which it is.
const tables_sql =
    \\PRAGMA journal_mode = OFF;
    \\PRAGMA synchronous = OFF;
    \\CREATE TABLE lamps (id TEXT PRIMARY KEY, name TEXT NOT NULL, photo TEXT,
    \\  stock INTEGER CHECK (stock BETWEEN 0 AND 100));
    \\CREATE TABLE orders (id TEXT PRIMARY KEY, state TEXT CHECK (state IN ('open', 'paid')),
    \\  note TEXT, charge TEXT NOT NULL DEFAULT '');
    \\CREATE UNIQUE INDEX charge_once ON orders (charge) WHERE charge != '';
    \\CREATE TABLE lines (order_id TEXT, lamp_id TEXT, quantity INTEGER,
    \\  PRIMARY KEY (order_id, lamp_id));
    \\CREATE TABLE receipts (id TEXT PRIMARY KEY, shop TEXT NOT NULL, order_id TEXT NOT NULL UNIQUE,
    \\  code TEXT NOT NULL);
    \\INSERT INTO lamps VALUES ('00000000000000000000000000000001', 'First', NULL, 3);
;

const stories = [_][]const u8{
    \\test: buy
    \\ann POST /lamps {"id": "$lamp", "name": "Red", "stock": 5}
    \\    -> make_lamp ok
    \\ann GET /lamps/$lamp
    \\    -> get_lamp ok
    \\ben POST /orders {"id": "$order", "lines": [{"lamp": "$lamp", "quantity": 2}], "note": "soon"}
    \\    -> place_order ok
    \\charge $order ends charged {"reference": "ch_1"}
    \\    -> ok
    \\let receipt = SELECT id FROM receipts WHERE order_id = $order
    \\let code = SELECT code FROM receipts WHERE id = $receipt
    \\ben POST /receipts/$receipt/open {"code": "$code", "copies": 1.5}
    \\    -> open_receipt ok
    ,
    \\test: search
    \\at 2026-01-05 09:00
    \\zoe GET /lamps?q=red%20one
    \\    -> search_lamps ok
    \\zoe packs $photo jpg 4821 public
    \\zoe POST /lamps {"id": "$red", "name": "Red one", "photo": "$photo", "gift": true}
    \\    -> make_lamp ok
    \\after 10m
    \\zoe POST /orders {"id": "$mine", "lines": [{"lamp": "$red", "quantity": 1}]}
    \\    -> place_order ok
    \\charge $mine ends timed out
    \\    -> charge_failed ok
    \\zoe DELETE /lamps/$red
    \\    -> drop_lamp ok
    ,
};

const Stats = struct {
    runs: u64 = 0,
    steps: u64 = 0,
    requests: u64 = 0,
    ends: u64 = 0,
    /// Of the runs' own: threw, no answer, timed out, named.
    ends_how: [4]u64 = @splat(0),
    quiet_ends: u64 = 0,
    lets: u64 = 0,
    afters: u64 = 0,
    /// The crons a run made late.
    lates: u64 = 0,
    /// Rows the steps made, all told.
    orders: u64 = 0,
    lists_long: u64 = 0,
    names_most: u64 = 0,
    ids_shared: u64 = 0,
    /// Files added, and the lamps that were given one.
    packs: u64 = 0,
    photos: u64 = 0,
};

pub fn main(allocator: std.mem.Allocator, args: FuzzArgs) !void {
    const events_max = args.events_max orelse 1_000;
    var prng = PRNG.from_seed(args.seed);

    var dir_buf: [paths.path_max]u8 = undefined;
    const dir = paths.temporary_seeded(&dir_buf, "check_random_fuzz", args.seed, "");
    std.fs.cwd().deleteTree(dir) catch {};
    try std.fs.cwd().makePath(dir);
    defer std.fs.cwd().deleteTree(dir) catch {};

    var learned_arena = std.heap.ArenaAllocator.init(allocator);
    defer learned_arena.deinit();

    const inputs = try inputs_learn(learned_arena.allocator(), dir);
    const endings = try check_random_endings.Endings.make(learned_arena.allocator(), &.{.{
        .name = "charge",
        .failure = "charge_failed",
        .named = &.{"charged"},
    }}, inputs.worker_ends.items);
    // The three failed ones, and the one a story shows.
    assert(endings.workers[0].endings.len == 4);
    assert(endings.workers[0].unshown.len == 0);
    assert(endings.planned_twice(runs_count));
    var stats: Stats = .{};
    for (0..events_max) |_| {
        var arena_state = std.heap.ArenaAllocator.init(allocator);
        defer arena_state.deinit();

        try event_run(arena_state.allocator(), &prng, dir, &inputs, &endings, &stats);
    }
    log.info("check_random fuzz: runs={d} steps={d} requests={d} ends={d} lets={d} afters={d} " ++
        "lates={d} orders={d} lists_long={d} names_most={d} ids_shared={d} packs={d} " ++
        "photos={d}", .{
        stats.runs,       stats.steps,      stats.requests,   stats.ends,
        stats.lets,       stats.afters,     stats.lates,      stats.orders,
        stats.lists_long, stats.names_most, stats.ids_shared, stats.packs,
        stats.photos,
    });
    if (events_max >= 500) coverage_check(&stats);
}

/// The runs reached what they are for.
fn coverage_check(stats: *const Stats) void {
    assert(stats.requests > 0);
    assert(stats.ends > 0);
    // Each ending, whether a story shows it or not.
    for (stats.ends_how) |count| assert(count > 0);
    assert(stats.quiet_ends > 0);
    assert(stats.lets > 0);
    assert(stats.afters > 0);
    assert(stats.lates > 0);
    assert(stats.orders > 0);
    assert(stats.lists_long > 0);
    assert(stats.ids_shared > 0);
    // More than the one that the story adds, once a run at most: the
    // requests that are made up add theirs.
    assert(stats.packs > stats.runs);
    assert(stats.photos > 0);
}

/// What the tests teach, as `check_main.zig` has it taught.
fn inputs_learn(arena: std.mem.Allocator, dir: []const u8) !check_random_inputs.Inputs {
    var inputs: check_random_inputs.Inputs = .{ .arena = arena };
    var prng = PRNG.from_seed(1);
    for (stories) |story| {
        const written = try test_read(arena, story);
        try inputs.test_add(&written);
        var stand: Stand = undefined;
        try stand.open(arena, dir, &prng, &inputs);
        defer stand.close();

        try inputs.run_begin(arena, stand.path);
        defer inputs.run_end();

        for (written.steps) |*step| assert(try stand.play(step) != .nothing);
    }
    const order = inputs.actions.getPtr("place_order").?;
    assert(order.names("body.id").?.fresh);
    assert(!order.names("body.lines[].lamp").?.fresh);
    return inputs;
}

fn event_run(
    arena: std.mem.Allocator,
    prng: *PRNG,
    dir: []const u8,
    inputs: *const check_random_inputs.Inputs,
    endings: *const check_random_endings.Endings,
    stats: *Stats,
) !void {
    const seed = prng.int(u64);
    const turns: u32 = if (prng.chance(PRNG.ratio(1, 20))) turns_long else turns_usual;
    var server_random = PRNG.from_seed(prng.int(u64));
    var server_same = server_random;
    const made = try steps_make(arena, seed, turns, dir, inputs, endings, &server_random);
    const again = try steps_make(arena, seed, turns, dir, inputs, endings, &server_same);
    for (made.ends_how, again.ends_how) |count, count_again| assert(count == count_again);
    const text = try steps_print(arena, made.steps);
    assert(std.mem.eql(u8, text, try steps_print(arena, again.steps)));

    const read = try test_read(arena, text);
    try test_check(arena, text, &read);
    try outcomes_check(arena, prng, dir, &read, made.outcomes);

    var fewer: std.ArrayListUnmanaged(Step) = .empty;
    const share = PRNG.ratio(prng.range_inclusive(u32, 1, 9), 10);
    for (read.steps) |*step| if (prng.chance(share)) try fewer.append(arena, step.*);
    const left = try check_random_less.steps_standing(arena, read.steps, fewer.items);
    if (left.len > 0) {
        const less = try steps_print(arena, left);
        try test_check(arena, less, &try test_read(arena, less));
    }
    try stats_add(arena, stats, &made);
}

/// Other codes and ids of the server's, and the same steps.
fn outcomes_check(
    arena: std.mem.Allocator,
    prng: *PRNG,
    dir: []const u8,
    written: *const check_steps.Test,
    outcomes: []const Outcome,
) !void {
    var server_other = PRNG.from_seed(prng.int(u64));
    var stand: Stand = undefined;
    try stand.open(arena, dir, &server_other, null);
    defer stand.close();

    assert(written.steps.len == outcomes.len);
    for (written.steps, outcomes) |*step, outcome| assert(try stand.play(step) == outcome);
}

const Made = struct {
    steps: []const Step,
    outcomes: []const Outcome,
    names: usize,
    orders: u32,
    photos: u32,
    /// The ends the run itself made, by how: threw, no answer, timed out,
    /// named.
    ends_how: [4]u64,
    quiet_ends: u32,
};

/// A run, as `check_random.zig` makes one: each step played as soon as it
/// is made, and those that did nothing left out.
fn steps_make(
    arena: std.mem.Allocator,
    seed: u64,
    turns: u32,
    dir: []const u8,
    inputs: *const check_random_inputs.Inputs,
    endings: *const check_random_endings.Endings,
    server_random: *PRNG,
) !Made {
    var stand: Stand = undefined;
    try stand.open(arena, dir, server_random, null);
    defer stand.close();

    var tables = try check_random_tables.Tables.open(arena, stand.path);
    defer tables.close();

    var generator: check_random_steps.Generator = .{
        .arena = arena,
        .prng = PRNG.from_seed(seed),
        .inputs = inputs,
        .tables = &tables,
        .request_body_max = Project.request_body_max(),
        .crons = &.{.{
            .name = @tagName(Project.Operation.tidy),
            .interval_ms = Project.cron_intervals_ms()[@intFromEnum(Project.Operation.tidy)].?,
        }},
        .endings = endings,
        .run = @intCast(seed % runs_count),
        .runs_count = runs_count,
    };
    // The place of an ending among its worker's is that of its count.
    const planned = endings.planned(0, generator.run);
    assert(endings.workers[0].endings[3] == .named);
    var ends_how: [4]u64 = @splat(0);
    var steps: std.ArrayListUnmanaged(Step) = .empty;
    var outcomes: std.ArrayListUnmanaged(Outcome) = .empty;
    const first = try generator.stories();
    try generator.begin();
    // How late the cron is: said in the second half of a check's runs,
    // and in no other.
    const late = try generator.crons_late();
    if (!check_random_steps.late_dealt(generator.run, runs_count)) assert(late.len == 0);
    for (late) |*step| {
        assert(step.action == .runs_late);
        assert(try stand.play(step) == .read);
        try steps.append(arena, step.*);
        try outcomes.append(arena, .read);
    }
    stories: for (first) |*step| {
        const own: []const Step = if (step.action == .worker_end)
            try generator.story_end(stand.values.names.const_slice(), &step.action.worker_end)
        else
            step[0..1];
        for (own) |*made| {
            const outcome = try stand.play(made);
            if (outcome == .nothing) break :stories;
            try steps.append(arena, made.*);
            try outcomes.append(arena, outcome);
        }
    }
    for (0..turns) |_| {
        const names = stand.values.names.const_slice();
        for (try generator.next(names, try stand.running(arena))) |*step| {
            const outcome = try stand.play(step);
            // What it was read for is there: it looked a moment ago.
            if (step.action != .request) assert(outcome != .nothing);
            if (outcome == .nothing) break;
            try steps.append(arena, step.*);
            try outcomes.append(arena, outcome);
            if (step.action == .worker_end) {
                const how: u32 = switch (step.action.worker_end.ending) {
                    .threw => 0,
                    .no_answer => 1,
                    .timed_out => 2,
                    .named => 3,
                };
                const none = ends_how[0] + ends_how[1] + ends_how[2] + ends_how[3] == 0;
                // The first is the one this run was dealt; a run that
                // has had its time loses the process instead.
                if (none and how != planned) {
                    assert(planned == 2);
                    assert(how == 1);
                }
                ends_how[how] += 1;
            }
            if (outcome != .wrote) continue;
            if (step.action != .request) continue;
            const request = &step.action.request;
            try generator.observe(
                request.who.text,
                request.expected.action.text,
                stand.path_sent,
                stand.body_sent,
            );
        }
    }
    // The quiet end: what runs is ended, the cron's time passes once, and
    // then nothing is made. A worker is left only when no step can say
    // its id.
    var quiet_ends: u32 = 0;
    var quiet_afters: u32 = 0;
    for (0..64) |_| {
        const names = stand.values.names.const_slice();
        const quiet = try generator.quiet(names, try stand.running(arena));
        if (quiet.len == 0) break;
        assert(quiet.len == 1);
        const outcome = try stand.play(&quiet[0]);
        assert(outcome != .nothing);
        try steps.append(arena, quiet[0]);
        try outcomes.append(arena, outcome);
        if (quiet[0].action == .worker_end) quiet_ends += 1;
        if (quiet[0].action == .after) quiet_afters += 1;
    } else unreachable;
    for (try stand.running(arena)) |*left| {
        const digits = try std.fmt.allocPrint(arena, "{x:0>32}", .{left.id});
        for (stand.values.names.const_slice()) |*known| {
            assert(!std.mem.eql(u8, known.value.text, digits));
        }
    }
    assert(quiet_afters == 1);
    assert(steps.items.len > 0);
    return .{
        .steps = steps.items,
        .outcomes = outcomes.items,
        .names = stand.values.names.count(),
        .orders = try stand.count("SELECT count(*) FROM orders"),
        .photos = try stand.count("SELECT count(*) FROM lamps WHERE photo LIKE '/engine-pack/%'"),
        .ends_how = ends_how,
        .quiet_ends = quiet_ends,
    };
}

fn stats_add(arena: std.mem.Allocator, stats: *Stats, made: *const Made) !void {
    stats.runs += 1;
    stats.steps += made.steps.len;
    stats.orders += made.orders;
    stats.photos += made.photos;
    stats.names_most = @max(stats.names_most, made.names);
    for (&stats.ends_how, made.ends_how) |*count, more| count.* += more;
    stats.quiet_ends += made.quiet_ends;
    var lamps: std.StringHashMapUnmanaged(void) = .empty;
    for (made.steps) |*step| switch (step.action) {
        .request => |*request| {
            stats.requests += 1;
            const body = request.body orelse continue;
            const value = try check_random_inputs.json_read(arena, body.text);
            const id = value.object.get("id") orelse continue;
            if (id != .string) continue;
            const order = std.mem.eql(u8, request.expected.action.text, "place_order");
            if (!order) {
                try lamps.put(arena, id.string, {});
            } else if (lamps.contains(id.string)) stats.ids_shared += 1;
            const lines = value.object.get("lines") orelse continue;
            if (lines == .array and lines.array.items.len > 20) stats.lists_long += 1;
        },
        .worker_end => stats.ends += 1,
        .let => stats.lets += 1,
        .after => stats.afters += 1,
        .packs => stats.packs += 1,
        .runs_late => stats.lates += 1,
        .at, .expect => {},
        // The random requests write none.
        .plays, .page => unreachable,
    };
}

fn steps_print(arena: std.mem.Allocator, steps: []const Step) ![]const u8 {
    var text: std.ArrayListUnmanaged(u8) = .empty;
    try check_steps.write(text.writer(arena), &.{ .name = .{ .text = "random" }, .steps = steps });
    return text.items;
}

fn test_read(arena: std.mem.Allocator, text: []const u8) !check_steps.Test {
    var refusals: check_refusal.Refusals = .{};
    const written = try check_steps.parse(arena, text, &refusals) orelse {
        try refusals.write(std.io.getStdErr().writer(), .{ .path = "random", .content = text });
        @panic("a step that is made does not parse");
    };
    assert(refusals.total == 0);
    return written;
}

fn test_check(arena: std.mem.Allocator, text: []const u8, written: *const check_steps.Test) !void {
    assert(std.mem.eql(u8, text, try steps_print(arena, written.steps)));
    const db = try database_open(":memory:");
    defer assert(c.sqlite3_close(db) == c.SQLITE_OK);

    var refusals: check_refusal.Refusals = .{};
    try check_before.BeforeType(Project).check(arena, db, &.{}, written, &refusals);
    if (refusals.total == 0) return;
    try refusals.write(std.io.getStdErr().writer(), .{ .path = "random", .content = text });
    @panic("a step that is made is refused before it runs");
}

fn database_open(path: [:0]const u8) !*c.sqlite3 {
    var db: ?*c.sqlite3 = null;
    if (c.sqlite3_open(path.ptr, &db) != c.SQLITE_OK) return error.DatabaseNotOpened;
    if (c.sqlite3_exec(db, tables_sql, null, null, null) != c.SQLITE_OK) {
        return error.TablesNotMade;
    }
    return db.?;
}

const Outcome = enum {
    /// No action took it, or no row answered it: it is left out.
    nothing,
    read,
    wrote,
};

/// The project's server, as far as steps see one.
const Stand = struct {
    arena: std.mem.Allocator,
    path: [:0]const u8,
    db: *c.sqlite3,
    /// The ids and codes the server makes.
    random: *PRNG,
    values: check_run.Values,
    /// Taught by each request, when they are being learned.
    learn: ?*check_random_inputs.Inputs,
    charges: std.ArrayListUnmanaged(u128),
    path_sent: []const u8,
    body_sent: ?[]const u8,

    fn open(
        stand: *Stand,
        arena: std.mem.Allocator,
        dir: []const u8,
        random: *PRNG,
        learn: ?*check_random_inputs.Inputs,
    ) !void {
        const path = try std.fmt.allocPrintZ(arena, "{s}/app.db", .{dir});
        std.fs.cwd().deleteFile(path) catch |err| switch (err) {
            error.FileNotFound => {},
            else => return err,
        };
        stand.* = .{
            .arena = arena,
            .path = path,
            .db = try database_open(path),
            .random = random,
            .values = .{ .arena = arena },
            .learn = learn,
            .charges = .empty,
            .path_sent = "",
            .body_sent = null,
        };
    }

    fn close(stand: *Stand) void {
        assert(c.sqlite3_close(stand.db) == c.SQLITE_OK);
        stand.* = undefined;
    }

    fn running(stand: *Stand, arena: std.mem.Allocator) ![]const check_random_steps.Running {
        const found = try arena.alloc(check_random_steps.Running, stand.charges.items.len);
        for (stand.charges.items, found) |id, *run| {
            run.* = .{ .worker = "charge", .id = id, .seconds_left = 60 };
        }
        return found;
    }

    fn play(stand: *Stand, step: *const Step) !Outcome {
        switch (step.action) {
            .request => |*request| return stand.request_play(request),
            .worker_end => |*end| {
                const id = stand.value(end.id.text) orelse return .nothing;
                const number = stdx.parse_uuid(id).?;
                const index = std.mem.indexOfScalar(u128, stand.charges.items, number) orelse
                    return .nothing;
                _ = stand.charges.orderedRemove(index);
                try stand.write("UPDATE orders SET state = 'paid' WHERE id = ?1", &.{id});
                if (end.ending == .named) if (end.ending.named.data) |data| {
                    try stand.charged(id, try stand.values.data_filled(data.text));
                };
                return .wrote;
            },
            .let => |*let| {
                const text = try stand.let_read(let) orelse return .nothing;
                stand.values.give(let.name.text, let.name.text, .{ .text = text });
                return .read;
            },
            .packs => |*packs| {
                // Another name each run, as the server's.
                const text = try std.fmt.allocPrint(stand.arena, "/engine-pack/{x:0>32}.{s}", .{
                    stand.random.int(u128),
                    @tagName(packs.extension),
                });
                stand.values.give(packs.name.text, packs.name.text, .{ .text = text });
                return .read;
            },
            // The stand-in runs no cron: the step is one a test may have.
            .at, .after, .runs_late => return .read,
            .expect, .plays, .page => unreachable,
        }
    }

    /// The charge the worker says it made, which the table lets one
    /// order have: a run whose ends said the same of two would fail
    /// here.
    fn charged(stand: *Stand, id: []const u8, data: []const u8) !void {
        const learned = if (stand.learn) |inputs|
            try inputs.request_before(stand.arena, "", data)
        else
            null;
        const body = try check_random_inputs.json_read(stand.arena, data);
        const reference = text_field(&body, "reference").?;
        try stand.write("UPDATE orders SET charge = ?2 WHERE id = ?1", &.{ id, reference });
        if (stand.learn) |inputs| try inputs.request_after("charged", learned.?);
    }

    fn value(stand: *const Stand, name: []const u8) ?[]const u8 {
        for (stand.values.names.const_slice()) |*known| {
            if (std.mem.eql(u8, known.name, name)) return known.value.text;
        }
        return null;
    }

    /// Null unless there is one row.
    fn let_read(stand: *Stand, let: *const check_steps.Let) !?[]const u8 {
        var stmt: ?*c.sqlite3_stmt = null;
        const sql = let.sql.text;
        const code = c.sqlite3_prepare_v2(stand.db, sql.ptr, @intCast(sql.len), &stmt, null);
        assert(code == c.SQLITE_OK);
        defer _ = c.sqlite3_finalize(stmt);

        for (0..@intCast(c.sqlite3_bind_parameter_count(stmt))) |index| {
            const number: c_int = @intCast(index + 1);
            const name = std.mem.span(c.sqlite3_bind_parameter_name(stmt, number));
            bind(stmt.?, number, stand.value(name[1..]) orelse return null);
        }
        if (c.sqlite3_step(stmt) != c.SQLITE_ROW) return null;
        const size: usize = @intCast(c.sqlite3_column_bytes(stmt, 0));
        const text = try stand.arena.dupe(u8, c.sqlite3_column_text(stmt, 0)[0..size]);
        if (c.sqlite3_step(stmt) != c.SQLITE_DONE) return null;
        return text;
    }

    fn request_play(stand: *Stand, request: *const check_steps.Request) !Outcome {
        const names_before = stand.values;
        stand.path_sent = try stand.values.path_filled(request.path.text);
        stand.body_sent = if (request.body) |body|
            try stand.values.data_filled(body.text)
        else
            null;
        const action = std.meta.stringToEnum(
            Project.Operation,
            request.expected.action.text,
        ).?;
        const id = path_id(stand.path_sent);
        const named = switch (action) {
            .get_lamp, .drop_lamp, .open_receipt => true,
            else => false,
        };
        if (named and stdx.parse_uuid(id) == null) {
            // No route takes it, and the test has no such step.
            stand.values = names_before;
            return .nothing;
        }
        const learned = if (stand.learn) |inputs|
            try inputs.request_before(stand.arena, stand.path_sent, stand.body_sent)
        else
            null;
        const changes = c.sqlite3_total_changes(stand.db);
        try stand.action_run(action, id);
        if (stand.learn) |inputs| try inputs.request_after(@tagName(action), learned.?);
        return if (c.sqlite3_total_changes(stand.db) == changes) .read else .wrote;
    }

    fn action_run(stand: *Stand, action: Project.Operation, id: []const u8) !void {
        const body = try check_random_inputs.json_read(stand.arena, stand.body_sent orelse "{}");
        const own = text_field(&body, "id") orelse "";
        switch (action) {
            .make_lamp => {
                const name = text_field(&body, "name") orelse return;
                if (stdx.parse_uuid(own) == null) return;
                try stand.write("INSERT OR IGNORE INTO lamps VALUES (?1, ?2, ?3, 1)", &.{
                    own, name, text_field(&body, "photo") orelse "",
                });
            },
            .drop_lamp => try stand.write("DELETE FROM lamps WHERE id = ?1", &.{id}),
            .place_order => try stand.order_place(own, &body),
            .open_receipt => {
                const code = text_field(&body, "code") orelse return;
                try stand.write("DELETE FROM receipts WHERE id = ?1 AND code = ?2", &.{ id, code });
            },
            .get_lamp, .search_lamps => {},
            .charge, .charged, .charge_failed, .tidy => unreachable,
        }
    }

    fn order_place(stand: *Stand, id: []const u8, body: *const json.Value) !void {
        const order = stdx.parse_uuid(id) orelse return;
        const changes = c.sqlite3_total_changes(stand.db);
        try stand.write(
            "INSERT OR IGNORE INTO orders (id, state, note) VALUES (?1, 'open', ?2)",
            &.{ id, text_field(body, "note") orelse "" },
        );
        if (c.sqlite3_total_changes(stand.db) == changes) return;
        const lines = body.object.get("lines") orelse json.Value{ .null = {} };
        if (lines == .array) for (lines.array.items) |*line| {
            const lamp = text_field(line, "lamp") orelse continue;
            try stand.write("INSERT OR IGNORE INTO lines VALUES (?1, ?2, 1)", &.{ id, lamp });
        };
        try stand.write("INSERT INTO receipts VALUES (?1, 'First', ?2, ?3)", &.{
            try std.fmt.allocPrint(stand.arena, "{x:0>32}", .{stand.random.int(u128) | 1}),
            id,
            try std.fmt.allocPrint(stand.arena, "code-{x:0>16}", .{stand.random.int(u64)}),
        });
        try stand.charges.append(stand.arena, order);
    }

    fn write(stand: *Stand, sql: [:0]const u8, texts: []const []const u8) !void {
        var stmt: ?*c.sqlite3_stmt = null;
        assert(c.sqlite3_prepare_v2(stand.db, sql.ptr, -1, &stmt, null) == c.SQLITE_OK);
        defer _ = c.sqlite3_finalize(stmt);

        for (texts, 1..) |text, number| bind(stmt.?, @intCast(number), text);
        if (c.sqlite3_step(stmt) != c.SQLITE_DONE) return error.StatementFailed;
    }

    fn count(stand: *Stand, sql: [:0]const u8) !u32 {
        var stmt: ?*c.sqlite3_stmt = null;
        assert(c.sqlite3_prepare_v2(stand.db, sql.ptr, -1, &stmt, null) == c.SQLITE_OK);
        defer _ = c.sqlite3_finalize(stmt);

        if (c.sqlite3_step(stmt) != c.SQLITE_ROW) return error.StatementFailed;
        return @intCast(c.sqlite3_column_int64(stmt, 0));
    }
};

fn bind(stmt: *c.sqlite3_stmt, number: c_int, text: []const u8) void {
    const size: c_int = @intCast(text.len);
    assert(c.sqlite3_bind_text(stmt, number, text.ptr, size, c.SQLITE_STATIC) == c.SQLITE_OK);
}

/// The second part of a path: `/lamps/<id>`.
fn path_id(path: []const u8) []const u8 {
    var parts = std.mem.splitScalar(u8, path, '/');
    _ = parts.next();
    _ = parts.next();
    return parts.next() orelse "";
}

fn text_field(value: *const json.Value, name: []const u8) ?[]const u8 {
    if (value.* != .object) return null;
    const field = value.object.get(name) orelse return null;
    return if (field == .string) field.string else null;
}
