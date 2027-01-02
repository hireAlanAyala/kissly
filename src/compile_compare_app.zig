//! The application (`packages/compiler`) as the second way of
//! `zig build test-compile -- --second=app` (`compile_compare.zig`): it is
//! built, started once for the run, and asked by every build of the second
//! way.
//!
//! What is compared is what the CLI leaves, as for the other way. That the
//! application made it is not seen in the files, which are to be the same. So
//! each build also says, in a file beside the project, what the application
//! did (`Said`), and what it asked is seen here on its way: every request
//! goes through `Between`. A build that says the application made its files and
//! did not fetch them is a fault.
//!
//! Each sample is then one of these (`Verdict`), and none is left out:
//!
//! - `same`: the application made both generated files, and everything the
//!   two ways left is the same.
//! - `not_yet`: it does not take the project, and the scanner did. Why is
//!   kept for each in `expected_path`: one that is not there is a fault, and so
//!   is one that is there and was taken.
//! - `refused`: the scan refuses the source, and the application is not
//!   asked: no rule of the scan is moved there yet.
//! - anything else is a fault.
//!
//! That a fault would be seen is asked at each run (`Fault`).

const std = @import("std");
const assert = std.debug.assert;

const compiler_app = @import("compiler_app.zig");

/// What the CLI writes the answer of the application in, from the project's
/// folder: beside it, so that it is no file of the project.
pub const said_path = "../said";

/// The longest is a name of an error and a path.
const said_bytes_max = 4096;

/// What one build said of the application: one line of `said_path`, which
/// `compile_way.zig` writes.
pub const Said = union(enum) {
    /// `made <build> <files named> <sent> <known>`.
    made: struct { build: []const u8, named: u32, sent: u32, known: u32 },
    /// `not_yet <why> [<file>]`: it does not take such a project.
    not_yet: Why,
    /// `failed <why> [<file>]`: it did not do what it is to do.
    failed: Why,
    /// No file: it was not asked.
    nothing,

    /// An error of `compile_orchestrator.zig`, and the file it is of.
    const Why = struct { why: []const u8, file: []const u8 };

    pub fn parse(line_whole: []const u8) error{SaidUnknown}!Said {
        if (!std.mem.endsWith(u8, line_whole, "\n")) return error.SaidUnknown;
        const line = line_whole[0 .. line_whole.len - 1];
        if (std.mem.indexOfScalar(u8, line, '\n') != null) return error.SaidUnknown;
        var words = std.mem.splitScalar(u8, line, ' ');
        const word = words.first();
        if (std.mem.eql(u8, word, "made")) {
            const build = words.next() orelse return error.SaidUnknown;
            if (build.len != 32) return error.SaidUnknown;
            var counts: [3]u32 = undefined;
            for (&counts) |*count| {
                const text = words.next() orelse return error.SaidUnknown;
                count.* = std.fmt.parseInt(u32, text, 10) catch return error.SaidUnknown;
            }
            if (words.next() != null) return error.SaidUnknown;
            if (counts[1] + counts[2] != counts[0]) return error.SaidUnknown;
            return .{ .made = .{
                .build = build,
                .named = counts[0],
                .sent = counts[1],
                .known = counts[2],
            } };
        }
        const why = words.next() orelse return error.SaidUnknown;
        if (why.len == 0) return error.SaidUnknown;
        const file = words.rest();
        if (std.mem.eql(u8, word, "not_yet")) return .{ .not_yet = .{ .why = why, .file = file } };
        if (std.mem.eql(u8, word, "failed")) return .{ .failed = .{ .why = why, .file = file } };
        return error.SaidUnknown;
    }

    /// What the last build in `folder` said, whose project was in `p/`. The
    /// file is taken away: the next build's is its own.
    pub fn take(arena: std.mem.Allocator, folder: std.fs.Dir) !Said {
        const name = std.fs.path.basename(said_path);
        const text = folder.readFileAlloc(arena, name, said_bytes_max) catch |err| switch (err) {
            error.FileNotFound => return .nothing,
            else => return err,
        };
        try folder.deleteFile(name);
        return parse(text);
    }
};

/// Why a sample is not built with the application whatever it takes: it is
/// scanned by the scanner's own program, as this repository's build does it,
/// and not by the CLI, which asks the application.
pub const why_scanned = "ScannedByItsOwnProgram";

/// What a sample showed.
pub const Verdict = union(enum) {
    same,
    /// By the application's own word.
    not_yet: []const u8,
    /// The project is refused before the application would be asked.
    refused,
    fault: Wrong,

    pub const Wrong = enum {
        /// The two ways left something else.
        different,
        /// The application was asked, and something went wrong.
        failed,
        /// It says that it was not asked, of a project that is built.
        not_asked,
        /// It was asked of a project that the scan refuses.
        asked_of_refused,
        /// It was to take the project, and did not.
        not_taken,
        /// It was not to take it for another reason, or takes it now.
        expected_otherwise,

        pub fn words(fault: Wrong) []const u8 {
            return switch (fault) {
                .different => "the two ways left something else",
                .failed => "the application was asked and did not answer as it is to",
                .not_asked => "the application was not asked, and the project is built",
                .asked_of_refused => "the application was asked of a project the scan refuses",
                .not_taken => "the application did not take the project, and no line of " ++
                    expected_path ++ " says so",
                .expected_otherwise => "not as its line of " ++ expected_path ++ " says: when " ++
                    "the application takes it now, remove the line",
            };
        }
    };

    pub const Given = struct {
        said: Said,
        /// The two ways left the same.
        same: bool,
        /// The sample is one the scan refuses.
        refused: bool,
        /// It is scanned by the scanner's own program.
        scanned: bool,
        /// Why the application does not take it.
        expected: ?[]const u8,
    };

    pub fn of(given: Given) Verdict {
        // First, whatever was said: a difference is never `not yet`. Where
        // the application makes nothing, the scanner does, in both.
        if (!given.same) return .{ .fault = .different };
        const said: Said = if (given.scanned) scanned: {
            if (given.said != .nothing) return .{ .fault = .asked_of_refused };
            break :scanned .{ .not_yet = .{ .why = why_scanned, .file = "" } };
        } else given.said;
        if (given.refused) {
            assert(!given.scanned);
            return if (said == .nothing) .refused else .{ .fault = .asked_of_refused };
        }
        switch (said) {
            .nothing => return .{ .fault = .not_asked },
            .failed => return .{ .fault = .failed },
            .made => {
                if (given.expected != null) return .{ .fault = .expected_otherwise };
                return .same;
            },
            .not_yet => |not_yet| {
                const why = given.expected orelse return .{ .fault = .not_taken };
                if (!std.mem.eql(u8, why, not_yet.why)) return .{ .fault = .expected_otherwise };
                return .{ .not_yet = not_yet.why };
            },
        }
    }
};

/// The samples the application does not take, each with why: a line each,
/// `<sample> <why>`.
pub const expected_path = "src/testdata/compile_compare_app.txt";

pub const Expected = struct {
    lines: []const Line,

    const Line = struct { sample: []const u8, why: []const u8 };

    pub fn read(arena: std.mem.Allocator) !Expected {
        return parse(arena, try std.fs.cwd().readFileAlloc(arena, expected_path, 256 * 1024));
    }

    fn parse(arena: std.mem.Allocator, text: []const u8) !Expected {
        var lines = std.ArrayList(Line).init(arena);
        var texts = std.mem.splitScalar(u8, text, '\n');
        while (texts.next()) |line| {
            if (line.len == 0) continue;
            const at = std.mem.indexOfScalar(u8, line, ' ') orelse return error.ExpectedUnread;
            const sample = line[0..at];
            for (lines.items) |*before| {
                if (std.mem.eql(u8, before.sample, sample)) return error.ExpectedTwice;
            }
            try lines.append(.{ .sample = sample, .why = line[at + 1 ..] });
        }
        return .{ .lines = lines.items };
    }

    pub fn why(expected: *const Expected, sample: []const u8) ?[]const u8 {
        for (expected.lines) |*line| {
            if (std.mem.eql(u8, line.sample, sample)) return line.why;
        }
        return null;
    }
};

/// A fault planted between the CLI and the application, one at a time, each
/// of which the run must see as what it is.
pub const Fault = enum {
    /// One byte of the project file is another when it comes back. What
    /// was made and what is written would differ, and no one says so: seen
    /// only if the files written are those that came back.
    output_changed,
    /// It says of a project it takes that it is too large.
    project_not_taken,
    /// It is gone when the build is to be sealed.
    gone_at_seal,
    /// The second way is the scanner, with the application never asked.
    not_asked,

    pub fn seen(fault: Fault, verdict: Verdict) bool {
        if (verdict != .fault) return false;
        return verdict.fault == switch (fault) {
            .output_changed => Verdict.Wrong.different,
            .project_not_taken => .not_taken,
            .gone_at_seal => .failed,
            .not_asked => .not_asked,
        };
    }
};

/// The project the faults are planted in: small, and taken.
pub const fault_sample = "examples/first-app-zig";

/// The application, built and started, and what is between it and who asks.
pub const App = struct {
    child: std.process.Child,
    between: *Between,

    pub const Options = struct {
        cli: []const u8,
        zig: []const u8,
        /// Where the gates keep what is built, so that it is built once.
        cache: []const u8,
        /// An empty folder for its copy and its data, absolute.
        folder: []const u8,
        environment: *const std.process.EnvMap,
    };

    pub fn start(gpa: std.mem.Allocator, arena: std.mem.Allocator, options: *const Options) !App {
        const made = try compiler_app.make(arena, std.fs.cwd(), &.{
            .cli = options.cli,
            .zig = options.zig,
            .cache = options.cache,
        });
        // In a copy: what the cache holds is not changed by who uses it.
        const copied = try std.process.Child.run(.{ .allocator = arena, .argv = &.{
            "cp", "-a", try std.fs.path.join(arena, &.{ made.path, "." }), options.folder,
        } });
        if (copied.term != .Exited or copied.term.Exited != 0) return error.CopyFailed;

        var child = std.process.Child.init(&.{
            "sh",
            "-c",
            "exec \"$0\" start --development --port=0 --data=test-compile >port.txt 2>log.txt",
            options.cli,
        }, arena);
        child.cwd = options.folder;
        child.env_map = options.environment;
        child.stdin_behavior = .Ignore;
        try child.spawn();
        errdefer _ = child.kill() catch {};

        const port = try port_wait(arena, options.folder);
        return .{ .child = child, .between = try Between.start(gpa, port) };
    }

    /// The server has no shutdown of its own, and its processes end with it.
    pub fn stop(app: *App) void {
        app.between.stop();
        _ = app.child.kill() catch {};
    }

    /// How long the server may take to listen. It makes its tables, and the
    /// computer may be busy.
    const start_time_max_ms = 60 * std.time.ms_per_s;
    const poll_ms = 20;

    fn port_wait(arena: std.mem.Allocator, folder: []const u8) !u16 {
        const path = try std.fs.path.join(arena, &.{ folder, "port.txt" });
        for (0..start_time_max_ms / poll_ms) |_| {
            const text = std.fs.cwd().readFileAlloc(arena, path, 4096) catch "";
            if (std.mem.indexOfScalar(u8, text, '\n')) |end| {
                return std.fmt.parseInt(u16, text[0..end], 10);
            }
            std.time.sleep(poll_ms * std.time.ns_per_ms);
        }
        const log_path = try std.fs.path.join(arena, &.{ folder, "log.txt" });
        const log = std.fs.cwd().readFileAlloc(arena, log_path, 1024 * 1024) catch "";
        std.debug.print("test-compile: the application never listened:\n{s}\n", .{log});
        return error.AppNeverListened;
    }
};

/// Every request goes through here to the application, and its answer back:
/// counted, and with the fault that is planted.
pub const Between = struct {
    gpa: std.mem.Allocator,
    listener: std.net.Server,
    app_port: u16,
    thread: std.Thread,
    /// The threads of connections, each of which ends with its own.
    open: std.Thread.WaitGroup = .{},
    stopping: std.atomic.Value(bool) = .init(false),
    /// Changed only while nobody asks.
    fault: std.atomic.Value(Planted) = .init(.none),
    /// Builds whose two files were fetched from their first part on.
    fetched: std.atomic.Value(u32) = .init(0),

    const Planted = enum(u8) { none, output_changed, project_not_taken, gone_at_seal };

    /// The longest request and answer, with their heads
    /// (`compile_orchestrator.zig` holds both to less).
    const message_bytes_max = 256 * 1024;

    fn start(gpa: std.mem.Allocator, app_port: u16) !*Between {
        assert(app_port > 0);
        const between = try gpa.create(Between);
        errdefer gpa.destroy(between);

        const address = std.net.Address.initIp4(.{ 127, 0, 0, 1 }, 0);
        between.* = .{
            .gpa = gpa,
            .listener = try address.listen(.{}),
            .app_port = app_port,
            .thread = undefined,
        };
        errdefer between.listener.deinit();

        between.thread = try std.Thread.spawn(.{}, accept_all, .{between});
        return between;
    }

    pub fn port(between: *const Between) u16 {
        return between.listener.listen_address.getPort();
    }

    pub fn plant(between: *Between, fault: ?Fault) void {
        const planted: Planted = switch (fault orelse return between.fault.store(.none, .release)) {
            .output_changed => .output_changed,
            .project_not_taken => .project_not_taken,
            .gone_at_seal => .gone_at_seal,
            .not_asked => .none,
        };
        between.fault.store(planted, .release);
    }

    fn stop(between: *Between) void {
        between.stopping.store(true, .release);
        // It waits in `accept`: a connection of our own wakes it.
        if (std.net.tcpConnectToAddress(between.listener.listen_address)) |stream| {
            stream.close();
        } else |_| {}
        between.thread.join();
        // Every build has ended, and its connections with it.
        between.open.wait();
        between.listener.deinit();
        between.gpa.destroy(between);
    }

    fn accept_all(between: *Between) void {
        while (true) {
            const connection = between.listener.accept() catch |err| {
                std.debug.panic("test-compile: accept: {s}", .{@errorName(err)});
            };
            if (between.stopping.load(.acquire)) return connection.stream.close();
            between.open.start();
            const stream = connection.stream;
            const thread = std.Thread.spawn(.{}, carry, .{ between, stream }) catch |err| {
                std.debug.panic("test-compile: a thread: {s}", .{@errorName(err)});
            };
            thread.detach();
        }
    }

    /// One connection, until either side closes it. An end of either is an
    /// end of both: who asks sees what the application did.
    fn carry(between: *Between, asker: std.net.Stream) void {
        defer between.open.finish();
        defer asker.close();

        between.carry_requests(asker) catch {};
    }

    fn carry_requests(between: *Between, asker: std.net.Stream) !void {
        const address = std.net.Address.initIp4(.{ 127, 0, 0, 1 }, between.app_port);
        const app = try std.net.tcpConnectToAddress(address);
        defer app.close();

        var arena_state = std.heap.ArenaAllocator.init(between.gpa);
        defer arena_state.deinit();

        while (true) {
            _ = arena_state.reset(.retain_capacity);
            const arena = arena_state.allocator();
            const request = try Message.read(arena, asker);
            const fault = between.fault.load(.acquire);
            const sealing = std.mem.indexOf(u8, request.line(), "/seal ") != null;
            if (fault == .gone_at_seal and sealing) return;
            try app.writeAll(request.bytes);
            var answer = try Message.read(arena, app);
            const project = std.mem.indexOf(u8, request.line(), "/outputs/project/0 ") != null;
            if (project) _ = between.fetched.fetchAdd(1, .monotonic);
            if (fault == .output_changed and project) try answer.text_change();
            if (fault == .project_not_taken and sealing) {
                answer = try Message.answer_make(arena, "<p id=\"answer\">too_large</p>");
            }
            try asker.writeAll(answer.bytes);
        }
    }
};

/// A request or an answer, whole.
const Message = struct {
    bytes: []u8,
    head_len: usize,

    fn line(message: *const Message) []const u8 {
        return message.bytes[0..std.mem.indexOf(u8, message.bytes, "\r\n").?];
    }

    fn read(arena: std.mem.Allocator, stream: std.net.Stream) !Message {
        var bytes = std.ArrayList(u8).init(arena);
        var head_len: ?usize = null;
        var whole: usize = 0;
        while (head_len == null or bytes.items.len < whole) {
            if (bytes.items.len > Between.message_bytes_max) return error.MessageTooLong;
            var buffer: [16 * 1024]u8 = undefined;
            const size = try stream.read(&buffer);
            if (size == 0) return error.Ended;
            try bytes.appendSlice(buffer[0..size]);
            if (head_len != null) continue;
            const end = std.mem.indexOf(u8, bytes.items, "\r\n\r\n") orelse continue;
            head_len = end + 4;
            whole = head_len.? + try body_len(bytes.items[0..end]);
        }
        // One is answered before the next is sent.
        if (bytes.items.len != whole) return error.MessageTooLong;
        return .{ .bytes = bytes.items, .head_len = head_len.? };
    }

    fn body_len(head: []const u8) !usize {
        var lines = std.mem.splitSequence(u8, head, "\r\n");
        while (lines.next()) |header| {
            const name = "content-length:";
            if (!std.ascii.startsWithIgnoreCase(header, name)) continue;
            return std.fmt.parseInt(usize, std.mem.trim(u8, header[name.len..], " "), 10);
        }
        return 0;
    }

    /// Another character in the middle of the text of a generated file: it
    /// is base64, and stays that.
    fn text_change(message: *Message) !void {
        const mark = "<p id=\"text\">";
        const start = (std.mem.indexOf(u8, message.bytes, mark) orelse return error.TextMissing) +
            mark.len;
        const end = std.mem.indexOfScalarPos(u8, message.bytes, start, '<') orelse
            return error.TextMissing;
        const at = start + (end - start) / 2;
        message.bytes[at] = if (message.bytes[at] == 'A') 'B' else 'A';
    }

    fn answer_make(arena: std.mem.Allocator, body: []const u8) !Message {
        const head = try std.fmt.allocPrint(
            arena,
            "HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: {d}\r\n\r\n",
            .{body.len},
        );
        return .{
            .bytes = try std.mem.concat(arena, u8, &.{ head, body }),
            .head_len = head.len,
        };
    }
};

const testing = std.testing;

test "compile compare app: what a build says, and what is no word of it" {
    const build = "0123456789abcdef0123456789abcdef";
    const made = try Said.parse("made " ++ build ++ " 7 5 2\n");
    try testing.expectEqualStrings(build, made.made.build);
    try testing.expectEqual(7, made.made.named);
    const not_yet = try Said.parse("not_yet FileTooLarge src/a b.zig\n");
    try testing.expectEqualStrings("FileTooLarge", not_yet.not_yet.why);
    try testing.expectEqualStrings("src/a b.zig", not_yet.not_yet.file);
    try testing.expectEqualStrings("", (try Said.parse("failed SendFailed\n")).failed.file);
    for ([_][]const u8{
        "",
        "\n",
        "made\n",
        "made " ++ build ++ " 7 5 2",
        "made " ++ build ++ " 7 5 1\n",
        "made " ++ build ++ " 7 5 2 1\n",
        "made 0123 7 5 2\n",
        "not_yet\n",
        "not_yet \n",
        "other FileTooLarge\n",
        "failed A\nfailed B\n",
    }) |text| try testing.expectError(error.SaidUnknown, Said.parse(text));
}

test "compile compare app: what each sample is, and that none is left out" {
    const made: Said = .{ .made = .{ .build = "", .named = 1, .sent = 1, .known = 0 } };
    const large: Said = .{ .not_yet = .{ .why = "ProjectTooLarge", .file = "" } };
    const gone: Said = .{ .failed = .{ .why = "SendFailed", .file = "" } };

    for ([_]struct { given: Verdict.Given, verdict: Verdict }{
        .{ .given = given_of(made, null), .verdict = .same },
        .{
            .given = given_of(large, "ProjectTooLarge"),
            .verdict = .{ .not_yet = "ProjectTooLarge" },
        },
        .{ .given = given_of(large, null), .verdict = .{ .fault = .not_taken } },
        .{ .given = given_of(large, "FileTooLarge"), .verdict = .{ .fault = .expected_otherwise } },
        .{ .given = given_of(made, "FileTooLarge"), .verdict = .{ .fault = .expected_otherwise } },
        .{ .given = given_of(gone, null), .verdict = .{ .fault = .failed } },
        .{ .given = given_of(gone, "SendFailed"), .verdict = .{ .fault = .failed } },
        .{ .given = given_of(.nothing, null), .verdict = .{ .fault = .not_asked } },
    }) |case| {
        try testing.expectEqualDeep(case.verdict, Verdict.of(case.given));
        // A difference is one, whatever was said and expected.
        var different = case.given;
        different.same = false;
        try testing.expectEqualDeep(Verdict{ .fault = .different }, Verdict.of(different));
        // And a project the scan refuses is never asked about.
        var refused = case.given;
        refused.refused = true;
        try testing.expectEqualDeep(
            if (case.given.said == .nothing) .refused else Verdict{ .fault = .asked_of_refused },
            Verdict.of(refused),
        );
    }
    var scanned = given_of(.nothing, why_scanned);
    scanned.scanned = true;
    try testing.expectEqualDeep(Verdict{ .not_yet = why_scanned }, Verdict.of(scanned));
    scanned.expected = null;
    try testing.expectEqualDeep(Verdict{ .fault = .not_taken }, Verdict.of(scanned));
}

fn given_of(said: Said, expected: ?[]const u8) Verdict.Given {
    return .{
        .said = said,
        .same = true,
        .refused = false,
        .scanned = false,
        .expected = expected,
    };
}

test "compile compare app: the list of what is not taken names a sample once" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const expected = try Expected.parse(arena, "a FileTooLarge\nb/c ProjectTooLarge\n");
    try testing.expectEqualStrings("ProjectTooLarge", expected.why("b/c").?);
    try testing.expect(expected.why("b") == null);
    try testing.expectError(error.ExpectedTwice, Expected.parse(arena, "a X\na Y\n"));
    try testing.expectError(error.ExpectedUnread, Expected.parse(arena, "a\n"));
}

test "compile compare app: a message is read whole, and a planted byte stays base64" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const body = "<p id=\"answer\">ok 1</p><p id=\"text\">QUJD</p>";
    var message = try Message.answer_make(arena, body);
    try testing.expectEqual(message.bytes.len - message.head_len, try Message.body_len(
        message.bytes[0 .. message.head_len - 4],
    ));
    try message.text_change();
    try testing.expect(std.mem.endsWith(u8, message.bytes, "<p id=\"text\">QUAD</p>"));
    var without = try Message.answer_make(arena, "<p id=\"answer\">not_found</p>");
    try testing.expectError(error.TextMissing, without.text_change());
}
