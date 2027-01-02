//! Tests of the build from outside the compiler's application
//! (`compile_orchestrator.zig`), against a stand-in that keeps its rows in
//! memory as the application's tables are. The last one is against the
//! application itself, when one is running.

const std = @import("std");
const assert = std.debug.assert;
const testing = std.testing;

const facts = @import("compile").facts;
const limits = @import("compile").limits;
const orchestrator = @import("compile_orchestrator.zig");
const scan_test = @import("compile_facts_scan_test.zig");

const Source = orchestrator.Source;

/// The application as its rules say it is. What it is told to do wrong is
/// in the fields of `Faults`.
const StandIn = struct {
    arena: std.heap.ArenaAllocator,
    mutex: std.Thread.Mutex = .{},
    faults: Faults = .{},

    builds: std.StringHashMapUnmanaged(Build) = .empty,
    /// By the build, the text's hash and the part, `<id> <hash> <part>`.
    pieces: std.StringHashMapUnmanaged([]const u8) = .empty,
    /// By the text's hash: the build whose pieces were joined.
    texts: std.StringHashMapUnmanaged([]const u8) = .empty,
    /// By the path and the text's hash: the hash of the facts.
    readings: std.StringHashMapUnmanaged([]const u8) = .empty,

    /// Requests answered, whatever they were told.
    requests: u32 = 0,
    /// Requests being answered, and the most there were.
    active: std.atomic.Value(u32) = .init(0),
    active_max: std.atomic.Value(u32) = .init(0),
    pieces_ok: u32 = 0,
    pieces_known: u32 = 0,
    saves_ok: u32 = 0,
    saves: u32 = 0,

    const Build = struct {
        files: u32,
        /// Each file named, as `readings` has it.
        named: std.ArrayListUnmanaged([]const u8) = .empty,
        sealed: bool = false,
    };

    const Faults = struct {
        made_by: u64 = 0,
        /// Requests carried before nothing is carried any more.
        sends_max: u32 = std.math.maxInt(u32),
        /// Saves that find a piece missing.
        pieces_lost: u32 = 0,
        /// Saves that find the pieces of the facts' text wrong.
        facts_wrong: u32 = 0,
        /// Every save finds other facts than the sender's.
        facts_other: bool = false,
        /// Texts checked that find a piece missing.
        texts_lost: u32 = 0,
        /// Pieces of a source that are kept with another first byte.
        pieces_wrong: u32 = 0,
        /// Saves that are forgotten once they were answered `ok`.
        readings_lost: u32 = 0,
        answer: ?[]const u8 = null,
    };

    fn init() StandIn {
        return .{ .arena = std.heap.ArenaAllocator.init(testing.allocator) };
    }

    fn deinit(app: *StandIn) void {
        app.arena.deinit();
    }

    fn sender(app: *StandIn) orchestrator.Sender {
        return .{ .context = app, .send_fn = send };
    }

    fn send(
        context: *anyopaque,
        arena: std.mem.Allocator,
        method: orchestrator.Method,
        path: []const u8,
        body: []const u8,
    ) error{ SendFailed, OutOfMemory }![]const u8 {
        const app: *StandIn = @ptrCast(@alignCast(context));
        const active = app.active.fetchAdd(1, .monotonic) + 1;
        defer _ = app.active.fetchSub(1, .monotonic);

        _ = app.active_max.fetchMax(active, .monotonic);

        app.mutex.lock();
        defer app.mutex.unlock();

        if (app.faults.sends_max == 0) return error.SendFailed;
        app.faults.sends_max -= 1;
        app.requests += 1;
        assert(method == .POST);
        const said = app.faults.answer orelse
            app.answer(path, body) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => std.debug.panic("a body that no action reads: {s}", .{@errorName(err)}),
        };
        return std.fmt.allocPrint(arena, "<p id=\"answer\">{s}</p>", .{said});
    }

    fn answer(app: *StandIn, path: []const u8, body: []const u8) ![]const u8 {
        const arena = app.arena.allocator();
        var words = std.mem.tokenizeScalar(u8, path, '/');
        assert(std.mem.eql(u8, words.next().?, "builds"));
        const id = words.next().?;
        const action = words.next() orelse {
            const sent = try parse(struct { files: u32, zig: u8 }, arena, body);
            try testing.expect(!app.builds.contains(id));
            try app.builds.put(arena, try arena.dupe(u8, id), .{ .files = sent.files });
            const made_by = if (app.faults.made_by == 0) facts.made_by() else app.faults.made_by;
            return std.fmt.allocPrint(arena, "ok {d}", .{made_by});
        };
        const build = app.builds.getPtr(id).?;
        if (std.mem.eql(u8, action, "seal")) {
            try testing.expectEqualStrings("", body);
            return app.build_seal(build);
        }
        try testing.expect(!build.sealed);
        if (std.mem.eql(u8, action, "names")) {
            return app.names_answer(build, try parse(struct {
                files: []const [2][]const u8,
            }, arena, body));
        }
        if (std.mem.eql(u8, action, "pieces")) return app.piece_put(id, try parse(struct {
            text_hash: []const u8,
            part: u32,
            parts: u32,
            bytes: u32,
            text: []const u8,
        }, arena, body));
        if (std.mem.eql(u8, action, "texts")) return app.text_check(id, try parse(struct {
            text_hash: []const u8,
            bytes: u32,
            parts: u32,
        }, arena, body));
        assert(std.mem.eql(u8, action, "files"));
        return app.file_save(id, try parse(Saved, arena, body));
    }

    /// Strict, as the application's routes are: an unknown field is refused.
    fn parse(comptime T: type, arena: std.mem.Allocator, body: []const u8) !T {
        return std.json.parseFromSliceLeaky(T, arena, body, .{ .allocate = .alloc_always });
    }

    fn piece_put(app: *StandIn, id: []const u8, sent: anytype) ![]const u8 {
        const arena = app.arena.allocator();
        try testing.expectEqual(limits.parts_of(sent.bytes), sent.parts);
        try testing.expect(sent.part < sent.parts);
        const decoder = std.base64.standard.Decoder;
        const bytes = try arena.alloc(u8, try decoder.calcSizeForSlice(sent.text));
        try decoder.decode(bytes, sent.text);
        if (sent.part + 1 < sent.parts) try testing.expectEqual(limits.piece_bytes, bytes.len);
        // A source, whose facts begin with `[` instead.
        if (app.faults.pieces_wrong > 0 and bytes.len > 0 and bytes[0] != '[') {
            app.faults.pieces_wrong -= 1;
            bytes[0] ^= 1;
        }
        // As the application has it: a text of one piece is compared at once.
        if (sent.parts == 1 and !std.mem.eql(u8, &limits.hash_of(bytes), sent.text_hash)) {
            return "text_differs";
        }
        const key = try piece_key(arena, id, sent.text_hash, sent.part);
        if (app.pieces.get(key)) |there| {
            if (!std.mem.eql(u8, there, bytes)) return "piece_differs";
            app.pieces_known += 1;
            return "known";
        }
        try app.pieces.put(arena, key, bytes);
        app.pieces_ok += 1;
        return "ok";
    }

    fn piece_key(
        arena: std.mem.Allocator,
        id: []const u8,
        hash: []const u8,
        part: u32,
    ) ![]const u8 {
        return std.fmt.allocPrint(arena, "{s} {s} {d}", .{ id, hash, part });
    }

    fn text_check(app: *StandIn, id: []const u8, sent: anytype) ![]const u8 {
        const arena = app.arena.allocator();
        try testing.expectEqual(limits.parts_of(sent.bytes), sent.parts);
        if (app.texts.contains(sent.text_hash)) return "known";
        const text = try app.text_of(id, sent.text_hash, sent.parts) orelse
            return "pieces_missing";
        if (app.faults.texts_lost > 0) {
            app.faults.texts_lost -= 1;
            return "pieces_missing";
        }
        if (!std.mem.eql(u8, &limits.hash_of(text), sent.text_hash)) return "text_differs";
        try testing.expectEqual(sent.bytes, text.len);
        try app.texts.put(arena, sent.text_hash, try arena.dupe(u8, id));
        return "ok";
    }

    fn build_seal(app: *StandIn, build: *Build) []const u8 {
        if (build.sealed) return "exists";
        if (build.named.items.len < build.files) return "names_short";
        for (build.named.items) |key| if (!app.readings.contains(key)) return "files_missing";
        build.sealed = true;
        return "ok";
    }

    fn names_answer(app: *StandIn, build: *Build, sent: anytype) ![]const u8 {
        const arena = app.arena.allocator();
        try testing.expect(sent.files.len > 0);
        try testing.expect(sent.files.len <= limits.names_max);
        var said = std.ArrayList(u8).init(arena);
        try said.appendSlice("ok");
        for (sent.files, 0..) |named, place| {
            const key = try std.mem.join(arena, " ", &named);
            try build.named.append(arena, key);
            if (!app.readings.contains(key)) try said.writer().print(" {d}", .{place});
        }
        try testing.expect(build.named.items.len <= build.files);
        return said.items;
    }

    const Saved = struct {
        path: []const u8,
        text_hash: []const u8,
        bytes: u32,
        parts: u32,
        language: u8,
        facts_text_hash: []const u8,
        facts_parts: u32,
        facts_bytes: u32,
        facts_hash: []const u8,
    };

    /// A text whose pieces are all there, joined.
    fn text_of(app: *StandIn, id: []const u8, hash: []const u8, parts: u32) !?[]const u8 {
        const arena = app.arena.allocator();
        var text = std.ArrayList(u8).init(arena);
        for (0..parts) |part| {
            const key = try piece_key(arena, id, hash, @intCast(part));
            try text.appendSlice(app.pieces.get(key) orelse return null);
        }
        return text.items;
    }

    fn file_save(app: *StandIn, id: []const u8, sent: Saved) ![]const u8 {
        const arena = app.arena.allocator();
        app.saves += 1;
        if (app.faults.pieces_lost > 0) {
            app.faults.pieces_lost -= 1;
            return "pieces_missing";
        }
        if (!app.texts.contains(sent.text_hash)) return "pieces_missing";
        if (app.faults.facts_wrong > 0) {
            app.faults.facts_wrong -= 1;
            return "text_differs";
        }
        if (app.faults.facts_other) return "facts_differ";
        const text = try app.text_of(id, sent.facts_text_hash, sent.facts_parts) orelse
            return "pieces_missing";
        try testing.expectEqualStrings(sent.facts_text_hash, &limits.hash_of(text));
        try testing.expectEqual(sent.facts_bytes, text.len);

        var lists = std.ArrayList([]const u8).init(arena);
        var lines = std.mem.splitScalar(u8, text, '\n');
        while (lines.next()) |line| try lists.append(line);
        const file: facts.File = .{
            .path = sent.path,
            .language = @enumFromInt(sent.language),
            .bytes = sent.bytes,
            .text_hash = try std.fmt.parseInt(u128, sent.text_hash, 16),
            .made_by = facts.made_by(),
            .facts = try facts.json_read(arena, lists.items),
        };
        // Its own facts only: no plan is among them.
        try testing.expectEqual(file.facts.len, facts.facts_own(file.facts).len);
        const hash = try std.fmt.allocPrint(arena, "{x:0>32}", .{file.hash()});
        if (!std.mem.eql(u8, hash, sent.facts_hash)) return "facts_differ";

        const key = try std.mem.join(arena, " ", &.{ sent.path, sent.text_hash });
        if (app.readings.contains(key)) return "known";
        app.saves_ok += 1;
        if (app.faults.readings_lost > 0) {
            app.faults.readings_lost -= 1;
        } else {
            try app.readings.put(arena, key, hash);
        }
        return "ok";
    }
};

/// A project of Zig files, read as the scan reads one.
const Project = struct {
    arena: std.mem.Allocator,
    files: []const Source,
    reads: u32 = 0,
    /// Files whose facts were asked for.
    files_read: u32 = 0,

    fn read(
        context: *anyopaque,
        arena: std.mem.Allocator,
    ) error{ ReadFailed, OutOfMemory }![]const facts.File {
        const project: *Project = @ptrCast(@alignCast(context));
        project.reads += 1;
        project.files_read += @intCast(project.files.len);
        // A file with text has one fact, and a `plan` after it, which is not
        // its own.
        const read_files = try arena.alloc(facts.File, project.files.len);
        for (project.files, read_files) |source, *file| {
            const size: u32 = @intCast(source.text.len);
            const place: facts.Place = .{ .start = 0, .end = size, .line = 1, .action = "a" };
            var under = place;
            under.under = 0;
            const list: []const facts.Fact = if (size == 0) &.{} else try arena.dupe(facts.Fact, &.{
                facts.function_fact(place, .{
                    .name = source.path,
                    .body_start = @min(1, size),
                    .exported = true,
                    .asynchronous = false,
                    .expression = false,
                }),
                facts.plan_fact(under, .one_trip),
            });
            file.* = .{
                .path = source.path,
                .language = .zig,
                .bytes = size,
                .text_hash = std.fmt.parseInt(u128, &limits.hash_of(source.text), 16) catch
                    unreachable,
                .made_by = facts.made_by(),
                .facts = list,
            };
        }
        return read_files;
    }

    fn build(
        project: *Project,
        app: *StandIn,
        file_refused: *[]const u8,
    ) orchestrator.Error!orchestrator.Result {
        const result = try orchestrator.build(testing.allocator, &.{
            .files = project.files,
            .zig = .process,
            .reader = .{ .context = project, .read = read },
            .sender = app.sender(),
        }, file_refused);
        // The build it gives back is sealed, and no other was sealed for it.
        assert(app.builds.get(&result.build).?.sealed);
        return result;
    }
};

/// `count` small files, in the order of their paths.
fn project_small(arena: std.mem.Allocator, count: u32, beside: []const Source) !Project {
    const files = try arena.alloc(Source, count + beside.len);
    for (files[0..count], 0..) |*file, index| file.* = .{
        .path = try std.fmt.allocPrint(arena, "src/a{d:0>5}.zig", .{index}),
        .text = try std.fmt.allocPrint(arena, "const a = {d};\n", .{index}),
    };
    for (files[count..], beside) |*file, given| file.* = given;
    return .{ .arena = arena, .files = files };
}

test "compile orchestrator: a file is sent once, and never when it is known" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    var app = StandIn.init();
    defer app.deinit();

    var refused: []const u8 = "";
    // More than one request names, and more than are sent at once.
    var project = try project_small(arena, 2 * limits.names_max + 1, &.{});
    const first = try project.build(&app, &refused);
    try testing.expectEqual(301, first.named);
    try testing.expectEqual(301, first.sent);
    try testing.expectEqual(0, first.known);
    try testing.expectEqual(301, app.saves);
    try testing.expectEqual(2 * 301, app.pieces_ok);
    try testing.expectEqual(0, app.pieces_known);
    try testing.expectEqual(1, project.reads);
    try testing.expect(app.active_max.raw <= orchestrator.sending_max);

    // Nothing is sent, and nothing is read.
    const second = try project.build(&app, &refused);
    try testing.expectEqual(301, second.known);
    try testing.expectEqual(0, second.sent);
    try testing.expectEqual(301, app.saves);
    try testing.expectEqual(1, project.reads);
    try testing.expect(!std.mem.eql(u8, &first.build, &second.build));

    // One file changed, and one is new.
    const files = try arena.dupe(Source, project.files);
    files[170].text = "const changed = true;\n";
    var changed: Project = .{
        .arena = arena,
        .files = try std.mem.concat(arena, Source, &.{
            files, &.{.{ .path = "src/b.zig", .text = "" }},
        }),
    };
    const third = try changed.build(&app, &refused);
    try testing.expectEqual(300, third.known);
    try testing.expectEqual(2, third.sent);
    try testing.expectEqual(303, app.saves);
}

// What a build asks of the application and of the reader, counted: time is
// judged on a machine of its own, and these on every change. A number that
// grows is a build that became slower, and one that falls is written down.
test "compile orchestrator: how many requests a build is, and how many files it reads" {
    // A build's start and its seal.
    const build_requests = 2;
    // Of a file whose source and facts are a piece each: the source asked
    // for, sent, and hashed; its facts sent; the file saved.
    const file_requests = 5;
    for ([_]struct { files: u32, nothing_known: u32, one_changed: u32, nothing_changed: u32 }{
        .{ .files = 7, .nothing_known = 38, .one_changed = 8, .nothing_changed = 3 },
        .{ .files = 150, .nothing_known = 753, .one_changed = 8, .nothing_changed = 3 },
        // One more than a request names.
        .{ .files = 151, .nothing_known = 759, .one_changed = 9, .nothing_changed = 4 },
        .{ .files = 900, .nothing_known = 4508, .one_changed = 13, .nothing_changed = 8 },
    }) |case| {
        const names = try std.math.divCeil(u32, case.files, limits.names_max);
        const fixed = build_requests + names;
        try testing.expectEqual(case.nothing_known, fixed + case.files * file_requests);
        try testing.expectEqual(case.one_changed, fixed + file_requests);
        try testing.expectEqual(case.nothing_changed, fixed);

        var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena_state.deinit();

        const arena = arena_state.allocator();
        var app = StandIn.init();
        defer app.deinit();

        var refused: []const u8 = "";
        var project = try project_small(arena, case.files, &.{});
        _ = try project.build(&app, &refused);
        try testing.expectEqual(case.nothing_known, app.requests);
        try testing.expectEqual(case.files, project.files_read);

        const files = try arena.dupe(Source, project.files);
        files[case.files / 2].text = "const changed = true;\n";
        var changed: Project = .{ .arena = arena, .files = files };
        app.requests = 0;
        _ = try changed.build(&app, &refused);
        try testing.expectEqual(case.one_changed, app.requests);
        // All of them, for one: the reader is asked for a project, and not
        // for a file. It is 1 when it can be asked for one.
        try testing.expectEqual(case.files, changed.files_read);

        app.requests = 0;
        changed.files_read = 0;
        _ = try changed.build(&app, &refused);
        try testing.expectEqual(case.nothing_changed, app.requests);
        try testing.expectEqual(0, changed.files_read);
    }
}

test "compile orchestrator: a project with no file is a build" {
    var app = StandIn.init();
    defer app.deinit();

    var refused: []const u8 = "";
    var project: Project = .{ .arena = testing.allocator, .files = &.{} };
    const result = try project.build(&app, &refused);
    try testing.expectEqual(0, result.named);
    try testing.expectEqual(0, project.reads);
}

test "compile orchestrator: a large file goes in pieces, and a sending cut short goes on" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    var app = StandIn.init();
    defer app.deinit();

    var refused: []const u8 = "";
    // 40,000 bytes, four pieces. The characters are of two bytes after the
    // first, so each cut falls inside one.
    const text = "x" ++ "é" ** 19_999 ++ "\n";
    try testing.expectEqual(4, limits.parts_of(text.len));
    var project = try project_small(arena, 0, &.{.{ .path = "src/large.zig", .text = text }});
    // The build's start, its names, whether the text is there, two pieces.
    app.faults.sends_max = 5;
    try testing.expectError(error.SendFailed, project.build(&app, &refused));
    try testing.expectEqualStrings("src/large.zig", refused);
    try testing.expectEqual(2, app.pieces_ok);

    // Pieces are their build's: this one sends all four, and is cut after
    // the text was hashed, before its facts.
    app.faults.sends_max = 8;
    try testing.expectError(error.SendFailed, project.build(&app, &refused));
    try testing.expectEqual(6, app.pieces_ok);
    try testing.expectEqual(1, app.texts.count());

    // A text that was hashed in one build is not sent in the next: the one
    // piece is of the facts.
    app.faults.sends_max = std.math.maxInt(u32);
    const result = try project.build(&app, &refused);
    try testing.expectEqual(1, result.sent);
    try testing.expectEqual(7, app.pieces_ok);
    try testing.expectEqual(0, app.pieces_known);
    try testing.expectEqual(1, app.saves_ok);
}

test "compile orchestrator: a wrong piece ends its build, and the next one is right" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    var refused: []const u8 = "";
    for ([_][]const u8{ "const a = 1;\n", "x" ** (limits.piece_bytes + 1) }) |text| {
        const parts = limits.parts_of(@intCast(text.len));
        for (1..orchestrator.builds_max + 1) |wrong| {
            var app = StandIn.init();
            defer app.deinit();

            var project = try project_small(arena, 0, &.{.{ .path = "src/a.zig", .text = text }});
            app.faults.pieces_wrong = @intCast(wrong);
            const failed = wrong == orchestrator.builds_max and parts == 1;
            const result = project.build(&app, &refused);
            if (failed) {
                try testing.expectError(error.FilesMissing, result);
                try testing.expectEqualStrings("src/a.zig", refused);
                try testing.expectEqual(orchestrator.builds_max, app.builds.count());
                try testing.expectEqual(0, app.texts.count());
                try testing.expectEqual(0, app.saves);
                continue;
            }
            // Of two pieces the first two faults are of one build.
            const builds = 1 + (std.math.divCeil(usize, wrong, parts) catch unreachable);
            const built = try result;
            try testing.expectEqual(1, built.sent);
            try testing.expectEqualStrings("", refused);
            try testing.expectEqual(builds, app.builds.count());
            try testing.expectEqual(1, project.reads);
            try testing.expectEqual(1, app.saves_ok);
            // The text that counts is of the build that ended well.
            const joined = app.texts.get(&limits.hash_of(text)).?;
            try testing.expectEqualStrings(&built.build, joined);
        }
    }
}

test "compile orchestrator: facts that came in wrong are sent again, and other facts are not" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    for (1..orchestrator.builds_max + 1) |wrong| {
        var app = StandIn.init();
        defer app.deinit();

        var refused: []const u8 = "";
        var project = try project_small(arena, 1, &.{});
        app.faults.facts_wrong = @intCast(wrong);
        const result = project.build(&app, &refused);
        if (wrong == orchestrator.builds_max) {
            try testing.expectError(error.FilesMissing, result);
            try testing.expectEqualStrings("src/a00000.zig", refused);
            try testing.expectEqual(orchestrator.builds_max, app.builds.count());
            try testing.expectEqual(0, app.saves_ok);
            continue;
        }
        try testing.expectEqual(1, (try result).sent);
        try testing.expectEqual(1 + wrong, app.builds.count());
        try testing.expectEqual(1, app.saves_ok);
    }

    // No second build mends a disagreement about what a text says.
    var app = StandIn.init();
    defer app.deinit();

    var refused: []const u8 = "";
    var project = try project_small(arena, 1, &.{});
    app.faults.facts_other = true;
    try testing.expectError(error.FactsDiffer, project.build(&app, &refused));
    try testing.expectEqualStrings("src/a00000.zig", refused);
    try testing.expectEqual(1, app.builds.count());
}

test "compile orchestrator: each limit of trying, and the one before it" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    var refused: []const u8 = "";
    for ([_]struct { lost: u32, failed: bool }{
        .{ .lost = orchestrator.file_tries_max - 1, .failed = false },
        .{ .lost = orchestrator.file_tries_max, .failed = true },
    }) |case| {
        var app = StandIn.init();
        defer app.deinit();

        var project = try project_small(arena, 1, &.{});
        app.faults.pieces_lost = case.lost;
        const result = project.build(&app, &refused);
        try testing.expectEqual(orchestrator.file_tries_max, app.saves);
        if (case.failed) {
            try testing.expectError(error.PiecesMissing, result);
            try testing.expectEqualStrings("src/a00000.zig", refused);
        } else try testing.expectEqual(1, (try result).sent);
    }
    // The same when it is the source that is not whole. It is asked for before
    // and after each sending, and before the first nothing is there to lose.
    const texts_lost_max = 2 * orchestrator.file_tries_max - 1;
    for ([_]struct { lost: u32, failed: bool }{
        .{ .lost = texts_lost_max - 1, .failed = false },
        .{ .lost = texts_lost_max, .failed = true },
    }) |case| {
        var app = StandIn.init();
        defer app.deinit();

        var project = try project_small(arena, 1, &.{});
        app.faults.texts_lost = case.lost;
        const result = project.build(&app, &refused);
        try testing.expectEqual(0, app.faults.texts_lost);
        if (case.failed) {
            try testing.expectError(error.PiecesMissing, result);
            try testing.expectEqual(0, app.saves);
        } else try testing.expectEqual(1, (try result).sent);
    }
    for ([_]struct { lost: u32, failed: bool }{
        .{ .lost = orchestrator.builds_max - 1, .failed = false },
        .{ .lost = orchestrator.builds_max, .failed = true },
    }) |case| {
        var app = StandIn.init();
        defer app.deinit();

        var project = try project_small(arena, 1, &.{});
        app.faults.readings_lost = case.lost;
        const result = project.build(&app, &refused);
        try testing.expectEqual(orchestrator.builds_max, app.builds.count());
        // The sources were read once, whatever the builds.
        try testing.expectEqual(1, project.reads);
        // A build that misses a file is never sealed.
        var sealed: u32 = 0;
        var builds = app.builds.valueIterator();
        while (builds.next()) |each| sealed += @intFromBool(each.sealed);
        try testing.expectEqual(@intFromBool(!case.failed), sealed);
        if (case.failed) {
            try testing.expectError(error.FilesMissing, result);
        } else try testing.expectEqual(1, (try result).sent);
    }
}

test "compile orchestrator: what stops a build, and what an answer may say" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    var refused: []const u8 = "";
    var app = StandIn.init();
    defer app.deinit();

    var project = try project_small(arena, 1, &.{});
    app.faults.made_by = facts.made_by() ^ 1;
    try testing.expectError(error.MadeByOther, project.build(&app, &refused));
    for ([_]struct { []const u8, orchestrator.Error }{
        .{ "made_by_other", error.MadeByOther },
        .{ "ok", error.AnswerUnknown }, // With no number.
        .{ "ok 1x", error.AnswerUnknown },
        .{ "OK 1", error.AnswerUnknown },
        .{ "fine", error.AnswerUnknown },
        .{ "", error.AnswerUnknown },
        .{ "exists 1", error.AnswerUnknown },
    }) |case| {
        app.faults.answer = case[0];
        try testing.expectError(case[1], project.build(&app, &refused));
    }
    app.faults = .{};
    try testing.expectEqual(0, app.pieces.count());

    // What the application would not take is never sent.
    for ([_]struct { Source, orchestrator.Error }{
        .{ .{ .path = "../a.zig", .text = "" }, error.PathRefused },
        .{
            .{ .path = "src/b.zig", .text = "x" ** (limits.source_bytes_max + 1) },
            error.FileTooLarge,
        },
    }) |case| {
        var other: Project = .{ .arena = arena, .files = &.{case[0]} };
        const builds = app.builds.count();
        try testing.expectError(case[1], other.build(&app, &refused));
        try testing.expectEqualStrings(case[0].path, refused);
        try testing.expectEqual(builds, app.builds.count());
    }
}

/// A server for one connection, which reads each request once: what came in
/// that read is what was written at once.
const OneRead = struct {
    listener: std.net.Server,
    requests: u32,
    failed: ?anyerror = null,

    const answer = "HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok";

    fn serve(server: *OneRead) void {
        server.serve_all() catch |err| {
            server.failed = err;
        };
    }

    fn serve_all(server: *OneRead) !void {
        const connection = try server.listener.accept();
        // Closed when a request is not whole: the client is not left waiting.
        defer connection.stream.close();

        for (0..server.requests) |_| {
            var buffer: [64 * 1024]u8 = undefined;
            const text = buffer[0..try connection.stream.read(&buffer)];
            const head_end = std.mem.indexOf(u8, text, "\r\n\r\n") orelse return error.HeadCut;
            const length_name = "Content-Length: ";
            const body_len = if (std.mem.indexOf(u8, text[0..head_end], length_name)) |at| length: {
                const value = text[at + length_name.len .. head_end];
                break :length try std.fmt.parseInt(usize, value, 10);
            } else 0;
            if (text.len != head_end + 4 + body_len) return error.BodyInAnotherWrite;
            try connection.stream.writeAll(answer);
        }
        var buffer: [1]u8 = undefined;
        if (try connection.stream.read(&buffer) != 0) return error.MoreCame;
    }
};

test "compile orchestrator: the largest request fits what the application takes" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const settings = try std.fs.cwd().readFileAlloc(arena, "packages/compiler/.framework", 4096);
    const key = "\nbody_max = ";
    const start = std.mem.indexOf(u8, settings, key).? + key.len;
    const end = std.mem.indexOfScalarPos(u8, settings, start, '\n').?;
    const body_max = try std.fmt.parseInt(u32, settings[start..end], 10);

    const number = std.math.maxInt(u32);
    const piece = try std.json.stringifyAlloc(arena, .{
        .text_hash = "f" ** 32,
        .part = number,
        .parts = number,
        .bytes = number,
        .text = "x" ** limits.piece_text_bytes,
    }, .{});
    try testing.expect(piece.len <= body_max);
    // Not twice as much either: nothing larger is ever sent.
    try testing.expect(body_max < 2 * piece.len);
}

test "compile orchestrator: a request is one write, and all go over one connection" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const requests = [_]struct { orchestrator.Method, []const u8 }{
        .{ .POST, "" },
        .{ .POST, "{\"files\": 1}" },
        .{ .GET, "" },
        // The largest there is: a piece of a text.
        .{ .POST, "x" ** (16 * 1024) },
        .{ .POST, "{}" },
    };
    var server: OneRead = .{
        .listener = try std.net.Address.initIp4(.{ 127, 0, 0, 1 }, 0).listen(.{}),
        .requests = requests.len,
    };
    defer server.listener.deinit();

    const thread = try std.Thread.spawn(.{}, OneRead.serve, .{&server});
    const sent = sent: {
        // Joined once the client has closed its connection, whatever it met.
        defer thread.join();

        const port = server.listener.listen_address.getPort();
        var http = orchestrator.Http.init(testing.allocator, port);
        defer http.deinit();

        const sender = http.sender();
        for (requests, 0..) |request, count| {
            const method, const body = request;
            const said = sender.send_fn(sender.context, arena, method, "/builds/a", body) catch
                break :sent count;
            try testing.expectEqualStrings("ok", said);
        }
        break :sent requests.len;
    };
    if (server.failed) |err| return err;
    try testing.expectEqual(requests.len, sent);
}

/// The repository's own Zig projects whose actions run beside the server.
const projects = [_][]const u8{ "examples/first-app-zig/src", "packages/compiler/src" };

/// A project as `scan` reads it: its files are read from the disk once, and
/// named, sent and read for their facts from that.
const Scanned = struct {
    reading: scan_test.Reading,

    fn read(
        context: *anyopaque,
        arena: std.mem.Allocator,
    ) error{ ReadFailed, OutOfMemory }![]const facts.File {
        const scanned: *Scanned = @ptrCast(@alignCast(context));
        const scan = scanned.reading.scan(.process) catch return error.ReadFailed;
        const compile_facts_scan = @import("compile_facts_scan.zig");
        return (try compile_facts_scan.project_of_scan(arena, &scan)).files;
    }

    fn sources(scanned: *const Scanned, arena: std.mem.Allocator) ![]const Source {
        const files = try arena.alloc(Source, scanned.reading.files.items.len);
        for (scanned.reading.files.items, files) |file, *source| {
            source.* = .{ .path = file.path, .text = file.content };
        }
        std.mem.sort(Source, files, {}, struct {
            fn less(_: void, a: Source, b: Source) bool {
                return std.mem.lessThan(u8, a.path, b.path);
            }
        }.less);
        return files;
    }
};

fn project_build_twice(
    arena: std.mem.Allocator,
    path: []const u8,
    sender: orchestrator.Sender,
) ![2]orchestrator.Result {
    var results: [2]orchestrator.Result = undefined;
    for (&results) |*result| {
        var scanned: Scanned = .{ .reading = scan_test.Reading.init(arena) };
        try scanned.reading.folder_add(path);
        var refused: []const u8 = "";
        result.* = orchestrator.build(testing.allocator, &.{
            .files = try scanned.sources(arena),
            .zig = .process,
            .reader = .{ .context = &scanned, .read = Scanned.read },
            .sender = sender,
        }, &refused) catch |err| {
            std.debug.print("{s}: {s} {s}\n", .{ path, @errorName(err), refused });
            return err;
        };
    }
    return results;
}

test "compile orchestrator: the repository's Zig projects, and the compiler itself" {
    var app = StandIn.init();
    defer app.deinit();

    for (projects) |path| {
        var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena_state.deinit();

        const first, const second = try project_build_twice(
            arena_state.allocator(),
            path,
            app.sender(),
        );
        try testing.expect(first.named > 1);
        try testing.expectEqual(first.named, first.sent);
        try testing.expectEqual(first.named, second.known);
        try testing.expectEqual(0, second.sent);
    }
}

// The application itself, built and running: the port it listens on is in
// COMPILER_PORT. Each save is refused unless the facts it read have
// the scanner's hash, and each build is sealed and then shown. Skipped
// without a port: no gate builds the application yet.
test "compile orchestrator: the same, by the application" {
    const text = std.posix.getenv("COMPILER_PORT") orelse return error.SkipZigTest;
    const port = try std.fmt.parseInt(u16, text, 10);
    var http = orchestrator.Http.init(testing.allocator, port);
    defer http.deinit();

    for (projects) |path| {
        var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena_state.deinit();

        const first, const second = try project_build_twice(
            arena_state.allocator(),
            path,
            http.sender(),
        );
        std.debug.print("{s}: {d} named, {d} sent, {d} known; again {d} sent\n", .{
            path, first.named, first.sent, first.known, second.sent,
        });
        try testing.expect(first.named > 1);
        try testing.expectEqual(0, second.sent);
        try testing.expectEqual(first.named, second.known);
        const arena = arena_state.allocator();
        for ([_]orchestrator.Result{ first, second }) |result| {
            const sender = http.sender();
            const address = try std.fmt.allocPrint(arena, "/builds/{s}", .{&result.build});
            const page = try sender.send_fn(sender.context, arena, .GET, address, "");
            const files = result.named;
            const shown = try std.fmt.allocPrint(arena, ">{d} files, 0 errors<", .{files});
            try testing.expect(std.mem.indexOf(u8, page, shown) != null);
        }
    }
}
