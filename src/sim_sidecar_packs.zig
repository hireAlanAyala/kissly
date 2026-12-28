//! Sidecar simulation tests: packed files (`framework/server_packs.zig`,
//! `docs/plans/pack.md`). What is a file's name, and which files a save may
//! name: how old, claimed or not, public or private, and read from where.
//!
//! The simulated handler writes names as text, as any handler does.

const std = @import("std");
const assert = std.debug.assert;
const stdx = @import("stdx");
const auth = @import("framework/auth.zig");
const failure_record = @import("framework/failure_record.zig");
const marks = @import("framework/marks.zig");
const pack_name = @import("framework/pack_name.zig");
const pack_store = @import("framework/pack_store.zig");
const sidecar_harness = @import("sim_sidecar_harness.zig");
const sim_io = @import("sim_io.zig");
const Object = pack_name.Object;
const TestHarness = sidecar_harness.TestHarness;
const native_script = sidecar_harness.native_script;
const two_trips_path = sidecar_harness.two_trips_path;

const key: *const auth.Key = &auth.Key.init(&sim_io.test_pack_key);
const minute_ms = std.time.ms_per_min;

const engine_headers = "Kissly-Request: 00112233445566778899aabbccddeeff 3\r\n" ++
    sidecar_harness.engine_build_header;

/// A file whose upload was allowed `age_ms` ago, and its name.
const File = struct {
    object: Object,
    name_buffer: [pack_name.name_size_max]u8,
    name_size: u8,
    key_buffer: [pack_name.key_size_max]u8,
    key_size: u8,

    fn init(h: *TestHarness, kind: pack_name.Kind, age_ms: i64, random: u128) File {
        var file: File = undefined;
        file.object = .{
            .kind = kind,
            .time_ms = now_ms(h) - age_ms,
            .random = random,
            .size = 48_213,
            .extension = .jpg,
        };
        file.name_size = @intCast(pack_name.write(&file.name_buffer, &file.object, key).len);
        file.key_size = @intCast(file.object.key_write(&file.key_buffer).len);
        return file;
    }

    fn name(file: *const File) []const u8 {
        return file.name_buffer[0..file.name_size];
    }

    fn store_key(file: *const File) []const u8 {
        return file.key_buffer[0..file.key_size];
    }

    /// As a save that committed before left it.
    fn claimed(file: *const File, h: *TestHarness) void {
        h.storage.begin();
        assert(h.storage.pack_claim(file.store_key()));
        h.storage.commit();
    }
};

fn now_ms(h: *TestHarness) i64 {
    return @divFloor(h.time_sim.time().realtime(), std.time.ns_per_ms);
}

const sql_size_max = 512;

/// A save with `text` in its middle.
fn row_with(buffer: *[sql_size_max]u8, comptime email: []const u8, text: []const u8) []const u8 {
    return std.fmt.bufPrint(buffer, "INSERT INTO login_codes (email, code, expires_at) " ++
        "VALUES ('" ++ email ++ "', 'before {s} after', 1);", .{text}) catch unreachable;
}

fn row_saved(h: *TestHarness, comptime email: [:0]const u8) bool {
    return h.storage.query(
        struct { count: i64 },
        "SELECT count(*) AS count FROM login_codes WHERE email = ?1;",
        .{@as([]const u8, email)},
    ).?.count == 1;
}

fn post(h: *TestHarness) !sim_io.SimIO.HttpResponse {
    h.inject_post();
    return h.wait_response() orelse error.TestUnexpectedResult;
}

/// Two trips: the handle is given the rows of a query.
fn post_two_trips(h: *TestHarness, body: []const u8) !sim_io.SimIO.HttpResponse {
    h.io.inject_post(TestHarness.http_slot, two_trips_path, body);
    return h.wait_response() orelse error.TestUnexpectedResult;
}

fn expect_refused(
    h: *TestHarness,
    response: sim_io.SimIO.HttpResponse,
    cause: failure_record.Cause,
    file: *const File,
    comptime place: []const u8,
) !void {
    try response.expect_failure(.failed);
    const heading = switch (cause) {
        .pack_expired => "<h1>A file was added too long ago</h1>",
        .pack_private => "<h1>This is the address of a private file</h1>",
        else => unreachable,
    };
    try std.testing.expect(std.mem.indexOf(u8, response.body, heading) != null);
    const record = h.failure_newest().?;
    try std.testing.expectEqual(response.reference().?, record.reference);
    try std.testing.expectEqual(@intFromEnum(cause), record.cause);
    try std.testing.expect(std.mem.startsWith(u8, record.text(), place ++ " names the file "));
    try std.testing.expect(std.mem.indexOf(u8, record.text(), file.store_key()) != null);
    // What is said opens nothing: the mac is not in it.
    const mac_start = pack_name.prefix.len + file.store_key().len -
        pack_name.key_prefix.len - ".jpg".len + 1;
    const mac = file.name()[mac_start..][0..32];
    try std.testing.expect(std.mem.indexOf(u8, record.text(), mac) == null);
    try std.testing.expect(std.mem.indexOf(u8, response.body, mac) == null);
}

test "packs: a name in a save claims its file, and a save that fails claims none" {
    // With a log and without: the names are read from the writes as the
    // log would hold them.
    for ([_]bool{ false, true }) |wal| {
        var h: TestHarness = undefined;
        try h.init_options(.{ .wal = wal });
        defer h.deinit();

        h.connect_sidecar();
        h.connect_http();
        const file = File.init(&h, .private, 5 * minute_ms, 7);
        var sql_buffer: [sql_size_max]u8 = undefined;
        h.sidecar.write_sql = row_with(&sql_buffer, "a", file.name());
        h.sidecar.write_sql_second = h.sidecar.write_sql;
        // The second breaks a rule of the table.
        try (try post(&h)).expect_failure(.failed);
        try std.testing.expect(!h.storage.pack_claimed(file.store_key()));

        h.sidecar.write_sql_second = null;
        for (0..2) |turn| {
            h.prepare_next_request();
            // Saved again, by another row: claimed already.
            if (turn == 1) h.sidecar.write_sql = row_with(&sql_buffer, "b", file.name());
            try (try post(&h)).expect_ok();
            try std.testing.expect(h.storage.pack_claimed(file.store_key()));
        }
        try std.testing.expect(row_saved(&h, "a"));
        try std.testing.expect(row_saved(&h, "b"));
    }
}

test "packs: what looks like a name and is not is stored as text" {
    var h: TestHarness = undefined;
    try h.init();
    defer h.deinit();

    h.connect_sidecar();
    h.connect_http();
    // Older than anything may be, and its mac is another's.
    var file = File.init(&h, .private, pack_store.expiry_ms, 7);
    const last = file.name_size - ".jpg".len - 1;
    file.name_buffer[last] = if (file.name_buffer[last] == '0') '1' else '0';
    var sql_buffer: [sql_size_max]u8 = undefined;
    h.sidecar.write_sql = row_with(&sql_buffer, "a", file.name());
    {
        // Anyone can send one: no line on a server users reach.
        const mark = marks.check("that look like a packed file's name");
        try (try post(&h)).expect_ok();
        try mark.expect_not_hit();
    }
    try std.testing.expect(row_saved(&h, "a"));
    try std.testing.expect(!h.storage.pack_claimed(file.store_key()));

    h.failures_on_page("app.db");
    h.prepare_next_request();
    h.sidecar.write_sql = row_with(&sql_buffer, "b", file.name());
    const mark = marks.check("text(s) that look like a packed file's name");
    try (try post(&h)).expect_ok();
    try mark.expect_hit();
}

test "packs: a file is claimed within the hour, and after it only when it was" {
    var h: TestHarness = undefined;
    try h.init();
    defer h.deinit();

    try h.failures_record(8, false);
    h.connect_sidecar();
    h.connect_http();
    var sql_buffer: [sql_size_max]u8 = undefined;
    for ([_]pack_name.Kind{ .public, .private }, 1..) |kind, random| {
        const old = File.init(&h, kind, pack_store.claim_ms + minute_ms, random);
        h.sidecar.write_sql = "UPDATE login_codes SET code = 'c' WHERE email = 'nobody';";
        h.sidecar.write_sql_second = row_with(&sql_buffer, "a", old.name());
        try expect_refused(&h, try post(&h), .pack_expired, &old, "write 2");
        try std.testing.expect(!row_saved(&h, "a"));
        try std.testing.expect(!h.storage.pack_claimed(old.store_key()));
        h.prepare_next_request();
    }
    // A second before the hour ends: the operation takes its time later.
    const recent = File.init(&h, .public, pack_store.claim_ms - std.time.ms_per_s, 3);
    h.sidecar.write_sql_second = row_with(&sql_buffer, "a", recent.name());
    try (try post(&h)).expect_ok();
    try std.testing.expect(h.storage.pack_claimed(recent.store_key()));

    // One that was claimed, at any age, by whoever saves it: a public
    // file's name is no secret.
    const claimed = File.init(&h, .public, 400 * std.time.ms_per_day, 4);
    claimed.claimed(&h);
    h.prepare_next_request();
    h.sidecar.write_sql_second = row_with(&sql_buffer, "b", claimed.name());
    try (try post(&h)).expect_ok();
    try std.testing.expect(row_saved(&h, "b"));
}

test "packs: a private file's name is saved again only from a row" {
    var h: TestHarness = undefined;
    try h.init();
    defer h.deinit();

    try h.failures_record(8, false);
    h.connect_sidecar();
    h.connect_http();
    const file = File.init(&h, .private, pack_store.claim_ms + minute_ms, 7);
    const other = File.init(&h, .private, pack_store.claim_ms + minute_ms, 8);
    for ([_]*const File{ &file, &other }) |claimed| claimed.claimed(&h);

    var sql_buffer: [sql_size_max]u8 = undefined;
    var body_buffer: [256]u8 = undefined;
    var query_buffer: [256]u8 = undefined;
    h.sidecar.write_sql = row_with(&sql_buffer, "a", file.name());
    // What the request says proves nothing, nor a row with another file.
    const body = try std.fmt.bufPrint(&body_buffer, "{{\"image\":\"{s}\"}}", .{file.name()});
    try expect_refused(&h, try post_two_trips(&h, body), .pack_private, &file, "write 1");
    h.prepare_next_request();
    h.sidecar.route_query_sql = try std.fmt.bufPrint(&query_buffer, "SELECT '{s}' AS image", .{
        other.name(),
    });
    try expect_refused(&h, try post_two_trips(&h, body), .pack_private, &file, "write 1");
    try std.testing.expect(!row_saved(&h, "a"));

    // The row that holds it, in the middle of a text of its own.
    h.prepare_next_request();
    h.sidecar.route_query_sql = try std.fmt.bufPrint(&query_buffer, "SELECT 'x{s}y' AS image", .{
        file.name(),
    });
    try (try post_two_trips(&h, "{}")).expect_ok();
    try std.testing.expect(row_saved(&h, "a"));
}

test "packs: a cron and a worker's end are not asked where a private name is from" {
    var h: TestHarness = undefined;
    try h.init_options(.{ .wal = true });
    defer h.deinit();

    const file = File.init(&h, .private, pack_store.claim_ms + minute_ms, 7);
    file.claimed(&h);
    var sql_buffer: [sql_size_max]u8 = undefined;
    h.sidecar.cron_operation = .purge_login_codes;
    h.sidecar.cron_write_sql = row_with(&sql_buffer, "cron", file.name());
    h.connect_sidecar();
    try std.testing.expect(row_saved(&h, "cron"));
    h.sidecar.cron_write_sql = null;

    // The simulated handle writes its SQL for a submitted operation too.
    h.connect_http();
    _ = try h.dispatch_worker();
    var worker_buffer: [sql_size_max]u8 = undefined;
    h.sidecar.write_sql = row_with(&worker_buffer, "worker", file.name());
    h.worker_answer(.{ .named = .{
        .operation = .complete_order,
        .id = 1,
        .data = "{}",
    } });
    h.run_until(TestHarness.worker_lifecycle_settled);
    try std.testing.expect(row_saved(&h, "worker"));
}

test "packs: a name in what a worker is given is claimed as one in a write is" {
    var h: TestHarness = undefined;
    try h.init_options(.{ .wal = true });
    defer h.deinit();

    try h.failures_record(8, false);
    h.connect_sidecar();
    h.connect_http();
    h.sidecar.dispatch_worker_name = sidecar_harness.worker_name;
    var args_buffer: [256]u8 = undefined;
    const old = File.init(&h, .public, pack_store.claim_ms + minute_ms, 7);
    const new = File.init(&h, .public, 0, 8);
    const op = h.wal.?.op;
    h.sidecar.dispatch_args_override = args_with(&args_buffer, &old);
    try expect_refused(&h, try post(&h), .pack_expired, &old, "worker 1");
    // Nothing of it is in the log, and no worker runs.
    try std.testing.expectEqual(op, h.wal.?.op);
    try std.testing.expectEqual(0, h.server.pending_index.len);

    h.prepare_next_request();
    h.sidecar.dispatch_args_override = args_with(&args_buffer, &new);
    try (try post(&h)).expect_ok();
    try std.testing.expect(h.storage.pack_claimed(new.store_key()));
    try std.testing.expectEqual(1, h.server.pending_index.len);
}

/// A worker's id and data, the slashes of the name escaped as some JSON
/// writers do.
fn args_with(buffer: *[256]u8, file: *const File) []const u8 {
    @memset(buffer[0..16], 1);
    const name = file.name();
    const rest = std.fmt.bufPrint(buffer[16..], "{{\"image\":\"\\/kissly-pack\\/{s}\"}}", .{
        name[pack_name.prefix.len..],
    }) catch unreachable;
    return buffer[0 .. 16 + rest.len];
}

test "packs: a handle written in Zig is held to the same" {
    var h: TestHarness = undefined;
    try h.init();
    defer h.deinit();

    try h.failures_record(8, false);
    h.connect_sidecar();
    h.connect_http();
    native_script.reset();
    defer native_script.reset();

    native_script.dispatch_count = 0;
    const new = File.init(&h, .private, 0, 7);
    const old = File.init(&h, .private, pack_store.claim_ms + minute_ms, 8);
    old.claimed(&h);
    native_script.insert_name = new.name();
    h.io.inject_post(TestHarness.http_slot, sidecar_harness.native_path, "{}");
    try (h.wait_response() orelse return error.TestUnexpectedResult).expect_ok();
    try std.testing.expect(h.storage.pack_claimed(new.store_key()));

    // Its rows are not in a CALL: it has none to show.
    h.prepare_next_request();
    native_script.insert_name = old.name();
    h.io.inject_post(TestHarness.http_slot, sidecar_harness.native_path, "{}");
    const response = h.wait_response() orelse return error.TestUnexpectedResult;
    try expect_refused(&h, response, .pack_private, &old, "write 1");
}

test "packs: the engine's notice says it in the same words" {
    var h: TestHarness = undefined;
    try h.init();
    defer h.deinit();

    h.connect_sidecar();
    h.connect_http();
    const old = File.init(&h, .private, pack_store.claim_ms + minute_ms, 7);
    var sql_buffer: [sql_size_max]u8 = undefined;
    h.sidecar.write_sql = row_with(&sql_buffer, "a", old.name());
    for ([_]struct { bool, []const u8 }{
        .{ false, "<strong>A file was added too long ago</strong> Nothing was changed. " ++
            "Please add the file again." },
        .{ true, "<strong>This is the address of a private file</strong> Nothing was " ++
            "changed. Add the file itself." },
    }) |case| {
        if (case[0]) old.claimed(&h);
        var body_buffer: [128]u8 = undefined;
        const body = h.post_body(&body_buffer);
        h.io.inject_post_with_headers(
            TestHarness.http_slot,
            "/products",
            body,
            engine_headers,
        );
        const response = h.wait_response() orelse return error.TestUnexpectedResult;
        try response.expect_failure_notice(.failed);
        try std.testing.expect(std.mem.indexOf(u8, response.body, case[1]) != null);
        h.prepare_next_request();
    }
}

test "packs: many names of old private files, each looked for in the rows" {
    var h: TestHarness = undefined;
    try h.init();
    defer h.deinit();

    h.connect_sidecar();
    h.connect_http();
    var text: stdx.BoundedArrayType(u8, 4096) = .{};
    var query: stdx.BoundedArrayType(u8, 4096) = .{};
    text.push_slice("INSERT INTO login_codes (email, code, expires_at) VALUES ('a', '");
    query.push_slice("SELECT '");
    for (1..36) |random| {
        const file = File.init(&h, .private, pack_store.claim_ms + minute_ms, random);
        file.claimed(&h);
        text.push_slice(file.name());
        query.push_slice(file.name());
    }
    text.push_slice("', 1);");
    query.push_slice("' AS images");
    h.sidecar.write_sql = text.const_slice();
    h.sidecar.route_query_sql = query.const_slice();
    try (try post_two_trips(&h, "{}")).expect_ok();
    try std.testing.expectEqual(35, h.packs.rows_names.count());
    try std.testing.expect(row_saved(&h, "a"));
}
