//! The stand-in for the outside, when `check` runs a worker's own code
//! (`check_worker_code.zig`): a process of its own, in a network, a list
//! of processes and a view of the files of its own
//! (`check_worker_sandbox.zig`), that starts the project's workers'
//! process (`packages/ts/src/bin/framework-worker-run.ts`), is every
//! address that process connects to, and answers what it sends there as a
//! service that is broken answers: each `Case`.
//!
//! It runs one worker, with the id and data a test gave it, twice for
//! each case, and writes down what the worker sent and how its run ended
//! (`Outcome`). The two tries are two processes, each of which plays
//! every case: a try again is a new run in a process that may be another,
//! so a value a module makes when it loads (a key) differs between the
//! tries as it does between two days. It judges nothing:
//! `check_worker_code.zig` reads the outcome, and says it.
//!
//! What it answers is fixed, and none of it is what a service that works
//! would say: `check` does not make up what a bank answers.
//!
//! **Time.** A worker is given the whole of its `// timeout`, and nobody
//! waits for it: the clock in the workers' process is ours
//! (`packages/ts/src/worker_clock.ts`). When that process says it only
//! waits (`idle`), the stand-in reads everything that has come, and says
//! so (`quiet`) with a count of what it did since; told the same twice,
//! the process moves its clock to its next timer. So a request that is
//! never answered is waited for until the worker's own limit or its
//! `// timeout`, in no time. When the `// timeout` has passed
//! (`aborted`), time is the machine's again: a run that is still going
//! `stop_grace_ms` later is one that does not stop, which was waited out
//! and not guessed. A wait the clock cannot reach (a child process, a
//! socket's own timeout) takes its real time, up to `run_limit_ms`; a run
//! stopped there is said, and never fails.
//!
//! One thread, one loop (`Standin.turn`): the `connect`s of the process
//! held, its connections, the names it asks, and what it says of its run.
//! Nothing here waits for the worker but the loop, and the loop has an
//! end for every wait (`run_limit_ms`, `stop_grace_ms`, `load_limit_ms`).

const std = @import("std");
const stdx = @import("stdx");
const assert = std.debug.assert;
const linux = std.os.linux;
const posix = std.posix;

const protocol = @import("dte/protocol.zig");
const sandbox = @import("check_worker_sandbox.zig");

const errno = sandbox.errno;

/// How the stand-in answers a request, the same for every request of a
/// run. Each is a way a service fails; none is a way it works.
pub const Case = enum(u8) {
    /// The request is read whole, and the connection is cut.
    cut,
    /// The request is read whole, and nothing is ever answered: the
    /// worker waits until a limit of its own, or its `// timeout`.
    no_answer,
    status_500,
    status_400,
    status_402,
    /// 200, and no body.
    empty_200,

    pub const all = std.enums.values(Case);

    /// As the file and the terminal name it.
    pub fn words(case: Case) []const u8 {
        return switch (case) {
            .cut => "connection cut",
            .no_answer => "no answer",
            .status_500 => "500",
            .status_400 => "400",
            .status_402 => "402",
            .empty_200 => "empty 200",
        };
    }

    fn status(case: Case) ?[]const u8 {
        return switch (case) {
            .cut, .no_answer => null,
            .status_500 => "500 Internal Server Error",
            .status_400 => "400 Bad Request",
            .status_402 => "402 Payment Required",
            .empty_200 => "200 OK",
        };
    }
};

/// The most bytes of a request's first line and headers. What it bounds:
/// a connection's memory. Why this number: Node refuses to send or take
/// more (its `--max-http-header-size`, 16 KiB). More is no request we
/// read (`Request.kind == .unread`), and its connection is cut.
pub const head_size_max = 16 * 1024;

/// The most bytes of a request's body that are kept, to be shown and
/// compared; the rest is read and counted (`Request.body_bytes`). What it
/// bounds: a connection's memory, and the outcome. Why this number: what
/// a worker is given is at most 4,080 bytes of data, and a body made of
/// it and a row or two is a few KiB; this is ten times a large one. A
/// longer body is said by its length, and none of it is shown.
pub const body_kept_max = 48 * 1024;

/// The most bytes of a body that are read. What it bounds: `check`, on a
/// worker that sends for ever. Why this number: a file a worker uploads
/// (a PDF, a picture) is a few MiB. A longer one is not read to its end:
/// the connection is cut, and that is said (`Request.kind == .long`).
pub const body_size_max = 16 * 1024 * 1024;

/// The most connections held at once. What it bounds: the loop's table
/// and its memory (each has `head_size_max + body_kept_max`, touched when
/// used). Why this number: a worker that asks once for each line of an
/// order asks tens at once, and Node opens a connection for each; this is
/// several times that. One more is cut at once, and said
/// (`Try.connections_refused`).
pub const connections_max = 128;

/// The most requests written down of one run. What it bounds: the
/// outcome (with `body_kept_max`), and a worker that asks again for
/// ever. Why this number: half of `connections_max`, so that a worker
/// that asks for every line at once has them all in the file. Those past
/// it are answered as the others, and counted (`Try.requests_more`).
pub const requests_max = 64;

/// How long one run may take by the machine's clock before its
/// `// timeout` has passed by its own. What it bounds: `check`, on a
/// worker that waits for something its clock does not reach, or works.
/// Why this number: timers are jumped and the stand-in answers at once,
/// so this time is the worker's own work, and its waits for a child or a
/// socket's own limit; ten seconds is long for either. A run still going
/// then is stopped, written down as one that did not end, and fails
/// nothing: work that is the worker's own (a picture made smaller) may
/// take longer than this, rightly.
pub const run_limit_ms = 10_000;

/// How long a run has to end once its `// timeout` has passed
/// (`ctx.signal`): the server's own grace, after which the server kills
/// the process. Waited by the machine's clock. A run that is still going
/// after this is a worker that does not stop.
pub const stop_grace_ms: u32 = protocol.worker_stop_grace_ms;

/// How long the workers' process has to load the project. What it
/// bounds: `check`, on a project whose files do not finish loading. Why
/// this number: the shop loads in half a second, a large project on a
/// slow machine in a few; thirty is far past both. One that takes longer
/// is not run, and said.
pub const load_limit_ms = 30_000;

/// The most bytes kept of what the workers' processes print.
/// What it bounds: the file `check` keeps them in. Why this number: a
/// stack is a few KiB, and a worker that logs each step a few dozen
/// lines. The rest is read, so that the process is not held by a full
/// pipe, and dropped; the file's last line says how much.
pub const printed_size_max = 256 * 1024;

/// The most bytes of one line the workers' process writes: a query (its
/// SQL, `protocol.sql_max`, and parameters as hex), or how a run ended
/// (the data it named, `protocol.worker_result_max`, or what it threw,
/// `protocol.failure_text_max`, each escaped as JSON, at most six bytes
/// for one). A longer line is no line of ours: the process is ended.
const line_size_max = 64 * 1024;

/// The address every name is answered with: of the range kept for
/// examples (192.0.2.0/24), which is nobody's. The worker's `connect` to
/// it ends at the stand-in like every other.
const names_answer = [4]u8{ 192, 0, 2, 1 };

pub const Header = struct { name: []const u8, value: []const u8 };

pub const Request = struct {
    kind: Kind,
    /// Where `connect` was told to go.
    address: []const u8,
    port: u16,
    /// With `tls`, the name it asked for; with `http`, its `Host`.
    host: []const u8 = "",
    method: []const u8 = "",
    /// The path, and what follows it.
    target: []const u8 = "",
    headers: []const Header = &.{},
    /// The body's first bytes: all of it when `body_bytes` is its length.
    body: []const u8 = "",
    body_bytes: u64 = 0,
    /// With `unread`: how many bytes came.
    bytes: u32 = 0,

    pub const Kind = enum {
        http,
        /// It began a secret connection (`https`), which the stand-in
        /// cannot answer: the connection was cut.
        tls,
        /// What came is no HTTP request. Nothing came (`bytes == 0`) when
        /// it connected and waited for the service to speak first.
        unread,
        /// An HTTP request whose body is longer than `body_size_max`:
        /// not read to its end, and the connection cut.
        long,
    };
};

pub const Ending = union(enum) {
    /// It returned after `action.<name>(id, data)`.
    named: struct { action: []const u8, data: []const u8 },
    /// It returned, and named no action.
    none: void,
    threw: struct { text: []const u8 },
    /// Its `// timeout` passed, and it was still going `stop_grace_ms`
    /// later by the machine's clock: killed.
    hung: void,
    /// It was still going after `run_limit_ms` by the machine's clock,
    /// before its `// timeout` had passed by its own: stopped.
    unended: void,
    /// Its process ended by itself.
    lost: void,
};

pub const Try = struct {
    requests: []const Request,
    ending: Ending,
    /// Its `// timeout` passed (`ctx.signal`) before it ended.
    signalled: bool = false,
    /// It asked for a file (`pack`, `unpack`), which no run here is
    /// given.
    asked_file: bool = false,
    requests_more: u32 = 0,
    connections_refused: u32 = 0,
    /// After its `// timeout` had passed: the wait it began first, in
    /// milliseconds, and how many requests it sent.
    waited_ms: ?u32 = null,
    requests_after: u32 = 0,
    /// When it ended or was killed, a request of it was still owed its
    /// answer.
    owed: bool = false,
    /// Its process was ended after it: its function did not return, and
    /// the cases after it were played in a new one.
    process_ended: bool = false,
};

/// One case: the first process's run of it and, when there is one, the
/// second's.
pub const CaseRun = struct { case: Case, tries: []const Try };

pub const Outcome = struct {
    /// The machine cannot hold the process: nothing was run.
    refusal: ?sandbox.Refusal = null,
    /// The workers' process did not load the project: why, in its words.
    load_failed: ?[]const u8 = null,
    cases: []const CaseRun = &.{},
    /// `connect`s to a socket of a file's name, refused.
    file_sockets_refused: u32 = 0,
    /// The lines the process printed, by `console.log` or as errors.
    printed_lines: u32 = 0,
};

/// What `check` gives the stand-in.
pub const Options = struct {
    /// `sh -c`, from the project's directory.
    command: [*:0]const u8,
    /// The whole environment of the workers' process, but the descriptor
    /// its answers go to and the time its clock begins at.
    environment: []const [*:0]const u8,
    /// A file that holds `sandbox.names_file`.
    names_path: [*:0]const u8,
    /// Where what the process prints is kept, each line under the case it
    /// was printed in.
    printed_path: [*:0]const u8,
    /// `TMPDIR`, as the worker is given it.
    temporary: [*:0]const u8,
    /// The project's `.env` files: empty for the worker.
    hidden: []const [*:0]const u8,
    worker: []const u8,
    id: []const u8,
    /// JSON.
    data: []const u8,
    /// The test's time at the step, in milliseconds.
    now_ms: u64,
    /// The worker's `// timeout`.
    timeout_ms: u32,
    /// The stand-in's words to `check`, and `check`'s answers.
    to_check: posix.fd_t,
    from_check: posix.fd_t,
};

/// Frames to `check`: `[kind: u8][length: u32 LE][bytes]`.
pub const frame_query: u8 = 'q';
pub const frame_done: u8 = 'd';

/// The stand-in's whole life: called in the process made for it, and
/// never returns. Its outcome is the last frame it writes.
///
/// Two processes: this one leaves the machine's network and processes
/// (`sandbox.enter`) and waits; the one it then makes is the first of the
/// new list of processes, and is the stand-in. When that one ends, the
/// kernel ends every process a worker started.
pub fn serve(options: *const Options) noreturn {
    var arena_instance = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    const arena = arena_instance.allocator();
    // Before the files are read-only for this process: it stays open.
    const printed = posix.openZ(
        options.printed_path,
        .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true },
        0o644,
    ) catch -1;
    if (sandbox.enter()) |refusal| outcome_say(arena, options, .{ .refusal = refusal });
    const first = posix.fork() catch outcome_say(arena, options, .{ .refusal = .processes });
    if (first != 0) {
        // `check` reads the stand-in's end of these, not this one's.
        posix.close(options.to_check);
        posix.close(options.from_check);
        var status: u32 = 0;
        _ = linux.waitpid(first, &status, 0);
        posix.exit(0);
    }
    // Dies with the process that waits for it, which dies with `check`.
    _ = linux.prctl(@intFromEnum(linux.PR.SET_PDEATHSIG), posix.SIG.KILL, 0, 0, 0);
    const outcome = outcome_make(arena, options, printed) catch |err| Outcome{
        .load_failed = std.fmt.allocPrint(arena, "the stand-in itself failed ({s}): that is " ++
            "Kissly's mistake, and not yours", .{@errorName(err)}) catch "the stand-in failed",
    };
    outcome_say(arena, options, outcome);
}

fn outcome_say(arena: std.mem.Allocator, options: *const Options, outcome: Outcome) noreturn {
    const text = std.json.stringifyAlloc(arena, outcome, .{}) catch posix.exit(3);
    frame_write(options.to_check, frame_done, text) catch posix.exit(3);
    posix.exit(0);
}

fn outcome_make(
    arena: std.mem.Allocator,
    options: *const Options,
    printed: posix.fd_t,
) !Outcome {
    assert(options.timeout_ms > 0);
    if (sandbox.files_hold(&.{
        .names_path = options.names_path,
        .temporary = options.temporary,
        .hidden = options.hidden,
    })) |refusal| return .{ .refusal = refusal };

    var standin = try Standin.init(arena, options, printed);
    defer standin.printed_end();

    const first = try standin.play(0, null);
    if (first.refusal != null or first.load_failed != null) return first;
    const second = try standin.play(1, first.cases);
    if (second.refusal != null or second.load_failed != null) return second;
    if (standin.notifications.descriptor_refused) return .{ .refusal = .descriptor };
    return .{
        .cases = second.cases,
        .file_sockets_refused = standin.notifications.file_sockets_refused,
        .printed_lines = standin.printed_lines,
    };
}

/// Each case is run this often: the second try is the one a person or a
/// cron makes when the first came to nothing, and what the two send is
/// compared (`check_worker_said.zig`).
pub const tries_count = 2;

/// How much later the second try's clock is than the first's. A try again
/// is later, and the amount is one that every time a worker writes shows,
/// to the second: so a value made of the time differs between the tries
/// in every `check`, and the file says `<varies>` for it. The clock
/// stands still while code runs (`worker_clock.ts`), so nothing else of
/// the time differs.
pub const try_later_ms = 1000;

/// Whether another case can end otherwise than this one did. It cannot
/// when the try sent no request the stand-in answers by the case: a
/// worker that asked nothing, or only began secret connections.
fn cases_differ(tried: *const Try) bool {
    for (tried.requests) |*request| if (request.kind == .http) return true;
    return false;
}

const Connection = struct {
    fd: posix.fd_t,
    /// `head_size_max`, then `body_kept_max`.
    buffer: []u8,
    head_len: u32 = 0,
    destination: sandbox.Destination,
    state: enum { head, body, held } = .head,
    /// What it sent is written down.
    recorded: bool = false,
    /// The worker only waited while this was open and had sent nothing.
    waited: bool = false,
    /// With `body` and `held`.
    http: Http = undefined,
    body: BodyReader = undefined,

    fn head(connection: *const Connection) []const u8 {
        return connection.buffer[0..connection.head_len];
    }

    fn kept(connection: *const Connection) []u8 {
        return connection.buffer[head_size_max..];
    }

    /// How many bytes it sent, as far as they were read.
    fn bytes_came(connection: *const Connection) u32 {
        const body = if (connection.state == .head) 0 else connection.body.raw;
        return @intCast(@min(connection.head_len + body, std.math.maxInt(u32)));
    }
};

const Process = struct {
    pid: linux.pid_t,
    commands: posix.fd_t,
    answers: posix.fd_t,
    /// What it prints, its output and its printed; null when it has closed
    /// both.
    printed: ?posix.fd_t,
    line: []u8,
    line_len: u32 = 0,
    ready: bool = false,
    load_failed: ?[]const u8 = null,
    ended: bool = false,
};

/// What the workers' process writes, one a line.
const Said = struct {
    ready: ?bool = null,
    load_failed: ?[]const u8 = null,
    /// Passed on to `check` as it is (`check_worker_code.zig` reads it).
    query: ?std.json.Value = null,
    file: ?[]const u8 = null,
    idle: ?u64 = null,
    aborted: ?bool = null,
    waits: ?u32 = null,
    settled: ?bool = null,
    end: ?struct {
        kind: []const u8,
        action: []const u8 = "",
        data: []const u8 = "",
        text: []const u8 = "",
    } = null,
};

const Standin = struct {
    arena: std.mem.Allocator,
    options: *const Options,
    stream_4: posix.fd_t,
    stream_6: ?posix.fd_t,
    names_4: posix.fd_t,
    names_6: ?posix.fd_t,
    notifications: sandbox.Notifications,
    process: ?Process = null,
    /// Which try the process that runs is of: its clock is that much
    /// later (`try_later_ms`).
    nth: u32 = 0,
    connections: [connections_max]?Connection = [_]?Connection{null} ** connections_max,
    buffers: [connections_max][]u8,
    scratch: []u8,
    printed: posix.fd_t,
    printed_kept: u64 = 0,
    printed_dropped: u64 = 0,
    printed_lines: u32 = 0,
    /// The case that runs, until a line is printed in it.
    printed_heading: ?Case = null,
    /// Goes up with everything the loop does for the worker: a `connect`,
    /// a connection, bytes read, a name answered.
    activity: u64 = 0,
    /// Where an HTTP request went, in the process that runs: a
    /// connection there that sends nothing is a client's spare.
    places: std.ArrayListUnmanaged(Place) = .empty,
    // --- The run that is on ---
    case: Case = .cut,
    requests: std.ArrayListUnmanaged(Request) = .empty,
    requests_more: u32 = 0,
    requests_after: u32 = 0,
    connections_refused: u32 = 0,
    ending: ?Ending = null,
    asked_file: bool = false,
    /// The process said that the worker only waits, and is owed `quiet`.
    idle_asked: ?u64 = null,
    /// The process said that the worker's `// timeout` passed.
    aborted: bool = false,
    /// The process said, after the run's end, that nothing more of the
    /// run is on its way to us.
    settled: bool = false,
    waited_ms: ?u32 = null,

    const Place = struct { destination: sandbox.Destination };

    fn init(arena: std.mem.Allocator, options: *const Options, printed: posix.fd_t) !Standin {
        var four: posix.sockaddr.in = .{
            .port = 0,
            .addr = @bitCast([4]u8{ 127, 0, 0, 1 }),
        };
        const size_4 = @sizeOf(posix.sockaddr.in);
        const stream_4 = try listener(@ptrCast(&four), size_4, posix.SOCK.STREAM);
        var six: posix.sockaddr.in6 = .{
            .port = 0,
            .flowinfo = 0,
            .addr = @splat(0),
            .scope_id = 0,
        };
        six.addr[15] = 1;
        // A machine without IPv6 has no such socket, and no worker of it
        // makes one.
        const size_6 = @sizeOf(posix.sockaddr.in6);
        const stream_6 = listener(@ptrCast(&six), size_6, posix.SOCK.STREAM) catch
            null;
        var four_length: posix.socklen_t = @sizeOf(posix.sockaddr.in);
        try posix.getsockname(stream_4, @ptrCast(&four), &four_length);
        var six_length: posix.socklen_t = @sizeOf(posix.sockaddr.in6);
        if (stream_6) |fd| try posix.getsockname(fd, @ptrCast(&six), &six_length);

        var names_four = four;
        names_four.port = std.mem.nativeToBig(u16, 53);
        const names_4 = try listener(
            @ptrCast(&names_four),
            @sizeOf(posix.sockaddr.in),
            posix.SOCK.DGRAM,
        );
        var names_six = six;
        names_six.port = std.mem.nativeToBig(u16, 53);
        const names_6 = if (stream_6 == null) null else listener(
            @ptrCast(&names_six),
            @sizeOf(posix.sockaddr.in6),
            posix.SOCK.DGRAM,
        ) catch null;

        var buffers: [connections_max][]u8 = undefined;
        for (&buffers) |*buffer| buffer.* = try arena.alloc(u8, head_size_max + body_kept_max);
        return .{
            .arena = arena,
            .options = options,
            .stream_4 = stream_4,
            .stream_6 = stream_6,
            .names_4 = names_4,
            .names_6 = names_6,
            .notifications = .{
                .fd = -1,
                .ours = .{ .stream_4 = four, .stream_6 = if (stream_6 == null) null else six },
            },
            .buffers = buffers,
            .scratch = try arena.alloc(u8, 64 * 1024),
            .printed = printed,
        };
    }

    /// The last line of the file of what was printed, when not all was kept.
    fn printed_end(standin: *Standin) void {
        if (standin.printed < 0 or standin.printed_dropped == 0) return;
        var buffer: [128]u8 = undefined;
        const line = std.fmt.bufPrint(&buffer, "\n(and {d} bytes more, which were not kept)\n", .{
            standin.printed_dropped,
        }) catch unreachable;
        fd_write(standin.printed, line) catch {};
    }

    /// Above the first line that a case printed: which, and which try.
    fn heading_write(standin: *Standin, case: Case) void {
        var buffer: [64]u8 = undefined;
        const line = std.fmt.bufPrint(&buffer, "-- {s}, try {d} --\n", .{
            case.words(), standin.nth + 1,
        }) catch unreachable;
        fd_write(standin.printed, line) catch {};
    }

    // --- One try of every case ---

    /// Play every case in one process of the workers', as try `nth`. The
    /// second try plays the cases the first played (`firsts`): but one in
    /// which the first did not stop or was waited for to our limit, which
    /// would take as long and say the same.
    fn play(standin: *Standin, nth: u32, firsts: ?[]const CaseRun) !Outcome {
        assert(nth < tries_count);
        assert((nth == 0) == (firsts == null));
        assert(standin.process == null);
        standin.nth = nth;
        defer standin.process_end();

        var cases: std.ArrayListUnmanaged(CaseRun) = .empty;
        for (Case.all, 0..) |case, index| {
            var tries: std.ArrayListUnmanaged(Try) = .empty;
            if (firsts) |runs| {
                if (index == runs.len) break;
                assert(runs[index].case == case);
                assert(runs[index].tries.len == 1);
                try tries.append(standin.arena, runs[index].tries[0]);
                switch (runs[index].tries[0].ending) {
                    .hung, .unended => {
                        // As the first try's process was after it.
                        if (runs[index].tries[0].process_ended) standin.process_end();
                        try cases.append(standin.arena, .{ .case = case, .tries = tries.items });
                        continue;
                    },
                    .named, .none, .threw, .lost => {},
                }
            }
            if (standin.process == null) {
                switch (try standin.process_start(nth)) {
                    .started => {},
                    .refused => |refusal| return .{ .refusal = refusal },
                }
                if (try standin.loaded()) |why| return .{ .load_failed = why };
            }
            // What the case before printed is in the pipe still.
            if (standin.process.?.printed != null) standin.printed_read(true);
            standin.printed_heading = case;
            const tried = try standin.run(case);
            try tries.append(standin.arena, tried);
            try cases.append(standin.arena, .{ .case = case, .tries = tries.items });
            switch (tried.ending) {
                .lost => break,
                .hung, .unended, .named, .none, .threw => {},
            }
            if (firsts == null and !cases_differ(&tried)) break;
        }
        // The cases the first try played and this one did not come to.
        if (firsts) |runs| {
            for (runs[cases.items.len..]) |first| try cases.append(standin.arena, first);
            assert(cases.items.len == runs.len);
        }
        return .{ .cases = cases.items };
    }

    // --- The workers' process ---

    const Started = union(enum) { started, refused: sandbox.Refusal };

    /// Start the workers' process, with the filter that gives us its
    /// `connect`s. It loads the project: `loaded` waits for that.
    fn process_start(standin: *Standin, nth: u32) !Started {
        assert(standin.process == null);
        assert(standin.options.environment.len <= environment_max);
        const commands = try posix.pipe2(.{ .CLOEXEC = true });
        const answers = try posix.pipe2(.{ .CLOEXEC = true });
        const printed = try posix.pipe2(.{ .CLOEXEC = true });
        // The filter's descriptor, said by its number; and the word to go
        // on once it is taken.
        const said = try posix.pipe2(.{ .CLOEXEC = true });
        const go = try posix.pipe2(.{ .CLOEXEC = true });
        const now = try std.fmt.allocPrintZ(standin.arena, now_variable ++ "={d}", .{
            standin.options.now_ms + nth * try_later_ms,
        });

        const pid = try posix.fork();
        if (pid == 0) {
            process_become(standin.options, now, .{
                .commands = commands[0],
                .answers = answers[1],
                .printed = printed[1],
                .said = said[1],
                .go = go[0],
            });
        }
        posix.close(commands[0]);
        posix.close(answers[1]);
        posix.close(printed[1]);
        posix.close(said[1]);
        posix.close(go[0]);
        defer posix.close(said[0]);
        defer posix.close(go[1]);

        var started = false;
        defer if (!started) {
            posix.close(commands[1]);
            posix.close(answers[0]);
            posix.close(printed[0]);
            processes_kill(pid);
        };

        var number_bytes: [4]u8 = undefined;
        const got = try posix.read(said[0], &number_bytes);
        const number = std.mem.readInt(i32, &number_bytes, .little);
        if (got != 4 or number < 0) return .{ .refused = .filter };
        const pidfd = linux.pidfd_open(pid, 0);
        if (errno(pidfd) != .SUCCESS) return error.ProcessNotOpened;
        defer posix.close(@intCast(pidfd));

        const filter = linux.pidfd_getfd(@intCast(pidfd), number, 0);
        if (errno(filter) != .SUCCESS) return .{ .refused = .descriptor };
        if (standin.notifications.fd >= 0) posix.close(standin.notifications.fd);
        standin.notifications.fd = @intCast(filter);
        _ = try posix.write(go[1], "g");

        started = true;
        standin.places = .empty;
        standin.process = .{
            .pid = pid,
            .commands = commands[1],
            .answers = answers[0],
            .printed = printed[0],
            .line = try standin.arena.alloc(u8, line_size_max),
        };
        return .started;
    }

    const Ends = struct {
        commands: posix.fd_t,
        answers: posix.fd_t,
        printed: posix.fd_t,
        said: posix.fd_t,
        go: posix.fd_t,
    };

    /// In the child: take the filter, say its descriptor, and become the
    /// command.
    fn process_become(options: *const Options, now: [*:0]const u8, ends: Ends) noreturn {
        // Dies with the stand-in, and leads a group that is killed whole.
        _ = linux.prctl(@intFromEnum(linux.PR.SET_PDEATHSIG), posix.SIG.KILL, 0, 0, 0);
        _ = linux.setpgid(0, 0);
        const filter = sandbox.filter_install();
        var number: [4]u8 = undefined;
        std.mem.writeInt(i32, &number, filter orelse -1, .little);
        _ = posix.write(ends.said, &number) catch posix.exit(126);
        if (filter == null) posix.exit(126);
        var word: [1]u8 = undefined;
        if ((posix.read(ends.go, &word) catch 0) != 1) posix.exit(126);

        // Above the ones dup2 writes, so that none is written over
        // before it is copied.
        const answers_kept = posix.fcntl(ends.answers, posix.F.DUPFD, 10) catch posix.exit(126);
        const commands_kept = posix.fcntl(ends.commands, posix.F.DUPFD, 10) catch posix.exit(126);
        const printed_kept = posix.fcntl(ends.printed, posix.F.DUPFD, 10) catch posix.exit(126);
        posix.dup2(@intCast(commands_kept), 0) catch posix.exit(126);
        posix.dup2(@intCast(printed_kept), 1) catch posix.exit(126);
        posix.dup2(@intCast(printed_kept), 2) catch posix.exit(126);
        posix.dup2(@intCast(answers_kept), answers_fd) catch posix.exit(126);
        // Nothing else of the stand-in's is the worker's: not the filter's
        // descriptor, not the listeners, not the file that keeps what it
        // prints.
        _ = linux.syscall3(.close_range, answers_fd + 1, std.math.maxInt(u32), 0);

        var environment = [_:null]?[*:0]const u8{null} ** (environment_max + 3);
        for (options.environment, 0..) |variable, index| environment[index] = variable;
        environment[options.environment.len] = answers_variable;
        environment[options.environment.len + 1] = now;
        const argv = [_:null]?[*:0]const u8{ "sh", "-c", options.command };
        _ = linux.execve("/bin/sh", &argv, &environment);
        posix.exit(127);
    }

    /// End the workers' process and every process it started: all of this
    /// list but the stand-in, which is its first (`sandbox.enter`). A
    /// child the worker let go of is among them.
    fn processes_kill(pid: linux.pid_t) void {
        assert(linux.getpid() == 1);
        _ = linux.kill(-1, posix.SIG.KILL);
        var status: u32 = 0;
        _ = linux.waitpid(pid, &status, 0);
        // Those whose parent ended are the first process's to bury.
        while (true) {
            const buried = linux.waitpid(-1, &status, linux.W.NOHANG);
            if (errno(buried) != .SUCCESS or buried == 0) break;
        }
    }

    fn process_end(standin: *Standin) void {
        const process = standin.process orelse return;
        posix.close(process.commands);
        processes_kill(process.pid);
        // What it printed last is in the pipe still.
        if (process.printed != null) standin.printed_read(true);
        if (standin.process.?.printed) |fd| posix.close(fd);
        posix.close(process.answers);
        standin.process = null;
        standin.connections_close();
    }

    /// A limit here is held by a clock nobody sets: the time of day put
    /// forward would end a run that had time left, and put back would have
    /// it waited for that much longer. As TigerBeetle's shell since their
    /// ef6b23247.
    fn timer_ms(timer: *std.time.Timer) i64 {
        return @intCast(timer.read() / std.time.ns_per_ms);
    }

    /// Wait until the process has loaded the project. Why it did not, or
    /// null.
    fn loaded(standin: *Standin) !?[]const u8 {
        var timer = try std.time.Timer.start();
        const deadline = timer_ms(&timer) + load_limit_ms;
        while (true) {
            const process = &standin.process.?;
            if (process.load_failed) |why| return why;
            if (process.ready) return null;
            if (process.ended) return "its process ended before it had loaded the project";
            const left = deadline - timer_ms(&timer);
            if (left <= 0) return std.fmt.comptimePrint(
                "the project was not loaded in {d} seconds",
                .{load_limit_ms / std.time.ms_per_s},
            );
            _ = try standin.turn(@intCast(left));
        }
    }

    // --- A run ---

    fn run(standin: *Standin, case: Case) !Try {
        const process = &standin.process.?;
        assert(process.ready);
        assert(!process.ended);
        standin.case = case;
        standin.requests = .empty;
        standin.requests_more = 0;
        standin.requests_after = 0;
        standin.connections_refused = 0;
        standin.ending = null;
        standin.asked_file = false;
        standin.idle_asked = null;
        standin.aborted = false;
        standin.settled = false;
        standin.waited_ms = null;
        try standin.command(.{ .run = .{
            .worker = standin.options.worker,
            .id = standin.options.id,
            .data = standin.options.data,
            .now = standin.options.now_ms + standin.nth * try_later_ms,
            .timeout = standin.options.timeout_ms,
        } });

        var signalled = false;
        var limit = false;
        var timer = try std.time.Timer.start();
        var deadline = timer_ms(&timer) + run_limit_ms;
        var settling = false;
        var ending: Ending = while (true) {
            if (standin.ending) |ending| {
                // What it sent and did not wait for is read before the
                // run is closed: the same requests at every run.
                if (standin.settled or standin.process.?.ended) break ending;
                if (!settling) deadline = timer_ms(&timer) + settle_limit_ms;
                settling = true;
                const left = deadline - timer_ms(&timer);
                if (left <= 0) break ending;
                _ = try standin.turn(@intCast(left));
                if (standin.idle_asked) |question| try standin.quiet_say(question);
                continue;
            }
            if (standin.process.?.ended) break .lost;
            if (standin.aborted and !signalled) {
                // Its time is up by its own clock. From here it is
                // waited for, by the machine's.
                signalled = true;
                deadline = timer_ms(&timer) + stop_grace_ms;
            }
            const left = deadline - timer_ms(&timer);
            if (left <= 0) {
                if (limit) break .unended;
                if (signalled) break .hung;
                try standin.command(.{ .abort = true });
                limit = true;
                deadline = timer_ms(&timer) + unended_grace_ms;
                continue;
            }
            _ = try standin.turn(@intCast(left));
            if (standin.idle_asked) |question| try standin.quiet_say(question);
        };
        // Stopped by us before its time was up: how it then ended says
        // nothing of the worker.
        // Both lines may have come in one read: it was told before it ended.
        if (standin.aborted) signalled = true;
        // Its process is kept for the next case when it did end, told to.
        const ended = switch (ending) {
            .named, .none, .threw => true,
            .hung, .unended, .lost => false,
        };
        if (limit) ending = .unended;
        const owed = for (standin.connections) |connection| {
            if (connection) |*found| if (found.state == .held) break true;
        } else false;
        standin.run_close(ended);
        // Its function may still run: nothing more is run in it.
        if (!ended) standin.process_end();
        return .{
            .requests = standin.requests.items,
            .ending = ending,
            .signalled = signalled,
            .asked_file = standin.asked_file,
            .requests_more = standin.requests_more,
            .connections_refused = standin.connections_refused,
            .waited_ms = standin.waited_ms,
            .requests_after = standin.requests_after,
            .owed = owed,
            .process_ended = !ended,
        };
    }

    /// After a run's end: how long its process has to say that nothing
    /// more of the run is on its way here, by the machine's clock. What it
    /// bounds: the wait for a request the worker sent and did not wait for.
    /// Why this number: the process says so within a few milliseconds
    /// unless it is busy (a child process, a file), and a second of that
    /// is long. Past it the run is closed as it is: a request that comes
    /// later is not in its list, and nothing fails for it.
    const settle_limit_ms = 1000;

    /// After `run_limit_ms`: how long a run that was told to stop has
    /// before it is killed. It fails nothing either way, so it is short.
    const unended_grace_ms = 500;

    /// The worker only waits, its process says. Read everything that has
    /// come, and say that nothing is on its way, with the count of what
    /// was done: the process jumps when it is told the same twice.
    fn quiet_say(standin: *Standin, question: u64) !void {
        standin.idle_asked = null;
        while (try standin.turn(0)) {}
        // What it said meanwhile is the newer question.
        if (standin.idle_asked != null) return;
        for (&standin.connections) |*slot| {
            const connection = &(slot.* orelse continue);
            if (connection.state == .head and connection.head_len == 0) connection.waited = true;
        }
        try standin.command(.{ .quiet = .{ .question = question, .activity = standin.activity } });
    }

    const Command = union(enum) {
        run: struct {
            worker: []const u8,
            id: []const u8,
            data: []const u8,
            now: u64,
            timeout: u32,
        },
        abort: bool,
        quiet: struct { question: u64, activity: u64 },
    };

    fn command(standin: *Standin, what: Command) !void {
        const text = try std.json.stringifyAlloc(standin.arena, what, .{});
        try standin.line_send(text);
    }

    fn line_send(standin: *Standin, text: []const u8) !void {
        const process = &standin.process.?;
        assert(std.mem.indexOfScalar(u8, text, '\n') == null);
        // A process that has ended reads nothing: the loop finds that it
        // has.
        fd_write(process.commands, text) catch return;
        fd_write(process.commands, "\n") catch return;
    }

    // --- The loop ---

    const fds_fixed = 8;

    /// Wait at most `timeout_ms` for something to happen, and do what it
    /// asks. Whether anything did.
    fn turn(standin: *Standin, timeout_ms: u32) !bool {
        var fds: [fds_fixed + connections_max]posix.pollfd = undefined;
        var count: usize = 0;
        const process: ?*Process = if (standin.process) |*found| found else null;
        const fixed = [fds_fixed]?posix.fd_t{
            standin.notifications.fd,
            if (process) |found| (if (found.ended) null else found.answers) else null,
            if (process) |found| found.printed else null,
            standin.stream_4,
            standin.stream_6,
            standin.names_4,
            standin.names_6,
            // Nothing is read here: it says when `check` is gone.
            standin.options.from_check,
        };
        for (fixed, 0..) |fd, index| {
            const events: i16 = if (index == fds_fixed - 1) 0 else posix.POLL.IN;
            fds[count] = .{ .fd = fd orelse -1, .events = events, .revents = 0 };
            count += 1;
        }
        for (standin.connections) |connection| {
            fds[count] = .{
                .fd = if (connection) |*found| found.fd else -1,
                .events = posix.POLL.IN,
                .revents = 0,
            };
            count += 1;
        }
        assert(count == fds.len);
        const ready = try posix.poll(&fds, @intCast(@min(timeout_ms, 1000)));
        if (ready == 0) return false;
        const seen = posix.POLL.IN | posix.POLL.HUP | posix.POLL.ERR;
        // `check` is gone: nobody reads what this would say.
        if (fds[7].revents & (posix.POLL.HUP | posix.POLL.ERR) != 0) posix.exit(1);
        // First: a `connect` that waits holds a thread of the process.
        if (fds[0].revents & seen != 0) {
            standin.notifications.take();
            standin.activity += 1;
        }
        if (fds[3].revents & seen != 0) standin.accept(standin.stream_4);
        if (fds[4].revents & seen != 0) standin.accept(standin.stream_6.?);
        if (fds[5].revents & seen != 0) standin.name_answered(standin.names_4);
        if (fds[6].revents & seen != 0) standin.name_answered(standin.names_6.?);
        for (fds[fds_fixed..], 0..) |*fd, index| {
            if (fd.revents & seen != 0) try standin.connection_read(index);
        }
        if (fds[2].revents & seen != 0) standin.printed_read(false);
        // Last: what the process says of its run comes after what it sent.
        if (fds[1].revents & seen != 0) try standin.said_read();
        return true;
    }

    fn name_answered(standin: *Standin, fd: posix.fd_t) void {
        name_answer(fd);
        standin.activity += 1;
    }

    /// Keep what the process printed, up to `printed_size_max`;
    /// read the rest and drop it, so that the process is not held.
    fn printed_read(standin: *Standin, all: bool) void {
        const process = &standin.process.?;
        const fd = process.printed.?;
        var fds = [_]posix.pollfd{.{ .fd = fd, .events = posix.POLL.IN, .revents = 0 }};
        while ((posix.poll(&fds, 0) catch 0) > 0) {
            const size = posix.read(fd, standin.scratch) catch 0;
            if (size == 0) {
                posix.close(fd);
                process.printed = null;
                return;
            }
            const room = printed_size_max - standin.printed_kept;
            const kept = @min(size, room);
            if (kept > 0 and standin.printed >= 0) {
                if (standin.printed_heading) |case| standin.heading_write(case);
                standin.printed_heading = null;
                fd_write(standin.printed, standin.scratch[0..kept]) catch {};
            }
            const lines = std.mem.count(u8, standin.scratch[0..size], "\n");
            standin.printed_lines +|= @intCast(lines);
            standin.printed_kept += kept;
            standin.printed_dropped += size - kept;
            // One read a turn while it runs: the loop has other work.
            if (!all) return;
        }
    }

    fn accept(standin: *Standin, from: posix.fd_t) void {
        var peer: posix.sockaddr.storage align(8) = undefined;
        var peer_length: posix.socklen_t = @sizeOf(posix.sockaddr.storage);
        const fd = posix.accept(from, @ptrCast(&peer), &peer_length, posix.SOCK.CLOEXEC) catch
            return;
        standin.activity += 1;
        const index = for (standin.connections, 0..) |connection, index| {
            if (connection == null) break index;
        } else {
            standin.connections_refused += 1;
            cut(fd);
            return;
        };
        standin.connections[index] = .{
            .fd = fd,
            .buffer = standin.buffers[index],
            .destination = standin.notifications.meant(@ptrCast(&peer)) orelse .{},
        };
    }

    fn connection_read(standin: *Standin, index: usize) !void {
        const connection = &standin.connections[index].?;
        const size = posix.read(connection.fd, standin.scratch) catch 0;
        standin.activity += 1;
        if (size == 0) {
            // It left. One that sent nothing was a client's spare
            // (`run_close`), or waited for the service to speak first.
            if (connection.state == .head and connection.head_len == 0) {
                if (standin.greeting_waited(connection)) {
                    try standin.record(connection, .{ .kind = .unread });
                }
                posix.close(connection.fd);
                standin.connections[index] = null;
            } else {
                try standin.connection_end(index);
            }
            return;
        }
        const input = standin.scratch[0..size];
        switch (connection.state) {
            .head => try standin.head_feed(index, input),
            .body => try standin.body_feed(index, input),
            // Its request is read whole: what follows is not ours to read.
            .held => {},
        }
    }

    fn head_feed(standin: *Standin, index: usize, input: []const u8) !void {
        const connection = &standin.connections[index].?;
        assert(connection.state == .head);
        const room = head_size_max - connection.head_len;
        const taken = @min(room, input.len);
        stdx.copy_disjoint(
            .exact,
            u8,
            connection.buffer[connection.head_len..][0..taken],
            input[0..taken],
        );
        connection.head_len += @intCast(taken);
        switch (head_read(connection.head())) {
            .more => if (connection.head_len == head_size_max) {
                try standin.connection_end(index);
            },
            .not_http => try standin.connection_end(index),
            .tls => |name| {
                try standin.record(connection, .{ .kind = .tls, .host = name });
                try standin.connection_end(index);
            },
            .http => |http| {
                connection.http = http;
                connection.body = BodyReader.init(&http);
                // The head stays where it is: its texts are in the buffer.
                connection.state = .body;
                if (http.expects_continue) {
                    // It waits for this before it sends its body.
                    fd_write(connection.fd, "HTTP/1.1 100 Continue\r\n\r\n") catch {};
                }
                // What came after the head: in the buffer, then not yet.
                const first = connection.buffer[http.head_size..connection.head_len];
                connection.head_len = http.head_size;
                if (try standin.body_fed(index, first)) return;
                try standin.body_feed(index, input[taken..]);
            },
        }
    }

    fn body_feed(standin: *Standin, index: usize, input: []const u8) !void {
        _ = try standin.body_fed(index, input);
    }

    /// Whether the connection is done with: its request answered, or cut.
    fn body_fed(standin: *Standin, index: usize, input: []const u8) !bool {
        const connection = &standin.connections[index].?;
        assert(connection.state == .body);
        const http = &connection.http;
        const fed = connection.body.feed(input, connection.kept());
        switch (fed) {
            .more => return false,
            .bad => try standin.connection_end(index),
            .done, .long => {
                try standin.record(connection, .{
                    .kind = if (fed == .done) .http else .long,
                    .host = http.host,
                    .method = http.method,
                    .target = http.target,
                    .headers = try http.headers_copy(standin.arena),
                    .body = try standin.arena.dupe(
                        u8,
                        connection.kept()[0..connection.body.kept_len],
                    ),
                    .body_bytes = connection.body.bytes,
                });
                if (fed == .done) try standin.answer(index) else try standin.connection_end(index);
            },
        }
        return true;
    }

    /// Write down what a connection sent. `request`'s texts are of the
    /// connection's buffer, or the arena's.
    const Recorded = struct {
        kind: Request.Kind,
        host: []const u8 = "",
        method: []const u8 = "",
        target: []const u8 = "",
        headers: []const Header = &.{},
        body: []const u8 = "",
        body_bytes: u64 = 0,
        bytes: u32 = 0,
    };

    fn record(standin: *Standin, connection: *Connection, request: Recorded) !void {
        assert(!connection.recorded);
        connection.recorded = true;
        const arena = standin.arena;
        if (request.kind == .http and !standin.place_known(&connection.destination)) {
            try standin.places.append(arena, .{ .destination = connection.destination });
        }
        if (standin.aborted) standin.requests_after += 1;
        if (standin.requests.items.len == requests_max) {
            standin.requests_more += 1;
            return;
        }
        try standin.requests.append(arena, .{
            .kind = request.kind,
            .address = try arena.dupe(u8, connection.destination.host()),
            .port = connection.destination.port,
            .host = try arena.dupe(u8, request.host),
            .method = try arena.dupe(u8, request.method),
            .target = try arena.dupe(u8, request.target),
            .headers = request.headers,
            .body = request.body,
            .body_bytes = request.body_bytes,
            .bytes = request.bytes,
        });
    }

    fn place_known(standin: *const Standin, destination: *const sandbox.Destination) bool {
        for (standin.places.items) |*place| {
            if (place.destination.port != destination.port) continue;
            if (std.mem.eql(u8, place.destination.host(), destination.host())) return true;
        }
        return false;
    }

    /// Whether a connection that sent nothing waited for the service to
    /// speak first (a mail server's greeting): the worker only waited
    /// while it was open, and no HTTP request went there, so it is no
    /// spare of an HTTP client.
    fn greeting_waited(standin: *const Standin, connection: *const Connection) bool {
        assert(connection.head_len == 0);
        return connection.waited and !standin.place_known(&connection.destination);
    }

    /// Answer the request just read, as the run's case says.
    fn answer(standin: *Standin, index: usize) !void {
        const connection = &standin.connections[index].?;
        assert(connection.recorded);
        if (standin.case.status()) |status| {
            var buffer: [128]u8 = undefined;
            const text = std.fmt.bufPrint(
                &buffer,
                "HTTP/1.1 {s}\r\nContent-Length: 0\r\nConnection: close\r\n\r\n",
                .{status},
            ) catch unreachable;
            fd_write(connection.fd, text) catch {};
            posix.close(connection.fd);
            standin.connections[index] = null;
            return;
        }
        switch (standin.case) {
            .cut => {
                cut(connection.fd);
                standin.connections[index] = null;
            },
            .no_answer => connection.state = .held,
            else => unreachable,
        }
    }

    /// The connection is over. What it sent and nobody read is said.
    fn connection_end(standin: *Standin, index: usize) !void {
        const connection = &standin.connections[index].?;
        if (!connection.recorded) try standin.record(connection, .{
            .kind = .unread,
            .bytes = connection.bytes_came(),
        });
        cut(connection.fd);
        standin.connections[index] = null;
    }

    /// A run is over. A connection that was sent something is closed,
    /// and what it sent and nobody read is said.
    ///
    /// One that was sent nothing stays, when the run ended by itself: a
    /// client keeps a spare connection for its next request (Node opens
    /// one after a request that was stopped), and the next run's request
    /// comes on it. Cut here, that request would fail with "connection
    /// reset", which no case asked for. When the run did not end, or the
    /// worker only waited on it (`greeting_waited`), such a connection is
    /// what it waited on, a protocol in which the service speaks first:
    /// it is said, and cut.
    fn run_close(standin: *Standin, ended: bool) void {
        for (&standin.connections) |*slot| {
            const connection = &(slot.* orelse continue);
            const silent = connection.state == .head and connection.head_len == 0;
            if (silent and ended and !standin.greeting_waited(connection)) {
                assert(!connection.recorded);
                continue;
            }
            if (!connection.recorded) standin.record(connection, .{
                .kind = .unread,
                .bytes = connection.bytes_came(),
            }) catch {};
            cut(connection.fd);
            slot.* = null;
        }
    }

    /// The process is gone, and its connections with it.
    fn connections_close(standin: *Standin) void {
        for (&standin.connections) |*slot| {
            const connection = &(slot.* orelse continue);
            cut(connection.fd);
            slot.* = null;
        }
    }

    // --- What the process says ---

    fn said_read(standin: *Standin) !void {
        const process = &standin.process.?;
        assert(!process.ended);
        if (process.line_len == process.line.len) {
            process.ended = true;
            return;
        }
        const size = posix.read(process.answers, process.line[process.line_len..]) catch 0;
        if (size == 0) {
            process.ended = true;
            return;
        }
        process.line_len += @intCast(size);
        while (std.mem.indexOfScalar(u8, process.line[0..process.line_len], '\n')) |end| {
            // A copy: the line's place is the next line's.
            const line = try standin.arena.dupe(u8, process.line[0..end]);
            const rest = process.line_len - (end + 1);
            const left = process.line[end + 1 .. process.line_len];
            stdx.copy_left(.exact, u8, process.line[0..rest], left);
            process.line_len = @intCast(rest);
            try standin.said_take(line);
        }
    }

    fn said_take(standin: *Standin, line: []const u8) !void {
        const process = &standin.process.?;
        const said = std.json.parseFromSliceLeaky(Said, standin.arena, line, .{}) catch {
            process.ended = true;
            return;
        };
        if (said.ready != null) process.ready = true;
        if (said.load_failed) |why| process.load_failed = why;
        if (said.file != null) standin.asked_file = true;
        if (said.idle) |question| standin.idle_asked = question;
        if (said.aborted != null) standin.aborted = true;
        if (said.settled != null and standin.ending != null) standin.settled = true;
        if (said.waits) |delay_ms| {
            if (standin.waited_ms == null) standin.waited_ms = delay_ms;
        }
        if (said.query != null) {
            // `check` holds the database: its answer is the process's.
            try frame_write(standin.options.to_check, frame_query, line);
            const answered = try frame_read(standin.arena, standin.options.from_check);
            try standin.line_send(answered);
        }
        if (said.end) |end| {
            if (standin.ending != null) {
                process.ended = true;
                return;
            }
            standin.ending = if (std.mem.eql(u8, end.kind, "named"))
                .{ .named = .{ .action = end.action, .data = end.data } }
            else if (std.mem.eql(u8, end.kind, "none"))
                .none
            else if (std.mem.eql(u8, end.kind, "threw"))
                .{ .threw = .{ .text = end.text } }
            else
                .lost;
        }
    }
};

/// The descriptor the workers' process writes to, and its name there;
/// and the name of the time its clock begins at
/// (`packages/ts/src/worker_run.ts`).
const answers_fd = 3;
const answers_variable = "FRAMEWORK_WORKER_RUN_FD=3";
const now_variable = "FRAMEWORK_WORKER_RUN_NOW";

/// The most variables `check` gives the process (`Options.environment`).
pub const environment_max = 16;

fn listener(address: *const posix.sockaddr, length: posix.socklen_t, kind: u32) !posix.fd_t {
    const fd = try posix.socket(address.family, kind | posix.SOCK.CLOEXEC, 0);
    errdefer posix.close(fd);

    try posix.bind(fd, address, length);
    if (kind == posix.SOCK.STREAM) try posix.listen(fd, connections_max);
    return fd;
}

/// Close so that the other end is told the connection broke, and not
/// that it ended well.
fn cut(fd: posix.fd_t) void {
    const linger: extern struct { on: c_int, seconds: c_int } = .{ .on = 1, .seconds = 0 };
    posix.setsockopt(fd, posix.SOL.SOCKET, posix.SO.LINGER, std.mem.asBytes(&linger)) catch {};
    posix.close(fd);
}

pub fn fd_write(fd: posix.fd_t, bytes: []const u8) !void {
    var written: usize = 0;
    while (written < bytes.len) {
        written += try posix.write(fd, bytes[written..]);
    }
}

pub fn frame_write(fd: posix.fd_t, kind: u8, bytes: []const u8) !void {
    var header: [5]u8 = undefined;
    header[0] = kind;
    std.mem.writeInt(u32, header[1..5], @intCast(bytes.len), .little);
    try fd_write(fd, &header);
    try fd_write(fd, bytes);
}

/// `check`'s answer: `[length: u32 LE][bytes]`.
fn frame_read(arena: std.mem.Allocator, fd: posix.fd_t) ![]const u8 {
    var header: [4]u8 = undefined;
    try fd_read(fd, &header);
    const length = std.mem.readInt(u32, &header, .little);
    if (length > answer_size_max) return error.AnswerTooLong;
    const bytes = try arena.alloc(u8, length);
    try fd_read(fd, bytes);
    return bytes;
}

/// The most bytes of `check`'s answer to a query: a set of rows
/// (`protocol.frame_max`) as hex, in a line of JSON.
pub const answer_size_max = 2 * protocol.frame_max + 256;

/// The most bytes of the outcome, as the stand-in writes it to `check`.
/// What it bounds: what `check` reads into memory for one worker. Why
/// this number: twelve runs of `requests_max` requests, each with
/// `body_kept_max` of body and a head, every byte written as six (JSON's
/// longest escape), is under it.
pub const outcome_size_max = 512 * 1024 * 1024;

pub fn fd_read(fd: posix.fd_t, bytes: []u8) !void {
    var got: usize = 0;
    while (got < bytes.len) {
        const size = try posix.read(fd, bytes[got..]);
        if (size == 0) return error.EndOfStream;
        got += size;
    }
}

// --- Names ---

/// Answer one question for a name: its address is `names_answer`,
/// whatever the name. A question we cannot read is not answered.
fn name_answer(fd: posix.fd_t) void {
    var question: [512]u8 = undefined;
    var from: posix.sockaddr.storage align(8) = undefined;
    var from_length: posix.socklen_t = @sizeOf(posix.sockaddr.storage);
    const size = posix.recvfrom(fd, &question, 0, @ptrCast(&from), &from_length) catch return;
    var reply: [512 + 16]u8 = undefined;
    const length = name_reply(question[0..size], &reply) orelse return;
    _ = posix.sendto(fd, reply[0..length], 0, @ptrCast(&from), from_length) catch {};
}

/// The reply to a DNS question (RFC 1035): the question again, and for an
/// IPv4 address (`A`) one answer. Any other kind is answered with no
/// record, which is "this name has none of that kind". Null for what is
/// no question.
fn name_reply(question: []const u8, reply: []u8) ?usize {
    assert(reply.len >= question.len + 16);
    const header_size = 12;
    if (question.len < header_size + 5) return null;
    // A question, and one of them.
    if (question[2] & 0x80 != 0) return null;
    if (std.mem.readInt(u16, question[4..6], .big) != 1) return null;
    // The name: labels, each its length and its bytes, to a zero.
    var at: usize = header_size;
    while (true) {
        if (at >= question.len) return null;
        const label = question[at];
        if (label == 0) break;
        if (label > 63) return null;
        at += 1 + @as(usize, label);
    }
    at += 1;
    if (at + 4 > question.len) return null;
    const kind = std.mem.readInt(u16, question[at..][0..2], .big);
    const class = std.mem.readInt(u16, question[at + 2 ..][0..2], .big);
    const end = at + 4;
    const address = kind == 1 and class == 1;

    stdx.copy_disjoint(.exact, u8, reply[0..end], question[0..end]);
    // An answer, with recursion as asked and as given, and no error.
    reply[2] = 0x80 | (question[2] & 0x01);
    reply[3] = 0x80;
    std.mem.writeInt(u16, reply[6..8], @intFromBool(address), .big);
    @memset(reply[8..12], 0);
    if (!address) return end;
    // The name of the question (a pointer to it), A, IN, kept for no
    // time, four bytes.
    const record = [_]u8{ 0xc0, header_size, 0, 1, 0, 1, 0, 0, 0, 0, 0, 4 } ++ names_answer;
    stdx.copy_disjoint(.exact, u8, reply[end..][0..record.len], &record);
    return end + record.len;
}

// --- Requests ---

/// What the bytes a connection sent so far are.
pub const Read = union(enum) {
    /// Not yet a whole head.
    more,
    /// The start of a secret connection, and the name it asks for.
    tls: []const u8,
    /// A request's first line and headers, whole. Its body follows
    /// (`BodyReader`).
    http: Http,
    not_http,
};

pub const Http = struct {
    method: []const u8,
    target: []const u8,
    host: []const u8,
    /// The header lines, without the request's own.
    head: []const u8,
    /// Where the body begins.
    head_size: u32,
    /// `Content-Length`, when it gave one.
    length: ?u64,
    chunked: bool,
    /// `Expect: 100-continue`: it sends its body when told to go on.
    expects_continue: bool,

    fn headers_copy(http: *const Http, arena: std.mem.Allocator) ![]const Header {
        var headers: std.ArrayListUnmanaged(Header) = .empty;
        var lines = std.mem.splitSequence(u8, http.head, "\r\n");
        while (lines.next()) |line| {
            const colon = std.mem.indexOfScalar(u8, line, ':') orelse continue;
            const name = try std.ascii.allocLowerString(arena, line[0..colon]);
            const value = try arena.dupe(u8, std.mem.trim(u8, line[colon + 1 ..], " \t"));
            try headers.append(arena, .{ .name = name, .value = value });
        }
        return headers.items;
    }
};

pub fn head_read(bytes: []const u8) Read {
    if (bytes.len == 0) return .more;
    // A TLS record of a handshake (RFC 8446, 5.1).
    if (bytes[0] == 0x16) return tls_read(bytes);
    const head_end = std.mem.indexOf(u8, bytes, "\r\n\r\n") orelse {
        // No method begins otherwise, in any HTTP.
        return if (std.ascii.isUpper(bytes[0])) .more else .not_http;
    };
    const line_end = std.mem.indexOf(u8, bytes, "\r\n").?;
    const line = bytes[0..line_end];
    var words = std.mem.splitScalar(u8, line, ' ');
    const method = words.next().?;
    const target = words.next() orelse return .not_http;
    const version = words.next() orelse return .not_http;
    if (words.next() != null) return .not_http;
    if (method.len == 0 or target.len == 0) return .not_http;
    for (method) |byte| if (!std.ascii.isUpper(byte)) return .not_http;
    if (!std.mem.startsWith(u8, version, "HTTP/1.")) return .not_http;

    var http: Http = .{
        .method = method,
        .target = target,
        .host = "",
        .head = if (line_end == head_end) "" else bytes[line_end + 2 .. head_end],
        .head_size = @intCast(head_end + 4),
        .length = null,
        .chunked = false,
        .expects_continue = false,
    };
    var lines = std.mem.splitSequence(u8, http.head, "\r\n");
    while (lines.next()) |header| {
        const colon = std.mem.indexOfScalar(u8, header, ':') orelse return .not_http;
        const name = header[0..colon];
        const value = std.mem.trim(u8, header[colon + 1 ..], " \t");
        if (std.ascii.eqlIgnoreCase(name, "host")) http.host = value;
        if (std.ascii.eqlIgnoreCase(name, "content-length")) {
            http.length = std.fmt.parseInt(u64, value, 10) catch return .not_http;
        }
        if (std.ascii.eqlIgnoreCase(name, "transfer-encoding")) {
            http.chunked = std.ascii.indexOfIgnoreCase(value, "chunked") != null;
        }
        if (std.ascii.eqlIgnoreCase(name, "expect")) {
            http.expects_continue = std.ascii.indexOfIgnoreCase(value, "100-continue") != null;
        }
    }
    return .{ .http = http };
}

/// A request's body, read as it comes: its first `body_kept_max` bytes
/// are kept, the rest counted. In chunks (RFC 9112, 7.1) or of a length.
pub const BodyReader = struct {
    state: State,
    /// Of the chunk, or of a body with a length: the bytes still to come.
    left: u64 = 0,
    /// The digits of a chunk's size read so far.
    digits: u8 = 0,
    /// The body's bytes so far, without what frames them.
    bytes: u64 = 0,
    /// Everything that came for it.
    raw: u64 = 0,
    kept_len: u32 = 0,

    const State = enum {
        data,
        chunk_size,
        chunk_extension,
        chunk_size_end,
        chunk_data,
        chunk_data_cr,
        chunk_data_lf,
        trailer_start,
        trailer_line,
        trailer_end,
        last_lf,
        done,
        long,
    };

    pub const Fed = enum { more, done, bad, long };

    pub fn init(http: *const Http) BodyReader {
        if (http.chunked) return .{ .state = .chunk_size };
        const length = http.length orelse 0;
        if (length > body_size_max) return .{ .state = .long };
        return .{ .state = if (length == 0) .done else .data, .left = length };
    }

    /// Take the next bytes of the connection. Bytes after the body's end
    /// are not read.
    pub fn feed(reader: *BodyReader, input: []const u8, kept: []u8) Fed {
        assert(kept.len == body_kept_max);
        var at: usize = 0;
        while (true) {
            switch (reader.state) {
                .done => return .done,
                .long => return .long,
                .data, .chunk_data => {
                    const taken: usize = @intCast(@min(reader.left, input.len - at));
                    reader.keep(input[at..][0..taken], kept);
                    at += taken;
                    reader.raw += taken;
                    reader.left -= taken;
                    if (reader.bytes > body_size_max) {
                        reader.state = .long;
                        continue;
                    }
                    if (reader.left > 0) return .more;
                    reader.state = if (reader.state == .data) .done else .chunk_data_cr;
                    continue;
                },
                else => {},
            }
            if (at == input.len) return .more;
            const byte = input[at];
            at += 1;
            reader.raw += 1;
            switch (reader.state) {
                .chunk_size => switch (byte) {
                    '0'...'9', 'a'...'f', 'A'...'F' => {
                        // Sixteen digits are more than any length here.
                        if (reader.digits == 15) return .bad;
                        reader.digits += 1;
                        reader.left = reader.left * 16 + (std.fmt.charToDigit(byte, 16) catch
                            unreachable);
                    },
                    ';', ' ', '\t' => {
                        if (reader.digits == 0) return .bad;
                        reader.state = .chunk_extension;
                    },
                    '\r' => {
                        if (reader.digits == 0) return .bad;
                        reader.state = .chunk_size_end;
                    },
                    else => return .bad,
                },
                .chunk_extension => if (byte == '\r') {
                    reader.state = .chunk_size_end;
                },
                .chunk_size_end => {
                    if (byte != '\n') return .bad;
                    reader.digits = 0;
                    reader.state = if (reader.left == 0) .trailer_start else .chunk_data;
                },
                .chunk_data_cr => {
                    if (byte != '\r') return .bad;
                    reader.state = .chunk_data_lf;
                },
                .chunk_data_lf => {
                    if (byte != '\n') return .bad;
                    reader.state = .chunk_size;
                },
                // After the chunk of no bytes: lines, to an empty one.
                .trailer_start => reader.state = if (byte == '\r') .last_lf else .trailer_line,
                .trailer_line => if (byte == '\r') {
                    reader.state = .trailer_end;
                },
                .trailer_end => {
                    if (byte != '\n') return .bad;
                    reader.state = .trailer_start;
                },
                .last_lf => {
                    if (byte != '\n') return .bad;
                    reader.state = .done;
                },
                .data, .chunk_data, .done, .long => unreachable,
            }
        }
    }

    fn keep(reader: *BodyReader, bytes: []const u8, kept: []u8) void {
        const room = kept.len - reader.kept_len;
        const taken = @min(room, bytes.len);
        stdx.copy_disjoint(.exact, u8, kept[reader.kept_len..][0..taken], bytes[0..taken]);
        reader.kept_len += @intCast(taken);
        reader.bytes += bytes.len;
    }
};

/// The name a TLS client asks for (its `server_name`, RFC 6066), from
/// its first message; `more` until that message is all there; an empty
/// name when it gives none.
fn tls_read(bytes: []const u8) Read {
    if (bytes.len < 5) return .more;
    const record_len = std.mem.readInt(u16, bytes[3..5], .big);
    if (bytes.len < 5 + @as(usize, record_len)) return .more;
    var reader: Bytes = .{ .bytes = bytes[5..][0..record_len] };
    // ClientHello: type 1, a length of three bytes, a version, 32 random
    // bytes, then three lists to pass over.
    if ((reader.take(1) orelse return .{ .tls = "" })[0] != 1) return .{ .tls = "" };
    _ = reader.take(3 + 2 + 32) orelse return .{ .tls = "" };
    _ = reader.list(1) orelse return .{ .tls = "" };
    _ = reader.list(2) orelse return .{ .tls = "" };
    _ = reader.list(1) orelse return .{ .tls = "" };
    var extensions: Bytes = .{ .bytes = reader.list(2) orelse return .{ .tls = "" } };
    while (extensions.take(2)) |kind_bytes| {
        const kind = std.mem.readInt(u16, kind_bytes[0..2], .big);
        const extension = extensions.list(2) orelse break;
        if (kind != 0) continue;
        var names: Bytes = .{ .bytes = extension };
        var entries: Bytes = .{ .bytes = names.list(2) orelse break };
        const name_kind = entries.take(1) orelse break;
        if (name_kind[0] != 0) break;
        return .{ .tls = entries.list(2) orelse break };
    }
    return .{ .tls = "" };
}

/// Bytes read from the front, never past their end.
const Bytes = struct {
    bytes: []const u8,

    fn take(reader: *Bytes, count: usize) ?[]const u8 {
        if (reader.bytes.len < count) return null;
        const taken = reader.bytes[0..count];
        reader.bytes = reader.bytes[count..];
        return taken;
    }

    /// A list that begins with its length, of `width` bytes.
    fn list(reader: *Bytes, width: usize) ?[]const u8 {
        const prefix = reader.take(width) orelse return null;
        var length: usize = 0;
        for (prefix) |byte| length = length << 8 | byte;
        return reader.take(length);
    }
};

comptime {
    assert(tries_count == 2);
    // A run that hangs holds `check` for the grace; one that does not end
    // for the limit: both are seconds, and neither is a minute.
    assert(stop_grace_ms <= run_limit_ms);
    assert(run_limit_ms <= 60_000);
    assert(body_kept_max >= 4 * protocol.worker_result_max);
    assert(body_kept_max <= body_size_max);
    assert(requests_max <= connections_max);
    const run_bytes_max = requests_max * (head_size_max + body_kept_max) * 6;
    assert(Case.all.len * tries_count * run_bytes_max <= outcome_size_max);
}

// --- Tests ---

const testing = std.testing;

/// Read a request as a connection does, its bytes coming in pieces of
/// `piece` bytes: its head, and the body that was kept.
fn test_request(arena: std.mem.Allocator, bytes: []const u8, piece: usize) !struct {
    http: Http,
    fed: BodyReader.Fed,
    body: []const u8,
    reader: BodyReader,
} {
    var end: usize = 0;
    const http = while (end < bytes.len) {
        end = @min(bytes.len, end + piece);
        switch (head_read(bytes[0..end])) {
            .more => {},
            .http => |http| break http,
            else => return error.NotHttp,
        }
    } else return error.HeadNotWhole;
    const kept = try arena.alloc(u8, body_kept_max);
    var reader = BodyReader.init(&http);
    var at: usize = http.head_size;
    var fed = reader.feed(bytes[at..end], kept);
    at = end;
    while (fed == .more and at < bytes.len) {
        const next = @min(bytes.len, at + piece);
        fed = reader.feed(bytes[at..next], kept);
        at = next;
    }
    return .{ .http = http, .fed = fed, .body = kept[0..reader.kept_len], .reader = reader };
}

test "head_read, BodyReader: a request with a body is whole when its body is" {
    var arena_instance = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_instance.deinit();

    const arena = arena_instance.allocator();
    const request = "POST /charges HTTP/1.1\r\nHost: bank.example:8443\r\n" ++
        "content-type: application/json\r\nContent-Length: 12\r\n\r\n{\"pence\": 7}";
    const head_size = request.len - 12;
    for (1..head_size) |cut_at| {
        try testing.expect(head_read(request[0..cut_at]) == .more);
    }
    for (1..request.len + 1) |piece| {
        const read = try test_request(arena, request, piece);
        try testing.expectEqual(BodyReader.Fed.done, read.fed);
        try testing.expectEqualStrings("POST", read.http.method);
        try testing.expectEqualStrings("/charges", read.http.target);
        try testing.expectEqualStrings("bank.example:8443", read.http.host);
        try testing.expectEqualStrings("{\"pence\": 7}", read.body);
        try testing.expectEqual(@as(u64, 12), read.reader.bytes);
    }
    // A byte short: not whole.
    const short = try test_request(arena, request[0 .. request.len - 1], 7);
    try testing.expectEqual(BodyReader.Fed.more, short.fed);

    const read = try test_request(arena, request, request.len);
    const headers = try read.http.headers_copy(arena);
    try testing.expectEqual(@as(usize, 3), headers.len);
    try testing.expectEqualStrings("content-length", headers[2].name);
    try testing.expectEqualStrings("12", headers[2].value);
}

test "head_read, BodyReader: a request with no body, and one in chunks" {
    var arena_instance = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_instance.deinit();

    const arena = arena_instance.allocator();
    const get = "GET /totals?month=2026-01 HTTP/1.1\r\nhost: 127.0.0.1:21801\r\n\r\n";
    const read = try test_request(arena, get, get.len);
    try testing.expectEqualStrings("/totals?month=2026-01", read.http.target);
    try testing.expectEqual(BodyReader.Fed.done, read.fed);
    try testing.expectEqual(@as(u64, 0), read.reader.bytes);

    const chunked = "POST /send HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n" ++
        "5\r\nhello\r\n6; x=1\r\n world\r\n0\r\nTrailer: 1\r\n\r\n";
    for (1..chunked.len + 1) |piece| {
        const whole = try test_request(arena, chunked, piece);
        try testing.expectEqual(BodyReader.Fed.done, whole.fed);
        try testing.expectEqualStrings("hello world", whole.body);
    }
    const short = try test_request(arena, chunked[0 .. chunked.len - 1], 9);
    try testing.expectEqual(BodyReader.Fed.more, short.fed);
    // A size that is none, and a chunk that does not end as one.
    const head = "POST /send HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n";
    for ([_][]const u8{ "zz\r\n", "\r\n", "5\r\nhelloXX", "5\nhello" }) |body| {
        const text = try std.mem.concat(arena, u8, &.{ head, body });
        try testing.expectEqual(BodyReader.Fed.bad, (try test_request(arena, text, 3)).fed);
    }
}

test "BodyReader: a long body is read to its end and its first bytes kept; a longer one is not" {
    var arena_instance = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_instance.deinit();

    const arena = arena_instance.allocator();
    const head = "PUT /upload HTTP/1.1\r\nContent-Length: 100000\r\n\r\n";
    const request = try arena.alloc(u8, head.len + 100_000);
    @memset(request, 'x');
    stdx.copy_disjoint(.exact, u8, request[0..head.len], head);
    request[head.len + body_kept_max] = 'y';
    const read = try test_request(arena, request, 4096);
    try testing.expectEqual(BodyReader.Fed.done, read.fed);
    try testing.expectEqual(@as(u64, 100_000), read.reader.bytes);
    try testing.expectEqual(@as(usize, body_kept_max), read.body.len);
    try testing.expect(std.mem.indexOfScalar(u8, read.body, 'y') == null);

    // Past the most that is read: said before a byte of it is.
    const longer = std.fmt.comptimePrint(
        "PUT /upload HTTP/1.1\r\nContent-Length: {d}\r\n\r\n",
        .{body_size_max + 1},
    );
    try testing.expectEqual(BodyReader.Fed.long, (try test_request(arena, longer, 64)).fed);
    // In chunks its length is not said first: read until it is past.
    const kept = try arena.alloc(u8, body_kept_max);
    var reader = BodyReader.init(&head_read("PUT / HTTP/1.1\r\ntransfer-encoding: chunked\r\n" ++
        "\r\n").http);
    try testing.expectEqual(BodyReader.Fed.more, reader.feed("1000001\r\n", kept));
    const piece = try arena.alloc(u8, 1024 * 1024);
    for (0..16) |_| try testing.expectEqual(BodyReader.Fed.more, reader.feed(piece, kept));
    try testing.expectEqual(BodyReader.Fed.long, reader.feed("x", kept));
}

test "head_read: a request that waits to be told to go on" {
    const request = "PUT /up HTTP/1.1\r\nExpect: 100-continue\r\nContent-Length: 5\r\n\r\n";
    try testing.expect(head_read(request).http.expects_continue);
    try testing.expect(!head_read("PUT /up HTTP/1.1\r\nContent-Length: 5\r\n\r\n").http
        .expects_continue);
}

test "head_read: what is no request is said to be none" {
    try testing.expect(head_read("220 mail.example ESMTP\r\n") == .not_http);
    try testing.expect(head_read("EHLO shop.example\r\n\r\n") == .not_http);
    try testing.expect(head_read("GET / HTTP/1.1\r\nno colon\r\n\r\n") == .not_http);
    try testing.expect(head_read("GET / SPDY/3\r\n\r\n") == .not_http);
    try testing.expect(head_read("POST / HTTP/1.1\r\nContent-Length: x\r\n\r\n") == .not_http);
    // Not known yet.
    try testing.expect(head_read("EHLO shop.example\r\n") == .more);
}

/// A TLS client's first message that asks for `name`.
fn tls_hello(buffer: []u8, name: []const u8) []const u8 {
    var stream = std.io.fixedBufferStream(buffer);
    const writer = stream.writer();
    const names_len: u16 = @intCast(name.len + 3);
    const extensions_len: u16 = 4 + 4 + 2 + names_len;
    const hello_len: u24 = @intCast(2 + 32 + 1 + 4 + 2 + 2 + extensions_len);
    writer.writeAll(&.{ 0x16, 3, 1 }) catch unreachable;
    writer.writeInt(u16, @intCast(hello_len + 4), .big) catch unreachable;
    writer.writeByte(1) catch unreachable;
    writer.writeInt(u24, hello_len, .big) catch unreachable;
    writer.writeAll(&.{ 3, 3 }) catch unreachable;
    writer.writeByteNTimes(7, 32) catch unreachable;
    writer.writeByte(0) catch unreachable;
    writer.writeAll(&.{ 0, 2, 0x13, 0x01 }) catch unreachable;
    writer.writeAll(&.{ 1, 0 }) catch unreachable;
    writer.writeInt(u16, extensions_len, .big) catch unreachable;
    // An extension that is not the name's, first.
    writer.writeAll(&.{ 0, 0x2b, 0, 0 }) catch unreachable;
    writer.writeAll(&.{ 0, 0 }) catch unreachable;
    writer.writeInt(u16, names_len + 2, .big) catch unreachable;
    writer.writeInt(u16, names_len, .big) catch unreachable;
    writer.writeByte(0) catch unreachable;
    writer.writeInt(u16, @intCast(name.len), .big) catch unreachable;
    writer.writeAll(name) catch unreachable;
    return stream.getWritten();
}

test "head_read: a secret connection, and the name it asks for" {
    var buffer: [256]u8 = undefined;
    const hello = tls_hello(&buffer, "api.bank.example");
    for (1..hello.len) |cut_at| {
        try testing.expect(head_read(hello[0..cut_at]) == .more);
    }
    try testing.expectEqualStrings("api.bank.example", head_read(hello).tls);
    // Lengths that lie are read to the end of what is there, never past.
    var damaged: [256]u8 = undefined;
    for (5..hello.len) |at| {
        stdx.copy_disjoint(.exact, u8, damaged[0..hello.len], hello);
        damaged[at] = 0xff;
        _ = head_read(damaged[0..hello.len]);
    }
}

test "name_reply: every name has the one address, and no other kind of record" {
    // A question for the A record of `bank.example`, recursion wanted.
    const name = [_]u8{ 4, 'b', 'a', 'n', 'k', 7, 'e', 'x', 'a', 'm', 'p', 'l', 'e', 0 };
    const question = [_]u8{ 0xab, 0xcd, 0x01, 0x00, 0, 1, 0, 0, 0, 0, 0, 0 } ++ name ++
        [_]u8{ 0, 1, 0, 1 };
    var reply: [512 + 16]u8 = undefined;
    const length = name_reply(&question, &reply).?;
    try testing.expectEqual(question.len + 16, length);
    try testing.expectEqualSlices(u8, &.{ 0xab, 0xcd, 0x81, 0x80, 0, 1, 0, 1 }, reply[0..8]);
    try testing.expectEqualSlices(u8, &names_answer, reply[length - 4 .. length]);

    // An IPv6 address (AAAA, 28) is asked: answered, with no record.
    var six = question;
    six[six.len - 3] = 28;
    const none = name_reply(&six, &reply).?;
    try testing.expectEqual(six.len, none);
    try testing.expectEqual(@as(u8, 0), reply[7]);

    // No question: an answer, two questions, a name that runs off.
    var answer_bytes = question;
    answer_bytes[2] |= 0x80;
    try testing.expectEqual(@as(?usize, null), name_reply(&answer_bytes, &reply));
    var two = question;
    two[5] = 2;
    try testing.expectEqual(@as(?usize, null), name_reply(&two, &reply));
    try testing.expectEqual(@as(?usize, null), name_reply(question[0 .. question.len - 5], &reply));
}
