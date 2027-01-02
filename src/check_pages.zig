//! The pages of a written test (`docs/plans/page-tests.md`): the page a
//! person opened (`ann opens /orders`) runs its own code and the
//! browser's engine, as the server sent them, and the steps on it
//! (`clicks`, `types`, `sees`) are played by that code.
//!
//! The page itself is in another process (`packages/pages`, node and
//! jsdom), started the first time a test opens a page: a project with no
//! such test starts none. That process moves
//! nothing by itself. Here is its network and its clock:
//!
//!   - a request a page makes is given to the simulated server as a
//!     browser would send it, with the person's cookie, which a page's
//!     script never sees, and its response is given back whole;
//!   - a live page's stream is a connection of its own, kept open, and
//!     what the server sends on it reaches the page at the end of the
//!     step that caused it: a page another person changed is redrawn
//!     before the next step looks at it;
//!   - a timer of a page fires when the test lets the time pass to it
//!     (`after 2 seconds`), never by the machine's clock.
//!
//! So a test with pages is the same run every time, as every other.
//!
//! What a page uses that the page of `check` does not have (layout, a
//! canvas, storage, a form the browser sends itself) is said, and the
//! step fails as "not tested here": never a pass (`lacks.mjs`).

const std = @import("std");
const command_error = @import("command_error.zig");
const assert = std.debug.assert;

const stdx = @import("stdx");
const App = @import("app.zig");
const auth = @import("dte/auth.zig");
const check_failure = @import("check_failure.zig");
const check_page = @import("check_page.zig");
const check_pages_has = @import("check_pages_has.zig");
const check_run = @import("check_run.zig");
const check_steps = @import("check_steps.zig");
const constants = @import("dte/constants.zig");
const sim_project = @import("sim_project.zig");

const Failure = check_failure.Failure;
const Operation = check_failure.Operation;
const Runner = check_run.Runner;
const Word = check_steps.Word;

/// The longest the pages' process may take to answer one command, in
/// real time: a page's script that loops without end fails its step and
/// does not hold the run. As long as a handler is given
/// (`sim_project.zig`).
const answer_timeout_ms = 30_000;

/// The most bytes of one answer of the pages' process: a page as a person
/// sees it, under the 128 KiB the server sends, and the requests it made.
/// A longer line is not one of ours.
const answer_size_max = 16 * 1024 * 1024;

/// The most streams open at once: the server's own places (64), which it
/// refuses past.
const streams_max = constants.live_streams_max;

/// The most requests, navigations and deliveries of one step before the
/// page is said never to rest. A press sends a request or a few, and each
/// may redraw a stream or two; a page that asks again on every answer
/// has no end.
const turns_max = 512;

/// The most times in one step the time stops for the pages that are
/// open: at a timer of a page that is due, and at what the server sends a
/// live page (its heartbeat every 30 seconds, its end after ten minutes).
/// What it bounds: how long one `after` takes, a few milliseconds a stop.
/// Why 10,000: a live page left open through `after 24h` is 2,880
/// heartbeats and 144 streams opened again, about 3,500 stops, and three
/// people's pages are that three times. What an excess gets: the step
/// fails and says to let less time pass in one step; a clock that ticks
/// every second through `after 30 days` is 2.6 million stops. Who checks:
/// `time_told`.
const time_stops_max = 10_000;

/// The most of a request's body shown in a failure.
const body_shown_max = 200;

/// What the pages' process answers a command with (`pages.mjs`).
const Answer = struct {
    requests: []const Request = &.{},
    aborted: []const u32 = &.{},
    leaves: []const Leave = &.{},
    errors: []const Said = &.{},
    reports: []const Said = &.{},
    lacks: []const Lack = &.{},
    timer_ms: ?i64 = null,
    result: ?std.json.Value = null,
    failed: ?[]const u8 = null,

    const Request = struct {
        id: u32,
        person: []const u8,
        kind: enum { script, call, stream, own },
        method: []const u8,
        url: []const u8,
        headers: []const [2][]const u8,
        /// Base64.
        body: ?[]const u8,
    };
    const Leave = struct { person: []const u8, url: []const u8 };
    const Said = struct { person: []const u8, text: []const u8 };
    const Lack = struct { person: []const u8, name: []const u8 };
};

/// The pages' process: started when first asked, the same for every test
/// of a command.
pub const Process = struct {
    allocator: std.mem.Allocator,
    /// What starts it (`sh -c`). It begins with `exec`, so that the
    /// process started is the program itself and a signal reaches it.
    command: []const u8,
    child: ?std.process.Child = null,
    line: std.ArrayListUnmanaged(u8) = .empty,
    /// `answer_timeout_ms`, but in this file's tests.
    timeout_ms: u64 = answer_timeout_ms,
    /// Commands asked, ever: who asks whether one was (`time_told`).
    asked: u64 = 0,

    fn start(process: *Process) !void {
        assert(process.child == null);
        var child = std.process.Child.init(&.{ "sh", "-c", process.command }, process.allocator);
        child.stdin_behavior = .Pipe;
        child.stdout_behavior = .Pipe;
        child.stderr_behavior = .Inherit;
        try child.spawn();
        process.child = child;
    }

    /// One command, and its answer: `arena`'s memory.
    pub fn ask(process: *Process, arena: std.mem.Allocator, command: anytype) !Answer {
        if (process.child == null) try process.start();
        const child = &process.child.?;
        var text: std.ArrayListUnmanaged(u8) = .empty;
        try std.json.stringify(command, .{}, text.writer(arena));
        try text.append(arena, '\n');
        process.asked += 1;
        child.stdin.?.writeAll(text.items) catch return process.ended(error.PagesEnded);

        process.line.clearRetainingCapacity();
        var timer = try std.time.Timer.start();
        const stdout = child.stdout.?;
        while (std.mem.indexOfScalar(u8, process.line.items, '\n') == null) {
            const elapsed_ms = timer.read() / std.time.ns_per_ms;
            if (elapsed_ms >= process.timeout_ms) return process.ended(error.PageNeverAnswered);
            var fds = [_]std.posix.pollfd{.{
                .fd = stdout.handle,
                .events = std.posix.POLL.IN,
                .revents = 0,
            }};
            const left_ms: i32 = @intCast(process.timeout_ms - elapsed_ms);
            if (try std.posix.poll(&fds, left_ms) == 0) continue;
            var buffer: [64 * 1024]u8 = undefined;
            const count = stdout.read(&buffer) catch return process.ended(error.PagesEnded);
            if (count == 0) return process.ended(error.PagesEnded);
            if (process.line.items.len + count > answer_size_max) {
                return process.ended(error.PageAnswerTooLong);
            }
            try process.line.appendSlice(process.allocator, buffer[0..count]);
        }
        // One answer for one command: nothing follows its line.
        assert(process.line.items[process.line.items.len - 1] == '\n');
        const answer = std.json.parseFromSliceLeaky(Answer, arena, process.line.items, .{
            .ignore_unknown_fields = true,
            .allocate = .alloc_always,
        }) catch {
            // A line that is no answer: a page's script cannot write one
            // (its `console` is not the program's), so the program did.
            fault_say(process.line.items[0..@min(process.line.items.len, 400)]);
            return process.ended(error.PagesFault);
        };
        if (answer.failed) |fault| {
            fault_say(fault);
            return process.ended(error.PagesFault);
        }
        return answer;
    }

    /// Ours: the program of the pages could not carry a command out. Said
    /// here, where its own words are; the step then fails (`error_words`).
    fn fault_say(fault: []const u8) void {
        command_error.write(std.io.getStdErr().writer(), .pages_fault, "the program that " ++
            "runs the pages of `check` failed. This is a fault of Kissly, not of your " ++
            "page\n" ++
            "  = cause: {s}\n" ++
            "  = help: send us this text and the test\n", .{
            fault,
        }) catch {};
    }

    /// The process is of no more use: in a script of a page that does
    /// not end, gone, or in a state nobody knows. It is ended, and the
    /// next test that opens a page starts another. `why` is given back.
    fn ended(process: *Process, why: anyerror) anyerror {
        const child = &process.child.?;
        std.posix.kill(child.id, std.posix.SIG.KILL) catch {};
        _ = child.wait() catch {};
        process.child = null;
        return why;
    }

    pub fn end(process: *Process) void {
        if (process.child) |*child| {
            // Its input closed, it ends.
            child.stdin.?.close();
            child.stdin = null;
            _ = child.wait() catch {};
            process.child = null;
        }
        process.line.deinit(process.allocator);
        process.* = undefined;
    }
};

/// A request a page sent, and what answered it.
const Sent = struct {
    person: []const u8,
    kind: Kind,
    method: []const u8,
    url: []const u8,
    body: ?[]const u8,
    /// Among the step's operations: the action that took it. None for a
    /// stream's, and for one no action took.
    operation: ?usize = null,
    /// Never sent, and why: the page was told its connection failed.
    refused: ?[]const u8 = null,

    const Kind = enum { call, own, navigation, stream };
};

/// A live page's stream: a connection of its own to the server.
const Stream = struct {
    /// The request's number in the pages' process.
    id: u32,
    client: usize,
};

/// The pages of one test.
pub const Session = struct {
    process: *Process,
    /// The pages' process knows this test: told at its first page.
    begun: bool = false,
    streams: stdx.BoundedArrayType(Stream, streams_max) = .{},
    stream_clients_used: usize = 0,
    /// When the next timer of any page is due; null for none.
    timer_ms: ?i64 = null,
    // Of the step being played:
    sent: std.ArrayListUnmanaged(Sent) = .empty,
    reports: std.ArrayListUnmanaged(Answer.Said) = .empty,
    errors: std.ArrayListUnmanaged(Answer.Said) = .empty,
    lacks: std.ArrayListUnmanaged(Answer.Lack) = .empty,
    /// What the pages asked for and has not been given.
    requests: std.ArrayListUnmanaged(Answer.Request) = .empty,
    leaves: std.ArrayListUnmanaged(Answer.Leave) = .empty,
    /// The times the time stopped for a page in this step
    /// (`time_stops_max`).
    time_stops: u32 = 0,
    /// The time passed and the pages were not told, because no timer of
    /// theirs was due: they are told before they are asked anything
    /// else. A day that passes stops at each thing due in it, more than a
    /// thousand times, and a page with no timer due does nothing at a
    /// stop.
    time_owed: bool = false,

    pub fn step_begin(session: *Session) void {
        assert(session.requests.items.len == 0);
        assert(session.leaves.items.len == 0);
        session.sent = .empty;
        session.reports = .empty;
        session.errors = .empty;
        session.lacks = .empty;
        session.time_stops = 0;
    }

    /// The test is over: its pages are closed when the next begins.
    pub fn close(session: *Session) void {
        session.* = undefined;
    }

    fn now_ms(runner: *const Runner) i64 {
        return @divFloor(runner.sim.clock.now_us, std.time.us_per_ms);
    }

    pub fn ask(session: *Session, runner: *Runner, command: anytype) !Answer {
        if (!session.begun) {
            session.begun = true;
            // What the last test left open is closed.
            const answer = try session.process.ask(runner.arena, .{
                .do = "reset",
                .now_ms = now_ms(runner),
            });
            assert(answer.requests.len == 0);
        }
        if (session.time_owed) {
            session.time_owed = false;
            _ = try session.ask(runner, .{ .do = "time", .now_ms = now_ms(runner) });
        }
        const answer = try session.process.ask(runner.arena, command);
        try session.requests.appendSlice(runner.arena, answer.requests);
        try session.leaves.appendSlice(runner.arena, answer.leaves);
        try session.reports.appendSlice(runner.arena, answer.reports);
        try session.errors.appendSlice(runner.arena, answer.errors);
        try session.lacks.appendSlice(runner.arena, answer.lacks);
        session.timer_ms = answer.timer_ms;
        for (answer.aborted) |id| session.stream_end(runner, id);
        return answer;
    }

    /// The page gave its stream up: its connection is closed.
    fn stream_end(session: *Session, runner: *Runner, id: u32) void {
        for (session.streams.const_slice(), 0..) |stream, index| {
            if (stream.id != id) continue;
            runner.sim.stream_close(stream.client);
            _ = session.streams.swap_remove(index);
            return;
        }
    }
};

/// How many ticks until a page's next timer; null when none is set.
pub fn timer_ticks(runner: *const Runner) ?u64 {
    const session = if (runner.pages) |*session| session else return null;
    const at_ms = session.timer_ms orelse return null;
    const left_ms = at_ms - Session.now_ms(runner);
    // One that is due now ran when it was set: at least a tick.
    if (left_ms <= 0) return 1;
    return stdx.div_ceil(@as(u64, @intCast(left_ms)), constants.tick_ms);
}

/// The time has passed: the pages are told when a timer of theirs is
/// due, and what the timers do, and what the server sent the live pages
/// meanwhile, is carried out.
pub fn time_told(runner: *Runner) !void {
    const session = if (runner.pages) |*session| session else return;
    if (!session.begun) return;
    const asked = session.process.asked;
    const due = if (session.timer_ms) |at_ms| at_ms <= Session.now_ms(runner) else false;
    if (due) {
        session.time_owed = false;
        _ = try session.ask(runner, .{ .do = "time", .now_ms = Session.now_ms(runner) });
    } else {
        session.time_owed = true;
    }
    try rest(runner);
    if (session.process.asked == asked) return;
    session.time_stops += 1;
    if (session.time_stops > time_stops_max) return error.PageTimeStops;
}

/// The document a navigation got is the person's open page.
pub fn opened(
    runner: *Runner,
    person: *Runner.Person,
    url: []const u8,
    response: []const u8,
) !void {
    const session = if (runner.pages) |*session| session else return error.PagesNotGiven;
    person.page_open = true;
    _ = try session.ask(runner, .{
        .do = "open",
        .person = person.name,
        .url = url,
        .response = try base64(runner.arena, response),
        .now_ms = Session.now_ms(runner),
    });
    try rest(runner);
}

/// Until the pages and the server have nothing more to give each other:
/// every request answered, every navigation made, every stream's page
/// delivered.
pub fn rest(runner: *Runner) !void {
    const session = if (runner.pages) |*session| session else return;
    if (!session.begun) return;
    if (runner.stopped != null) return;
    var forced_idle = false;
    for (0..turns_max) |_| {
        if (session.requests.items.len > 0) {
            const request = session.requests.orderedRemove(0);
            try request_serve(runner, session, &request);
            continue;
        }
        if (session.leaves.items.len > 0) {
            const leave = session.leaves.orderedRemove(0);
            try navigate(runner, session, &leave);
            continue;
        }
        const state = try runner.sim.streams_turn();
        try runner.operations_take();
        const gave = try streams_deliver(runner, session);
        if (gave) {
            forced_idle = false;
            continue;
        }
        switch (state) {
            .rest => return,
            .busy => {},
            // A render that fails, or gives the page it gave, stays due:
            // once more, and it is left to the server's own time.
            .due => {
                if (forced_idle) return;
                forced_idle = true;
            },
        }
    }
    return error.PageNeverRests;
}

/// What the server sent on each stream since the last look is given to
/// its page. Whether anything was.
fn streams_deliver(runner: *Runner, session: *Session) !bool {
    var gave = false;
    var index: usize = 0;
    while (index < session.streams.count()) {
        const stream = session.streams.const_slice()[index];
        const taken = try runner.sim.stream_take(stream.client);
        if (taken.bytes.len == 0 and !taken.closed) {
            index += 1;
            continue;
        }
        gave = true;
        if (taken.closed) {
            _ = session.streams.swap_remove(index);
        } else {
            index += 1;
        }
        _ = try session.ask(runner, .{
            .do = "answer",
            .id = stream.id,
            .bytes = try base64(runner.arena, taken.bytes),
            .end = taken.closed,
        });
    }
    return gave;
}

/// A request of a page, as its browser would send it.
fn request_serve(runner: *Runner, session: *Session, request: *const Answer.Request) !void {
    const arena = runner.arena;
    const person = runner.person_of(request.person);
    const body: ?[]const u8 = if (request.body) |encoded| body: {
        const decoder = std.base64.standard.Decoder;
        const what = "a request's body that is not base64";
        const size = decoder.calcSizeForSlice(encoded) catch return answer_fault(what);
        const decoded = try arena.alloc(u8, size);
        decoder.decode(decoded, encoded) catch return answer_fault(what);
        break :body decoded;
    } else null;
    const kind: ?Sent.Kind = switch (request.kind) {
        .script => null,
        .call => .call,
        .own => .own,
        .stream => .stream,
    };
    var sent: Sent = .{
        .person = person.name,
        .kind = kind orelse .own,
        .method = request.method,
        .url = request.url,
        .body = body,
    };
    const bytes = try request_bytes(arena, person, request, body);
    // The server refuses a longer head itself; this is what its client
    // here can send at once.
    const size_max: usize = if (request.kind == .stream)
        sim_project.stream_request_size_max
    else
        2 * check_run.http_path_max;
    const body_size = if (body) |given| given.len else 0;
    if (bytes.len - body_size > size_max or body_size > App.request_body_max()) {
        sent.refused = "longer than the server reads";
        try session.sent.append(arena, sent);
        // Its connection fails, as the server would close it.
        _ = try session.ask(runner, .{
            .do = "answer",
            .id = request.id,
            .bytes = "",
            .end = true,
        });
        return;
    }
    if (request.kind == .stream) return stream_open(runner, session, request, sent, bytes);

    const before = runner.operations.items.len;
    const response = try runner.sim.request_run(bytes);
    try runner.sim.settle();
    cookie_keep(person, response.bytes);
    try runner.operations_take();
    if (kind != null) {
        sent.operation = operation_first(runner, before);
        try session.sent.append(arena, sent);
    }
    _ = try session.ask(runner, .{
        .do = "answer",
        .id = request.id,
        .bytes = try base64(arena, response.bytes),
        .end = true,
    });
}

fn stream_open(
    runner: *Runner,
    session: *Session,
    request: *const Answer.Request,
    sent: Sent,
    bytes: []const u8,
) !void {
    try session.sent.append(runner.arena, sent);
    if (session.streams.full()) {
        // The server has no more places: it would refuse this one.
        session.sent.items[session.sent.items.len - 1].refused = "more streams than the " ++
            "server keeps open";
        _ = try session.ask(runner, .{
            .do = "answer",
            .id = request.id,
            .bytes = "",
            .end = true,
        });
        return;
    }
    // A connection no stream is on: in turn, so that one just closed has
    // been seen closed by the server before it is used again, and past
    // those still open. One is free: the streams here are fewer.
    const client = for (0..sim_project.stream_clients) |_| {
        const candidate = sim_project.client_stream_first +
            session.stream_clients_used % sim_project.stream_clients;
        session.stream_clients_used += 1;
        if (runner.sim.stream_free(candidate)) break candidate;
    } else unreachable;
    try runner.sim.stream_open(client, bytes);
    session.streams.push(.{ .id = request.id, .client = client });
    // Its first page is its request's answer: delivered here, so that
    // what its action ran is read before the next request's.
    for (0..turns_max) |_| {
        const state = try runner.sim.streams_turn();
        _ = try streams_deliver(runner, session);
        if (state != .busy) break;
    } else return error.PageNeverRests;
    try runner.operations_take();
}

/// A person follows a link, or the page sends them on: the address is
/// asked for as a browser asks, and what answers is the open page.
fn navigate(runner: *Runner, session: *Session, leave: *const Answer.Leave) !void {
    const arena = runner.arena;
    const person = runner.person_of(leave.person);
    var sent: Sent = .{
        .person = person.name,
        .kind = .navigation,
        .method = "GET",
        .url = leave.url,
        .body = null,
    };
    if (leave.url.len > check_run.http_path_max / 2) {
        sent.refused = "longer than the server reads";
        try session.sent.append(arena, sent);
        return;
    }
    var bytes: std.ArrayListUnmanaged(u8) = .empty;
    const writer = bytes.writer(arena);
    try writer.print("GET {s} HTTP/1.1\r\nHost: check\r\nConnection: close\r\n" ++
        "Sec-Fetch-Site: same-origin\r\n", .{leave.url});
    if (person.cookie) |cookie| try writer.print("Cookie: {s}\r\n", .{cookie});
    try writer.writeAll("\r\n");
    const before = runner.operations.items.len;
    const response = try runner.sim.request_run(bytes.items);
    try runner.sim.settle();
    cookie_keep(person, response.bytes);
    try runner.operations_take();
    sent.operation = operation_first(runner, before);
    try session.sent.append(arena, sent);
    _ = try session.ask(runner, .{
        .do = "open",
        .person = person.name,
        .url = leave.url,
        .response = try base64(arena, response.bytes),
        .now_ms = Session.now_ms(runner),
    });
}

/// The first operation since `before` that a request began: a stream's
/// re-render and a worker's action are the server's own.
fn operation_first(runner: *const Runner, before: usize) ?usize {
    for (runner.operations.items[before..], before..) |*operation, index| {
        if (operation.kind == .request) return index;
    }
    return null;
}

fn cookie_keep(person: *Runner.Person, response: []const u8) void {
    const cookie = sim_project.header_value(response, "Set-Cookie") orelse return;
    assert(std.mem.startsWith(u8, cookie, auth.cookie_name ++ "="));
    person.cookie = cookie[0 .. std.mem.indexOfScalar(u8, cookie, ';') orelse cookie.len];
}

fn request_bytes(
    arena: std.mem.Allocator,
    person: *const Runner.Person,
    request: *const Answer.Request,
    body: ?[]const u8,
) ![]const u8 {
    var bytes: std.ArrayListUnmanaged(u8) = .empty;
    const writer = bytes.writer(arena);
    try writer.print("{s} {s} HTTP/1.1\r\nHost: check\r\n", .{ request.method, request.url });
    // A stream's connection stays; every other request has one of its own.
    if (request.kind != .stream) try writer.writeAll("Connection: close\r\n");
    try writer.writeAll("Sec-Fetch-Site: same-origin\r\n");
    for (request.headers) |header| {
        // The browser's own to say, and not a script's.
        const own = [_][]const u8{ "host", "connection", "cookie", "content-length" };
        const browsers = for (own) |name| {
            if (std.ascii.eqlIgnoreCase(header[0], name)) break true;
        } else std.ascii.startsWithIgnoreCase(header[0], "sec-");
        if (browsers) continue;
        if (std.mem.indexOfAny(u8, header[0], "\r\n:") != null) continue;
        if (std.mem.indexOfAny(u8, header[1], "\r\n") != null) continue;
        try writer.print("{s}: {s}\r\n", .{ header[0], header[1] });
    }
    if (person.cookie) |cookie| try writer.print("Cookie: {s}\r\n", .{cookie});
    if (body) |given| try writer.print("Content-Length: {d}\r\n", .{given.len});
    try writer.writeAll("\r\n");
    if (body) |given| try writer.writeAll(given);
    return bytes.items;
}

/// An answer of the pages' program that it cannot have given.
pub fn answer_fault(comptime what: []const u8) error{PagesFault} {
    Process.fault_say("it answered with " ++ what);
    return error.PagesFault;
}

fn base64(arena: std.mem.Allocator, bytes: []const u8) ![]const u8 {
    const encoder = std.base64.standard.Encoder;
    const text = try arena.alloc(u8, encoder.calcSize(bytes.len));
    return encoder.encode(text, bytes);
}

// --- What a person sees ---

/// The text of the page a person has open, as they see it now: what is
/// hidden is not in it, and a field holds what was typed.
pub fn text_of(runner: *Runner, person: []const u8) ![]const u8 {
    const session = &runner.pages.?;
    const answer = try session.ask(runner, .{ .do = "look", .person = person });
    const result = answer.result orelse return answer_fault("no page to look at");
    const html = field_text(result, "html") orelse return answer_fault("no page to look at");
    const document = try std.mem.concat(runner.arena, u8, &.{
        "HTTP/1.1 200 OK\r\nContent-Type: text/html\r\n\r\n",
        html,
    });
    return check_page.text_of(runner.arena, document);
}

fn field_text(value: std.json.Value, name: []const u8) ?[]const u8 {
    if (value != .object) return null;
    const field = value.object.get(name) orelse return null;
    return if (field == .string) field.string else null;
}

fn field_count(value: std.json.Value, name: []const u8) u64 {
    if (value != .object) return 0;
    const field = value.object.get(name) orelse return 0;
    return if (field == .integer and field.integer >= 0) @intCast(field.integer) else 0;
}

fn field_true(value: std.json.Value, name: []const u8) bool {
    if (value != .object) return false;
    const field = value.object.get(name) orelse return false;
    return field == .bool and field.bool;
}

/// The names a refusal gives, each quoted, as one line.
fn named_words(arena: std.mem.Allocator, value: std.json.Value) ![]const u8 {
    var text: std.ArrayListUnmanaged(u8) = .empty;
    const writer = text.writer(arena);
    if (value != .object) return "";
    const named = value.object.get("named") orelse return "";
    if (named != .array) return "";
    for (named.array.items, 0..) |item, index| {
        if (item != .string) continue;
        if (index > 0) try writer.writeAll(", ");
        try writer.print("\"{s}\"", .{item.string});
    }
    const count = field_count(value, "count");
    if (count > named.array.items.len) {
        try writer.print(", and {d} more", .{count - named.array.items.len});
    }
    return text.items;
}

// --- The steps ---

/// `ann clicks "..."`, `ann types "..." in "..."`, `ann sees`.
pub fn play(runner: *Runner, step: *const check_steps.PageStep, index: u32) !?Failure {
    const session = if (runner.pages) |*session| session else return error.PagesNotGiven;
    const person = runner.person_of(step.who.text);
    // Opened above: `check_before.zig`.
    assert(person.page_open);
    assert(session.begun);
    const in: ?[]const u8 = if (step.in) |in| try runner.values.text_filled(in.text) else null;
    const done: ?std.json.Value = switch (step.act) {
        .sees => null,
        .clicks => |clicks| (try session.ask(runner, .{
            .do = "click",
            .person = person.name,
            .text = clicks.text,
            .in = in,
        })).result,
        .types => |types| (try session.ask(runner, .{
            .do = "type",
            .person = person.name,
            .text = try runner.values.typed(types.text.text),
            .control = types.control.text,
            .in = in,
        })).result,
    };
    try rest(runner);
    const page = try text_of(runner, person.name);
    try runner.step_done(page);
    if (done) |result| {
        if (try act_refused(runner, step, result, index)) |refused| {
            var failure = refused;
            failure.page = page;
            return failure;
        }
    }
    // Before what it sent: a script that threw sent what it sent by then.
    if (try step_failure(runner, index, step.who)) |failure| return failure;
    if (try sent_check(runner, session, step, index)) |found| {
        var failure = found;
        failure.page = page;
        return failure;
    }
    const asked = try check_pages_has.ask(runner, .{ .open = person.name }, step.page);
    for (step.page, 0..) |*line, at| {
        if (line.has != null) {
            if (try asked.failure(runner, at, page, index)) |found| return found;
            continue;
        }
        const said = try check_page.says(runner.arena, page, line.text);
        switch (line.kind) {
            .shows => if (said) continue,
            .hides => if (!said) continue,
        }
        var failure = try runner.fail(index, line.source, "{s}", .{
            if (said) "the page says it" else "the page does not say it",
        });
        failure.page = page;
        return failure;
    }
    return null;
}

/// Why the page could not do what the step says, when it could not.
fn act_refused(
    runner: *Runner,
    step: *const check_steps.PageStep,
    result: std.json.Value,
    index: u32,
) !?Failure {
    const arena = runner.arena;
    const why = field_text(result, "why");
    const clicks = step.act == .clicks;
    const at: Word = switch (step.act) {
        .clicks => |text| text.source,
        .types => |types| types.control.source,
        .sees => unreachable,
    };
    const what = if (clicks) "button or link" else "field";
    const named = try named_words(arena, result);
    if (why == null) {
        if (!field_true(result, "disabled")) return null;
        return try runner.fail(index, at, "it is disabled: a person cannot {s}", .{
            if (clicks) "press it" else "type in it",
        });
    }
    if (std.mem.eql(u8, why.?, "no_id")) {
        return try runner.fail(index, step.in.?, "the page has no element of this id", .{});
    }
    if (std.mem.eql(u8, why.?, "none")) {
        const failure = try runner.fail(index, at, "no {s} {s}", .{
            what,
            if (clicks) "says this" else "has this name",
        });
        const offers = if (clicks) "the page offers" else "the page's fields";
        return failure.noted(if (named.len == 0)
            try std.fmt.allocPrint(arena, "the page has no {s}{s}", .{
                what,
                if (step.in != null) " under this id" else "",
            })
        else
            try std.fmt.allocPrint(arena, "{s}: {s}", .{ offers, named }));
    }
    if (std.mem.eql(u8, why.?, "several")) {
        const failure = try runner.fail(index, at, "{d} {s}s {s}", .{
            field_count(result, "count"),
            if (clicks) "buttons or link" else "field",
            if (clicks) "say this" else "have this name",
        });
        // A label a screen reader says may tell them apart (`page_code.mjs`).
        const by_name = if (field_true(result, "called")) ", or by what it is called" else "";
        return failure.noted(try std.fmt.allocPrint(arena, "say which with `in #<id>` " ++
            "after the step, an id of its own or of what it is in{s}\nthey are: {s}", .{
            by_name,
            named,
        }));
    }
    if (std.mem.eql(u8, why.?, "too_long")) {
        return try runner.fail(index, step.act.types.text.source, "the field takes {d} " ++
            "characters at most (`maxlength`): a person cannot type this", .{
            field_count(result, "count"),
        });
    }
    if (std.mem.eql(u8, why.?, "no_option")) {
        const failure = try runner.fail(index, step.act.types.text.source, "the list has " ++
            "no such choice", .{});
        return failure.noted(try std.fmt.allocPrint(arena, "its choices: {s}", .{named}));
    }
    return answer_fault("an answer to a step that is none");
}

/// Whether the step sent what its `->` lines say, in their order.
fn sent_check(
    runner: *Runner,
    session: *const Session,
    step: *const check_steps.PageStep,
    index: u32,
) !?Failure {
    var counted: usize = 0;
    for (session.sent.items) |*sent| {
        if (sent.kind == .stream) continue;
        // Another person's page, redrawn by this step, may ask too.
        if (!std.mem.eql(u8, sent.person, step.who.text)) continue;
        defer counted += 1;

        const words = try sent_words(runner, sent);
        if (counted >= step.expected.len) {
            const at = step.nothing orelse if (step.expected.len > 0)
                step.expected[step.expected.len - 1].status
            else
                step.who;
            // Which one, `sent` says below.
            const failure = try runner.fail(index, at, "the page sent {s}", .{
                if (step.expected.len == 0) "a request" else "one more request",
            });
            if (step.act == .sees) return failure;
            return failure.noted("say each request the step sends on a line of its own " ++
                "under it: `-> <action> <status>`");
        }
        const expected = &step.expected[counted];
        if (sent.refused) |why| {
            return try runner.fail(index, expected.action, "the page's request was not " ++
                "sent, {s}: {s}", .{ why, words });
        }
        const operation: *const Operation = if (sent.operation) |at|
            &runner.operations.items[at]
        else
            return try runner.fail(index, expected.action, "no action took it: {s}", .{words});
        if (operation.answer == .failed and operation.answer.failed.cause.declined()) {
            return try runner.fail(index, expected.action, "no action took it: {s}", .{words});
        }
        if (!std.mem.eql(u8, operation.action, expected.action.text)) {
            return try runner.fail(index, expected.action, "`{s}` answered: {s}", .{
                operation.action,
                operation.answer_words(),
            });
        }
        switch (operation.answer) {
            .status => |status| if (!std.mem.eql(u8, status, expected.status.text)) {
                return try runner.fail(index, expected.status, "it answered `{s}`", .{status});
            },
            .none, .failed => return try runner.fail(index, expected.status, "`{s}` gave " ++
                "no status: {s}", .{ operation.action, operation.answer_words() }),
        }
    }
    if (counted == step.expected.len) return null;
    const expected = &step.expected[counted];
    const failure = try runner.fail(index, expected.action, "the page sent {s}", .{
        if (counted == 0) "no request" else "no more requests",
    });
    if (counted > 0) return failure;
    return failure.noted("for a press that sends none: `-> nothing`");
}

/// A request as one line: `POST /orders {...} -> create_order ok`.
fn sent_words(runner: *Runner, sent: *const Sent) ![]const u8 {
    var text: std.ArrayListUnmanaged(u8) = .empty;
    const writer = text.writer(runner.arena);
    try writer.print("{s} {s}", .{ sent.method, sent.url });
    if (sent.body) |body| {
        const shown = body[0..@min(body.len, body_shown_max)];
        try writer.print(" {s}{s}", .{ shown, if (shown.len < body.len) "..." else "" });
    }
    if (sent.kind == .stream) try writer.writeAll(" (the page's stream)");
    if (sent.refused) |why| {
        try writer.print(" (not sent: {s})", .{why});
    } else if (sent.operation) |at| {
        const operation = &runner.operations.items[at];
        try writer.print(" -> {s} {s}", .{ operation.action, operation.answer_words() });
    } else if (sent.kind != .stream) {
        try writer.writeAll(" -> no action took it");
    }
    return text.items;
}

/// What a page did in this step that fails it whatever the step expects:
/// its script threw, or it used what the page of `check` does not have.
pub fn step_failure(runner: *Runner, index: u32, at: Word) !?Failure {
    const session = if (runner.pages) |*session| session else return null;
    const arena = runner.arena;
    if (session.lacks.items.len > 0) {
        const lack = session.lacks.items[0];
        var failure = try runner.fail(index, at, "not tested here: {s}{s}page uses what the " ++
            "page of `check` does not have", .{
            lack.person,
            if (lack.person.len > 0) "'s " else "a ",
        });
        var note: std.ArrayListUnmanaged(u8) = .empty;
        for (session.lacks.items, 0..) |*item, number| {
            if (number > 0) try note.append(arena, '\n');
            try note.appendSlice(arena, item.name);
        }
        failure.note = note.items;
        return failure;
    }
    if (session.errors.items.len == 0) return null;
    const first = session.errors.items[0];
    var failure = try runner.fail(index, at, "{s}{s}page's script threw", .{
        first.person,
        if (first.person.len > 0) "'s " else "a ",
    });
    var note: std.ArrayListUnmanaged(u8) = .empty;
    for (session.errors.items, 0..) |*item, number| {
        if (number > 0) try note.append(arena, '\n');
        try note.appendSlice(arena, item.text);
    }
    failure.note = note.items;
    return failure;
}

/// What the pages sent and reported in the step, for its failure.
pub fn failure_fill(runner: *Runner, failure: *Failure) !void {
    const session = if (runner.pages) |*session| session else return;
    const arena = runner.arena;
    if (session.sent.items.len > 0) {
        var text: std.ArrayListUnmanaged(u8) = .empty;
        for (session.sent.items, 0..) |*sent, number| {
            if (number > 0) try text.append(arena, '\n');
            // As a test writes a request: who, and what.
            try text.writer(arena).print("{s} {s}", .{
                sent.person,
                try sent_words(runner, sent),
            });
        }
        failure.sent = text.items;
    }
    if (session.reports.items.len > 0) {
        var text: std.ArrayListUnmanaged(u8) = .empty;
        for (session.reports.items, 0..) |*report, number| {
            if (number > 0) try text.append(arena, '\n');
            try text.writer(arena).print("{s}: {s}", .{ report.person, report.text });
        }
        failure.reports = text.items;
    }
}

/// The errors of this file that are the project's doing, or the
/// machine's, in a developer's words; null for any other.
pub fn error_words(err: anyerror) ?struct { label: []const u8, note: []const u8 } {
    return switch (err) {
        error.PageNeverAnswered => .{
            .label = "a page's script did not end in 30 seconds",
            .note = "most often this is a loop that does not end, in a script of the page " ++
                "or in what a press runs",
        },
        error.PageNeverRests => .{
            .label = std.fmt.comptimePrint("the page did not come to rest: more than {d} " ++
                "requests and answers in this step", .{turns_max}),
            .note = "a page that asks again on every answer has no end: see `sent` below",
        },
        error.PageTimeStops => .{
            .label = std.fmt.comptimePrint("the time stopped more than {d} times for the " ++
                "pages that are open", .{time_stops_max}),
            .note = "at each timer of a page, and each time the server sends a live page " ++
                "its sign of life: let less time pass in one step, as `after 24h` twice " ++
                "for two days",
        },
        error.PageAnswerTooLong => .{
            .label = "a page gave more than 16 MiB in this step: what it shows and the " ++
                "requests it made",
            .note = "the next test starts the pages anew",
        },
        error.PagesEnded => .{
            .label = "the program that runs the pages ended in this step",
            .note = "what it said as it ended, if anything, is above. Most often a script " ++
                "of the page used more memory than node gives. The next test starts it anew",
        },
        error.PagesFault => .{
            .label = "the program that runs the pages failed: a fault of Kissly, not " ++
                "of your page",
            .note = "its words are above: send us them and this test",
        },
        else => null,
    };
}

test "Process: one that never answers, or ends, is ended; the next command starts another" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    var process: Process = .{
        .allocator = std.testing.allocator,
        .command = "exec sleep 60",
        .timeout_ms = 50,
    };
    defer process.end();

    // In a script that does not end: no line in its time.
    try std.testing.expectError(error.PageNeverAnswered, process.ask(arena, .{ .do = "look" }));
    try std.testing.expect(process.child == null);

    // Gone as it was asked.
    process.command = "read line; exit 3";
    process.timeout_ms = answer_timeout_ms;
    try std.testing.expectError(error.PagesEnded, process.ask(arena, .{ .do = "look" }));
    try std.testing.expect(process.child == null);

    // Neither holds the next test up: a new process answers.
    process.command = "while read line; do echo '{\"timer_ms\": 7}'; done";
    const answer = try process.ask(arena, .{ .do = "look" });
    try std.testing.expectEqual(@as(?i64, 7), answer.timer_ms);
    try std.testing.expectEqual(@as(u64, 3), process.asked);
}
