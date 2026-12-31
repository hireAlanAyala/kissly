//! Sidecar sim tests: how a page that is open learns of a save under
//! `kissly dev` (`dte/server_changes.zig`). The project of the simulation
//! is one of a development build (`sim_sidecar_project.zig`,
//! `development_assets`); a server is a development server when a test
//! starts it as one (`failures_on_page`).
//!
//! - A document says the version it was drawn under, and that it answered
//!   a form; a failure page asks too.
//! - The question is held until other handlers are paired, and answered at
//!   once when they were before it came: the document's word closes the
//!   race with the page's first question.
//! - The same handlers started anew are no news to the page they failed.
//! - While nothing can draw a page nothing is answered, and what is held
//!   is bounded in time and in number.
//! - A request of another site, another method, and a server started
//!   without `--development` get what an unmapped address gets.

const std = @import("std");
const client_wire = @import("dte/client_wire.zig");
const constants = @import("dte/constants.zig");
const http = @import("dte/http.zig");
const http_response = @import("dte/http_response.zig");
const project = @import("project");
const sidecar_harness = @import("sim_sidecar_harness.zig");
const stop_wait = @import("dte/stop_wait.zig");
const SimIO = @import("sim_io.zig").SimIO;
const TestHarness = sidecar_harness.TestHarness;
const Server = sidecar_harness.Server;

const testing = std.testing;
const page_path = "/login";
const question = "/engine-dev?seen=";
const unmapped_body = "invalid request\n";
const word_open = "<script type=\"engine-dev\">";
const client_first = SimIO.client_small_first;
const held_ticks = 25_000 / constants.tick_ms;
const held_max = 8;

/// A development server with its handlers' process paired.
fn start(h: *TestHarness) void {
    h.failures_on_page("app.db");
    h.connect_sidecar();
    h.connect_http();
}

/// The version `body` says, with what follows it.
fn word_of(body: []const u8) ![]const u8 {
    const at = std.mem.indexOf(u8, body, word_open) orelse return error.TestUnexpectedResult;
    const text = body[at + word_open.len ..];
    return text[0..std.mem.indexOfScalar(u8, text, '<').?];
}

/// The version now, read off a page: copied into `buffer`.
fn version_drawn(h: *TestHarness, buffer: *[64]u8) ![]const u8 {
    h.io.inject_get(TestHarness.http_slot, page_path);
    const response = h.wait_response() orelse return error.TestUnexpectedResult;
    try response.expect_ok();
    const text = try std.fmt.bufPrint(buffer, "{s}", .{try word_of(response.body)});
    h.prepare_next_request();
    return text;
}

fn ask(h: *TestHarness, client: usize, seen: []const u8, headers: []const u8) !void {
    h.io.connect_client(client, TestHarness.http_listen_fd);
    var path_buffer: [128]u8 = undefined;
    const path = try std.fmt.bufPrint(&path_buffer, question ++ "{s}", .{seen});
    h.io.inject_get_with_headers(client, path, headers);
    // Accepted, read, and answered if it is answered at once, however the
    // simulated socket splits the answer.
    for (0..64) |_| h.tick_all();
}

/// What `client` was answered with, or null while it is held.
fn answer(h: *TestHarness, client: usize) ?[]const u8 {
    const response = h.io.read_close_response(client) orelse return null;
    return response.body;
}

/// A save under `dev`: the handlers' process ends and one of other code
/// is paired.
fn handlers_stop(h: *TestHarness) void {
    h.sidecar.disconnect();
    h.run_server_until(TestHarness.sidecar_disconnected);
}
fn handlers_start(h: *TestHarness, code: enum { same, other }) void {
    h.sidecar_restart_as_new_process(&h.sidecar);
    if (code == .other) h.sidecar.handlers_fingerprint += 1;
    h.connect_sidecar();
    for (0..64) |_| h.tick_all();
}

test "changes: a question is held until a save, and answered with the version of the next page" {
    var h: TestHarness = undefined;
    try h.init();
    defer h.deinit();

    start(&h);
    var first_buffer: [64]u8 = undefined;
    const first = try version_drawn(&h, &first_buffer);
    try testing.expectEqual(33, first.len);
    try ask(&h, client_first, first, "Sec-Fetch-Site: same-origin\r\n");
    try testing.expect(answer(&h, client_first) == null);

    // The same code started again draws the same pages.
    handlers_stop(&h);
    handlers_start(&h, .same);
    try testing.expect(answer(&h, client_first) == null);

    handlers_stop(&h);
    // Nothing can draw a page yet.
    for (0..64) |_| h.tick_server();
    try testing.expect(answer(&h, client_first) == null);
    handlers_start(&h, .other);
    const told = answer(&h, client_first) orelse return error.TestUnexpectedResult;
    try testing.expect(!std.mem.eql(u8, told, first));
    var second_buffer: [64]u8 = undefined;
    try testing.expectEqualStrings(told, try version_drawn(&h, &second_buffer));
}

test "changes: a save between the page and its first question is answered at once" {
    var h: TestHarness = undefined;
    try h.init();
    defer h.deinit();

    start(&h);
    var first_buffer: [64]u8 = undefined;
    const first = try version_drawn(&h, &first_buffer);
    handlers_stop(&h);
    handlers_start(&h, .other);
    // Over plain http from a phone: a browser says no site.
    try ask(&h, client_first, first, "");
    const told = answer(&h, client_first) orelse return error.TestUnexpectedResult;
    try testing.expect(!std.mem.eql(u8, told, first));
    // A version of another server, too.
    try ask(&h, client_first + 1, "00000000000000ff-0000000000000001", "");
    try testing.expectEqualStrings(told, answer(&h, client_first + 1).?);
}

test "changes: a held question ends in its time, a ninth ends the oldest, a stop ends all" {
    var h: TestHarness = undefined;
    try h.init();
    defer h.deinit();

    start(&h);
    var buffer: [64]u8 = undefined;
    const seen = try version_drawn(&h, &buffer);
    try ask(&h, client_first, seen, "");
    for (0..held_ticks - 128) |_| h.tick_all();
    try testing.expect(answer(&h, client_first) == null);
    for (0..256) |_| h.tick_all();
    try testing.expectEqualStrings(seen, answer(&h, client_first).?);

    for (1..held_max + 1) |n| try ask(&h, client_first + n, seen, "");
    for (1..held_max + 1) |n| try testing.expect(answer(&h, client_first + n) == null);
    try ask(&h, client_first + held_max + 1, seen, "");
    // The oldest alone, told what it has seen.
    try testing.expectEqualStrings(seen, answer(&h, client_first + 1).?);
    for (2..held_max + 2) |n| try testing.expect(answer(&h, client_first + n) == null);

    // One whose tab was closed is let go as the others are.
    h.io.disconnect_client(client_first + 2);
    const ServerStopWait = stop_wait.ServerStopWaitType(Server);
    const wait = ServerStopWait.begin(&h.server);
    for (0..stop_wait.stop_idle_grace_ticks + 64) |_| {
        h.tick_all();
        ServerStopWait.tick(&h.server, wait.idle_due(h.server.tick_count));
    }
    for (3..held_max + 2) |n| {
        try testing.expectEqualStrings(seen, answer(&h, client_first + n).?);
    }
    try testing.expectEqual(0, h.server.connections_used);
}

test "changes: a page that answered a form says so, and a failure page waits for a save" {
    var h: TestHarness = undefined;
    try h.init();
    defer h.deinit();

    start(&h);
    var buffer: [64]u8 = undefined;
    const version = try version_drawn(&h, &buffer);
    h.sidecar.handle_fails = true;
    h.io.inject_get(TestHarness.http_slot, page_path);
    const failed = h.wait_response() orelse return error.TestUnexpectedResult;
    try testing.expect(failed.failure() != null);
    try testing.expectEqualStrings(version, try word_of(failed.body));
    var element: [client_wire.element_size]u8 = undefined;
    client_wire.element_write(&element, project.engine_build);
    try testing.expect(std.mem.indexOf(u8, failed.body, &element) != null);
    try testing.expect(std.mem.endsWith(u8, failed.body, "</script>"));
    h.prepare_next_request();

    // The browser's own form.
    h.inject_post();
    const posted = h.wait_response() orelse return error.TestUnexpectedResult;
    try testing.expect(posted.failure() != null);
    var posted_buffer: [64]u8 = undefined;
    try testing.expectEqualStrings(
        try std.fmt.bufPrint(&posted_buffer, "{s} posted", .{version}),
        try word_of(posted.body),
    );
    h.prepare_next_request();

    // Under a page whose handlers ended: it names the ones that failed it.
    // The same started anew are no news, or a page that ends its handlers
    // would be loaded, and end them, without end. Others are.
    h.sidecar.handle_fails = false;
    handlers_stop(&h);
    h.io.inject_get(TestHarness.http_slot, page_path);
    const response = for (0..TestHarness.max_wait_ticks) |_| {
        h.tick_server();
        if (h.io.read_response(TestHarness.http_slot)) |response| break response;
    } else return error.TestUnexpectedResult;
    try testing.expectEqualStrings(version, try word_of(response.body));
    try ask(&h, client_first, version, "");
    // Nor is an older one told of them while nothing can draw a page.
    try ask(&h, client_first + 1, "0000000000000001-0000000000000001", "");
    try testing.expect(answer(&h, client_first) == null);
    try testing.expect(answer(&h, client_first + 1) == null);
    handlers_start(&h, .same);
    try testing.expect(answer(&h, client_first) == null);
    try testing.expectEqualStrings(version, answer(&h, client_first + 1).?);
    handlers_stop(&h);
    handlers_start(&h, .other);
    try testing.expect(!std.mem.eql(u8, version, answer(&h, client_first).?));
}

test "changes: before any handlers were paired the version is none, and the first are news" {
    var h: TestHarness = undefined;
    try h.init();
    defer h.deinit();

    h.failures_on_page("app.db");
    for (0..4) |_| h.tick_server();
    try ask(&h, client_first, "none", "");
    try testing.expect(answer(&h, client_first) == null);
    h.connect_sidecar();
    for (0..64) |_| h.tick_all();
    h.connect_http();
    var buffer: [64]u8 = undefined;
    const first = try version_drawn(&h, &buffer);
    try testing.expectEqualStrings(first, answer(&h, client_first).?);
}

test "changes: a page with no room for the word goes without it, and is not refused" {
    var h: TestHarness = undefined;
    try h.init();
    defer h.deinit();

    start(&h);
    const html = try testing.allocator.alloc(u8, http.send_buf_max);
    defer testing.allocator.free(html);

    @memset(html, 'x');
    var item = [_]client_wire.Item{.{ .kind = .html, .bytes = html[0..1] }};
    const around = client_wire.document_size(&item, false) - 1;
    // As large as a connection's own buffer holds.
    item[0].bytes = html[0 .. http.send_buf_max - http_response.header_reserve - around];
    // The list as a sidecar sends it: a count, then the item's kind, its
    // size and its bytes.
    var list = std.ArrayList(u8).init(testing.allocator);
    defer list.deinit();

    try list.appendSlice(&.{ 1, @intFromEnum(item[0].kind) });
    try list.writer().writeInt(u32, @intCast(item[0].bytes.len), .big);
    try list.appendSlice(item[0].bytes);
    h.sidecar.items = list.items;
    h.io.inject_get(TestHarness.http_slot, page_path);
    const response = h.wait_response() orelse return error.TestUnexpectedResult;
    try response.expect_ok();
    try testing.expectEqual(client_wire.document_size(&item, false), response.body.len);
    try testing.expect(std.mem.indexOf(u8, response.body, word_open) == null);
}

test "changes: what is no question of a page of this site gets the unmapped answer" {
    var h: TestHarness = undefined;
    try h.init();
    defer h.deinit();

    start(&h);
    var buffer: [64]u8 = undefined;
    const seen = try version_drawn(&h, &buffer);
    var client: usize = client_first;
    for ([_][]const u8{
        "Sec-Fetch-Site: cross-site\r\n",
        "Sec-Fetch-Site: same-site\r\n",
        "Sec-Fetch-Site: none\r\n",
    }) |headers| {
        try ask(&h, client, seen, headers);
        try testing.expect(std.mem.startsWith(u8, answer(&h, client).?, unmapped_body));
        client += 1;
    }
    // One that says it twice is refused as any such request is
    // (`cross_site.zig`).
    const twice = "Sec-Fetch-Site: same-origin\r\nSec-Fetch-Site: same-origin\r\n";
    try ask(&h, client, seen, twice);
    const repeated = answer(&h, client).?;
    try testing.expect(std.mem.indexOf(u8, repeated, "sec_fetch_site_repeated") != null);
    client += 1;
    for ([_][]const u8{ "", "0" ** 34 }) |text| {
        try ask(&h, client, text, "");
        try testing.expect(std.mem.startsWith(u8, answer(&h, client).?, unmapped_body));
        client += 1;
    }

    // Started without `--development`: no page says a version, and the
    // question is no address.
    h.server.failure_development = null;
    try ask(&h, client, seen, "");
    try testing.expectEqualStrings(unmapped_body, answer(&h, client).?);
    h.io.inject_get(TestHarness.http_slot, page_path);
    const page = h.wait_response() orelse return error.TestUnexpectedResult;
    try testing.expect(std.mem.indexOf(u8, page.body, "engine-dev") == null);
}
