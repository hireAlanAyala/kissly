//! The cross-language replay: an adapter answers what the TypeScript one
//! answered, byte for byte.
//!
//! One application is written twice: in TypeScript, `examples/first-app`
//! with the actions of `src/testdata/adapter_replay/`, and in the
//! adapter's language. The TypeScript one runs on a real server that
//! records every CALL, and is sent the application's own test and then
//! random requests: signed in or not, good input and bad. Then each CALL
//! is given to the adapter's replay command, whose answer is the recorded
//! one, byte for byte: what the server was answered. No action is left
//! out, and there is no list of those that may differ.
//!
//! That holds the build's page step (`client_build.zig`) for the adapter's
//! language too, which compiles the client code in a page and adds the
//! engine to it: a page is recorded as the step left it, engine and all
//! (`pages_say`), and an application whose program was compiled from its
//! actions as they are written differs at each.
//!
//! A CALL of one trip says which parameters its reads were given, and
//! not their SQL. So the request in each is asked again of both adapters,
//! as the first of two trips, whose answer holds the route's data and every
//! read whole; and once more with other parameters, which reroutes it.
//! None of these was recorded: the TypeScript adapter's own replay answers
//! them, and it is held to the recorded answers first.
//!
//! The adapter is data: the folder with its `adapter.json`, and the
//! folder of this application as it was built for that adapter, where
//! its commands run. So is what it is compared with (`Reference`).
//! Nothing here knows which language the adapter is of, and there is no
//! list of what one does not have yet: a CALL it does not answer
//! differs, and fails.
//!
//! A worker's own run is not compared: it asks the server its queries
//! while it runs, which a pipe does not answer. What it leaves is: the
//! dispatch in its handle's answer, and the prefetch and handle of the
//! action it named or failed into, which nobody asked for, as a cron's.
//!
//! A packed file is put in the server's store as a page puts one there
//! (`photos_send`), so that the CALLs name it as a file the server
//! vouches for: what a handle is told of it, the file as a render's
//! answer, and its deletion are compared like any other answer.
//!
//! It fails when nothing was compared, when a CALL of any kind differs,
//! and when an action, or a status one can answer with, was never
//! recorded: what was not tried is not known to agree.

const std = @import("std");
const assert = std.debug.assert;
const builtin = @import("builtin");
const stdx = @import("stdx");

const Shell = @import("shell.zig");
const failure_record = @import("dte/failure_record.zig");
const failures_command = @import("failures_command.zig");
const project_tests = @import("project_tests.zig");
const protocol = @import("dte/protocol.zig");
const replay_command = @import("replay_command.zig");

const HandlersProcess = replay_command.HandlersProcess;
const ProjectServer = project_tests.ProjectServer;

const adapter_folder: []const u8 = @import("test_options").adapter_folder;
const adapter_app: []const u8 = @import("test_options").adapter_app;

const first_app = "examples/first-app";
const actions_more = "src/testdata/adapter_replay";
const photos_migration = "migrations/0004_add_photos.sql";

/// The random requests: some forty of each kind, a few seconds on a
/// server.
const requests_random = 300;

/// The most bytes of a file read here.
const file_size_max = 4 * 1024 * 1024;

/// The adapter whose answers were recorded, `reference.json`: the
/// command that answers its CALLs, run in the application's folder.
const Reference = struct {
    replay: []const u8,

    fn read(arena: std.mem.Allocator) !Reference {
        const path = actions_more ++ "/reference.json";
        const text = try std.fs.cwd().readFileAlloc(arena, path, file_size_max);
        return std.json.parseFromSliceLeaky(Reference, arena, text, .{});
    }
};

/// What is read of an `adapter.json`: the command that answers CALLs over
/// a pipe, run under `sh -c` in the application's folder.
fn replay_command_read(arena: std.mem.Allocator, folder: []const u8) ![]const u8 {
    const path = try std.fs.path.join(arena, &.{ folder, "adapter.json" });
    const text = try std.fs.cwd().readFileAlloc(arena, path, file_size_max);
    const Said = struct { commands: struct { replay: []const u8 } };
    const said = try std.json.parseFromSliceLeaky(Said, arena, text, .{
        .ignore_unknown_fields = true,
    });
    if (said.commands.replay.len == 0) return error.AdapterHasNoReplay;
    return said.commands.replay;
}

/// What of a CALL's kind and action was compared.
const Kind = enum {
    /// A request of one trip: route, prefetch, handle and render.
    one_trip,
    /// The first of two: route and prefetch.
    first_trip,
    /// The second of two: handle and render. Also the handle nobody
    /// asked for: a cron's, and that of an action a worker named.
    second_trip,
    /// What such a handle is to be given: its prefetch.
    submitted,
};

const Recorded = struct {
    header: failure_record.SlotHeader,
    frames: []const u8,
    kind: Kind,
    /// The action, or "" for an address that is no action's.
    action: []const u8,
    /// What it answered with: a handle's status, or the RESULT's flag.
    outcome: []const u8,

    fn call(recorded: *const Recorded) []const u8 {
        return recorded.frames[0..recorded.header.call_len];
    }

    fn answer(recorded: *const Recorded) []const u8 {
        return recorded.frames[recorded.header.call_len..];
    }
};

test "adapter replay: every CALL the TypeScript application answered, answered the same" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    const arena = shell.arena.allocator();
    const command = try replay_command_read(arena, adapter_folder);
    const reference = try Reference.read(arena);

    const project = try project_make(shell);
    defer std.fs.cwd().deleteTree(project) catch {};

    {
        var server = try ProjectServer.start(shell, project);
        defer server.stop();

        try server.wait_until_serving();
        const people: People = .{ .server = &server, .build = try build_read(&server) };
        try app_tests_play(&people);
        try requests_known_send(&people);
        try requests_random_send(&people);
        // The runs of the workers and of the cron, which no request
        // waits for. What did not end by now is not recorded, and fails
        // below as an action never recorded.
        std.time.sleep(2 * std.time.ns_per_s);
    }

    const names = try names_read(shell, project);
    const records = try records_read(shell, project, names);
    try coverage_check(shell, project, records);

    try std.testing.expect(records.len > 0);
    try records_compare(shell, project, &reference, command, records);
    counts_say(records);
    try pages_say(records);
}

// =====================================================================
// The recording
// =====================================================================

/// The TypeScript application, scaffolded and its files copied over: a
/// folder of its own under the build's cache.
fn project_make(shell: *Shell) ![]const u8 {
    const project = try project_tests.project_new(shell);
    errdefer std.fs.cwd().deleteTree(project) catch {};

    var target = try std.fs.openDirAbsolute(project, .{});
    defer target.close();

    for ([_][]const u8{ "src", "migrations" }) |folder| {
        try target.deleteTree(folder);
        try target.makeDir(folder);
    }
    for ([_][2][]const u8{
        .{ first_app, "src" },    .{ first_app, "migrations" },
        .{ actions_more, "src" }, .{ actions_more, "migrations" },
    }) |from| {
        const path = try shell.fmt("{s}/{s}", .{ from[0], from[1] });
        var source = try std.fs.cwd().openDir(path, .{ .iterate = true });
        defer source.close();

        var entries = source.iterate();
        while (try entries.next()) |entry| {
            assert(entry.kind == .file);
            const name = try shell.fmt("{s}/{s}", .{ from[1], entry.name });
            try source.copyFile(entry.name, target, name, .{});
        }
    }
    const cwd = std.fs.cwd();
    // The first app's tables, and the one the actions here add.
    const arena = shell.arena.allocator();
    const tables = try cwd.readFileAlloc(arena, first_app ++ "/schema.sql", file_size_max);
    const added_path = actions_more ++ "/" ++ photos_migration;
    const added = try cwd.readFileAlloc(arena, added_path, file_size_max);
    const schema = try std.mem.concat(arena, u8, &.{ tables, "\n", added });
    try target.writeFile(.{ .sub_path = "schema.sql", .data = schema });
    // The actions' numbers, which both applications are built with.
    try cwd.copyFile(actions_more ++ "/operations.json", target, "operations.json", .{});
    return project;
}

/// Who sends the requests: as the browser's engine sends an action's
/// call, or as a browser goes to an address.
const People = struct {
    server: *const ProjectServer,
    /// The engine's build, which each of its calls states.
    build: []const u8,

    const From = enum { engine, navigation };

    /// A request by whom `cookie` names, null for a new visitor; it is
    /// then whom the answer names. What is answered is not checked here:
    /// it is recorded.
    fn send(
        people: *const People,
        from: From,
        method: std.http.Method,
        target: []const u8,
        payload: ?[]const u8,
        cookie: *?[]const u8,
    ) !void {
        const shell = people.server.shell;
        const arena = shell.arena.allocator();
        var headers: stdx.BoundedArrayType(std.http.Header, 3) = .{};
        if (from == .engine) {
            const page = "0123456789abcdef0123456789abcdef 7";
            headers.push(.{ .name = "Engine-Request", .value = page });
            headers.push(.{ .name = "Engine-Build", .value = people.build });
        }
        if (cookie.*) |value| headers.push(.{
            .name = "Cookie",
            .value = try shell.fmt(cookie_name ++ "{s}", .{value}),
        });

        var client = std.http.Client{ .allocator = arena };
        defer client.deinit();

        const url = try shell.fmt("http://127.0.0.1:{d}{s}", .{ people.server.port, target });
        var header_buffer: [16 * 1024]u8 = undefined;
        var request = try client.open(method, try std.Uri.parse(url), .{
            .server_header_buffer = &header_buffer,
            .extra_headers = headers.slice(),
            .keep_alive = false,
        });
        defer request.deinit();

        if (payload) |body| request.transfer_encoding = .{ .content_length = body.len };
        try request.send();
        if (payload) |body| try request.writeAll(body);
        try request.finish();
        try request.wait();
        _ = try request.reader().readAllAlloc(arena, file_size_max);

        var answered = request.response.iterateHeaders();
        while (answered.next()) |header| {
            if (!std.ascii.eqlIgnoreCase(header.name, "set-cookie")) continue;
            if (!std.mem.startsWith(u8, header.value, cookie_name)) continue;
            const value = header.value[cookie_name.len..];
            const end = std.mem.indexOfScalar(u8, value, ';') orelse value.len;
            cookie.* = try arena.dupe(u8, value[0..end]);
        }
    }

    const cookie_name = "__Host-visit_id=";
};

/// The engine's build, out of the address of its file in the page: the
/// first request there is, so the page of no items too.
fn build_read(server: *const ProjectServer) ![]const u8 {
    const page = try server.request(.GET, "/", null);
    try page.expect_ok();
    const address = "/engine-";
    const at = std.mem.indexOf(u8, page.body, address) orelse return error.PageHasNoEngine;
    return page.body[at + address.len ..][0..32];
}

const id_milk = "0000000000000000000000000000a001";

/// The application's own tests, and how many requests are in each.
const app_tests = [_]struct { []const u8, u32 }{
    .{ "one_vote.test", 4 },
    .{ "pasted_name.test", 2 },
};

/// Play the application's own tests, every one there is.
fn app_tests_play(people: *const People) !void {
    var folder = try std.fs.cwd().openDir(first_app ++ "/tests", .{ .iterate = true });
    defer folder.close();

    var files: u32 = 0;
    var entries = folder.iterate();
    while (try entries.next()) |_| files += 1;
    try std.testing.expectEqual(app_tests.len, files);

    for (app_tests) |app_test| {
        const name, const requests = app_test;
        try std.testing.expectEqual(requests, try app_test_play(people, name));
    }
}

/// Play one: each line of a request, `ann POST /items/$milk {...}` or
/// `bob GET /`. What it answers is not checked here, `kissly check` does
/// that: here it is recorded. How many were sent is returned.
fn app_test_play(people: *const People, name: []const u8) !u32 {
    const shell = people.server.shell;
    const path = try shell.fmt("{s}/tests/{s}", .{ first_app, name });
    const text = try std.fs.cwd().readFileAlloc(shell.arena.allocator(), path, file_size_max);
    var cookies = std.StringHashMap(?[]const u8).init(shell.arena.allocator());
    var played: u32 = 0;
    var lines = std.mem.tokenizeScalar(u8, text, '\n');
    while (lines.next()) |line| {
        const person, const asked = stdx.cut(line, " ") orelse continue;
        const method_name, const words = stdx.cut(asked, " ") orelse continue;
        const method: std.http.Method = if (std.mem.eql(u8, method_name, "POST"))
            .POST
        else if (std.mem.eql(u8, method_name, "GET"))
            .GET
        else
            continue;
        const target_end = std.mem.indexOfScalar(u8, words, ' ') orelse words.len;
        const target = try std.mem.replaceOwned(
            u8,
            shell.arena.allocator(),
            words[0..target_end],
            "$milk",
            id_milk,
        );
        const body = std.mem.trim(u8, words[target_end..], " ");
        const cookie = try cookies.getOrPutValue(person, null);
        if (method == .GET) {
            assert(body.len == 0);
            try people.send(.navigation, .GET, target, null, cookie.value_ptr);
        } else {
            try people.send(.engine, .POST, target, body, cookie.value_ptr);
        }
        played += 1;
    }
    return played;
}

/// Names of items: with what a string of JSON escapes and what it does
/// not, the characters no page may hold, DEL (U+007F) too, characters of
/// each length, and the two ends of the length rule.
const item_names = [_][]const u8{
    "Milk",
    "a \"quoted\" name \\ and a slash /",
    "<b>&amp;</b> </script>",
    "caf\u{e9} \u{20ac} \u{2028}\u{2029} \u{1f600}",
    " spaces around ",
    "a tab\t, a line\n, and \u{1}",
    "Oat\u{7f}milk\u{7}",
    "\u{7f}",
    "",
    "   ",
    "x" ** 100,
    "x" ** 101,
    "\u{1f600}" ** 50,
    "\u{1f600}" ** 51,
};

/// Accounts that are none, most of them ids that are none, which each
/// adapter tells from an id by itself.
const sign_in_bodies_bad = [_][]const u8{
    "",
    "no",
    "{}",
    "[]",
    "{\"account\":5}",
    "{\"account\":\"\"}",
    "{\"account\":\"B3\"}",
    "{\"account\":\"0000000000000000000000000000000G\"}",
    "{\"account\":\"00000000000000000000000000000000\"}",
    "{\"account\":\"00000000-0000-0000-0000-000000000000\"}",
    "{\"account\":\"-\"}",
    "{\"account\":\"" ++ "a" ** 31 ++ "\"}",
    "{\"account\":\"" ++ "a" ** 33 ++ "\"}",
    "{\"account\":\"" ++ "A" ** 32 ++ "\"}",
    "{\"account\":\"" ++ "a" ** 15 ++ "_" ++ "a" ** 16 ++ "\"}",
    "{\"account\":\"+" ++ "a" ** 31 ++ "\"}",
    "{\"account\":\" " ++ "a" ** 32 ++ "\"}",
    // Longer than what is told of it, cut inside a character or beside one.
    "{\"account\":\"" ++ "a" ** 100 ++ "\"}",
    "{\"account\":\"" ++ "a" ** 63 ++ "\u{e9}\"}",
    "{\"account\":\"" ++ "a" ** 62 ++ "\u{e9}b\"}",
    "{\"account\":\"" ++ "a" ** 61 ++ "\u{1f600}\"}",
};

/// One that is an id, with its dashes and without.
const sign_in_bodies_same = [_][]const u8{
    "{\"account\":\"" ++ id_milk ++ "\"}",
    "{\"account\":\"" ++ id_milk[0..8] ++ "-" ++ id_milk[8..12] ++ "-" ++ id_milk[12..] ++
        "\"}",
};

const votes_queries = [_][]const u8{
    "",
    "?most=1",
    "?most=2",
    "?most=3",
    "?most=",
    "?most=%35",
    "?other=%ff&most=4",
    "?most=6",
    "?most=x",
    "?most=1&most=2",
    "?most=11",
    "?Most=1",
};

/// The items there are: more than one page of `browse_items` holds, so
/// that some pages have a next one and some do not.
const items_known = 24;

/// One of each request there is a list of, so that each status of each
/// action is had whatever the seed.
fn requests_known_send(people: *const People) !void {
    const shell = people.server.shell;
    // Who has voted for nothing.
    var cookie: ?[]const u8 = null;
    for (votes_queries) |query| {
        try people.send(.engine, .GET, try shell.fmt("/votes{s}", .{query}), null, &cookie);
    }
    for (item_names, 1..) |name, item| {
        const target = try shell.fmt("/items/{x:0>32}", .{item});
        try people.send(.engine, .POST, target, try create_body(shell, name), &cookie);
    }
    // Signed in, and signed in already.
    for (sign_in_bodies_same) |body| {
        try people.send(.engine, .POST, "/sign-in", body, &cookie);
    }
    for (sign_in_bodies_bad) |body| {
        try people.send(.engine, .POST, "/sign-in", body, &cookie);
    }
    const nothing = "/items/0000000000000000000000000000dead/votes";
    try people.send(.engine, .POST, nothing, "", &cookie);
    // Nobody has voted yet, so each count fails, its failed action
    // starts it again, and that one names its action.
    for ([_]u32{ 1, 2, 3, 0xdead }) |item| {
        const target = try shell.fmt("/items/{x:0>32}/tally", .{item});
        try people.send(.engine, .POST, target, "", &cookie);
    }
    try photos_send(people, &cookie);
}

/// A file in the store, as a page's `pack` puts it there, and each
/// answer of the actions that keep its name, show it and remove it.
fn photos_send(people: *const People, cookie: *?[]const u8) !void {
    const shell = people.server.shell;
    const bytes = "a photo of the test\n";
    const visitor: std.http.Header = .{
        .name = "Cookie",
        .value = try shell.fmt(People.cookie_name ++ "{s}", .{cookie.*.?}),
    };
    const json: std.http.Header = .{ .name = "Content-Type", .value = "application/json" };
    const asked = try people.server.request_headers(.POST, "/engine-pack", try shell.fmt(
        "{{\"size\":{d},\"type\":\"text/plain\",\"public\":false}}",
        .{bytes.len},
    ), &.{ visitor, json });
    try asked.expect_ok();
    const put = try people.server.request_headers(.PUT, try field(asked.body, "put"), bytes, &.{
        .{ .name = "Content-Type", .value = "text/plain" },
        .{ .name = "Content-Encoding", .value = "identity" },
        .{ .name = "If-None-Match", .value = "*" },
    });
    try put.expect_ok();
    const done = try people.server.request_headers(.POST, "/engine-pack/done", try shell.fmt(
        "{{\"pass\":\"{s}\"}}",
        .{try field(asked.body, "pass")},
    ), &.{ visitor, json });
    try done.expect_ok();
    const named = try shell.fmt("{{\"photo\":\"{s}\"}}", .{try field(done.body, "name")});

    const photo = "/items/" ++ id_milk ++ "/photo";
    // Kept, kept already, and a text that is no file.
    try people.send(.engine, .POST, photo, named, cookie);
    try people.send(.engine, .POST, photo, named, cookie);
    try people.send(.engine, .POST, photo, "{\"photo\":\"/photos/x.txt\"}", cookie);
    const none = "/items/0000000000000000000000000000dead/photo";
    for ([_][]const u8{ photo, none }) |target| {
        try people.send(.navigation, .GET, target, null, cookie);
    }
    // Removed, and removed already.
    for (0..2) |_| try people.send(.engine, .POST, photo ++ "/drop", "", cookie);
}

/// A field of a small JSON answer, which holds no escape.
fn field(answer: []const u8, comptime name: []const u8) ![]const u8 {
    const before = "\"" ++ name ++ "\":\"";
    const start = (std.mem.indexOf(u8, answer, before) orelse return error.AnswerHasNoField) +
        before.len;
    const end = std.mem.indexOfScalarPos(u8, answer, start, '"') orelse
        return error.AnswerHasNoField;
    return answer[start..end];
}

fn create_body(shell: *Shell, name: []const u8) ![]const u8 {
    return std.json.stringifyAlloc(shell.arena.allocator(), .{ .name = name }, .{});
}

/// Requests by people of whom the server knows some, to every action.
fn requests_random_send(people: *const People) !void {
    var prng = stdx.PRNG.from_seed_testing();
    const shell = people.server.shell;
    var cookies: [4]?[]const u8 = @splat(null);
    for (1..items_known + 1) |item| {
        const target = try shell.fmt("/items/{x:0>32}", .{item});
        try people.send(.engine, .POST, target, "{\"name\":\"One of many\"}", &cookies[0]);
    }
    const Request = enum { list, browse, create, vote, votes, sign_in, sign_in_bad, nowhere };
    for (0..requests_random) |_| {
        const item = prng.int_inclusive(u32, items_known);
        const cookie = &cookies[prng.index(cookies)];
        const asked = prng.enum_uniform(Request);
        const method: std.http.Method, const target: []const u8, const body: ?[]const u8 =
            switch (asked) {
                .list => .{ .GET, "/", null },
                .browse => .{ .GET, if (prng.boolean()) "/browse" else try shell.fmt(
                    "/browse?before={d}&before_id={x:0>32}",
                    .{ prng.int(u32), item },
                ), null },
                .create => .{
                    .POST,
                    try shell.fmt("/items/{x:0>32}", .{
                        prng.range_inclusive(u32, 1, items_known),
                    }),
                    try create_body(shell, item_names[prng.index(item_names)]),
                },
                // Number 0 is no id, which no route takes.
                .vote => .{ .POST, try shell.fmt("/items/{x:0>32}/votes", .{
                    if (prng.chance(stdx.PRNG.ratio(1, 6))) 0xdead else item,
                }), "" },
                .votes => .{
                    .GET,
                    try shell.fmt("/votes{s}", .{votes_queries[prng.index(votes_queries)]}),
                    null,
                },
                .sign_in => .{ .POST, "/sign-in", try shell.fmt("{{\"account\":\"{x:0>32}\"}}", .{
                    0xac0 + prng.int_inclusive(u32, 1),
                }) },
                .sign_in_bad => .{
                    .POST, "/sign-in", sign_in_bodies_bad[prng.index(sign_in_bodies_bad)],
                },
                .nowhere => .{ .GET, "/nowhere", null },
            };
        const from: People.From = switch (asked) {
            .list, .browse, .nowhere => .navigation,
            else => .engine,
        };
        try people.send(from, method, target, body, cookie);
    }
}

// =====================================================================
// What was recorded
// =====================================================================

/// The name of each action, by its number.
fn names_read(shell: *Shell, project: []const u8) !std.AutoArrayHashMap(u16, []const u8) {
    const arena = shell.arena.allocator();
    const path = try shell.fmt("{s}/operations.json", .{project});
    const text = try std.fs.cwd().readFileAlloc(arena, path, file_size_max);
    const Registry = std.json.ArrayHashMap(u16);
    const registry = try std.json.parseFromSliceLeaky(Registry, arena, text, .{});
    var names = std.AutoArrayHashMap(u16, []const u8).init(arena);
    for (registry.map.keys(), registry.map.values()) |name, number| try names.put(number, name);
    return names;
}

/// Every CALL the server recorded, oldest first, each with its answer.
fn records_read(
    shell: *Shell,
    project: []const u8,
    names: std.AutoArrayHashMap(u16, []const u8),
) ![]const Recorded {
    const arena = shell.arena.allocator();
    const path = try shell.fmt("{s}/site.db.failures", .{project});
    const file = try std.fs.cwd().openFile(path, .{});
    defer file.close();

    const source: failure_record.Target = .{ .file = file.handle };
    const slot_count = failure_record.file_header_read(source).?.slot_count;
    var records = std.ArrayList(Recorded).init(arena);
    var header: failure_record.SlotHeader = undefined;
    for (0..slot_count) |index| {
        const slot: u32 = @intCast(index);
        const read = failure_record.slot_header_read(source, slot_count, slot, &header);
        if (read != .valid) continue;
        // Each has a CALL and its answer: nothing here ends a process, or
        // is too slow for one.
        // But a worker's run that failed: no CALL of it is kept, and what
        // it ended in was recorded as its failed action's CALLs.
        if (header.dispatch_op != 0 and header.call_len == 0) continue;
        if (header.call_len == 0 or header.answer_len == 0) {
            std.debug.print("a record with no answer: {s}\n", .{header.text()});
            return error.RecordHasNoAnswer;
        }
        const buffer = try arena.create([failure_record.frames_size]u8);
        const frames = failures_command.frames_checked(
            source,
            slot_count,
            slot,
            &header,
            buffer,
        ) orelse return error.RecordDamaged;
        try records.append(try recorded_of(header, frames, names));
    }
    // The ring was not filled, so nothing recorded was written over.
    try std.testing.expect(records.items.len < slot_count);
    std.sort.insertion(Recorded, records.items, {}, struct {
        fn before(_: void, a: Recorded, b: Recorded) bool {
            return a.header.sequence < b.header.sequence;
        }
    }.before);
    return records.items;
}

/// A CALL's args, after `[tag: u8][request_id: u64][name_len: u16][name]`.
fn call_args(call: []const u8) []const u8 {
    const name = failures_command.call_function(call);
    assert(name.len > 0);
    return call[11 + name.len ..];
}

fn recorded_of(
    header: failure_record.SlotHeader,
    frames: []const u8,
    names: std.AutoArrayHashMap(u16, []const u8),
) !Recorded {
    var recorded: Recorded = .{
        .header = header,
        .frames = frames,
        .kind = undefined,
        .action = "",
        .outcome = undefined,
    };
    const call = recorded.call();
    const function = failures_command.call_function(call);
    const args = call_args(call)[protocol.operation_context_size..];
    const frame = protocol.parse_sidecar_frame(recorded.answer()) orelse return error.NoResult;
    const result = protocol.parse_result_payload(frame.payload) orelse return error.NoResult;
    recorded.outcome = @tagName(result.flag);

    if (std.mem.eql(u8, function, "handle_render")) {
        const number = std.mem.readInt(u16, args[0..2], .big);
        recorded.action = names.get(number) orelse return error.ActionUnknown;
        const route_size = std.mem.readInt(u16, args[18..20], .big);
        recorded.kind = if (route_size > 0) .one_trip else .second_trip;
        if (result.flag == .success) {
            recorded.outcome = result.data[2..][0..std.mem.readInt(u16, result.data[0..2], .big)];
        }
        return recorded;
    }
    if (std.mem.eql(u8, function, "submitted_prefetch")) {
        const number = std.mem.readInt(u16, args[0..2], .big);
        recorded.action = names.get(number) orelse return error.ActionUnknown;
        recorded.kind = .submitted;
        return recorded;
    }
    if (!std.mem.eql(u8, function, "route_prefetch")) return error.CallOfNoRequest;
    recorded.kind = .first_trip;
    const number = switch (result.flag) {
        .success => std.mem.readInt(u16, result.data[0..2], .big),
        .route_declined => std.mem.readInt(u16, result.data[1..3], .big),
        // Which action is not said, and nothing is sent here that fails a
        // first trip.
        else => return error.FirstTripFailed,
    };
    if (number > 0) recorded.action = names.get(number) orelse return error.ActionUnknown;
    return recorded;
}

/// Each action of the TypeScript application was recorded, with each of
/// the statuses the build found in it.
fn coverage_check(shell: *Shell, project: []const u8, records: []const Recorded) !void {
    const arena = shell.arena.allocator();
    const path = try shell.fmt("{s}/framework/manifest.json", .{project});
    const text = try std.fs.cwd().readFileAlloc(arena, path, file_size_max);
    const Manifest = struct {
        annotations: []const struct {
            phase: []const u8,
            operation: []const u8,
            statuses: []const []const u8 = &.{},
        },
    };
    const manifest = try std.json.parseFromSliceLeaky(Manifest, arena, text, .{
        .ignore_unknown_fields = true,
    });
    for (records) |*record| {
        if (!std.mem.eql(u8, record.outcome, @tagName(protocol.ResultFlag.failure))) continue;
        std.debug.print("a request failed when it was recorded: .{s}\n", .{record.action});
        return error.RecordedFailure;
    }
    var statuses: u32 = 0;
    var missing: u32 = 0;
    for (manifest.annotations) |annotation| {
        for (annotation.statuses) |status| {
            statuses += 1;
            for (records) |*record| {
                if (!std.mem.eql(u8, record.action, annotation.operation)) continue;
                if (std.mem.eql(u8, record.outcome, status)) break;
            } else {
                std.debug.print("never recorded: .{s} answering `{s}`\n", .{
                    annotation.operation, status,
                });
                missing += 1;
            }
        }
    }
    try std.testing.expect(statuses > 0);
    try std.testing.expectEqual(0, missing);
}

// =====================================================================
// The comparison
// =====================================================================

/// Give each CALL to both, and hold each answer to what was recorded, or
/// where nothing was, the adapter's to the reference's. Every difference
/// is counted and shown.
fn records_compare(
    shell: *Shell,
    project: []const u8,
    reference: *const Reference,
    command: []const u8,
    records: []const Recorded,
) !void {
    const arena = shell.arena.allocator();
    var recorder = try Answerer.start(shell, project, reference.replay);
    defer recorder.stop();

    var adapter = try Answerer.start(shell, adapter_app, command);
    defer adapter.stop();

    // Of one application, and one protocol.
    try std.testing.expectEqual(recorder.registry_checksum, adapter.registry_checksum);

    var asked_again: u32 = 0;
    var rerouted_count: u32 = 0;
    var different: u32 = 0;
    // Of the reference's own replay, from what was recorded.
    var other: u32 = 0;
    for (records) |*record| {
        const call = record.call();
        different += try answers_same(arena, record, call, record.answer(), &adapter);
        other += try answers_same(arena, record, call, record.answer(), &recorder);
        if (record.kind != .one_trip) continue;
        const again = try first_trip_of(arena, record.call());
        different += try answers_same(arena, record, again, try recorder.answer(again), &adapter);
        asked_again += 1;
        const other_params = try params_changed(arena, record.call());
        const rerouted = try recorder.answer(other_params);
        different += try answers_same(arena, record, other_params, rerouted, &adapter);
        rerouted_count += @intFromBool(rerouted[0] == @intFromEnum(protocol.CallTag.result) and
            rerouted[9] == @intFromEnum(protocol.ResultFlag.rerouted));
    }
    std.debug.print("the adapter's answers and the recorded ones: {d} CALLs, and the " ++
        "reference's: {d} asked again as the first of two trips, {d} rerouted for other " ++
        "parameters; {d} different\n", .{ records.len, asked_again, rerouted_count, different });
    try std.testing.expect(rerouted_count > 0);

    try std.testing.expectEqual(0, different);
    try std.testing.expectEqual(0, other);
}

/// 0 when the adapter answers `call` with the bytes expected, and 1, the
/// difference shown, when not.
fn answers_same(
    arena: std.mem.Allocator,
    record: *const Recorded,
    call: []const u8,
    expected: []const u8,
    adapter: *Answerer,
) !u32 {
    const actual = try adapter.answer(call);
    if (std.mem.eql(u8, expected, actual)) return 0;
    const function = failures_command.call_function(call);
    std.debug.print("different: {s} of .{s}, recorded as {s}\n", .{
        function, record.action, record.outcome,
    });
    const version = protocol.protocol_version;
    const expected_read = try failures_command.answer_decode(arena, function, expected, version);
    const actual_read = try failures_command.answer_decode(arena, function, actual, version);
    // "recorded" is the reference's, and "now" the adapter's.
    const out = std.io.getStdErr().writer();
    _ = try failures_command.answers_compare(out, &expected_read, &actual_read);
    return 1;
}

/// `route_prefetch` for the request a CALL of one trip holds.
fn first_trip_of(arena: std.mem.Allocator, call: []const u8) ![]const u8 {
    const args = call_args(call);
    const size = protocol.operation_context_size;
    var pos: usize = size + 2 + 16;
    const route = sized_take(args, &pos);
    _ = sized_take(args, &pos); // The parameters of the reads.
    const body = sized_take(args, &pos);
    assert(route.len > 1);

    var first = std.ArrayList(u8).init(arena);
    const w = first.writer();
    try w.writeAll(call[0..9]);
    const name = "route_prefetch";
    try w.writeInt(u16, name.len, .big);
    try w.writeAll(name);
    try w.writeAll(args[0..size]);
    try w.writeByte(route[0]);
    try w.writeInt(u16, @intCast(route.len - 1), .big);
    try w.writeAll(route[1..]);
    try w.writeInt(u16, @intCast(body.len), .big);
    try w.writeAll(body);
    return first.items;
}

/// A CALL of one trip whose reads were given other parameters than the
/// prefetch asks for: `rerouted`, or declined by its route. The server
/// predicts these actions right, so none was recorded.
fn params_changed(arena: std.mem.Allocator, call: []const u8) ![]const u8 {
    const changed = try arena.dupe(u8, call);
    const args = call_args(call);
    var pos: usize = protocol.operation_context_size + 2 + 16;
    _ = sized_take(args, &pos); // The route.
    const params = sized_take(args, &pos);
    assert(params.len > 0);
    const params_end = call.len - args.len + pos;
    changed[params_end - 1] ^= 1;
    return changed;
}

/// `[len: u16 BE][bytes]`, at `pos`.
fn sized_take(bytes: []const u8, pos: *usize) []const u8 {
    const size = std.mem.readInt(u16, bytes[pos.*..][0..2], .big);
    defer pos.* += 2 + size;

    return bytes[pos.* + 2 ..][0..size];
}

/// One replay process that is given CALLs one after another.
const Answerer = struct {
    process: HandlersProcess,
    deadline: replay_command.Deadline,
    /// Of the actions' names and numbers, as its READY says.
    registry_checksum: u32,

    /// For all of them: a process that hangs is killed, and the test says
    /// so.
    const time_max_ms = 180_000;

    fn start(shell: *Shell, folder: []const u8, command: []const u8) !Answerer {
        const run = try shell.fmt("cd '{s}' && exec {s}", .{ folder, command });
        var answerer: Answerer = .{
            .process = try HandlersProcess.start(shell.gpa, run, .held_back),
            .deadline = try replay_command.Deadline.start(time_max_ms),
            .registry_checksum = undefined,
        };
        errdefer answerer.stop();

        const ready = protocol.parse_ready_frame(try answerer.receive()) orelse
            return error.NoReady;
        if (ready.version != protocol.protocol_version) return error.OtherProtocol;
        answerer.registry_checksum = ready.registry_checksum;
        return answerer;
    }

    fn stop(answerer: *Answerer) void {
        _ = answerer.process.end() catch {};
    }

    /// The bytes are the process's until the next CALL.
    fn answer(answerer: *Answerer, call: []const u8) ![]const u8 {
        switch (try answerer.process.call_send(call, &answerer.deadline)) {
            .sent => {},
            .late => return error.AdapterLate,
        }
        return answerer.receive();
    }

    fn receive(answerer: *Answerer) ![]const u8 {
        return switch (try answerer.process.frame_receive(&answerer.deadline)) {
            .frame => |frame| frame,
            .ended => error.AdapterEnded,
            .late => error.AdapterLate,
        };
    }
};

/// The CALLs compared, by kind, action and outcome.
fn counts_say(records: []const Recorded) void {
    for (records, 0..) |*record, index| {
        const earlier = for (records[0..index]) |*other| {
            if (alike(record, other)) break true;
        } else false;
        if (earlier) continue;
        var count: u32 = 0;
        for (records[index..]) |*other| count += @intFromBool(alike(record, other));
        std.debug.print("compared {d: >4}  {s: <11}  {s} {s}\n", .{
            count,
            @tagName(record.kind),
            if (record.action.len > 0) record.action else "(no action)",
            record.outcome,
        });
    }
    std.debug.print("compared {d} CALLs, all the same\n", .{records.len});
}

/// The page step is done for the adapter's language: of the recorded
/// answers, now known to be the adapter's too, those that hold a page have
/// the engine in its head. None at all would prove nothing.
fn pages_say(records: []const Recorded) !void {
    const engine = "<head><script src=/engine-";
    var pages: u32 = 0;
    for (records, 0..) |*record, index| {
        if (std.mem.indexOf(u8, record.answer(), "<head>") == null) continue;
        try std.testing.expect(std.mem.indexOf(u8, record.answer(), engine) != null);
        pages += 1;
        const earlier = for (records[0..index]) |*other| {
            if (alike(record, other)) break true;
        } else false;
        if (!earlier) std.debug.print("a page with the engine: {s}\n", .{record.action});
    }
    try std.testing.expect(pages > 0);
    std.debug.print("the build's page step is done for this adapter: its {d} pages are the " ++
        "recorded ones, compiled client code and engine included\n", .{pages});
}

fn alike(a: *const Recorded, b: *const Recorded) bool {
    return a.kind == b.kind and std.mem.eql(u8, a.action, b.action) and
        std.mem.eql(u8, a.outcome, b.outcome);
}
