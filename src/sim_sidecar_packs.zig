//! Sidecar simulation tests: packed files (`dte/server_packs.zig`,
//! `docs/plans/pack.md`). What is a file's name, and which files a save may
//! name: how old, claimed or not, and read from where.
//!
//! The simulated handler writes names as text, as any handler does.

const std = @import("std");
const assert = std.debug.assert;
const stdx = @import("stdx");
const auth = @import("dte/auth.zig");
const failure_record = @import("dte/failure_record.zig");
const marks = @import("dte/marks.zig");
const constants = @import("dte/constants.zig");
const pack_fields = @import("dte/pack_fields.zig");
const pack_name = @import("dte/pack_name.zig");
const pack_pass = @import("dte/pack_pass.zig");
const pack_store = @import("dte/pack_store.zig");
const protocol = @import("dte/protocol.zig");
const saves = @import("dte/saves.zig");
const Folder = @import("dte/pack_folder.zig").Folder;
const Uploads = @import("dte/connection_upload.zig").Uploads;
const storage_packs = @import("dte/storage_packs.zig");
const storage_file = @import("dte/storage.zig");
const c = @import("dte/sqlite.zig").c;
const server_packs = @import("dte/server_packs.zig");
const server_packs_erase = @import("dte/server_packs_erase.zig");
const sidecar_harness = @import("sim_sidecar_harness.zig");
const sim_io = @import("sim_io.zig");
const pack_admission = @import("dte/pack_admission.zig");
const ops = @import("project_names.zig").ops;
const Object = pack_name.Object;
const Value = protocol.Value;
const TestHarness = sidecar_harness.TestHarness;
const native_script = sidecar_harness.native_script;
const two_trips_path = sidecar_harness.two_trips_path;

const key: *const auth.Key = &auth.Key.init(&sim_io.test_pack_key);
const minute_ms = std.time.ms_per_min;

const login_path = "/login";

const engine_headers = "Engine-Request: 00112233445566778899aabbccddeeff 3\r\n" ++
    sidecar_harness.engine_build_header;

/// A file whose upload was allowed `age_ms` ago, and its name.
const File = struct {
    object: Object,
    name_buffer: [pack_name.name_size_max]u8,
    name_size: u8,
    key_buffer: [pack_name.key_size_max]u8,
    key_size: u8,

    fn init(h: *TestHarness, kind: pack_name.Kind, age_ms: i64, random: u128) File {
        return init_size(h, kind, age_ms, random, 48_213);
    }

    /// New, and of the bytes that `stored` puts in the store.
    fn init_stored(h: *TestHarness, kind: pack_name.Kind, random: u128) File {
        const file = init_size(h, kind, 0, random, "the bytes".len);
        stored(h, &file.object);
        return file;
    }

    fn init_size(
        h: *TestHarness,
        kind: pack_name.Kind,
        age_ms: i64,
        random: u128,
        size: u32,
    ) File {
        return of(.{
            .kind = kind,
            .time_ms = now_ms(h) - age_ms,
            .random = random,
            .size = size,
            .extension = .jpg,
        });
    }

    fn of(object: Object) File {
        var file: File = undefined;
        file.object = object;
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
        .pack_deleted, .pack_not_deleted => "",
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
    h.sidecar.cron_operation = ops.purge_login_codes;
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
        .operation = sidecar_harness.worker_named,
        .id = 1,
        .data = "{}",
    } });
    h.run_until(TestHarness.worker_lifecycle_settled);
    // The action that the worker named ran, not the one for its failure.
    try std.testing.expectEqual(
        sidecar_harness.worker_named,
        h.sidecar.submitted_handle_last.?.operation,
    );
    try std.testing.expect(row_saved(&h, "worker"));
}

test "packs: a name in what a worker is given is judged as one in a write, and held" {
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
    try std.testing.expect(!h.storage.pack_claimed(new.store_key()));
    try std.testing.expect(storage_packs.held(&h.storage, new.store_key()));
    try std.testing.expectEqual(1, h.server.pending_index.len);
}

/// A worker's id and data, the slashes of the name escaped as some JSON
/// writers do.
fn args_with(buffer: *[256]u8, file: *const File) []const u8 {
    @memset(buffer[0..16], 1);
    const name = file.name();
    const rest = std.fmt.bufPrint(buffer[16..], "{{\"image\":\"\\/engine-pack\\/{s}\"}}", .{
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
/// The names in a CALL's section of packed files are `files`, in their
/// order.
fn expect_vouched(section: []const u8, files: []const *const File) !void {
    var names: pack_fields.Names = .{ .section = section };
    for (files) |file| try std.testing.expectEqualStrings(file.name(), names.next().?);
    try std.testing.expectEqual(null, names.next());
    try std.testing.expect(names.whole);
}

test "packs: the fields of a call's data that are files are vouched for in its CALL" {
    var h: TestHarness = undefined;
    try h.init_options(.{ .wal = true });
    defer h.deinit();

    h.connect_sidecar();
    h.connect_http();
    const photo = File.init(&h, .public, 5 * minute_ms, 7);
    const scan = File.init(&h, .private, 2 * 24 * 60 * minute_ms, 8);
    // Of a name's shape, with a mac that this server did not make.
    var forged_buffer: [pack_name.name_size_max]u8 = undefined;
    const forged = pack_name.write(&forged_buffer, &photo.object, &auth.Key.init(&@as(
        [32]u8,
        @splat(9),
    )));
    var body_buffer: [1024]u8 = undefined;
    const body = try std.fmt.bufPrint(&body_buffer, "{{\"id\":\"" ++ "ab" ** 16 ++ "\"," ++
        "\"name\":\"see {s}\",\"scan\":\"{s}\",\"forged\":\"{s}\",\"others\":[\"{s}\"]," ++
        "\"album\":{{\"cover\":\"{s}\"}},\"price_cents\":100,\"photo\":\"{s}\"}}", .{
        photo.name(), scan.name(), forged, photo.name(), scan.name(), photo.name(),
    });

    // One trip: the request's own body, searched before any handler ran.
    h.io.inject_post(TestHarness.http_slot, "/products", body);
    try (h.wait_response() orelse return error.TestUnexpectedResult).expect_ok();
    try std.testing.expectEqualStrings(body, h.sidecar.body_seen.?);
    try expect_vouched(h.sidecar.packs_seen.?, &.{ &scan, &photo });

    // Two trips: the body that `route` returned.
    h.prepare_next_request();
    try (try post_two_trips(&h, body)).expect_ok();
    try std.testing.expectEqualStrings(body, h.sidecar.body_seen.?);
    try expect_vouched(h.sidecar.packs_seen.?, &.{ &scan, &photo });

    // A call without a file, and one whose only names are no field's.
    h.prepare_next_request();
    try (try post(&h)).expect_ok();
    try expect_vouched(h.sidecar.packs_seen.?, &.{});
    h.prepare_next_request();
    const deep = try std.fmt.bufPrint(
        &body_buffer,
        "{{\"others\":[\"{s}\"],\"forged\":\"{s}\"}}",
        .{ photo.name(), forged },
    );
    try (try post_two_trips(&h, deep)).expect_ok();
    try expect_vouched(h.sidecar.packs_seen.?, &.{});
}

test "packs: a worker's action is vouched for the files in its data, as a request is" {
    var h: TestHarness = undefined;
    try h.init_options(.{ .wal = true });
    defer h.deinit();

    h.connect_sidecar();
    h.connect_http();
    const small = File.init(&h, .public, minute_ms, 7);
    var data_buffer: [512]u8 = undefined;
    const data = try std.fmt.bufPrint(&data_buffer, "{{\"of\":\"a\",\"small\":\"{s}\"}}", .{
        small.name(),
    });
    _ = try h.dispatch_worker();
    h.worker_answer(.{ .named = .{
        .operation = sidecar_harness.worker_named,
        .id = 1,
        .data = data,
    } });
    h.run_until(TestHarness.worker_lifecycle_settled);
    const seen = &h.sidecar.submitted_handle_last.?;
    try std.testing.expectEqualStrings(data, seen.body());
    try expect_vouched(seen.packs(), &.{&small});
}

test "packs: a call is vouched for its first eight files" {
    var h: TestHarness = undefined;
    try h.init_options(.{ .wal = true });
    defer h.deinit();

    h.connect_sidecar();
    h.connect_http();
    var files: [pack_fields.fields_max + 1]File = undefined;
    var body: stdx.BoundedArrayType(u8, 2048) = .{};
    body.push('{');
    for (&files, 0..) |*file, index| {
        file.* = File.init(&h, .private, minute_ms, 7 + index);
        var field_buffer: [160]u8 = undefined;
        body.push_slice(try std.fmt.bufPrint(&field_buffer, "{s}\"photo_{d}\":\"{s}\"", .{
            if (index == 0) "" else ",", index, file.name(),
        }));
    }
    body.push('}');
    try (try post_two_trips(&h, body.const_slice())).expect_ok();
    var first: [pack_fields.fields_max]*const File = undefined;
    for (&first, files[0..pack_fields.fields_max]) |*slot, *file| slot.* = file;
    try expect_vouched(h.sidecar.packs_seen.?, &first);
}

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
    try std.testing.expectError(error.SyntaxError, page.post("/engine-pack/other", "{}"));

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
// What nobody saved ends (`dte/server_packs_expiry.zig`).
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

test "packs: the answer that sends the browser on tells it when its session was over" {
    var h: TestHarness = undefined;
    try h.init();
    defer h.deinit();

    h.connect_sidecar();
    h.connect_http();
    var list_buffer: [512]u8 = undefined;
    const file = File.init(&h, .private, minute_ms, 7);
    h.sidecar.items = pack_list(&list_buffer, file.name(), "");
    const valid_ms = h.sm.now_ms;
    const over_ms = valid_ms - constants.session_lifetime_ms - std.time.ms_per_hour;
    for ([_]i64{ valid_ms, over_ms }) |issued_ms| {
        h.io.cookie = .{ .signed = .{ .visitor = 1, .user = 1, .issued_ms = issued_ms } };
        h.io.inject_get(TestHarness.http_slot, login_path);
        const response = h.wait_response() orelse return error.TestUnexpectedResult;
        try std.testing.expectEqual(302, response.status_code);
        try std.testing.expectEqual(issued_ms == over_ms, response.clears_cache);
        h.prepare_next_request();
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
        .operation = sidecar_harness.worker_named,
        .id = 1,
        .data = "{}",
    } });
    h.run_until(TestHarness.worker_lifecycle_settled);
    // The action that the worker named ran, not the one for its failure.
    try std.testing.expectEqual(
        sidecar_harness.worker_named,
        h.sidecar.submitted_handle_last.?.operation,
    );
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

fn deleted_state(h: *TestHarness, file: *const File) ?storage_packs.State {
    return storage_packs.deleted(&h.storage, file.store_key());
}

fn held(h: *TestHarness, file: *const File) bool {
    return storage_packs.held(&h.storage, file.store_key());
}

/// The handle's prefetch reads a row whose column `image` is `text`.
fn row_read(h: *TestHarness, buffer: *[256]u8, text: []const u8) void {
    h.sidecar.route_query_sql = std.fmt.bufPrint(buffer, "SELECT 1 AS id, '{s}' AS image", .{
        text,
    }) catch unreachable;
}

fn expect_not_deleted(
    h: *TestHarness,
    response: sim_io.SimIO.HttpResponse,
    why: []const u8,
) !void {
    try response.expect_failure(.failed);
    const record = h.failure_newest().?;
    try std.testing.expectEqual(response.reference().?, record.reference);
    try std.testing.expectEqual(
        @intFromEnum(failure_record.Cause.pack_not_deleted),
        record.cause,
    );
    const begins = "packDelete 1 cannot delete its file: ";
    try std.testing.expect(std.mem.startsWith(u8, record.text(), begins));
    try std.testing.expect(std.mem.indexOf(u8, record.text(), why) != null);
}

/// One round of what erases the bytes of deleted files, now.
fn erase_run(h: *TestHarness) !void {
    const erase = &h.packs.erase;
    erase.rest_tick = null;
    for (0..1000 * std.time.ms_per_s) |_| {
        h.tick_all();
        if (erase.round == null and erase.rest_tick != null) return;
    }
    return error.TestUnexpectedResult;
}

test "packs: a handle deletes the file that a row it read names, with its commit" {
    for ([_]pack_name.Kind{ .public, .private }) |kind| {
        var h: TestHarness = undefined;
        try h.init_options(.{ .wal = true });
        defer h.deinit();

        try h.failures_record(8, false);
        h.connect_sidecar();
        h.connect_http();
        const file = File.init(&h, kind, 2 * std.time.ms_per_day, 7);
        file.claimed(&h);
        var sql_buffer: [sql_size_max]u8 = undefined;
        var query_buffer: [256]u8 = undefined;
        const names = [_][]const u8{file.name()};
        h.sidecar.write_sql = row_with(&sql_buffer, "a", "its row goes");
        row_read(&h, &query_buffer, file.name());
        h.sidecar.handle_deletes = &names;
        const op = h.wal.?.op;
        try (try post_two_trips(&h, "{}")).expect_ok();
        try std.testing.expect(row_saved(&h, "a"));
        try std.testing.expect(!h.storage.pack_claimed(file.store_key()));
        try std.testing.expectEqual(.deleted, deleted_state(&h, &file).?);
        try std.testing.expectEqual(op + 1, h.wal.?.op);
        // The log's entry names it, each name after its length.
        const entry = try h.wal_entry_last();
        try std.testing.expectEqual(1 + file.name().len, entry.pack_deletes_size);

        // Twice: nothing more happens.
        h.prepare_next_request();
        h.sidecar.write_sql = row_with(&sql_buffer, "b", "again");
        try (try post_two_trips(&h, "{}")).expect_ok();
        try std.testing.expect(row_saved(&h, "b"));
        try std.testing.expectEqual(.deleted, deleted_state(&h, &file).?);

        // Saved again, from the row that held it or given to a worker:
        // refused whole.
        h.prepare_next_request();
        h.sidecar.handle_deletes = &.{};
        h.sidecar.write_sql = row_with(&sql_buffer, "c", file.name());
        const response = try post_two_trips(&h, "{}");
        try expect_refused(&h, response, .pack_deleted, &file, "write 1");
        try expect_said(&h, "A deleted file is not kept again");
        try std.testing.expect(!row_saved(&h, "c"));
        try std.testing.expect(!h.storage.pack_claimed(file.store_key()));

        h.prepare_next_request();
        var args_buffer: [256]u8 = undefined;
        h.sidecar.write_sql = null;
        h.sidecar.route_query_sql = null;
        h.sidecar.dispatch_worker_name = sidecar_harness.worker_name;
        h.sidecar.dispatch_args_override = args_with(&args_buffer, &file);
        try expect_refused(&h, try post(&h), .pack_deleted, &file, "worker 1");
        try std.testing.expect(!held(&h, &file));
        try std.testing.expectEqual(0, h.server.pending_index.len);
    }
}

test "packs: what a handle may not delete, and nothing of it is applied" {
    var h: TestHarness = undefined;
    try h.init_options(.{ .wal = true });
    defer h.deinit();

    try h.failures_record(8, false);
    h.connect_sidecar();
    h.connect_http();
    const file = File.init(&h, .private, 10 * minute_ms, 7);
    const other = File.init(&h, .private, 10 * minute_ms, 8);
    for ([_]*const File{ &file, &other }) |claimed| claimed.claimed(&h);
    var forged = file;
    forged.name_buffer[forged.name_size - 6] ^= 1;

    var sql_buffer: [sql_size_max]u8 = undefined;
    var query_buffer: [256]u8 = undefined;
    var text_buffer: [256]u8 = undefined;
    const longer = try std.fmt.bufPrint(&text_buffer, "x{s}y", .{file.name()});
    const op = h.wal.?.op;
    const Case = struct {
        deletes: []const u8,
        /// What the row read holds; null: no row is read.
        row: ?[]const u8,
        writes: bool = true,
        why: []const u8,
    };
    const no_row = "no row this handle was given has the name as the whole of a column";
    for ([_]Case{
        // What the request says proves nothing, nor a row with another file.
        .{ .deletes = file.name(), .row = null, .why = no_row },
        .{ .deletes = file.name(), .row = other.name(), .why = no_row },
        .{ .deletes = file.name(), .row = longer, .why = no_row },
        .{ .deletes = forged.name(), .row = forged.name(), .why = "is no name of a file" },
        .{ .deletes = "a payslip", .row = "a payslip", .why = "is no name of a file" },
        .{ .deletes = file.name(), .row = file.name(), .writes = false, .why = "writes nothing" },
    }) |case| {
        const names = [_][]const u8{case.deletes};
        h.sidecar.handle_deletes = &names;
        h.sidecar.write_sql = if (case.writes) row_with(&sql_buffer, "a", "a row") else null;
        h.sidecar.route_query_sql = null;
        if (case.row) |row| row_read(&h, &query_buffer, row);
        try expect_not_deleted(&h, try post_two_trips(&h, "{}"), case.why);
        try std.testing.expect(!row_saved(&h, "a"));
        try std.testing.expect(h.storage.pack_claimed(file.store_key()));
        try std.testing.expect(deleted_state(&h, &file) == null);
        try std.testing.expectEqual(op, h.wal.?.op);
        h.prepare_next_request();
    }

    // Saved and deleted by one handle.
    const names = [_][]const u8{file.name()};
    h.sidecar.handle_deletes = &names;
    h.sidecar.write_sql = row_with(&sql_buffer, "a", file.name());
    row_read(&h, &query_buffer, file.name());
    const response = try post_two_trips(&h, "{}");
    try expect_refused(&h, response, .pack_not_deleted, &file, "write 1");
    try expect_said(&h, "this handle deletes it too");
    try std.testing.expect(!row_saved(&h, "a"));
    try std.testing.expect(h.storage.pack_claimed(file.store_key()));
    try std.testing.expectEqual(op, h.wal.?.op);

    // An action that only reads deletes nothing.
    h.prepare_next_request();
    h.sidecar.write_sql = null;
    h.io.inject_get(TestHarness.http_slot, login_path);
    try (h.wait_response() orelse return error.TestUnexpectedResult).expect_failure(.failed);
    try std.testing.expect(h.storage.pack_claimed(file.store_key()));
    try std.testing.expect(deleted_state(&h, &file) == null);
}

test "packs: a deleted file is shown no more" {
    var h: TestHarness = undefined;
    try h.init();
    defer h.deinit();

    try h.failures_record(8, false);
    h.connect_sidecar();
    h.connect_http();
    const private = File.init(&h, .private, minute_ms, 7);
    const public = File.init(&h, .public, minute_ms, 8);
    h.storage.begin();
    for ([_]*const File{ &private, &public }) |file| {
        assert(h.storage.pack_claim(file.store_key()));
        const deleted = storage_packs.delete(&h.storage, file.store_key(), now_ms(&h));
        assert(deleted == .deleted);
    }
    h.storage.commit();

    var list_buffer: [512]u8 = undefined;
    h.sidecar.items = pack_list(&list_buffer, private.name(), "");
    h.io.inject_get(TestHarness.http_slot, login_path);
    const response = h.wait_response() orelse return error.TestUnexpectedResult;
    try response.expect_failure(.failed);
    try expect_not_shown(&h, "the file was deleted");

    // Its address leads nowhere, as a private one's.
    h.sidecar.items = "";
    const mark = marks.check("unmapped request");
    h.io.inject_get(TestHarness.http_slot, public.name());
    for (0..TestHarness.max_wait_ticks) |_| {
        h.tick_all();
        if (h.io.read_close_response(TestHarness.http_slot)) |answer| {
            try mark.expect_hit();
            try std.testing.expectEqual(200, answer.status_code);
            break;
        }
    } else return error.TestUnexpectedResult;
}

test "packs: a file that only a worker was given ends with the worker" {
    var h: TestHarness = undefined;
    try h.init_options(.{ .wal = true });
    defer h.deinit();

    try h.failures_record(8, false);
    h.packs_store.faults_stop();
    h.connect_sidecar();
    h.connect_http();
    var args_buffer: [256]u8 = undefined;
    var sql_buffer: [sql_size_max]u8 = undefined;

    // Its worker's end saves no row that names it: the file is let go,
    // and its bytes erased.
    const gone = File.init_stored(&h, .private, 7);
    h.sidecar.dispatch_args_override = args_with(&args_buffer, &gone);
    _ = try h.dispatch_worker();
    try std.testing.expect(!h.storage.pack_claimed(gone.store_key()));
    try std.testing.expect(held(&h, &gone));
    try std.testing.expect(deleted_state(&h, &gone) == null);
    try erase_run(&h);
    try std.testing.expect(h.packs_store.has(&gone.object));
    h.worker_answer(.none);
    h.run_until(TestHarness.worker_lifecycle_settled);
    try std.testing.expect(!held(&h, &gone));
    try std.testing.expectEqual(.unheld, deleted_state(&h, &gone).?);
    try erase_run(&h);
    try std.testing.expect(!h.packs_store.has(&gone.object));
    try std.testing.expectEqual(.erased, deleted_state(&h, &gone).?);

    // Its worker's end saves the name: kept, as any file a row names.
    h.prepare_next_request();
    const kept = File.init_stored(&h, .private, 8);
    h.sidecar.dispatch_args_override = args_with(&args_buffer, &kept);
    _ = try h.dispatch_worker();
    try std.testing.expect(held(&h, &kept));
    h.sidecar.dispatch_args_override = null;
    h.sidecar.write_sql = row_with(&sql_buffer, "worker", kept.name());
    h.worker_answer(.{ .named = .{
        .operation = sidecar_harness.worker_named,
        .id = 1,
        .data = "{}",
    } });
    h.run_until(TestHarness.worker_lifecycle_settled);
    try std.testing.expectEqual(
        sidecar_harness.worker_named,
        h.sidecar.submitted_handle_last.?.operation,
    );
    try std.testing.expect(row_saved(&h, "worker"));
    try std.testing.expect(h.storage.pack_claimed(kept.store_key()));
    try std.testing.expect(!held(&h, &kept));
    try std.testing.expect(deleted_state(&h, &kept) == null);
    try erase_run(&h);
    try std.testing.expect(h.packs_store.has(&kept.object));
}

/// `file` is held for a worker whose dispatch the log does not have: of
/// a log that was set aside, or a copy of the database put back.
fn held_by_none(h: *TestHarness, file: *const File) !void {
    h.storage.begin();
    assert(storage_packs.hold(&h.storage, file.store_key(), 999, 0));
    h.storage.commit();
    try std.testing.expect(held(h, file));
}

/// The look a start makes at what workers hold (`holds_sweep`) finds
/// `file`'s, and the database refuses the write that lets it go: the
/// server is told so, and runs on with the file held.
fn holds_end_refused(h: *TestHarness, file: *const File) !void {
    const owed = marks.check("are still held");
    try std.testing.expect(h.packs.holds_swept);
    h.packs.holds_swept = false;
    h.packs.holds_after = null;
    for (0..8) |_| {
        h.tick_all();
        if (h.server.saves.refusal() != null) break;
    } else return error.TestUnexpectedResult;
    try owed.expect_hit();
    try std.testing.expect(held(h, file));
    try std.testing.expect(deleted_state(h, file) == null);
    try std.testing.expect(!h.packs.holds_swept);
    // Pair: `Storage.begin` asserts it of the next save.
    try std.testing.expect(!h.storage.raw_rolled_back);
}

/// The write is made later, by the server that ran on: within `ticks`.
fn holds_end_made(h: *TestHarness, file: *const File, ticks: usize) !void {
    for (0..ticks) |_| {
        h.tick_all();
        if (!held(h, file)) break;
    } else return error.TestUnexpectedResult;
    try std.testing.expectEqual(.unheld, deleted_state(h, file).?);
    for (0..8) |_| h.tick_all();
    try std.testing.expect(h.packs.holds_swept);
    try std.testing.expectEqual(null, h.server.saves.refusal());
}

test "packs: another program's lock as a hold is let go: the server runs on, and does it later" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    var folder_buffer: [std.fs.max_path_bytes]u8 = undefined;
    const folder = try tmp.dir.realpath(".", &folder_buffer);
    var path_buffer: [std.fs.max_path_bytes]u8 = undefined;
    const path = try std.fmt.bufPrintZ(&path_buffer, "{s}/site.db", .{folder});

    var h: TestHarness = undefined;
    try h.init_options(.{ .wal = true, .database = path });
    defer h.deinit();

    var outside: ?*c.sqlite3 = null;
    assert(c.sqlite3_open(path.ptr, &outside) == c.SQLITE_OK);
    defer assert(c.sqlite3_close(outside.?) == c.SQLITE_OK);

    h.packs_store.faults_stop();
    h.connect_sidecar();
    h.connect_http();
    var sql_buffer: [sql_size_max]u8 = undefined;

    const gone = File.init_stored(&h, .private, 7);
    try held_by_none(&h, &gone);

    assert(c.sqlite3_exec(outside.?, "BEGIN IMMEDIATE;", null, null, null) == c.SQLITE_OK);
    try holds_end_refused(&h, &gone);
    try std.testing.expectEqual(saves.Reason.lock, h.server.saves.refusal().?);
    // The lock is kept: it is asked for and never waited for again, and
    // the write is not tried.
    var timer = try std.time.Timer.start();
    for (0..3 * server_packs.holds_again_ticks) |_| h.tick_all();
    try std.testing.expect(timer.read() < @TypeOf(h.storage).busy_timeout_ms * std.time.ns_per_ms);
    try std.testing.expect(held(&h, &gone));
    try std.testing.expectEqual(saves.Reason.lock, h.server.saves.refusal().?);

    assert(c.sqlite3_exec(outside.?, "ROLLBACK;", null, null, null) == c.SQLITE_OK);
    try holds_end_made(&h, &gone, 8);
    // A save after it: its `begin` is where the server stopped.
    h.prepare_next_request();
    const file = File.init(&h, .private, minute_ms, 9);
    h.sidecar.write_sql = row_with(&sql_buffer, "a", file.name());
    try (try post(&h)).expect_ok();
    try std.testing.expect(row_saved(&h, "a"));
    try erase_run(&h);
    try std.testing.expect(!h.packs_store.has(&gone.object));
}

test "packs: no room as a hold is let go: the server runs on, and does it when there is" {
    var h: TestHarness = undefined;
    try h.init_options(.{ .wal = true });
    defer h.deinit();

    h.packs_store.faults_stop();
    h.connect_sidecar();
    h.connect_http();
    var sql_buffer: [sql_size_max]u8 = undefined;

    const gone = File.init_stored(&h, .private, 7);
    try held_by_none(&h, &gone);

    // The database grows no further, and the page of the files that
    // left has no room: rows as small as they come, until one is refused.
    h.storage.script_execute_framework("PRAGMA max_page_count = 1;");
    {
        storage_file.framework_statement_begin();
        defer storage_file.framework_statement_end();

        for (1..100_000) |number| {
            var buffer: [128]u8 = undefined;
            const sql = try std.fmt.bufPrintZ(&buffer, "INSERT INTO framework_packs_deleted " ++
                "(file, at_ms, state) VALUES ('a{d:0>7}', 1, 2);", .{number});
            if (c.sqlite3_exec(h.storage.db, sql, null, null, null) != c.SQLITE_OK) break;
        } else return error.TestUnexpectedResult;
    }

    try holds_end_refused(&h, &gone);
    try std.testing.expectEqual(saves.Reason.disk_failed, h.server.saves.refusal().?);
    // Tried again, and refused again: at most once a second.
    const tries = marks.check("are still held");
    for (0..4 * saves.look_ticks) |_| h.tick_all();
    try tries.expect_hit();
    try std.testing.expect(held(&h, &gone));
    try std.testing.expect(!h.storage.raw_rolled_back);

    h.storage.script_execute_framework("PRAGMA max_page_count = 1000000;");
    try holds_end_made(&h, &gone, 16 * saves.look_ticks);
    h.prepare_next_request();
    const file = File.init(&h, .private, minute_ms, 9);
    h.sidecar.write_sql = row_with(&sql_buffer, "a", file.name());
    try (try post(&h)).expect_ok();
    try std.testing.expect(row_saved(&h, "a"));
}

test "packs: what a worker holds neither expires nor is erased, until it is let go" {
    var h: TestHarness = undefined;
    try h.init_options(.{ .wal = true });
    defer h.deinit();

    h.packs_store.faults_stop();
    h.connect_sidecar();
    h.connect_http();
    // The start's look at the holds is over.
    try std.testing.expect(h.packs.holds_swept);
    h.packs.erase.days = 0;

    // One that nobody saved, and one that a row named and an action
    // deleted while its worker was at it.
    // The first let in by this server: of an hour that the expiry goes
    // through.
    var page = Page.init(&h);
    defer page.deinit();

    const said = try page.post(pack_pass.path, pass_ask);
    upload(&h, said.put, "the bytes");
    _ = try page.done(said.pass);
    const unsaved = File.of(pack_pass.put_address_read(said.put, key).?);
    const deleted = File.init_stored(&h, .private, 8);
    h.storage.begin();
    for ([_]*const File{ &unsaved, &deleted }, 0..) |file, index| {
        assert(storage_packs.hold(&h.storage, file.store_key(), 999, @intCast(index)));
    }
    assert(h.storage.pack_claim(deleted.store_key()));
    assert(storage_packs.delete(&h.storage, deleted.store_key(), now_ms(&h)) == .deleted);
    h.storage.commit();

    hours_pass(&h, 5);
    try expiry_run(&h);
    try erase_run(&h);
    for ([_]*const File{ &unsaved, &deleted }) |file| {
        try std.testing.expect(h.packs_store.has(&file.object));
    }
    try std.testing.expect(hours_left(&h));

    for (0..2) |index| {
        const ended = storage_packs.holds_end(&h.storage, 999, @intCast(index), now_ms(&h));
        assert(ended != .refused);
    }
    try std.testing.expectEqual(.unheld, deleted_state(&h, &unsaved).?);
    try std.testing.expectEqual(.deleted, deleted_state(&h, &deleted).?);
    try erase_run(&h);
    for ([_]*const File{ &unsaved, &deleted }) |file| {
        try std.testing.expect(!h.packs_store.has(&file.object));
        try std.testing.expectEqual(.erased, deleted_state(&h, file).?);
    }
}

test "packs: a deleted file's bytes stay the owner's days, and then are erased" {
    var h: TestHarness = undefined;
    try h.init();
    defer h.deinit();

    h.packs_store.faults_stop();
    h.connect_sidecar();
    h.connect_http();
    h.packs.erase.days = 2;
    const file = File.init_stored(&h, .public, 7);
    h.storage.begin();
    assert(h.storage.pack_claim(file.store_key()));
    assert(storage_packs.delete(&h.storage, file.store_key(), now_ms(&h)) == .deleted);
    h.storage.commit();

    try erase_run(&h);
    try std.testing.expect(h.packs_store.has(&file.object));
    hours_pass(&h, 47);
    try erase_run(&h);
    try std.testing.expect(h.packs_store.has(&file.object));
    try std.testing.expectEqual(.deleted, deleted_state(&h, &file).?);
    hours_pass(&h, 2);
    try erase_run(&h);
    try std.testing.expect(!h.packs_store.has(&file.object));
    try std.testing.expectEqual(.erased, deleted_state(&h, &file).?);
    // Erased or not, its name is never kept again.
    h.storage.begin();
    try std.testing.expect(storage_packs.delete(&h.storage, file.store_key(), 1) == .not_kept);
    h.storage.commit();
}

test "packs: a start lets go what a worker held that the log no longer has" {
    var h: TestHarness = undefined;
    try h.init_options(.{ .wal = true });
    defer h.deinit();

    // As a database put back from a copy has them: of a dispatch that the
    // log beside it never had.
    const file = File.init(&h, .private, 0, 7);
    const saved = File.init(&h, .private, 0, 8);
    h.storage.begin();
    assert(storage_packs.hold(&h.storage, file.store_key(), 999, 0));
    assert(storage_packs.hold(&h.storage, saved.store_key(), 999, 1));
    assert(h.storage.pack_claim(saved.store_key()));
    h.storage.commit();
    try std.testing.expect(!h.packs.holds_swept);
    for (0..8) |_| h.tick_all();
    try std.testing.expect(h.packs.holds_swept);
    try std.testing.expect(!held(&h, &file));
    try std.testing.expect(!held(&h, &saved));
    // Let go, and its bytes perhaps erased by now.
    try std.testing.expect(deleted_state(&h, &file).? != .deleted);
    try std.testing.expect(deleted_state(&h, &saved) == null);
    try std.testing.expect(h.storage.pack_claimed(saved.store_key()));
}

/// The start of a server on a database that was put back from a copy at
/// this moment, as what the operator said (null: by a build that did not
/// ask): the restore's row, a server that knows nothing of the one before
/// it, and a clock that is past the restore.
fn start_put_back(h: *TestHarness, as: ?storage_packs.RestoredAs, days: ?u32) !i64 {
    const restored_ms = now_ms(h);
    const put_back = try put_back_start(h, restored_ms, as, days);
    // No file of the simulation is of a time after its clock.
    assert(put_back.at_ms == restored_ms);
    return restored_ms;
}

/// `start_put_back` by a machine whose clock says `clock_ms`.
fn put_back_start(
    h: *TestHarness,
    clock_ms: i64,
    as: ?storage_packs.RestoredAs,
    days: ?u32,
) !storage_packs.PutBack {
    const put_back = storage_packs.put_back(&h.storage, clock_ms, as orelse .site).?;
    assert(put_back.at_ms >= clock_ms);
    if (as == null) restored_sql(h, "UPDATE framework_pack_restored SET put_back_as = NULL;");
    const read = storage_packs.restored_read(&h.storage).?;
    assert(read.at_ms == put_back.at_ms);
    assert(read.as == as);
    try h.restart();
    // A restarted clock is the simulated one's start again: set right,
    // past the restore and every file.
    h.time_sim.advance(std.time.s_per_hour);
    const hours_max = 24 * 365 * 10;
    for (0..hours_max) |_| {
        if (now_ms(h) > put_back.at_ms) break;
        h.time_sim.advance(std.time.s_per_hour);
    } else unreachable;
    assert(now_ms(h) > clock_ms);
    assert(!h.packs.holds_swept);
    h.packs.erase.days = days;
    return put_back;
}

/// A statement of the framework's own on the restore's table, as a build
/// before this one, or a person, left it.
fn restored_sql(h: *TestHarness, sql: [*:0]const u8) void {
    storage_file.framework_statement_begin();
    defer storage_file.framework_statement_end();

    assert(c.sqlite3_exec(h.storage.db, sql, null, null, null) == c.SQLITE_OK);
}

/// A round of the eraser from its beginning to its end, after whichever
/// was under way: a start begins one.
fn erase_run_whole(h: *TestHarness) !void {
    if (h.packs.erase.round != null) try erase_run(h);
    try erase_run(h);
}

/// The files of a copy's unfinished workers, as the copy has them: of a
/// dispatch that the log beside it never had, for no worker of a copy is
/// run. One was given to the worker alone; a row names the other too.
const Unfinished = struct {
    given: File,
    saved: File,

    fn init(h: *TestHarness) Unfinished {
        const files: Unfinished = .{
            .given = File.init_stored(h, .private, 7),
            .saved = File.init_stored(h, .private, 8),
        };
        h.storage.begin();
        assert(storage_packs.hold(&h.storage, files.given.store_key(), 999, 0));
        assert(storage_packs.hold(&h.storage, files.saved.store_key(), 999, 1));
        assert(h.storage.pack_claim(files.saved.store_key()));
        h.storage.commit();
        return files;
    }

    /// The start has let them go: the one that no row names is on its
    /// way out, and the other is kept.
    fn expect_let_go(files: *const Unfinished, h: *TestHarness) !void {
        for (0..8) |_| h.tick_all();
        try std.testing.expect(h.packs.holds_swept);
        try std.testing.expect(!held(h, &files.given));
        try std.testing.expect(!held(h, &files.saved));
        try std.testing.expectEqual(.unheld, deleted_state(h, &files.given).?);
        try std.testing.expectEqual(null, deleted_state(h, &files.saved));
    }

    fn expect_saved_kept(files: *const Unfinished, h: *TestHarness) !void {
        try std.testing.expect(h.packs_store.has(&files.saved.object));
        try std.testing.expect(h.storage.pack_claimed(files.saved.store_key()));
    }
};

test "packs: put back as the site, the files of unfinished workers wait the owner's days" {
    var h: TestHarness = undefined;
    try h.init_options(.{ .wal = true });
    defer h.deinit();

    h.packs_store.faults_stop();
    const files = Unfinished.init(&h);
    const mark = marks.check("pack: this database was put back as the site");
    _ = try start_put_back(&h, .site, 2);
    try files.expect_let_go(&h);
    try erase_run_whole(&h);
    try mark.expect_hit();
    // The owner is told to look at what each worker was for, and the
    // database that this one replaced may have a row that names it.
    try std.testing.expect(h.packs_store.has(&files.given.object));
    try std.testing.expectEqual(.unheld, deleted_state(&h, &files.given).?);
    try std.testing.expectEqual(1, h.packs.erase.waiting);

    // An hour before the two days are over, and an hour after.
    hours_pass(&h, 2 * 24 - 2);
    try erase_run_whole(&h);
    try std.testing.expect(h.packs_store.has(&files.given.object));
    try std.testing.expectEqual(1, h.packs.erase.waiting);
    hours_pass(&h, 2);
    try erase_run_whole(&h);
    try std.testing.expect(!h.packs_store.has(&files.given.object));
    try std.testing.expectEqual(.erased, deleted_state(&h, &files.given).?);
    try std.testing.expectEqual(0, h.packs.erase.waiting);
    try files.expect_saved_kept(&h);
}

test "packs: put back as the site with no days, the files of unfinished workers are kept" {
    var h: TestHarness = undefined;
    try h.init_options(.{ .wal = true });
    defer h.deinit();

    h.packs_store.faults_stop();
    const files = Unfinished.init(&h);
    // An application that deletes no file is given no days.
    const restored_ms = try start_put_back(&h, .site, null);
    try files.expect_let_go(&h);
    for (0..3) |_| {
        try erase_run_whole(&h);
        try std.testing.expect(h.packs_store.has(&files.given.object));
        try std.testing.expectEqual(.unheld, deleted_state(&h, &files.given).?);
        try std.testing.expectEqual(1, h.packs.erase.waiting);
        hours_pass(&h, 24 * 365);
    }
    try files.expect_saved_kept(&h);

    // What a worker of the site's own is given after that, and no row
    // names, is erased at once as ever: it is newer than the restore.
    const added = File.init_stored(&h, .private, 9);
    try std.testing.expect(added.object.time_ms > restored_ms);
    h.storage.begin();
    assert(storage_packs.hold(&h.storage, added.store_key(), 1_000, 0));
    h.storage.commit();
    assert(storage_packs.holds_end(&h.storage, 1_000, 0, now_ms(&h)) == .let_go);
    try erase_run_whole(&h);
    try std.testing.expect(!h.packs_store.has(&added.object));
    try std.testing.expect(h.packs_store.has(&files.given.object));
    try std.testing.expectEqual(1, h.packs.erase.waiting);
}

test "packs: put back as the site, a database erases deleted files on its days from the start" {
    var h: TestHarness = undefined;
    try h.init_options(.{ .wal = true });
    defer h.deinit();

    h.packs_store.faults_stop();
    // The site's files, as its copy has them: one kept, and one that was
    // deleted long before, whose days are over.
    const kept = File.init_stored(&h, .public, 7);
    const deleted = File.init_stored(&h, .private, 8);
    h.storage.begin();
    assert(h.storage.pack_claim(kept.store_key()));
    assert(h.storage.pack_claim(deleted.store_key()));
    assert(storage_packs.delete(&h.storage, deleted.store_key(), 1) == .deleted);
    h.storage.commit();

    const restored_ms = try start_put_back(&h, .site, 2);
    try std.testing.expect(kept.object.time_ms <= restored_ms);
    h.storage.begin();
    assert(storage_packs.delete(&h.storage, kept.store_key(), now_ms(&h)) == .deleted);
    h.storage.commit();

    // The first round, minutes after the start: no wait of the restore's.
    try erase_run_whole(&h);
    try std.testing.expect(!h.packs_store.has(&deleted.object));
    try std.testing.expectEqual(.erased, deleted_state(&h, &deleted).?);
    try std.testing.expectEqual(0, h.packs.erase.waiting);
    // What the site deletes now has the owner's days, and no more.
    try std.testing.expect(h.packs_store.has(&kept.object));
    hours_pass(&h, 2 * 24 - 1);
    try erase_run_whole(&h);
    try std.testing.expect(h.packs_store.has(&kept.object));
    hours_pass(&h, 2);
    try erase_run_whole(&h);
    try std.testing.expect(!h.packs_store.has(&kept.object));
    try std.testing.expectEqual(.erased, deleted_state(&h, &kept).?);
}

/// A copy of the site, started with the site's own bucket and no days at
/// all: it deletes a file of the site's and lets go of what its unfinished
/// workers held, and deletes one that was added to it. Years on, with
/// starts between, the site shows its files still, and what is the copy's
/// alone is gone.
fn expect_trial_keeps(h: *TestHarness, as: ?storage_packs.RestoredAs, said: []const u8) !void {
    h.packs_store.faults_stop();
    const kept = File.init_stored(h, .public, 5);
    const deleted = File.init_stored(h, .private, 6);
    h.storage.begin();
    assert(h.storage.pack_claim(kept.store_key()));
    assert(h.storage.pack_claim(deleted.store_key()));
    assert(storage_packs.delete(&h.storage, deleted.store_key(), 1) == .deleted);
    h.storage.commit();
    const files = Unfinished.init(h);

    // Said by the first round, which a start begins.
    const mark = marks.check(said);
    const restored_ms = try start_put_back(h, as, 0);
    try files.expect_let_go(h);
    const added = File.init_stored(h, .private, 9);
    try std.testing.expect(added.object.time_ms > restored_ms);
    try std.testing.expect(kept.object.time_ms <= restored_ms);
    h.storage.begin();
    assert(h.storage.pack_claim(added.store_key()));
    assert(storage_packs.delete(&h.storage, kept.store_key(), now_ms(h)) == .deleted);
    assert(storage_packs.delete(&h.storage, added.store_key(), now_ms(h)) == .deleted);
    h.storage.commit();

    try erase_run_whole(h);
    try mark.expect_hit();
    for (0..3) |year| {
        try std.testing.expect(h.packs_store.has(&kept.object));
        try std.testing.expect(h.packs_store.has(&deleted.object));
        try std.testing.expect(h.packs_store.has(&files.given.object));
        try std.testing.expect(!h.packs_store.has(&added.object));
        try std.testing.expectEqual(.deleted, deleted_state(h, &kept).?);
        try std.testing.expectEqual(.deleted, deleted_state(h, &deleted).?);
        try std.testing.expectEqual(.unheld, deleted_state(h, &files.given).?);
        try std.testing.expectEqual(.erased, deleted_state(h, &added).?);
        try std.testing.expectEqual(3, h.packs.erase.waiting);
        try files.expect_saved_kept(h);

        // Every start says it again, and none ends it.
        const mark_again = marks.check(said);
        try h.restart();
        h.time_sim.advance((@as(i64, @intCast(year)) + 1) * 365 * std.time.s_per_day);
        h.packs.erase.days = 0;
        try erase_run_whole(h);
        try mark_again.expect_hit();
        // And once a start.
        const mark_once = marks.check(said);
        try erase_run_whole(h);
        try mark_once.expect_not_hit();
    }
}

test "packs: put back as a trial, a database never erases a file older than that, at any days" {
    var h: TestHarness = undefined;
    try h.init_options(.{ .wal = true });
    defer h.deinit();

    try expect_trial_keeps(&h, .trial, "pack: this database is a trial (restore --as=trial)");
}

test "packs: put back by a build that did not ask, a database is taken for a trial and says so" {
    var h: TestHarness = undefined;
    try h.init_options(.{ .wal = true });
    defer h.deinit();

    try expect_trial_keeps(&h, null, "pack: this database was put back from a backup by a " ++
        "build that did not ask whether it is the site or a trial of it");
}

test "packs: the restore's table of a build that did not ask is given the word's column" {
    var h: TestHarness = undefined;
    try h.init();
    defer h.deinit();

    // As that build made it and wrote it.
    restored_sql(&h, "DROP TABLE framework_pack_restored; " ++
        "CREATE TABLE framework_pack_restored (" ++
        "id INTEGER PRIMARY KEY CHECK (id = 1), at_ms INTEGER NOT NULL CHECK (at_ms > 0)); " ++
        "INSERT INTO framework_pack_restored (id, at_ms) VALUES (1, 5);");
    // What a start does (`Storage.packs_create`), twice.
    for (0..2) |_| {
        storage_file.framework_statement_begin();
        defer storage_file.framework_statement_end();

        assert(storage_packs.restored_table(&h.storage));
    }
    const read = storage_packs.restored_read(&h.storage).?;
    try std.testing.expectEqual(5, read.at_ms);
    try std.testing.expectEqual(null, read.as);
    // The next restore's word is the database's, and the one after it.
    for ([_]storage_packs.RestoredAs{ .trial, .site, .trial }, 6..) |as, at_ms| {
        assert(storage_packs.put_back(&h.storage, @intCast(at_ms), as) != null);
        const again = storage_packs.restored_read(&h.storage).?;
        try std.testing.expectEqual(@as(i64, @intCast(at_ms)), again.at_ms);
        try std.testing.expectEqual(as, again.as.?);
    }
}

test "packs: a restore's time is the newest name's when the clock is behind it" {
    var h: TestHarness = undefined;
    try h.init_options(.{ .wal = true });
    defer h.deinit();

    h.packs_store.faults_stop();
    // The site's files as its copy has them: kept, deleted, and held by a
    // worker alone. The machine that restores is a day behind the site.
    const files = Unfinished.init(&h);
    const kept = File.init_stored(&h, .public, 9);
    h.storage.begin();
    assert(h.storage.pack_claim(kept.store_key()));
    h.storage.commit();
    var newest_ms: i64 = 0;
    for ([_]*const File{ &files.given, &files.saved, &kept }) |file| {
        newest_ms = @max(newest_ms, file.object.time_ms);
    }
    const clock_ms = newest_ms - std.time.ms_per_day;
    const put_back = try put_back_start(&h, clock_ms, .trial, 0);
    try std.testing.expectEqual(newest_ms, put_back.at_ms);
    try std.testing.expectEqual(null, put_back.before);

    // So no file the copy names is newer than its restore: the trial
    // deletes them, and erases none.
    try files.expect_let_go(&h);
    h.storage.begin();
    assert(storage_packs.delete(&h.storage, kept.store_key(), now_ms(&h)) == .deleted);
    assert(storage_packs.delete(&h.storage, files.saved.store_key(), now_ms(&h)) == .deleted);
    h.storage.commit();
    for (0..3) |_| {
        try erase_run_whole(&h);
        for ([_]*const File{ &files.given, &files.saved, &kept }) |file| {
            try std.testing.expect(h.packs_store.has(&file.object));
        }
        try std.testing.expectEqual(3, h.packs.erase.waiting);
        hours_pass(&h, 24 * 200);
    }
}

test "packs: what a trial deleted of the files before it is never erased by the site it becomes" {
    for ([_]?storage_packs.RestoredAs{ .trial, null }) |was| {
        var h: TestHarness = undefined;
        try h.init_options(.{ .wal = true });
        defer h.deinit();

        h.packs_store.faults_stop();
        const old = File.init_stored(&h, .public, 7);
        h.storage.begin();
        assert(h.storage.pack_claim(old.store_key()));
        h.storage.commit();
        const trial_ms = try start_put_back(&h, was, 0);
        // Testers delete a file of the site's, and one they added.
        const own = File.init_stored(&h, .private, 8);
        try std.testing.expect(own.object.time_ms > trial_ms);
        h.storage.begin();
        assert(h.storage.pack_claim(own.store_key()));
        assert(storage_packs.delete(&h.storage, old.store_key(), now_ms(&h)) == .deleted);
        assert(storage_packs.delete(&h.storage, own.store_key(), now_ms(&h)) == .deleted);
        h.storage.commit();

        // Its backup, put back as the site: the wrong file from the
        // backups, or a trial that is made the site.
        const put_back = try put_back_start(&h, now_ms(&h), .site, 0);
        try std.testing.expectEqual(was, put_back.before.?.as);
        try std.testing.expectEqual(trial_ms, put_back.before.?.at_ms);
        // With no word, nothing says that the old time was right: both.
        try std.testing.expectEqual(@as(u32, if (was == null) 2 else 1), put_back.never);
        for (0..3) |_| {
            try erase_run_whole(&h);
            try std.testing.expect(h.packs_store.has(&old.object));
            try std.testing.expectEqual(was == null, h.packs_store.has(&own.object));
            try std.testing.expectEqual(0, h.packs.erase.waiting);
            hours_pass(&h, 24 * 400);
        }
        // Deleted all the same: shown no more, and never saved again.
        try std.testing.expectEqual(.deleted, deleted_state(&h, &old).?);
        try std.testing.expect(!h.storage.pack_claimed(old.store_key()));
        // Once is enough: the next restore finds nothing to keep anew.
        const again = try put_back_start(&h, now_ms(&h), .site, 0);
        try std.testing.expectEqual(0, again.never);
        try std.testing.expectEqual(storage_packs.RestoredAs.site, again.before.?.as.?);
    }
}

test "packs: a restore by a build that did not ask leaves no word, whatever word was there" {
    var h: TestHarness = undefined;
    try h.init_options(.{ .wal = true });
    defer h.deinit();

    for ([_]storage_packs.RestoredAs{ .site, .trial }) |as| {
        const put_back = storage_packs.put_back(&h.storage, now_ms(&h), as).?;
        try std.testing.expectEqual(as, storage_packs.restored_read(&h.storage).?.as.?);
        // What that build's restore writes: its time, and nothing else.
        restored_sql(&h, "UPDATE framework_pack_restored SET at_ms = at_ms + 1;");
        const read = storage_packs.restored_read(&h.storage).?;
        try std.testing.expectEqual(put_back.at_ms + 1, read.at_ms);
        try std.testing.expectEqual(null, read.as);
    }
}

test "packs: a database that never was put back waits for nothing" {
    var h: TestHarness = undefined;
    try h.init();
    defer h.deinit();

    h.packs_store.faults_stop();
    try std.testing.expectEqual(null, storage_packs.restored_read(&h.storage));
    const file = File.init_stored(&h, .private, 7);
    h.storage.begin();
    assert(storage_packs.hold(&h.storage, file.store_key(), 999, 0));
    h.storage.commit();
    assert(storage_packs.holds_end(&h.storage, 999, 0, now_ms(&h)) == .let_go);
    const mark = marks.check("pack: this database ");
    try erase_run(&h);
    try mark.expect_not_hit();
    try std.testing.expect(!h.packs_store.has(&file.object));
    try std.testing.expectEqual(0, h.packs.erase.waiting);
}

test "packs: which files of a database that was put back wait, rule by rule" {
    const waits = server_packs_erase.waits;
    const State = storage_packs.State;
    const restored_ms = 1_000;
    const day = std.time.ms_per_day;
    const now = restored_ms + 10 * day;
    const Case = struct {
        as: ?storage_packs.RestoredAs,
        restored: bool = true,
        added_ms: i64,
        state: State,
        left_ms: i64 = restored_ms + 1,
        days: ?u32 = 2,
        waits: bool,
    };
    const cases = [_]Case{
        // Never put back: nothing waits, whatever its age.
        .{ .restored = false, .as = null, .added_ms = 1, .state = .deleted, .waits = false },
        .{ .restored = false, .as = null, .added_ms = 1, .state = .unheld, .waits = false },
        // A trial, and a database with no word: every file not newer.
        .{ .as = .trial, .added_ms = restored_ms, .state = .deleted, .waits = true },
        .{ .as = .trial, .added_ms = restored_ms, .state = .unheld, .waits = true },
        .{ .as = .trial, .added_ms = restored_ms, .state = .unheld, .days = null, .waits = true },
        .{ .as = null, .added_ms = restored_ms, .state = .deleted, .waits = true },
        .{ .as = null, .added_ms = restored_ms, .state = .unheld, .waits = true },
        // Its own, added a millisecond after: never.
        .{ .as = .trial, .added_ms = restored_ms + 1, .state = .deleted, .waits = false },
        .{ .as = .trial, .added_ms = restored_ms + 1, .state = .unheld, .waits = false },
        .{ .as = null, .added_ms = restored_ms + 1, .state = .unheld, .waits = false },
        .{ .as = .site, .added_ms = restored_ms + 1, .state = .unheld, .waits = false },
        // The site: what was deleted, never.
        .{ .as = .site, .added_ms = 1, .state = .deleted, .waits = false },
        // What only a worker was given: the owner's days from when it was
        // let go, to the millisecond; and with no days, kept.
        .{ .as = .site, .added_ms = 1, .state = .unheld, .left_ms = now - 2 * day, .waits = false },
        .{
            .as = .site,
            .added_ms = 1,
            .state = .unheld,
            .left_ms = now - 2 * day + 1,
            .waits = true,
        },
        .{
            .as = .site,
            .added_ms = 1,
            .state = .unheld,
            .left_ms = now,
            .days = 0,
            .waits = false,
        },
        .{
            .as = .site,
            .added_ms = 1,
            .state = .unheld,
            .left_ms = 1,
            .days = null,
            .waits = true,
        },
    };
    for (cases, 0..) |case, index| {
        errdefer std.debug.print("case {d}\n", .{index});
        const days: i64 = case.days orelse 0;
        try std.testing.expectEqual(case.waits, waits(&.{
            .restored = if (case.restored) .{ .at_ms = restored_ms, .as = case.as } else null,
            .added_ms = case.added_ms,
            .state = case.state,
            .left_ms = case.left_ms,
            .days = case.days,
            .deleted_max_ms = now - days * day,
        }));
    }
}

test "packs: a file saved and deleted within the hour keeps its bytes the owner's days" {
    var h: TestHarness = undefined;
    try h.init();
    defer h.deinit();

    h.packs_store.faults_stop();
    h.connect_sidecar();
    h.connect_http();
    h.packs.erase.days = 2;
    var page = Page.init(&h);
    defer page.deinit();

    // Let in by this server, so its hour is one the expiry goes through.
    const said = try page.post(pack_pass.path, pass_ask);
    const object = pack_pass.put_address_read(said.put, key).?;
    upload(&h, said.put, "the bytes");
    const done = try page.done(said.pass);
    var sql_buffer: [sql_size_max]u8 = undefined;
    h.sidecar.write_sql = row_with(&sql_buffer, "a", done.name);
    h.prepare_next_request();
    try (try post(&h)).expect_ok();
    var key_buffer: [pack_name.key_size_max]u8 = undefined;
    const file = object.key_write(&key_buffer);
    try std.testing.expect(h.storage.pack_claimed(file));
    h.storage.begin();
    assert(storage_packs.delete(&h.storage, file, now_ms(&h)) == .deleted);
    h.storage.commit();

    // The hour is gone through twice, and forgotten: the file is neither
    // kept nor held, and is not the expiry's all the same.
    hours_pass(&h, 3);
    try expiry_run(&h);
    try std.testing.expect(hours_left(&h));
    try std.testing.expect(h.packs_store.has(&object));
    hours_pass(&h, 25);
    try expiry_run(&h);
    try std.testing.expect(!hours_left(&h));
    try erase_run(&h);
    try std.testing.expect(h.packs_store.has(&object));
    try std.testing.expectEqual(.deleted, storage_packs.deleted(&h.storage, file).?);

    hours_pass(&h, 19);
    try erase_run(&h);
    try std.testing.expect(h.packs_store.has(&object));
    hours_pass(&h, 2);
    try erase_run(&h);
    try std.testing.expect(!h.packs_store.has(&object));
    try std.testing.expectEqual(.erased, storage_packs.deleted(&h.storage, file).?);
}

test "packs: bytes that a late upload puts back after the erasing go by the expiry" {
    var h: TestHarness = undefined;
    try h.init();
    defer h.deinit();

    h.packs_store.faults_stop();
    h.connect_sidecar();
    h.connect_http();
    h.packs.erase.days = 0;
    var page = Page.init(&h);
    defer page.deinit();

    const said = try page.post(pack_pass.path, pass_ask);
    const object = pack_pass.put_address_read(said.put, key).?;
    upload(&h, said.put, "the bytes");
    const done = try page.done(said.pass);
    var sql_buffer: [sql_size_max]u8 = undefined;
    h.sidecar.write_sql = row_with(&sql_buffer, "a", done.name);
    h.prepare_next_request();
    try (try post(&h)).expect_ok();
    var key_buffer: [pack_name.key_size_max]u8 = undefined;
    const file = object.key_write(&key_buffer);
    h.storage.begin();
    assert(storage_packs.delete(&h.storage, file, now_ms(&h)) == .deleted);
    h.storage.commit();
    try erase_run(&h);
    try std.testing.expect(!h.packs_store.has(&object));
    try std.testing.expectEqual(.erased, storage_packs.deleted(&h.storage, file).?);

    // The browser's second try of the same upload, which its store ends
    // hours later: no delete stops a put that is under way.
    upload_late(&h, &object, 5 * std.time.ms_per_hour);
    hours_pass(&h, 3);
    try expiry_run(&h);
    hours_pass(&h, 3);
    try erase_run(&h);
    try std.testing.expect(h.packs_store.has(&object));
    hours_pass(&h, 24);
    try expiry_run(&h);
    try std.testing.expect(!h.packs_store.has(&object));
    try std.testing.expect(!hours_left(&h));
    try std.testing.expectEqual(.erased, storage_packs.deleted(&h.storage, file).?);
}

test "packs: a deleted public file's address in a longer text is text, and keeps nothing" {
    var h: TestHarness = undefined;
    try h.init();
    defer h.deinit();

    h.connect_sidecar();
    h.connect_http();
    const file = File.init(&h, .public, minute_ms, 7);
    h.storage.begin();
    assert(h.storage.pack_claim(file.store_key()));
    assert(storage_packs.delete(&h.storage, file.store_key(), now_ms(&h)) == .deleted);
    h.storage.commit();
    // With a new file beside it, so that the save has a name to keep.
    const new = File.init(&h, .public, 0, 8);
    var text_buffer: [256]u8 = undefined;
    const text = try std.fmt.bufPrint(&text_buffer, "see {s} and {s}", .{
        file.name(),
        new.name(),
    });
    // A parameter: in the text of the SQL itself a name is taken for whole.
    h.sidecar.write_sql = row_param("a");
    h.sidecar.write_param = text;
    try (try post(&h)).expect_ok();
    try std.testing.expect(row_saved(&h, "a"));
    try std.testing.expect(h.storage.pack_claimed(new.store_key()));
    try std.testing.expect(!h.storage.pack_claimed(file.store_key()));
    try std.testing.expectEqual(.deleted, deleted_state(&h, &file).?);
}

fn expect_nowhere(h: *TestHarness, file: *const File) !void {
    const mark = marks.check("unmapped request");
    h.io.inject_get(TestHarness.http_slot, file.name());
    for (0..TestHarness.max_wait_ticks) |_| {
        h.tick_all();
        if (h.io.read_close_response(TestHarness.http_slot)) |answer| {
            try mark.expect_hit();
            try std.testing.expectEqual(200, answer.status_code);
            return;
        }
    }
    return error.TestUnexpectedResult;
}

test "packs: whether any file ever left is known without a read, and is never wrong" {
    var h: TestHarness = undefined;
    try h.init_options(.{ .wal = true });
    defer h.deinit();

    h.connect_sidecar();
    h.connect_http();
    const shown = File.init(&h, .public, minute_ms, 7);
    const deleted = File.init(&h, .public, minute_ms, 8);
    for ([_]*const File{ &shown, &deleted }) |file| file.claimed(&h);

    // After a start nothing is known. The first file shown asks the
    // table once, and no file after it asks anything.
    try std.testing.expectEqual(null, h.packs.deleted_some);
    for (0..2) |_| {
        h.io.inject_get(TestHarness.http_slot, shown.name());
        try expect_sent_on(&h, &shown, "", "public, max-age=86400");
        h.io.clear_response(TestHarness.http_slot);
        try std.testing.expectEqual(false, h.packs.deleted_some.?);
    }

    // A deletion's commit: known from then on, with no read of the table.
    var sql_buffer: [sql_size_max]u8 = undefined;
    var query_buffer: [256]u8 = undefined;
    const names = [_][]const u8{deleted.name()};
    h.sidecar.write_sql = row_with(&sql_buffer, "a", "its row goes");
    row_read(&h, &query_buffer, deleted.name());
    h.sidecar.handle_deletes = &names;
    try (try post_two_trips(&h, "{}")).expect_ok();
    try std.testing.expectEqual(true, h.packs.deleted_some.?);
    h.prepare_next_request();
    try expect_nowhere(&h, &deleted);
    h.prepare_next_request();
    h.io.inject_get(TestHarness.http_slot, shown.name());
    try expect_sent_on(&h, &shown, "", "public, max-age=86400");

    // Another start, as of a copy put back: read again, from the table.
    try h.restart();
    try std.testing.expectEqual(null, h.packs.deleted_some);
    h.connect_sidecar();
    h.connect_http();
    try expect_nowhere(&h, &deleted);
    try std.testing.expectEqual(true, h.packs.deleted_some.?);
}

test "packs: a deletion that is rolled back leaves the file shown" {
    var h: TestHarness = undefined;
    try h.init();
    defer h.deinit();

    h.connect_sidecar();
    h.connect_http();
    const file = File.init(&h, .public, minute_ms, 7);
    file.claimed(&h);
    // As the handle's transaction leaves it when its commit fails: said
    // before the row was written, and the row is not there.
    h.storage.begin();
    h.packs.deleted_some = true;
    assert(storage_packs.delete(&h.storage, file.store_key(), now_ms(&h)) == .deleted);
    h.storage.rollback();
    try std.testing.expect(deleted_state(&h, &file) == null);
    try std.testing.expect(h.storage.pack_claimed(file.store_key()));
    h.io.inject_get(TestHarness.http_slot, file.name());
    try expect_sent_on(&h, &file, "", "public, max-age=86400");
    try std.testing.expectEqual(true, h.packs.deleted_some.?);
}

/// From here on a page's requests are this visitor's, signed in as `user`
/// or, with zero, as nobody.
fn asks_as(h: *TestHarness, visitor: u128, user: u128) void {
    h.io.cookie = .{ .signed = .{
        .visitor = visitor,
        .user = user,
        .issued_ms = sim_io.cookie_issued_ms,
    } };
}

test "packs: strangers fill their part of the hour, and a signed-in person still adds" {
    var h: TestHarness = undefined;
    try h.init();
    defer h.deinit();

    h.packs_store.faults_stop();
    h.connect_http();
    var page = Page.init(&h);
    defer page.deinit();

    // As the harness starts: 1 GiB an hour, 256 MiB a person, 512 MiB for
    // those who are not signed in. Each file is of the largest size.
    const limits = h.packs.admission.limits;
    try std.testing.expectEqual(pack_admission.Limits.recommended, limits);
    const ask = "{\"size\":16777216,\"type\":\"image/png\",\"public\":true}";
    const person_files = 16;

    // Somebody who means it: a new cookie when one is refused.
    for (0..2) |stranger| {
        asks_as(&h, 100 + stranger, 0);
        for (0..person_files) |_| {
            try std.testing.expect((try page.post(pack_pass.path, ask)).put.len > 0);
        }
        // Its own limit, which is said before everybody's.
        try std.testing.expectEqualStrings(
            "visitor_limit",
            (try page.post(pack_pass.path, ask)).refused,
        );
    }
    asks_as(&h, 102, 0);
    const refused = try page.post(pack_pass.path, ask);
    try std.testing.expectEqualStrings("strangers_limit", refused.refused);
    try std.testing.expect(std.mem.indexOf(u8, refused.words, "Sign in") != null);
    try std.testing.expect(refused.after_s > 0);
    try std.testing.expectEqual(limits.strangers_bytes, h.packs.admission.strangers_bytes);
    try std.testing.expectEqual(limits.strangers_bytes, h.packs.admission.bytes);

    // The same browser, signed in: counted by who it is, with any cookie.
    for (0..person_files) |file| {
        asks_as(&h, 102 + file, 7);
        try std.testing.expect((try page.post(pack_pass.path, ask)).put.len > 0);
    }
    asks_as(&h, 999, 7);
    try std.testing.expectEqualStrings(
        "visitor_limit",
        (try page.post(pack_pass.path, ask)).refused,
    );
    // Signed out again, it is a stranger, and their part is full.
    asks_as(&h, 999, 0);
    try std.testing.expectEqualStrings(
        "strangers_limit",
        (try page.post(pack_pass.path, ask)).refused,
    );

    // Until the site's hour is full, which refuses everybody.
    asks_as(&h, 5, 8);
    for (0..person_files) |_| {
        try std.testing.expect((try page.post(pack_pass.path, ask)).put.len > 0);
    }
    try std.testing.expectEqual(limits.site_bytes, h.packs.admission.bytes);
    try std.testing.expectEqual(limits.strangers_bytes, h.packs.admission.strangers_bytes);
    asks_as(&h, 6, 9);
    try std.testing.expectEqualStrings("site_limit", (try page.post(pack_pass.path, ask)).refused);

    // The next hour is everybody's again.
    h.server.tick_count += @divExact(std.time.ms_per_hour, constants.tick_ms);
    asks_as(&h, 102, 0);
    try std.testing.expect((try page.post(pack_pass.path, ask)).put.len > 0);
    try std.testing.expectEqual(16777216, h.packs.admission.strangers_bytes);
}
