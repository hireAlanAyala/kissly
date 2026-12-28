//! Sidecar simulation tests: packed files (`framework/server_packs.zig`,
//! `docs/plans/pack.md`). What is a file's name, and which files a save may
//! name: how old, claimed or not, and read from where.
//!
//! The simulated handler writes names as text, as any handler does.

const std = @import("std");
const assert = std.debug.assert;
const stdx = @import("stdx");
const auth = @import("framework/auth.zig");
const failure_record = @import("framework/failure_record.zig");
const marks = @import("framework/marks.zig");
const constants = @import("framework/constants.zig");
const pack_name = @import("framework/pack_name.zig");
const pack_pass = @import("framework/pack_pass.zig");
const pack_store = @import("framework/pack_store.zig");
const protocol = @import("framework/protocol.zig");
const saves = @import("framework/saves.zig");
const Folder = @import("framework/pack_folder.zig").Folder;
const Uploads = @import("framework/connection_upload.zig").Uploads;
const sidecar_harness = @import("sim_sidecar_harness.zig");
const sim_io = @import("sim_io.zig");
const Object = pack_name.Object;
const Value = protocol.Value;
const TestHarness = sidecar_harness.TestHarness;
const native_script = sidecar_harness.native_script;
const two_trips_path = sidecar_harness.two_trips_path;

const key: *const auth.Key = &auth.Key.init(&sim_io.test_pack_key);
const minute_ms = std.time.ms_per_min;

const login_path = "/login";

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

fn visitor_set(h: *TestHarness, visitor: u128) void {
    h.io.cookie = .{ .signed = .{
        .visitor = visitor,
        .user = 0,
        .issued_ms = sim_io.cookie_issued_ms,
    } };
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
        .pack_not_read => "<h1>This file is already saved</h1>",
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
        h.prepare_next_request();
        try (try post(&h)).expect_ok();
        try std.testing.expect(h.storage.pack_claimed(file.store_key()));
        try std.testing.expect(row_saved(&h, "a"));
    }
}

test "packs: no room to claim the file: the save is refused whole, and made when there is" {
    var h: TestHarness = undefined;
    try h.init_options(.{ .wal = true });
    defer h.deinit();

    try h.failures_record(8, false);
    h.connect_sidecar();
    h.connect_http();
    // The page of the table of claims is full, and the row's has room.
    var claimed: u8 = 1;
    h.storage.script_execute_framework("PRAGMA max_page_count = 1;");
    while (true) : (claimed += 1) {
        const other = File.init(&h, .private, minute_ms, claimed);
        h.storage.begin();
        const claim = h.storage.pack_claim(other.store_key());
        if (claim) h.storage.commit() else h.storage.rollback();
        if (!claim) break;
    }
    try std.testing.expect(claimed > 1);

    const file = File.init(&h, .private, minute_ms, claimed + 1);
    var sql_buffer: [sql_size_max]u8 = undefined;
    h.sidecar.write_sql = row_with(&sql_buffer, "a", file.name());
    const op = h.wal.?.op;
    const response = try post(&h);
    try response.expect_failure(.nothing_applied);
    try std.testing.expect(!row_saved(&h, "a"));
    try std.testing.expect(!h.storage.pack_claimed(file.store_key()));
    try std.testing.expectEqual(op, h.wal.?.op);
    const record = h.failure_newest().?;
    try std.testing.expectEqual(@intFromEnum(failure_record.Cause.disk_full), record.cause);
    try std.testing.expect(std.mem.indexOf(
        u8,
        record.text(),
        "in the server's own write of a file's name",
    ) != null);

    h.storage.script_execute_framework("PRAGMA max_page_count = 1000000;");
    h.prepare_next_request();
    // A save that found the disk full ends them until there is room.
    for (0..saves.look_ticks + 1) |_| h.tick_all();
    try (try post(&h)).expect_ok();
    try std.testing.expect(h.storage.pack_claimed(file.store_key()));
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
}

test "packs: another visitor cannot save the name of a kept public file" {
    var h: TestHarness = undefined;
    try h.init();
    defer h.deinit();

    try h.failures_record(8, false);
    h.connect_sidecar();
    h.connect_http();
    const file = File.init(&h, .public, 10 * minute_ms, 7);
    var body_buffer: [256]u8 = undefined;
    const body = try std.fmt.bufPrint(&body_buffer, "{{\"image\":\"{s}\"}}", .{file.name()});
    visitor_set(&h, 1);
    h.sidecar.write_sql = row_param("owner");
    h.sidecar.write_param = file.name();
    try (try post_two_trips(&h, body)).expect_ok();
    try std.testing.expect(h.storage.pack_claimed(file.store_key()));

    // Its address is on a page that everybody sees.
    h.prepare_next_request();
    visitor_set(&h, 2);
    h.sidecar.write_sql = row_param("other");
    h.sidecar.write_sql_second = "UPDATE login_codes SET code = 'taken' WHERE email = 'owner';";
    try expect_refused(&h, try post_two_trips(&h, body), .pack_not_read, &file, "write 1");
    try std.testing.expect(!row_saved(&h, "other"));
    try std.testing.expectEqual(0, h.storage.query(
        struct { count: i64 },
        "SELECT count(*) AS count FROM login_codes WHERE code = 'taken';",
        .{},
    ).?.count);
}

test "packs: the address of a public photo, pasted into a longer text, is text" {
    var h: TestHarness = undefined;
    try h.init_options(.{ .wal = true });
    defer h.deinit();

    try h.failures_record(8, false);
    h.connect_sidecar();
    h.connect_http();
    var text_buffer: [256]u8 = undefined;
    const around = [_]struct { []const u8, []const u8 }{
        .{ "look at ", ", so good" }, .{ "", " " },
        .{ "", "?w=1" },              .{ "https://site.example", "" },
        .{ "{\"photo\":\"", "\"}" },
    };
    // Whose name it is says nothing about the text; whether it is kept
    // does, and whether anybody may see it.
    for ([_]pack_name.Kind{ .public, .private }, 0..) |kind, kind_index| {
        const file = File.init(&h, kind, 10 * minute_ms, 7 + kind_index);
        file.claimed(&h);
        for (around) |case| {
            const text = try std.fmt.bufPrint(&text_buffer, "{s}{s}{s}", .{
                case[0], file.name(), case[1],
            });
            h.sidecar.write_sql = row_param("comment");
            h.sidecar.write_param = text;
            const response = try post_two_trips(&h, "{}");
            if (kind == .public) {
                try response.expect_ok();
                try std.testing.expectEqual(1, saved_as(&h, text));
                h.storage.script_execute("DELETE FROM login_codes;");
            } else {
                try expect_refused(&h, response, .pack_not_read, &file, "write 1");
                try std.testing.expectEqual(0, saved_as(&h, text));
            }
            h.prepare_next_request();
        }
        h.sidecar.write_param = file.name();
        const response = try post_two_trips(&h, "{}");
        try expect_refused(&h, response, .pack_not_read, &file, "write 1");
        h.prepare_next_request();
    }

    // One that no save has named is kept by the text it stands in.
    const new = File.init(&h, .public, minute_ms, 9);
    h.sidecar.write_param = try std.fmt.bufPrint(&text_buffer, "look at {s}", .{new.name()});
    try (try post_two_trips(&h, "{}")).expect_ok();
    try std.testing.expect(h.storage.pack_claimed(new.store_key()));

    // The same of a worker's data, where a string is the value.
    const kept = File.init(&h, .public, 10 * minute_ms, 10);
    kept.claimed(&h);
    h.sidecar.write_sql = null;
    h.sidecar.write_param = null;
    h.sidecar.dispatch_worker_name = sidecar_harness.worker_name;
    var args_buffer: [256]u8 = undefined;
    @memset(args_buffer[0..16], 1);
    for ([_][]const u8{ "", "look at " }) |before| {
        h.prepare_next_request();
        const data = try std.fmt.bufPrint(args_buffer[16..], "{{\"text\":\"{s}{s}\"}}", .{
            before, kept.name(),
        });
        h.sidecar.dispatch_args_override = args_buffer[0 .. 16 + data.len];
        const response = try post(&h);
        if (before.len > 0) try response.expect_ok() else {
            try expect_refused(&h, response, .pack_not_read, &kept, "worker 1");
        }
    }
    try std.testing.expectEqual(1, h.server.pending_index.len);
}

test "packs: a pasted address is no row that holds the name" {
    var h: TestHarness = undefined;
    try h.init();
    defer h.deinit();

    try h.failures_record(8, false);
    h.connect_sidecar();
    h.connect_http();
    const file = File.init(&h, .public, 10 * minute_ms, 7);
    file.claimed(&h);
    var buffer: [256]u8 = undefined;
    visitor_set(&h, 2);
    h.sidecar.write_sql = row_param("bio");
    h.sidecar.write_param = try std.fmt.bufPrint(&buffer, "look at {s}", .{file.name()});
    try (try post_two_trips(&h, "{}")).expect_ok();

    // The next action reads its visitor's own row, the pasted text in it.
    h.prepare_next_request();
    h.sidecar.route_query_sql = "SELECT code FROM login_codes WHERE email = 'bio'";
    h.sidecar.write_sql = row_param("photo");
    h.sidecar.write_param = file.name();
    const response = try post_two_trips(&h, "{}");
    try expect_refused(&h, response, .pack_not_read, &file, "write 1");
    try std.testing.expectEqual(0, saved_as(&h, file.name()));
}

/// A save whose value is `SimSidecar.write_param`.
fn row_param(comptime email: []const u8) []const u8 {
    return "INSERT INTO login_codes (email, code, expires_at) VALUES ('" ++ email ++ "', ?1, 1);";
}

fn saved_as(h: *TestHarness, text: []const u8) i64 {
    return h.storage.query(
        struct { count: i64 },
        "SELECT count(*) AS count FROM login_codes WHERE code = ?1;",
        .{text},
    ).?.count;
}

test "packs: a kept file's name is saved again only from a row, at any age" {
    const day_ms = std.time.ms_per_day;
    for ([_]struct { pack_name.Kind, i64 }{
        .{ .public, 10 * minute_ms },
        .{ .public, 2 * day_ms },
        .{ .public, 400 * day_ms },
        .{ .private, 10 * minute_ms },
        .{ .private, 2 * day_ms },
    }) |case| {
        var h: TestHarness = undefined;
        try h.init();
        defer h.deinit();

        try h.failures_record(8, false);
        h.connect_sidecar();
        h.connect_http();
        const file = File.init(&h, case[0], case[1], 7);
        const other = File.init(&h, case[0], case[1], 8);
        for ([_]*const File{ &file, &other }) |claimed| claimed.claimed(&h);

        var sql_buffer: [sql_size_max]u8 = undefined;
        var body_buffer: [256]u8 = undefined;
        var query_buffer: [256]u8 = undefined;
        h.sidecar.write_sql = row_with(&sql_buffer, "a", file.name());
        // What the request says proves nothing, nor a row with another file.
        const body = try std.fmt.bufPrint(&body_buffer, "{{\"image\":\"{s}\"}}", .{file.name()});
        try expect_refused(&h, try post_two_trips(&h, body), .pack_not_read, &file, "write 1");
        try expect_said(&h, "Read the row that holds it in this action's prefetch");
        h.prepare_next_request();
        h.sidecar.route_query_sql = try std.fmt.bufPrint(&query_buffer, "SELECT '{s}' AS image", .{
            other.name(),
        });
        try expect_refused(&h, try post_two_trips(&h, body), .pack_not_read, &file, "write 1");
        try std.testing.expect(!row_saved(&h, "a"));

        // The row that holds it in the middle of a text, as JSON in a
        // column does. A public address is in whatever text it was pasted.
        h.prepare_next_request();
        h.sidecar.route_query_sql = try std.fmt.bufPrint(
            &query_buffer,
            "SELECT 'x{s}y' AS image",
            .{file.name()},
        );
        const response = try post_two_trips(&h, "{}");
        if (case[0] == .private) {
            try response.expect_ok();
        } else {
            try expect_refused(&h, response, .pack_not_read, &file, "write 1");
            try expect_said(&h, "column that is the name and nothing else");
            h.prepare_next_request();
            h.sidecar.route_query_sql = try std.fmt.bufPrint(
                &query_buffer,
                "SELECT 1 AS one, NULL AS none, '{s}' AS image",
                .{file.name()},
            );
            try (try post_two_trips(&h, "{}")).expect_ok();
        }
        try std.testing.expect(row_saved(&h, "a"));
    }
}

fn expect_said(h: *TestHarness, words: []const u8) !void {
    try std.testing.expect(std.mem.indexOf(u8, h.failure_newest().?.text(), words) != null);
}

test "packs: a photo is replaced: the old name from its row, and a new one beside it" {
    var h: TestHarness = undefined;
    try h.init();
    defer h.deinit();

    try h.failures_record(8, false);
    h.connect_sidecar();
    h.connect_http();
    const old = File.init(&h, .public, 10 * minute_ms, 7);
    const new = File.init(&h, .public, minute_ms, 8);
    old.claimed(&h);
    var new_buffer: [sql_size_max]u8 = undefined;
    var old_buffer: [sql_size_max]u8 = undefined;
    var query_buffer: [256]u8 = undefined;
    h.sidecar.write_sql = row_with(&new_buffer, "photo", new.name());
    h.sidecar.write_sql_second = row_with(&old_buffer, "photo_before", old.name());
    // One that may not be saved, and the new one is not kept either.
    try expect_refused(&h, try post_two_trips(&h, "{}"), .pack_not_read, &old, "write 2");
    try std.testing.expect(!row_saved(&h, "photo"));
    try std.testing.expect(!h.storage.pack_claimed(new.store_key()));

    h.prepare_next_request();
    h.sidecar.route_query_sql = try std.fmt.bufPrint(&query_buffer, "SELECT '{s}' AS photo", .{
        old.name(),
    });
    try (try post_two_trips(&h, "{}")).expect_ok();
    try std.testing.expect(row_saved(&h, "photo"));
    try std.testing.expect(row_saved(&h, "photo_before"));
    try std.testing.expect(h.storage.pack_claimed(new.store_key()));
}

test "packs: a new file's name in a row and in a worker's data, in one handle" {
    var h: TestHarness = undefined;
    try h.init_options(.{ .wal = true });
    defer h.deinit();

    try h.failures_record(8, false);
    h.connect_sidecar();
    h.connect_http();
    const file = File.init(&h, .public, 0, 7);
    var sql_buffer: [sql_size_max]u8 = undefined;
    var args_buffer: [256]u8 = undefined;
    h.sidecar.write_sql = row_with(&sql_buffer, "a", file.name());
    h.sidecar.dispatch_worker_name = sidecar_harness.worker_name;
    h.sidecar.dispatch_args_override = args_with(&args_buffer, &file);
    try (try post(&h)).expect_ok();
    try std.testing.expect(row_saved(&h, "a"));
    try std.testing.expect(h.storage.pack_claimed(file.store_key()));
    try std.testing.expectEqual(1, h.server.pending_index.len);

    // Given to a worker by a request that read no row with it: a worker's
    // end is not asked, so this is where it is.
    h.prepare_next_request();
    h.sidecar.write_sql = row_with(&sql_buffer, "b", "no file''s name" ** 4);
    const op = h.wal.?.op;
    try expect_refused(&h, try post(&h), .pack_not_read, &file, "worker 1");
    try std.testing.expect(!row_saved(&h, "b"));
    try std.testing.expectEqual(op, h.wal.?.op);
}

test "packs: a cron and a worker's end are not asked where a kept name is from" {
    var h: TestHarness = undefined;
    try h.init_options(.{ .wal = true });
    defer h.deinit();

    const file = File.init(&h, .private, pack_store.claim_ms + minute_ms, 7);
    const recent = File.init(&h, .public, 10 * minute_ms, 8);
    file.claimed(&h);
    recent.claimed(&h);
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
    h.sidecar.write_sql = row_with(&worker_buffer, "worker", recent.name());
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
    try expect_refused(&h, response, .pack_not_read, &old, "write 1");
    try expect_said(&h, "INSERT INTO ... SELECT");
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
        .{ true, "<strong>This file is already saved</strong> Nothing was changed. " ++
            "To use it here too, add the file itself." },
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

test "packs: many names of kept files, each looked for in the rows" {
    var h: TestHarness = undefined;
    try h.init();
    defer h.deinit();

    h.connect_sidecar();
    h.connect_http();
    var text: stdx.BoundedArrayType(u8, 4096) = .{};
    var query: stdx.BoundedArrayType(u8, 8192) = .{};
    text.push_slice("INSERT INTO login_codes (email, code, expires_at) VALUES ('a', '");
    query.push_slice("SELECT 1 AS one");
    for (1..31) |random| {
        const kind: pack_name.Kind = if (random % 2 == 0) .public else .private;
        const file = File.init(&h, kind, pack_store.claim_ms + minute_ms, random);
        file.claimed(&h);
        text.push_slice(file.name());
        var column_buffer: [128]u8 = undefined;
        query.push_slice(try std.fmt.bufPrint(&column_buffer, ", '{s}' AS c{d}", .{
            file.name(), random,
        }));
    }
    text.push_slice("', 1);");
    h.sidecar.write_sql = text.const_slice();
    h.sidecar.route_query_sql = query.const_slice();
    try (try post_two_trips(&h, "{}")).expect_ok();
    try std.testing.expectEqual(30, h.packs.rows_names.count());
    try std.testing.expect(row_saved(&h, "a"));
}

// =====================================================================
// An upload: the pass, the file, "done", and the save.
// =====================================================================

/// What the server says about an upload (`pack_pass.Answer`), as a page
/// reads it.
const Said = struct {
    put: []const u8 = "",
    pass: []const u8 = "",
    name: []const u8 = "",
    again_ms: u32 = 0,
    why: []const u8 = "",
    refused: []const u8 = "",
    words: []const u8 = "",
    after_s: u32 = 0,
};

const Page = struct {
    h: *TestHarness,
    arena: std.heap.ArenaAllocator,

    fn init(h: *TestHarness) Page {
        return .{ .h = h, .arena = std.heap.ArenaAllocator.init(std.testing.allocator) };
    }

    fn deinit(page: *Page) void {
        page.arena.deinit();
    }

    fn post(page: *Page, path: []const u8, body: []const u8) !Said {
        const h = page.h;
        h.prepare_next_request();
        h.io.inject_post(TestHarness.http_slot, path, body);
        // At most the deadline of a request, which is longer than the
        // harness waits.
        const response = h.wait_response() orelse h.wait_response() orelse
            return error.TestUnexpectedResult;
        try std.testing.expectEqual(200, response.status_code);
        const arena = page.arena.allocator();
        return std.json.parseFromSliceLeaky(Said, arena, try arena.dupe(u8, response.body), .{
            .ignore_unknown_fields = true,
        });
    }

    fn done(page: *Page, pass: []const u8) !Said {
        var body: [256]u8 = undefined;
        return page.post(pack_pass.path_done, try std.fmt.bufPrint(&body, "{{\"pass\":\"{s}\"}}", .{
            pass,
        }));
    }

    /// Until the store says something, as the engine is to ask.
    fn done_settled(page: *Page, pass: []const u8) !Said {
        for (0..100) |_| {
            const said = try page.done(pass);
            if (!std.mem.eql(u8, said.why, "cannot_tell")) return said;
        }
        return error.TestUnexpectedResult;
    }
};

const pass_ask = "{\"size\":9,\"type\":\"image/jpeg\",\"public\":false}";

/// The browser's upload: straight to the store, which the server learns
/// nothing of.
fn upload(h: *TestHarness, address: []const u8, bytes: []const u8) void {
    const object = pack_pass.put_address_read(address, key).?;
    var call: pack_store.Call = .{ .request = .{ .put = .{ .object = object, .bytes = bytes } } };
    h.packs_store.submit(&call);
    for (0..10 * std.time.ms_per_s) |_| {
        if (call.answer != null) return;
        h.tick_all();
    }
    unreachable; // The store is not slow here.
}

test "packs: a pass, the upload, done, and a save that names the file" {
    var h: TestHarness = undefined;
    try h.init();
    defer h.deinit();

    h.packs_store.faults_stop();
    h.connect_sidecar();
    h.connect_http();
    var page = Page.init(&h);
    defer page.deinit();

    const said = try page.post(pack_pass.path, pass_ask);
    const object = pack_pass.put_address_read(said.put, key).?;
    try std.testing.expectEqual(.private, object.kind);
    try std.testing.expectEqual(9, object.size);
    try std.testing.expectEqual(.jpg, object.extension);
    // Said too early: ask again, and be given no name.
    const early = try page.done(said.pass);
    try std.testing.expectEqualStrings("not_there", early.why);
    try std.testing.expectEqualStrings("", early.name);

    upload(&h, said.put, "the bytes");
    const done = try page.done(said.pass);
    try std.testing.expect(object.equal(&pack_name.read(done.name, key).?));
    // Asked again, the same.
    try std.testing.expectEqualStrings(done.name, (try page.done(said.pass)).name);

    var sql_buffer: [sql_size_max]u8 = undefined;
    h.sidecar.write_sql = row_with(&sql_buffer, "a", done.name);
    h.prepare_next_request();
    try (try post(&h)).expect_ok();
    var key_buffer: [pack_name.key_size_max]u8 = undefined;
    try std.testing.expect(h.storage.pack_claimed(object.key_write(&key_buffer)));
}

test "packs: a pass is its visitor's, and a new one is given a cookie with it" {
    var h: TestHarness = undefined;
    try h.init();
    defer h.deinit();

    h.packs_store.faults_stop();
    h.connect_http();
    h.io.cookie = .none;
    // No sidecar is needed, nor asked.
    h.io.inject_post(TestHarness.http_slot, pack_pass.path, pass_ask);
    const response = h.wait_response() orelse return error.TestUnexpectedResult;
    const cookie = (try response.cookie()) orelse return error.TestUnexpectedResult;
    var page = Page.init(&h);
    defer page.deinit();

    const arena = page.arena.allocator();
    const body = try arena.dupe(u8, response.body);
    const said = try std.json.parseFromSliceLeaky(Said, arena, body, .{
        .ignore_unknown_fields = true,
    });
    upload(&h, said.put, "the bytes");
    try std.testing.expectEqualStrings("pass_invalid", (try page.done(said.pass)).refused);
    h.io.cookie = .{ .signed = cookie };
    try std.testing.expect((try page.done(said.pass)).name.len > 0);
    try std.testing.expectEqual(0, h.sidecar.calls_processed);
}

test "packs: what an upload is refused for, in words" {
    var h: TestHarness = undefined;
    try h.init();
    defer h.deinit();

    h.packs_store.faults_stop();
    h.connect_http();
    var page = Page.init(&h);
    defer page.deinit();

    const cases = [_]struct { []const u8, []const u8, []const u8 }{
        .{ "{\"size\":16777217,\"type\":\"image/png\",\"public\":true}", "too_large", "16 MB" },
        .{ "{\"size\":1,\"type\":\"text/html\",\"public\":true}", "type_not_taken", "kind" },
        .{ "{}", "unreadable", "add it again" },
    };
    for (cases) |case| {
        const said = try page.post(pack_pass.path, case[0]);
        try std.testing.expectEqualStrings(case[1], said.refused);
        try std.testing.expect(std.mem.indexOf(u8, said.words, case[2]) != null);
        try std.testing.expectEqualStrings("", said.put);
    }
    // A pass from over an hour ago: no save could name its file.
    const old = File.init(&h, .public, pack_store.claim_ms + minute_ms, 7);
    var pass_buffer: [pack_pass.pass_size_max]u8 = undefined;
    const pass = pack_pass.pass_write(&pass_buffer, &old.object, 1, key);
    try std.testing.expectEqualStrings("too_late", (try page.done(pass)).refused);
    // The server's own address by another method is the project's to answer.
    try std.testing.expectError(error.SyntaxError, page.post("/kissly-pack/other", "{}"));

    // The limits of one visitor, whose next hour is another.
    const mark = marks.check("pack: an upload refused, over the limit");
    const ask = "{\"size\":16777216,\"type\":\"image/png\",\"public\":true}";
    for (0..16) |_| try std.testing.expect((try page.post(pack_pass.path, ask)).put.len > 0);
    const said = try page.post(pack_pass.path, ask);
    try std.testing.expectEqualStrings("visitor_limit", said.refused);
    try std.testing.expect(said.after_s > 0);
    try std.testing.expect(said.after_s <= std.time.s_per_hour);
    try mark.expect_hit();
}

test "packs: a file with another size than its name says is given no name" {
    var h: TestHarness = undefined;
    try h.init();
    defer h.deinit();

    h.connect_http();
    var page = Page.init(&h);
    defer page.deinit();

    const said = try page.post(pack_pass.path, pass_ask);
    var body_buffer: [256]u8 = undefined;
    const body = try std.fmt.bufPrint(&body_buffer, "{{\"pass\":\"{s}\"}}", .{said.pass});
    h.prepare_next_request();
    h.io.inject_post(TestHarness.http_slot, pack_pass.path_done, body);
    h.run_until(connection_waits);
    // The store's answer, played by the test.
    h.packs_store.server_died();
    for (&h.packs.places) |*place| {
        if (place.visitor != 0) place.call.answered(.{ .there = 8 });
    }
    const mark = marks.check("bytes in the store, and was to have");
    const response = h.wait_response() orelse return error.TestUnexpectedResult;
    try mark.expect_hit();
    try std.testing.expect(std.mem.indexOf(u8, response.body, "size_differs") != null);
}

fn connection_waits(h: *TestHarness) bool {
    return h.packs.connections_waiting() == 1;
}

test "packs: the server waits for no store, and a visitor for no longer than for a page" {
    var h: TestHarness = undefined;
    try h.init();
    defer h.deinit();

    h.connect_sidecar();
    h.connect_http();
    h.connect_http_b();
    var page = Page.init(&h);
    defer page.deinit();

    const said = try page.post(pack_pass.path, pass_ask);
    // A store that answers nothing: the calls of before are nobody's.
    var body_buffer: [256]u8 = undefined;
    const body = try std.fmt.bufPrint(&body_buffer, "{{\"pass\":\"{s}\"}}", .{said.pass});
    h.prepare_next_request();
    h.io.inject_post(TestHarness.http_slot, pack_pass.path_done, body);
    h.run_until(connection_waits);
    h.packs_store.server_died();
    const begun = h.server.tick_count;

    // Somebody else is served meanwhile.
    h.inject_post_b();
    h.run_until(client_b_answered);
    try std.testing.expectEqual(1, h.packs.connections_waiting());

    for (0..constants.request_deadline_ticks + 10) |_| {
        if (h.packs.connections_waiting() == 0) break;
        h.tick_all();
    }
    const waited = h.server.tick_count - begun;
    try std.testing.expect(waited >= constants.request_deadline_ticks - 2);
    try std.testing.expect(waited <= constants.request_deadline_ticks + 2);
    const response = h.wait_response() orelse return error.TestUnexpectedResult;
    try std.testing.expect(std.mem.indexOf(u8, response.body, "cannot_tell") != null);

    // The place is held for as long as the store has the call: three
    // more, and the visitor has its share.
    try std.testing.expect(h.packs.places[h.packs.places.len - 1].visitor != 0);
    for (h.packs.places[0..3]) |*place| place.* = .{ .visitor = 1 };
    try std.testing.expectEqualStrings("busy", (try page.done(said.pass)).why);
    h.packs.places = @splat(.{});
}

fn client_b_answered(h: *TestHarness) bool {
    return h.io.read_response(TestHarness.http_slot_b) != null;
}

test "packs: whatever the store does, a name is only ever given to a file that is there" {
    // The faulty store: slow, unsure, and late.
    var h: TestHarness = undefined;
    try h.init();
    defer h.deinit();

    h.connect_http();
    var page = Page.init(&h);
    defer page.deinit();

    var named: u32 = 0;
    for (0..20) |_| {
        const said = try page.post(pack_pass.path, pass_ask);
        const object = pack_pass.put_address_read(said.put, key).?;
        var call: pack_store.Call = .{
            .request = .{ .put = .{ .object = object, .bytes = "the bytes" } },
        };
        h.packs_store.submit(&call);
        for (0..5) |_| {
            const done = try page.done_settled(said.pass);
            if (done.name.len == 0) continue;
            try std.testing.expect(h.packs_store.has(&object));
            named += 1;
            break;
        }
        h.packs_store.server_died();
    }
    try std.testing.expect(named > 0);
}

// =====================================================================
// What nobody saved ends (`framework/server_packs_expiry.zig`).
// =====================================================================

/// Until every hour that is due has been gone through once more.
fn expiry_run(h: *TestHarness) !void {
    const expiry = &h.packs.expiry;
    expiry.rest_tick = null;
    for (0..1000 * std.time.ms_per_s) |_| {
        h.tick_all();
        if (expiry.rest_tick != null) return;
    }
    return error.TestUnexpectedResult;
}

fn hours_pass(h: *TestHarness, hours: i64) void {
    h.time_sim.advance(hours * std.time.s_per_hour);
    h.tick_all();
}

fn hours_left(h: *TestHarness) bool {
    return h.storage.pack_hour_next(null, std.math.maxInt(i64), 1 << 40) != null;
}

/// An upload that its store ends only `late_ms` from now, for a browser
/// that is gone.
fn upload_late(h: *TestHarness, object: *const Object, late_ms: i64) void {
    var call: pack_store.Call = .{
        .request = .{ .put = .{ .object = object.*, .bytes = "the bytes" } },
    };
    h.packs_store.submit(&call);
    for (&h.packs_store.operations) |*operation| {
        if (operation.call == &call) operation.effect_ms = h.packs_store.now_ms + late_ms;
    }
    h.packs_store.server_died();
}

/// A file as another program, or a server of another database, left it.
fn stored(h: *TestHarness, object: *const Object) void {
    var address: [pack_store.link_size_max]u8 = undefined;
    upload(h, pack_pass.put_address_write(&address, object, key), "the bytes");
}

test "packs: a file that nobody saved ends, and every other stays" {
    var h: TestHarness = undefined;
    try h.init();
    defer h.deinit();

    h.packs_store.faults_stop();
    h.connect_sidecar();
    h.connect_http();
    var page = Page.init(&h);
    defer page.deinit();

    // The first is saved. The last comes late: its upload began in time.
    var objects: [4]Object = undefined;
    for (&objects, 0..) |*object, index| {
        const said = try page.post(pack_pass.path, if (index == 1)
            "{\"size\":9,\"type\":\"image/png\",\"public\":true}"
        else
            pass_ask);
        object.* = pack_pass.put_address_read(said.put, key).?;
        if (index == 3) {
            upload_late(&h, object, 5 * std.time.ms_per_hour);
            continue;
        }
        upload(&h, said.put, "the bytes");
        const done = try page.done(said.pass);
        if (index > 0) continue;
        var sql_buffer: [sql_size_max]u8 = undefined;
        h.sidecar.write_sql = row_with(&sql_buffer, "a", done.name);
        h.prepare_next_request();
        try (try post(&h)).expect_ok();
    }
    // Of a site that has the same bucket, and the same key: a copy.
    var foreign = objects[1];
    foreign.random ^= 1 << 100;
    stored(&h, &foreign);

    const late = &objects[3];
    const kept = [_]*const Object{ &objects[0], &foreign };
    const ended = [_]*const Object{ &objects[1], &objects[2] };
    // Not a moment too soon: an hour more than any save may take.
    hours_pass(&h, 2);
    try expiry_run(&h);
    for (kept ++ ended) |object| try std.testing.expect(h.packs_store.has(object));

    const mark = marks.check("nobody saved");
    hours_pass(&h, 1);
    try expiry_run(&h);
    try mark.expect_hit();
    for (kept) |object| try std.testing.expect(h.packs_store.has(object));
    for (ended) |object| try std.testing.expect(!h.packs_store.has(object));

    hours_pass(&h, 3);
    try expiry_run(&h);
    try std.testing.expect(h.packs_store.has(late));
    try std.testing.expect(hours_left(&h));
    hours_pass(&h, 24);
    try expiry_run(&h);
    try std.testing.expect(!h.packs_store.has(late));
    for (kept) |object| try std.testing.expect(h.packs_store.has(object));
    try std.testing.expect(!hours_left(&h));

    // The next upload is of an hour of its own.
    _ = try page.post(pack_pass.path, pass_ask);
    try std.testing.expect(hours_left(&h));
}

test "packs: a clock set back while an hour is gone through ends no file that can be saved" {
    var h: TestHarness = undefined;
    try h.init();
    defer h.deinit();

    h.packs_store.faults_stop();
    h.connect_sidecar();
    h.connect_http();
    var page = Page.init(&h);
    defer page.deinit();

    const said = try page.post(pack_pass.path, pass_ask);
    const object = pack_pass.put_address_read(said.put, key).?;
    upload(&h, said.put, "the bytes");
    // The hour is taken by a clock three hours ahead, and its list asked for.
    const expiry = &h.packs.expiry;
    expiry.rest_tick = null;
    h.time_sim.advance(3 * std.time.s_per_hour);
    for (0..1000) |_| {
        h.tick_all();
        if (expiry.asked and expiry.kind == .private) break;
    }
    try std.testing.expect(expiry.asked and expiry.kind == .private);
    const mark = marks.check("could not all be deleted");
    h.time_sim.advance(-3 * std.time.s_per_hour);
    // The answer, by hand: the simulated store waits for its own clock.
    h.packs_store.server_died();
    expiry.objects[0] = object;
    expiry.call.answer = .{ .listed = .{ .count = 1, .more = false } };
    h.tick_all();
    try std.testing.expect(!expiry.looking);
    try mark.expect_hit();
    try std.testing.expect(h.packs_store.has(&object));
    // Not forgotten either.
    hours_pass(&h, 3);
    try expiry_run(&h);
    try std.testing.expect(!h.packs_store.has(&object));
}

test "packs: whatever the store does, exactly what was saved is there in the end" {
    for (0..8) |seed| {
        var h: TestHarness = undefined;
        try h.init_with(std.testing.allocator, .{
            .wal = false,
            .wal_path = "",
            .seed = seed,
        });
        defer h.deinit();

        h.connect_sidecar();
        h.connect_http();
        var page = Page.init(&h);
        defer page.deinit();

        var objects: [28]Object = undefined;
        for (&objects, 0..) |*object, index| {
            const said = try page.post(pack_pass.path, pass_ask);
            object.* = pack_pass.put_address_read(said.put, key).?;
            var call: pack_store.Call = .{
                .request = .{ .put = .{ .object = object.*, .bytes = "the bytes" } },
            };
            h.packs_store.submit(&call);
            h.tick_all();
            h.packs_store.server_died();
            // Some hours have many files, and some a few.
            if (index % 12 == 11) hours_pass(&h, 1);
        }
        // Those that are there now are saved, one of two.
        for (&objects, 0..) |*object, index| {
            if (index % 2 == 0 or !h.packs_store.has(object)) continue;
            var key_buffer: [pack_name.key_size_max]u8 = undefined;
            h.storage.begin();
            assert(h.storage.pack_claim(object.key_write(&key_buffer)));
            h.storage.commit();
        }
        for (0..200) |_| {
            if (!hours_left(&h)) break;
            hours_pass(&h, 1);
            try expiry_run(&h);
            if (seed % 2 == 0) {
                // A server that dies loses where it was, and nothing else.
                h.packs.expiry = .{};
                h.packs_store.server_died();
            }
        } else return error.TestUnexpectedResult;
        var saved: u32 = 0;
        for (&objects) |*object| {
            var key_buffer: [pack_name.key_size_max]u8 = undefined;
            const claimed = h.storage.pack_claimed(object.key_write(&key_buffer));
            try std.testing.expectEqual(claimed, h.packs_store.has(object));
            saved += @intFromBool(claimed);
        }
        try std.testing.expect(saved > 0);
        try std.testing.expect(saved < objects.len);
    }
}

// =====================================================================
// The folder of a development server, which takes the files in itself.
// =====================================================================

/// A harness whose store is a folder, as `dev`'s is.
const FolderHarness = struct {
    h: TestHarness,
    directory: std.testing.TmpDir,
    folder: Folder,
    uploads: Uploads,

    fn init(f: *FolderHarness) !void {
        try f.h.init();
        f.directory = std.testing.tmpDir(.{ .iterate = true });
        f.folder = try Folder.init(f.directory.dir, now_ms(&f.h), key.*);
        f.uploads = .{ .folder = &f.folder, .key = key.* };
        f.h.packs.store = .{ .folder = &f.folder };
        f.h.server.bounds.uploads = &f.uploads;
        f.h.io.recv_fault_probability = stdx.PRNG.Ratio.zero();
    }

    fn deinit(f: *FolderHarness) void {
        f.h.deinit();
        f.directory.cleanup();
    }

    /// No more than what was saved: no half of a file, no open one.
    fn expect_files(f: *FolderHarness, count_expected: u32) !void {
        try std.testing.expectEqual(0, f.uploads.open());
        var count: u32 = 0;
        var entries = f.directory.dir.iterate();
        while (try entries.next()) |_| count += 1;
        try std.testing.expectEqual(count_expected, count);
    }
};

const slot_upload = TestHarness.http_slot_b;

const PutForm = struct {
    content_type: []const u8 = "image/jpeg",
    encoding: []const u8 = "identity",
    once: []const u8 = "if-none-match: *\r\n",
    size: ?usize = null,
    /// What is sent of the bytes.
    sent: ?usize = null,
};

/// As a browser sends a file to the address it was given.
fn put(f: *FolderHarness, address: []const u8, bytes: []const u8, form: PutForm) void {
    const h = &f.h;
    h.io.connect_client(slot_upload, h.server.listen_fd);
    var head_buffer: [2048]u8 = undefined;
    const head = std.fmt.bufPrint(&head_buffer, "PUT {s} HTTP/1.1\r\nHost: localhost\r\n" ++
        "Content-Type: {s}\r\nContent-Encoding: {s}\r\n{s}Content-Length: {d}\r\n\r\n", .{
        address, form.content_type, form.encoding, form.once, form.size orelse bytes.len,
    }) catch unreachable;
    h.io.inject_bytes(slot_upload, head);
    h.io.inject_bytes(slot_upload, bytes[0 .. form.sent orelse bytes.len]);
}

/// The connection's end, and what it was sent.
fn put_ended(f: *FolderHarness) ![]const u8 {
    const client = &f.h.io.clients[slot_upload];
    for (0..constants.request_arrival_max_ticks + 200) |_| {
        if (client.server_closed) return client.recv_buf[0..client.recv_len];
        f.h.tick_all();
    }
    return error.TestUnexpectedResult;
}

test "packs: an hour with more files than one list holds is gone through whole" {
    var f: FolderHarness = undefined;
    try f.init();
    defer f.deinit();

    const h = &f.h;
    h.tick_all();
    for (0..2 * pack_store.list_max + 1) |index| {
        const object = @TypeOf(h.server).PackExpiry.object_make(
            &h.server,
            if (index % 100 == 99) .private else .public,
            9,
            .pdf,
        );
        var call: pack_store.Call = .{
            .request = .{ .put = .{ .object = object, .bytes = "the bytes" } },
        };
        f.folder.submit(&call);
        h.tick_all();
        try std.testing.expect(call.answer.? == .saved);
        // The last of the first list, and one of the last.
        if (index != 99 and index != 200) continue;
        var key_buffer: [pack_name.key_size_max]u8 = undefined;
        h.storage.begin();
        assert(h.storage.pack_claim(object.key_write(&key_buffer)));
        h.storage.commit();
    }
    try f.expect_files(2 * pack_store.list_max + 1);
    hours_pass(h, 3);
    try expiry_run(h);
    try f.expect_files(2);
}

test "packs: a folder takes the file in itself, in whatever parts it comes" {
    var f: FolderHarness = undefined;
    try f.init();
    defer f.deinit();

    f.h.connect_http();
    var page = Page.init(&f.h);
    defer page.deinit();

    // Smaller than a read, with its headers in the same one; larger than
    // many; and none.
    var bytes: [100_000]u8 = undefined;
    f.h.io.prng.fill(&bytes);
    for ([_]u32{ 9, bytes.len, 0, 8192 }, 1..) |size, files| {
        var ask_buffer: [128]u8 = undefined;
        const ask = try std.fmt.bufPrint(&ask_buffer, "{{\"size\":{d}," ++
            "\"type\":\"image/jpeg\",\"public\":true}}", .{size});
        const said = try page.post(pack_pass.path, ask);
        try std.testing.expectEqualStrings("not_there", (try page.done(said.pass)).why);
        put(&f, said.put, bytes[0..size], .{});
        const told = try put_ended(&f);
        try std.testing.expect(std.mem.startsWith(u8, told, "HTTP/1.1 200 OK\r\n"));

        const done = try page.done(said.pass);
        const object = pack_name.read(done.name, key).?;
        try std.testing.expectEqual(size, object.size);
        var into: [bytes.len]u8 = undefined;
        var call: pack_store.Call = .{ .request = .{ .get = .{
            .object = object,
            .into = &into,
        } } };
        f.folder.submit(&call);
        f.h.tick_all();
        try std.testing.expectEqual(size, call.answer.?.there);
        try std.testing.expectEqualSlices(u8, bytes[0..size], into[0..size]);

        // Sent again, it changes nothing.
        put(&f, said.put, bytes[bytes.len - size ..], .{});
        _ = try put_ended(&f);
        try f.expect_files(@intCast(files));
    }
}

test "packs: a folder takes what a provider takes, and leaves nothing of the rest" {
    var f: FolderHarness = undefined;
    try f.init();
    defer f.deinit();

    f.h.connect_http();
    var page = Page.init(&f.h);
    defer page.deinit();

    const said = try page.post(pack_pass.path, pass_ask);
    const refused = [_]PutForm{
        .{ .content_type = "image/png" },
        .{ .encoding = "gzip" },
        .{ .once = "" },
        .{ .once = "if-none-match: x\r\n" },
        .{ .size = 8 },
        .{ .size = 10 },
    };
    for (refused) |form| {
        const mark = marks.check("upload refused: {s} fd={d}");
        put(&f, said.put, "the bytes", form);
        try std.testing.expectEqualStrings("", try put_ended(&f));
        try mark.expect_hit();
    }
    // Another file's address, and one after its pass.
    var other_buffer: [256]u8 = undefined;
    const other = try std.fmt.bufPrint(&other_buffer, "{s}", .{said.put});
    other[other.len - 1] ^= 1;
    put(&f, other, "the bytes", .{});
    try std.testing.expectEqualStrings("", try put_ended(&f));
    try std.testing.expectEqualStrings("not_there", (try page.done(said.pass)).why);
    try f.expect_files(0);

    // Cut in the middle, by the browser and by its silence.
    for ([_]bool{ true, false }) |leaves| {
        const mark = marks.check("upload: dropped with {d} bytes to come: {s} fd={d}");
        put(&f, said.put, "the bytes", .{ .sent = 4 });
        for (0..200) |_| f.h.tick_all();
        try std.testing.expectEqual(1, f.uploads.open());
        if (leaves) f.h.io.disconnect_client(slot_upload);
        _ = if (leaves) {
            for (0..200) |_| f.h.tick_all();
        } else try put_ended(&f);
        try mark.expect_hit();
        try f.expect_files(0);
    }
    {
        // Never silent, and begun ten minutes ago.
        const mark = marks.check("upload: dropped with {d} bytes to come: {s} fd={d}");
        put(&f, said.put, "the bytes", .{ .sent = 4 });
        for (0..200) |_| f.h.tick_all();
        const ten_minutes_ticks = 10 * std.time.ms_per_min / constants.tick_ms;
        for (&f.uploads.places) |*place| {
            if (place.*) |*under_way| under_way.begun_tick -%= ten_minutes_ticks;
        }
        for (0..200) |_| f.h.tick_all();
        try mark.expect_hit();
        try f.expect_files(0);
    }
    // And whole, it is taken all the same.
    put(&f, said.put, "the bytes", .{});
    _ = try put_ended(&f);
    try std.testing.expect((try page.done(said.pass)).name.len > 0);
    try f.expect_files(1);

    const late = try page.post(pack_pass.path, pass_ask);
    f.h.time_sim.advance(@divExact(pack_store.pass_ms, std.time.ms_per_s) + 1);
    put(&f, late.put, "the bytes", .{});
    try std.testing.expectEqualStrings("", try put_ended(&f));
    try f.expect_files(1);
}

test "packs: a folder takes so many files at once, and no more" {
    var f: FolderHarness = undefined;
    try f.init();
    defer f.deinit();

    f.h.connect_http();
    var page = Page.init(&f.h);
    defer page.deinit();

    const said = try page.post(pack_pass.path, pass_ask);
    const object = pack_pass.put_address_read(said.put, key).?;
    for (&f.uploads.places) |*place| place.* = .{
        .file = (try f.folder.upload_begin(&object)).?,
        .begun_tick = 0,
    };
    put(&f, said.put, "the bytes", .{});
    try std.testing.expectEqualStrings("", try put_ended(&f));
    for (&f.uploads.places) |*place| {
        f.folder.upload_drop(&place.*.?.file);
        place.* = null;
    }
    try f.expect_files(0);
}

/// A list of one item, a file (`protocol.ItemKind.pack`).
fn pack_list(buffer: *[512]u8, name: []const u8, download: []const u8) []const u8 {
    var stream = std.io.fixedBufferStream(buffer);
    const writer = stream.writer();
    writer.writeByte(1) catch unreachable;
    writer.writeByte(@intFromEnum(protocol.ItemKind.pack)) catch unreachable;
    writer.writeInt(u32, @intCast(name.len + 1 + download.len), .big) catch unreachable;
    writer.print("{s}\n{s}", .{ name, download }) catch unreachable;
    return stream.getWritten();
}

/// Sent on to `file`'s address, by an answer that is kept as `kept` says.
fn expect_sent_on(
    h: *TestHarness,
    file: *const File,
    download: []const u8,
    kept: []const u8,
) !void {
    const response = h.wait_response() orelse return error.TestUnexpectedResult;
    try std.testing.expectEqual(302, response.status_code);
    try std.testing.expectEqualStrings("", response.body);
    const client = &h.io.clients[TestHarness.http_slot];
    const headers = client.recv_buf[0..client.recv_len];
    var address_buffer: [pack_store.link_size_max]u8 = undefined;
    const address = h.packs.store.link(&file.object, download, &address_buffer);
    var line_buffer: [pack_store.link_size_max + 64]u8 = undefined;
    for ([_][]const u8{ "Location", "Cache-Control" }, [_][]const u8{ address, kept }) |n, v| {
        const line = try std.fmt.bufPrint(&line_buffer, "\r\n{s}: {s}\r\n", .{ n, v });
        try std.testing.expect(std.mem.indexOf(u8, headers, line) != null);
    }
}

test "packs: a render that answers with a file sends the browser to it" {
    var h: TestHarness = undefined;
    try h.init();
    defer h.deinit();

    h.connect_sidecar();
    h.connect_http();
    var list_buffer: [512]u8 = undefined;
    // An old one too: what a name opens has nothing to do with its age.
    for ([_]i64{ minute_ms, 90 * 24 * 60 * minute_ms }) |age_ms| {
        for ([_]pack_name.Kind{ .public, .private }) |kind| {
            for ([_][]const u8{ "", "paye d'août.pdf" }) |download| {
                const file = File.init(&h, kind, age_ms, 7);
                h.sidecar.items = pack_list(&list_buffer, file.name(), download);
                h.io.inject_get(TestHarness.http_slot, login_path);
                try expect_sent_on(&h, &file, download, "no-store");
                h.prepare_next_request();
            }
        }
    }
    // A write may answer so: its writes are made.
    const file = File.init(&h, .private, minute_ms, 9);
    h.sidecar.items = pack_list(&list_buffer, file.name(), "");
    var sql_buffer: [sql_size_max]u8 = undefined;
    h.sidecar.write_sql = row_with(&sql_buffer, "written", "");
    h.inject_post();
    try expect_sent_on(&h, &file, "", "no-store");
    try std.testing.expect(row_saved(&h, "written"));
}

test "packs: a file that cannot be shown fails its answer whole, and says why" {
    var h: TestHarness = undefined;
    try h.init();
    defer h.deinit();

    try h.failures_record(8, false);
    h.connect_sidecar();
    h.connect_http();
    var file = File.init(&h, .private, minute_ms, 7);
    var list_buffer: [512]u8 = undefined;
    var sql_buffer: [sql_size_max]u8 = undefined;
    h.sidecar.write_sql = row_with(&sql_buffer, "written", "");

    // The page's script asked.
    h.sidecar.items = pack_list(&list_buffer, file.name(), "");
    var body_buffer: [128]u8 = undefined;
    const body = h.post_body(&body_buffer);
    h.io.inject_post_with_headers(TestHarness.http_slot, "/products", body, engine_headers);
    const notice = h.wait_response() orelse return error.TestUnexpectedResult;
    try notice.expect_failure_notice(.failed);
    try expect_not_shown(&h, "the page's script asked");

    // No file's name: its mac changed, its public name's letter, any text.
    file.name_buffer[pack_name.prefix.len] = 'p';
    for ([_][]const u8{ file.name(), "", "a payslip" }) |name| {
        h.sidecar.items = pack_list(&list_buffer, name, "");
        h.inject_post();
        const response = h.wait_response() orelse return error.TestUnexpectedResult;
        try response.expect_failure(.failed);
        try expect_not_shown(&h, "the name is no file's of this server");
    }
    try std.testing.expect(!row_saved(&h, "written"));
}

fn expect_not_shown(h: *TestHarness, why: []const u8) !void {
    const record = h.failure_newest().?;
    try std.testing.expectEqual(
        @intFromEnum(failure_record.Cause.pack_not_shown),
        record.cause,
    );
    try std.testing.expect(std.mem.indexOf(u8, record.text(), "[render] .") != null);
    try std.testing.expect(std.mem.indexOf(u8, record.text(), why) != null);
    h.prepare_next_request();
}

test "packs: an answer with a file that breaks the protocol is refused" {
    // Null: a name that is a file's.
    const Case = struct { ?[]const u8, []const u8, []const u8 };
    for ([_]Case{
        .{ null, "a/b.pdf", "is saved under what is no file's name" },
        .{ null, "a\nb.pdf", "is saved under what is no file's name" },
        .{ null, "a" ** 101, "is saved under what is no file's name" },
        .{ "a\rb", "", "holds a byte that no name does" },
        .{ "a" ** 107, "", "is longer than a name is" },
        .{ null, "", "a file is the whole answer" },
        .{ "a", "", "has no line feed after its name" },
    }, 0..) |case, index| {
        // One a case: a process that breaks the protocol is not kept.
        var h: TestHarness = undefined;
        try h.init();
        defer h.deinit();

        try h.failures_record(8, false);
        h.connect_sidecar();
        h.connect_http();
        const file = File.init(&h, .private, minute_ms, 7);
        var list_buffer: [512]u8 = undefined;
        var list = pack_list(&list_buffer, case[0] orelse file.name(), case[1]);
        if (index == 5) {
            const empty_html = [_]u8{ @intFromEnum(protocol.ItemKind.html), 0, 0, 0, 0 };
            stdx.copy_disjoint(.exact, u8, list_buffer[list.len..][0..empty_html.len], &empty_html);
            list_buffer[0] = 2;
            list = list_buffer[0 .. list.len + empty_html.len];
        }
        if (index == 6) {
            list_buffer[5] = 1;
            list = list[0 .. list.len - 1];
        }
        h.sidecar.items = list;
        const mark = marks.check("handle RESULT refused: ");
        h.io.inject_get(TestHarness.http_slot, login_path);
        const response = h.wait_response() orelse return error.TestUnexpectedResult;
        const said = std.mem.indexOf(u8, mark.message(), case[2]) != null;
        try mark.expect_hit();
        try std.testing.expect(said);
        try response.expect_failure(.failed);
        try std.testing.expectEqual(
            @intFromEnum(failure_record.Cause.answer_violation),
            h.failure_newest().?.cause,
        );
    }
}

test "packs: a public file's name leads to it, and a private one's nowhere" {
    var h: TestHarness = undefined;
    try h.init();
    defer h.deinit();

    // No sidecar: no handler is asked.
    h.connect_http();
    const public = File.init(&h, .public, 90 * 24 * 60 * minute_ms, 7);
    // On one connection, which is kept.
    for (0..3) |_| {
        h.io.inject_get(TestHarness.http_slot, public.name());
        try expect_sent_on(&h, &public, "", "public, max-age=86400");
        try std.testing.expect(!h.io.clients[TestHarness.http_slot].server_closed);
        h.io.clear_response(TestHarness.http_slot);
    }
    const private = File.init(&h, .private, minute_ms, 7);
    const mark = marks.check("unmapped request");
    h.io.inject_get(TestHarness.http_slot, private.name());
    for (0..TestHarness.max_wait_ticks) |_| {
        h.tick_all();
        if (h.io.read_close_response(TestHarness.http_slot)) |response| {
            try mark.expect_hit();
            try std.testing.expectEqual(200, response.status_code);
            break;
        }
    } else return error.TestUnexpectedResult;
}

/// The one row a worker is answered with, by its columns' places.
fn worker_row(h: *TestHarness, query_id: u16, ask: *const sidecar_harness.WorkerAsk) ![3]Value {
    const answer = sidecar_harness.worker_ask(h, query_id, ask).?;
    if (answer != .rows) {
        std.debug.print("refused: {s}\n", .{answer.failed.text});
        return error.TestUnexpectedResult;
    }
    const header = protocol.read_row_set_header(answer.rows, 0).?;
    try std.testing.expectEqual(3, header.count);
    const count = protocol.read_row_count(answer.rows, header.pos).?;
    try std.testing.expectEqual(1, count.count);
    var values: [3]Value = undefined;
    var pos = count.pos;
    for (&values) |*value| {
        const read = protocol.read_value(answer.rows, pos).?;
        value.* = read.value;
        pos = read.pos;
    }
    try std.testing.expectEqual(answer.rows.len, pos);
    return values;
}

const here = "http://127.0.0.1:0";

test "packs: a worker fetches a file, sends one, and its action saves the name" {
    var h: TestHarness = undefined;
    try h.init_options(.{ .wal = true });
    defer h.deinit();

    h.packs_store.faults_stop();
    h.connect_sidecar();
    h.connect_http();
    var page = Page.init(&h);
    defer page.deinit();

    const photo = "the photo";
    var name_buffer: [pack_name.name_size_max]u8 = undefined;
    const name = name: {
        const said = try page.post(pack_pass.path, pass_ask);
        var pass_buffer: [pack_pass.pass_size_max]u8 = undefined;
        const pass = try std.fmt.bufPrint(&pass_buffer, "{s}", .{said.pass});
        upload(&h, said.put, photo);
        const done = try page.done_settled(pass);
        break :name try std.fmt.bufPrint(&name_buffer, "{s}", .{done.name});
    };

    h.prepare_next_request();
    _ = try h.dispatch_worker();
    const from = try worker_row(&h, 0, &.{ .mode = .unpack, .params = &.{.{ .text = name }} });
    try std.testing.expect(std.mem.startsWith(u8, from[0].text, here));
    const linked = h.packs_store.link_follow(from[0].text[here.len..]).?;
    try std.testing.expectEqualStrings(photo, linked);
    try std.testing.expectEqualStrings("image/jpeg", from[1].text);
    try std.testing.expectEqual(@as(i64, photo.len), from[2].integer);

    const small = "small";
    const to = try worker_row(&h, 1, &.{ .mode = .pack, .params = &.{
        .{ .integer = small.len },
        .{ .text = "image/webp" },
        .{ .integer = 1 },
    } });
    try std.testing.expectEqualStrings("image/webp", to[1].text);
    var made_buffer: [pack_name.name_size_max]u8 = undefined;
    const made = try std.fmt.bufPrint(&made_buffer, "{s}", .{to[2].text});
    const object = pack_name.read(made, key).?;
    try std.testing.expectEqual(.public, object.kind);
    try std.testing.expectEqual(small.len, object.size);
    upload(&h, to[0].text[here.len..], small);
    try std.testing.expect(h.packs_store.has(&object));

    var row_buffer: [sql_size_max]u8 = undefined;
    h.sidecar.write_sql = row_with(&row_buffer, "worker", made);
    h.worker_answer(.{ .named = .{
        .operation = .complete_order,
        .id = 1,
        .data = "{}",
    } });
    h.run_until(TestHarness.worker_lifecycle_settled);
    try std.testing.expect(row_saved(&h, "worker"));
}

test "packs: what a worker asks of files and is not given, and its run goes on" {
    var h: TestHarness = undefined;
    try h.init_options(.{ .wal = true });
    defer h.deinit();

    h.packs_store.faults_stop();
    h.connect_sidecar();
    h.connect_http();
    _ = try h.dispatch_worker();

    const size: Value = .{ .integer = 9 };
    const jpeg: Value = .{ .text = "image/jpeg" };
    const public: Value = .{ .integer = 1 };
    const cases = [_]struct { ask: sidecar_harness.WorkerAsk, why: []const u8 }{
        .{ .ask = .{ .mode = .unpack }, .why = "as its SDK asks" },
        .{ .ask = .{ .mode = .unpack, .params = &.{size} }, .why = "as its SDK asks" },
        .{ .ask = .{ .mode = .unpack, .params = &.{ jpeg, jpeg } }, .why = "as its SDK asks" },
        .{
            .ask = .{ .mode = .unpack, .sql = "SELECT 1", .params = &.{jpeg} },
            .why = "as its SDK asks",
        },
        .{ .ask = .{ .mode = .unpack, .params = &.{jpeg} }, .why = "no file's of this server" },
        .{ .ask = .{ .mode = .pack, .params = &.{ jpeg, jpeg, public } }, .why = "as its SDK" },
        .{ .ask = .{ .mode = .pack, .params = &.{ size, jpeg } }, .why = "as its SDK asks" },
        .{
            .ask = .{ .mode = .pack, .params = &.{ .{ .integer = -1 }, jpeg, public } },
            .why = "the most is 16777216",
        },
        .{
            .ask = .{ .mode = .pack, .params = &.{
                .{ .integer = pack_store.size_max + 1 }, jpeg, public,
            } },
            .why = "the most is 16777216",
        },
        .{
            .ask = .{ .mode = .pack, .params = &.{ size, .{ .text = "text/html" }, public } },
            .why = ".webp",
        },
    };
    for (&cases, 0..) |*case, query_id| {
        const answer = sidecar_harness.worker_ask(&h, @intCast(query_id), &case.ask).?;
        try std.testing.expect(answer == .failed);
        errdefer std.debug.print("{s}\n", .{answer.failed.text});
        try std.testing.expect(std.mem.indexOf(u8, answer.failed.text, case.why) != null);
    }
    try std.testing.expect(sidecar_harness.worker_query(&h, cases.len, "SELECT 1"));
    h.worker_answer(.none);
    h.run_until(TestHarness.worker_lifecycle_settled);
}
