//! Packed files fuzzer: uploads and saves through the whole server, against
//! a model of what may be saved (`framework/server_packs.zig`,
//! `docs/plans/pack.md`).
//!
//! Visitors ask for passes, send files to a store that is slow, unsure and
//! late (`framework/pack_memory.zig`), say "done" (to their own pass, to
//! another's, to a damaged one, too early), and save texts that hold names:
//! new, old, claimed, and one letter wrong. The clock jumps by up to 70
//! minutes and is set back, and the server dies and starts again.
//!
//! What must hold, whatever the order:
//!
//! - a name is given only to the visitor whose pass it is, only for a file
//!   that is in the store whole, and never after the hour;
//! - a save commits exactly when every name in it may be saved, and fails
//!   for the first that may not, with that one's cause; the model says which
//!   from the ages, the claims, the rows, and, for a public file, whether
//!   the name is the whole of what is written;
//! - the files claimed in the database are those of the saves that
//!   committed, all of them, and none that only a failed save named;
//! - a visitor's passes are refused exactly from its limit on;
//! - no file goes that a save has named, or that one could still name; and
//!   in the end, days later, the files there are those of the saves.
//!
//! `pack_name_fuzz.zig` looks for names in any text, and
//! `pack_store_fuzz.zig` holds the store to its contract: neither has a
//! server.

const std = @import("std");
const assert = std.debug.assert;
const stdx = @import("stdx");
const PRNG = stdx.PRNG;
const auth = @import("framework/auth.zig");
const fuzz = @import("fuzz_lib.zig");
const pack_admission = @import("framework/pack_admission.zig");
const pack_name = @import("framework/pack_name.zig");
const pack_pass = @import("framework/pack_pass.zig");
const pack_store = @import("framework/pack_store.zig");
const paths = @import("framework/testing/paths.zig");
const sidecar_harness = @import("sim_sidecar_harness.zig");
const sim_io = @import("sim_io.zig");
const FailureCause = @import("framework/failure_record.zig").Cause;
const TestHarness = sidecar_harness.TestHarness;

const log = std.log.scoped(.fuzz);

const key: *const auth.Key = &auth.Key.init(&sim_io.test_pack_key);

/// One server's life of files: fewer than the store has places.
const files_max = 24;
const events_round = 200;
const visitors_count = 3;
const file_size_max = 1024;
/// The names in one save, and in the row it is given.
const names_max = 4;

const File = struct {
    object: pack_name.Object,
    /// From zero: visitor `visitor + 1` of the cookies.
    visitor: u8,
    pass_buffer: [pack_pass.pass_size_max]u8,
    pass_size: u8,
    named: bool = false,
    claimed: bool = false,
    /// It was in the store whole, at some moment.
    there: bool = false,

    fn pass(file: *const File) []const u8 {
        return file.pass_buffer[0..file.pass_size];
    }

    fn name(file: *const File, buffer: *[pack_name.name_size_max]u8) []const u8 {
        return pack_name.write(buffer, &file.object, key);
    }
};

const Event = enum { pass, put, done, done_wrong, save, clock, restart };

/// Not drawn: most mixes never get a file from its pass to a save that is
/// refused for its age.
const event_weights: PRNG.EnumWeightsType(Event) = .{
    .pass = 6,
    .put = 10,
    .done = 12,
    .done_wrong = 2,
    .save = 16,
    .clock = 5,
    .restart = 1,
};

const Stats = struct {
    passes: u32 = 0,
    passes_refused: u32 = 0,
    named: u32 = 0,
    not_there: u32 = 0,
    cannot_tell: u32 = 0,
    too_late: u32 = 0,
    saved: u32 = 0,
    saved_old: u32 = 0,
    expired: u32 = 0,
    not_read_public: u32 = 0,
    pasted: u32 = 0,
    not_read_private: u32 = 0,
    failed_otherwise: u32 = 0,
    restarts: u32 = 0,
    ended: u32 = 0,
};

const Env = struct {
    h: TestHarness,
    prng: PRNG,
    arena: std.heap.ArenaAllocator,
    files: stdx.BoundedArrayType(File, files_max),
    /// Of this server, since it started.
    visitor_passes: [visitors_count]u32,
    /// The clock against the simulated one's start, which a restart
    /// brings back.
    clock_s: i64,
    /// The latest time an action that writes was given: such times never go
    /// back, though the clock does.
    write_ms: i64,
    /// The same, of the saves that committed: what a restart knows.
    write_saved_ms: i64 = 0,
    /// The latest time there was.
    time_ms: i64,
    rows_saved: u32,
    save_sequence: u32,
    stats: Stats,
    path_buffer: [paths.path_max]u8,
};

pub fn main(allocator: std.mem.Allocator, args: fuzz.FuzzArgs) !void {
    const events_max = args.events_max orelse 5_000;
    const env = try allocator.create(Env);
    defer allocator.destroy(env);

    env.prng = PRNG.from_seed(args.seed);
    env.stats = .{};
    env.save_sequence = 0;
    env.arena = std.heap.ArenaAllocator.init(allocator);
    defer env.arena.deinit();

    const directory = paths.temporary_seeded(&env.path_buffer, "packs_fuzz", args.seed, "");
    std.fs.cwd().deleteTree(directory) catch {};
    try std.fs.cwd().makePath(directory);
    defer std.fs.cwd().deleteTree(directory) catch {};

    var wal_buffer: [paths.path_max + 16]u8 = undefined;
    const wal_path = try std.fmt.bufPrintZ(&wal_buffer, "{s}/app.db.wal", .{directory});

    var events: usize = 0;
    while (events < events_max) : (events += events_round) {
        try round(env, allocator, wal_path);
    }
    log.info("{}", .{env.stats});
    if (events_max >= 2_000) coverage_check(&env.stats);
}

/// A run in which something never happened has checked less than it says.
fn coverage_check(stats: *const Stats) void {
    inline for (std.meta.fields(Stats)) |field| {
        if (@field(stats, field.name) == 0) {
            std.debug.panic("packs_fuzz: never happened: {s}", .{field.name});
        }
    }
}

fn round(env: *Env, allocator: std.mem.Allocator, wal_path: [:0]const u8) !void {
    const h = &env.h;
    env.files = .{};
    env.visitor_passes = @splat(0);
    env.clock_s = 0;
    env.write_ms = 0;
    env.write_saved_ms = 0;
    env.time_ms = 0;
    env.rows_saved = 0;
    try h.init_with(allocator, .{ .wal = true, .wal_path = wal_path, .seed = env.prng.int(u64) });
    defer h.deinit();

    try h.failures_record(8, false);
    h.connect_sidecar();
    h.connect_http();
    for (0..events_round) |_| {
        _ = env.arena.reset(.retain_capacity);
        switch (env.prng.enum_weighted(Event, event_weights)) {
            .pass => try pass_event(env),
            .put => put_event(env),
            .done => try done_event(env),
            .done_wrong => try done_wrong_event(env),
            .save => try save_event(env),
            .clock => clock_event(env),
            .restart => try restart_event(env),
        }
        try claims_check(env);
        files_check(env);
    }
    try files_end(env);
}

fn now_ms(env: *Env) i64 {
    return @divFloor(env.h.time_sim.time().realtime(), std.time.ns_per_ms);
}

/// The time an operation takes is a little after this: the model does not
/// decide what happens at the very end of the hour.
fn age_undecided(age_ms: i64) bool {
    const ages = [_]i64{ pack_store.claim_ms - 20 * std.time.ms_per_s, pack_store.claim_ms };
    return age_ms >= ages[0] and age_ms <= ages[1];
}

const Said = struct {
    put: []const u8 = "",
    pass: []const u8 = "",
    name: []const u8 = "",
    why: []const u8 = "",
    refused: []const u8 = "",
};

fn post(env: *Env, visitor: u8, path: []const u8, body: []const u8) !Said {
    const h = &env.h;
    h.prepare_next_request();
    cookie_set(env, visitor);
    h.io.inject_post(TestHarness.http_slot, path, body);
    const response = response_of(h);
    assert(response.status_code == 200);
    const arena = env.arena.allocator();
    const text = try arena.dupe(u8, response.body);
    return std.json.parseFromSliceLeaky(Said, arena, text, .{ .ignore_unknown_fields = true });
}

/// At most a request's deadline, which is longer than the harness waits.
fn response_of(h: *TestHarness) sim_io.SimIO.HttpResponse {
    return h.wait_response() orelse h.wait_response() orelse
        @panic("packs_fuzz: a request was not answered");
}

fn cookie_set(env: *Env, visitor: u8) void {
    assert(visitor < visitors_count);
    env.h.io.cookie = .{ .signed = .{
        .visitor = @as(u128, visitor) + 1,
        .user = 0,
        .issued_ms = sim_io.cookie_issued_ms,
    } };
}

fn file_random(env: *Env) ?*File {
    if (env.files.count() == 0) return null;
    return &env.files.slice()[env.prng.index(env.files.const_slice())];
}

/// One whose upload is likely under way still.
fn file_recent(env: *Env) ?*File {
    const count = env.files.count();
    if (count == 0 or env.prng.chance(PRNG.ratio(1, 4))) return file_random(env);
    const back = env.prng.int_inclusive(u32, @intCast(@min(count, 3) - 1));
    return &env.files.slice()[count - 1 - back];
}

/// One that has a name, when a few looks find it.
fn file_named(env: *Env) ?*File {
    for (0..8) |_| {
        const file = file_random(env) orelse return null;
        if (file.named) return file;
    }
    return file_random(env);
}

fn pass_event(env: *Env) !void {
    // Now and then a visitor asks until it is refused.
    const asks: u32 = if (env.prng.chance(PRNG.ratio(1, 30)))
        pack_admission.visitor_passes_max + 1
    else
        1;
    const visitor: u8 = @intCast(env.prng.int_inclusive(u32, visitors_count - 1));
    for (0..asks) |_| {
        const size = env.prng.int_inclusive(u32, file_size_max);
        const public = env.prng.boolean();
        var body_buffer: [128]u8 = undefined;
        const body = try std.fmt.bufPrint(&body_buffer, "{{\"size\":{d}," ++
            "\"type\":\"image/png\",\"public\":{}}}", .{ size, public });
        const asked_ms = now_ms(env);
        const said = try post(env, visitor, pack_pass.path, body);
        if (env.visitor_passes[visitor] == pack_admission.visitor_passes_max) {
            assert(std.mem.eql(u8, said.refused, "visitor_limit"));
            assert(said.put.len == 0);
            env.stats.passes_refused += 1;
            return;
        }
        env.visitor_passes[visitor] += 1;
        env.stats.passes += 1;
        const object = pack_pass.put_address_read(said.put, key).?;
        assert(object.size == size);
        assert(object.kind == @as(pack_name.Kind, if (public) .public else .private));
        assert(object.time_ms >= asked_ms - std.time.ms_per_s);
        assert(object.time_ms <= now_ms(env));
        if (env.files.full()) continue;
        for (env.files.const_slice()) |*other| assert(other.object.random != object.random);
        env.files.push(.{
            .object = object,
            .visitor = visitor,
            .pass_buffer = undefined,
            .pass_size = @intCast(said.pass.len),
        });
        const file = &env.files.slice()[env.files.count() - 1];
        stdx.copy_disjoint(.inexact, u8, &file.pass_buffer, said.pass);
    }
}

/// The browser's upload: the server learns nothing of it.
fn put_event(env: *Env) void {
    const file = file_recent(env) orelse return;
    const store = &env.h.packs_store;
    if (!store.room()) return;
    const bytes = @as([file_size_max]u8, @splat('b'));
    var call: pack_store.Call = .{ .request = .{ .put = .{
        .object = file.object,
        .bytes = bytes[0..file.object.size],
    } } };
    store.submit(&call);
    // The browser gives up first, now and then: the file may still come.
    const ticks: u32 = if (env.prng.boolean()) 5 else 3_000;
    for (0..ticks) |_| {
        if (call.answer != null) return;
        env.h.tick_all();
    }
    // Every other call has ended: each event waits for its own answers.
    store.server_died();
    for (&env.h.packs.places) |*place| place.* = .{};
    // Nobody answers its call either: it is made again.
    const expiry = &env.h.packs.expiry;
    if (expiry.asked and expiry.call.answer == null) expiry.asked = false;
}

fn done_event(env: *Env) !void {
    const file = file_recent(env) orelse return;
    const there_before = env.h.packs_store.has(&file.object);
    const asked_ms = now_ms(env);
    const said = try post(env, file.visitor, pack_pass.path_done, try done_body(env, file.pass()));
    const there_after = env.h.packs_store.has(&file.object);

    if (said.name.len > 0) {
        assert(there_after);
        assert(asked_ms - file.object.time_ms <= pack_store.claim_ms);
        var name_buffer: [pack_name.name_size_max]u8 = undefined;
        assert(std.mem.eql(u8, said.name, file.name(&name_buffer)));
        file.named = true;
        env.stats.named += 1;
    } else if (std.mem.eql(u8, said.refused, "too_late")) {
        assert(now_ms(env) - file.object.time_ms > pack_store.claim_ms);
        env.stats.too_late += 1;
    } else if (std.mem.eql(u8, said.why, "not_there")) {
        assert(!there_before);
        env.stats.not_there += 1;
    } else {
        assert(said.refused.len == 0);
        assert(std.mem.eql(u8, said.why, "cannot_tell") or std.mem.eql(u8, said.why, "busy"));
        env.stats.cannot_tell += 1;
    }
}

fn done_wrong_event(env: *Env) !void {
    const file = file_random(env) orelse return;
    var pass = file.pass_buffer;
    var visitor = file.visitor;
    if (env.prng.boolean()) {
        visitor = (visitor + 1) % visitors_count;
    } else {
        const at = env.prng.index(file.pass());
        pass[at] = if (pass[at] == '1') '2' else '1';
    }
    const body = try done_body(env, pass[0..file.pass_size]);
    const said = try post(env, visitor, pack_pass.path_done, body);
    assert(said.name.len == 0);
    assert(std.mem.eql(u8, said.refused, "pass_invalid"));
}

fn done_body(env: *Env, pass: []const u8) ![]const u8 {
    return std.fmt.allocPrint(env.arena.allocator(), "{{\"pass\":\"{s}\"}}", .{pass});
}

/// The names one save holds, or the row it is given: of files that have
/// one, and texts that are none.
fn names_text(env: *Env, names: *stdx.BoundedArrayType(*File, names_max)) ![]const u8 {
    var text: std.ArrayListUnmanaged(u8) = .empty;
    const arena = env.arena.allocator();
    for (0..env.prng.int_inclusive(u32, names_max)) |_| {
        const file = file_named(env) orelse break;
        var buffer: [pack_name.name_size_max]u8 = undefined;
        const name = file.name(&buffer);
        if (file.named and env.prng.chance(PRNG.ratio(4, 5))) {
            names.push(file);
        } else {
            // One letter of the mac, or of what it signs.
            const mac_end = name.len - ".png".len;
            const at = env.prng.range_inclusive(usize, mac_end - 32, mac_end - 1);
            buffer[at] = if (buffer[at] == '1') '2' else '1';
        }
        try text.appendSlice(arena, name);
        if (env.prng.boolean()) try text.append(arena, ' ');
    }
    return text.items;
}

const Expected = union(enum) { saved, cause: FailureCause, undecided };

/// The row a save is given.
const Rows = struct {
    names: stdx.BoundedArrayType(*File, names_max) = .{},
    text: []const u8,
    /// Each name in a column of its own, or the text in one.
    columns: bool,

    /// A public file's name counts as the whole of a column alone.
    fn hold(rows: *const Rows, file: *File) bool {
        if (std.mem.indexOfScalar(*File, rows.names.const_slice(), file) == null) return false;
        if (rows.columns or file.object.kind == .private) return true;
        var buffer: [pack_name.name_size_max]u8 = undefined;
        return std.mem.eql(u8, rows.text, file.name(&buffer));
    }

    fn query(rows: *const Rows, arena: std.mem.Allocator) ![]const u8 {
        if (!rows.columns) {
            return std.fmt.allocPrint(arena, "SELECT '{s}' AS image", .{rows.text});
        }
        var text: std.ArrayListUnmanaged(u8) = .empty;
        try text.appendSlice(arena, "SELECT 1 AS one");
        for (rows.names.const_slice(), 0..) |file, index| {
            var buffer: [pack_name.name_size_max]u8 = undefined;
            try text.writer(arena).print(", '{s}' AS image_{d}", .{ file.name(&buffer), index });
        }
        return text.items;
    }
};

/// The rules, from the model alone.
fn save_expected(
    env: *Env,
    names: []const *File,
    rows: *const Rows,
    pasted: bool,
) Expected {
    for (names) |file| {
        const age_ms = @max(now_ms(env), env.write_ms) - file.object.time_ms;
        if (file.claimed) {
            if (pasted and file.object.kind == .public) continue;
            if (!rows.hold(file)) return .{ .cause = .pack_not_read };
            continue;
        }
        if (age_undecided(age_ms)) return .undecided;
        if (age_ms > pack_store.claim_ms) return .{ .cause = .pack_expired };
    }
    return .saved;
}

/// Of the first kept file that no row holds.
fn not_read_kind(names: []const *File, rows: *const Rows, pasted: bool) pack_name.Kind {
    for (names) |file| {
        if (!file.claimed) continue;
        if (pasted and file.object.kind == .public) continue;
        if (!rows.hold(file)) return file.object.kind;
    }
    unreachable;
}

fn save_event(env: *Env) !void {
    const h = &env.h;
    const arena = env.arena.allocator();
    var names: stdx.BoundedArrayType(*File, names_max) = .{};
    const text = try names_text(env, &names);
    var rows: Rows = .{ .text = "", .columns = env.prng.boolean() };
    rows.text = try names_text(env, &rows.names);
    if (env.prng.boolean()) {
        rows.names = names;
        rows.text = text;
    }
    // In a parameter, a public name in a longer text is a pasted address.
    const param = env.prng.boolean();
    var name_buffer: [pack_name.name_size_max]u8 = undefined;
    const pasted = param and !(names.count() == 1 and
        std.mem.eql(u8, text, names.get(0).name(&name_buffer)));
    const expected = save_expected(env, names.const_slice(), &rows, pasted);
    // The model says nothing of the last seconds of the hour.
    if (expected == .undecided) return;

    env.save_sequence +%= 1;
    const insert = "INSERT INTO login_codes (email, code, expires_at) VALUES ('{d}', '{s}', 1);";
    const insert_param = "INSERT INTO login_codes (email, code, expires_at) VALUES ('{d}', ?1, 1);";
    h.sidecar.write_sql = if (param)
        try std.fmt.allocPrint(arena, insert_param, .{env.save_sequence})
    else
        try std.fmt.allocPrint(arena, insert, .{ env.save_sequence, text });
    h.sidecar.write_param = if (param) text else null;
    // Its second write breaks a rule of the table: nothing is claimed.
    const fails = env.prng.chance(PRNG.ratio(1, 5));
    h.sidecar.write_sql_second = if (!fails) null else try std.fmt.allocPrint(
        arena,
        insert,
        .{ env.save_sequence, "" },
    );
    h.sidecar.route_query_sql = try rows.query(arena);

    h.prepare_next_request();
    cookie_set(env, 0);
    // The request names every file: that must open none.
    const body = try std.fmt.allocPrint(arena, "{{\"image\":\"{s}\"}}", .{text});
    h.io.inject_post(TestHarness.http_slot, sidecar_harness.two_trips_path, body);
    const response = response_of(h);
    env.write_ms = @max(env.write_ms, now_ms(env));
    if (fails) {
        try response.expect_failure(.failed);
        const cause: FailureCause = @enumFromInt(h.failure_newest().?.cause);
        assert(!cause.of_pack());
        env.stats.failed_otherwise += 1;
        return;
    }
    switch (expected) {
        .undecided => unreachable,
        .saved => {
            try response.expect_ok();
            // Before the claims: one save may name a new file twice.
            for (names.const_slice()) |file| {
                if (!file.claimed) continue;
                if (rows.hold(file)) continue;
                assert(pasted);
                assert(file.object.kind == .public);
                env.stats.pasted += 1;
            }
            for (names.const_slice()) |file| {
                if (file.claimed) env.stats.saved_old += 1;
                file.claimed = true;
            }
            env.write_saved_ms = env.write_ms;
            env.rows_saved += 1;
            env.stats.saved += 1;
        },
        .cause => |cause| {
            try response.expect_failure(.failed);
            const record = h.failure_newest().?;
            assert(record.reference == response.reference().?);
            assert(record.cause == @intFromEnum(cause));
            switch (cause) {
                .pack_expired => env.stats.expired += 1,
                .pack_not_read => switch (not_read_kind(
                    names.const_slice(),
                    &rows,
                    pasted,
                )) {
                    .public => env.stats.not_read_public += 1,
                    .private => env.stats.not_read_private += 1,
                },
                else => unreachable,
            }
        },
    }
}

fn clock_event(env: *Env) void {
    const seconds: i64 = if (env.prng.chance(PRNG.ratio(1, 8)))
        -@as(i64, env.prng.int_inclusive(u32, 5 * 60))
    else
        env.prng.int_inclusive(u32, if (env.prng.boolean()) 5 * 60 else 70 * 60);
    env.h.time_sim.advance(seconds);
    env.clock_s += seconds;
    // The operation after it takes the time of the server's last tick.
    for (0..3) |_| env.h.tick_all();
}

fn restart_event(env: *Env) !void {
    const h = &env.h;
    // A restarted clock is the simulated one's start again.
    try h.restart();
    // A server knows of the writes before it what its log holds: a save that
    // failed left nothing there (`docs/internal/decision-operation-time.md`,
    // "After a restart"). With the clock set back, time is earlier again.
    env.write_ms = env.write_saved_ms;
    // A server draws from another seed each time it starts; the harness
    // gives it the same.
    h.sm.prng = PRNG.from_seed(env.prng.int(u64));
    h.time_sim.advance(env.clock_s);
    h.killed_count = 0;
    env.visitor_passes = @splat(0);
    h.connect_sidecar();
    h.connect_http();
    env.stats.restarts += 1;
}

/// The files the database claims are those of the saves that committed.
fn claims_check(env: *Env) !void {
    const storage = &env.h.storage;
    for (env.files.const_slice()) |*file| {
        var buffer: [pack_name.key_size_max]u8 = undefined;
        assert(storage.pack_claimed(file.object.key_write(&buffer)) == file.claimed);
        if (file.claimed) assert(file.named);
    }
    const Count = struct { count: i64 };
    const rows = "SELECT count(*) AS count FROM login_codes;";
    assert(storage.query(Count, rows, .{}).?.count == env.rows_saved);
}

/// A file goes only when no save has named it and none can any more.
fn files_check(env: *Env) void {
    env.time_ms = @max(env.time_ms, now_ms(env));
    for (env.files.slice()) |*file| {
        if (env.h.packs_store.has(&file.object)) {
            file.there = true;
            continue;
        }
        if (!file.there) continue;
        assert(!file.claimed);
        assert(env.time_ms - file.object.time_ms >= pack_store.expiry_ms);
    }
}

/// Days later, with a store that answers: the files that a save named are
/// there, and no other.
fn files_end(env: *Env) !void {
    const h = &env.h;
    const expiry = &h.packs.expiry;
    h.packs_store.faults_stop();
    for (0..32) |_| {
        h.time_sim.advance(std.time.s_per_hour);
        // It rests for 10 minutes after every look.
        h.tick_all();
        expiry.rest_tick = null;
        for (0..100_000) |_| {
            h.tick_all();
            if (expiry.rest_tick != null) break;
        } else @panic("packs_fuzz: what nobody saved is gone through without an end");
        files_check(env);
    }
    for (env.files.const_slice()) |*file| {
        const there = h.packs_store.has(&file.object);
        assert(there == file.claimed);
        if (file.there and !there) env.stats.ended += 1;
    }
}
