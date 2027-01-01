//! A worker's own code, run by `kissly check` (`src/check_worker_code.zig`).
//!
//! `check` plays a project's tests on a simulated server, and a step of a
//! test only says how a worker ended. Here the worker's real function is
//! given the id and the data a test gave it, in a process that has no
//! network but `check`'s stand-in. The stand-in writes one command a line
//! to standard input, and reads one answer a line from the descriptor
//! `answers_variable` names. The lines are TypeScript's
//! (`packages/ts/src/worker_run.ts`), so that one stand-in serves both:
//!
//!   in   {"run": {"worker", "id", "data", "now", "timeout"}}
//!        {"abort": true}
//!        {"quiet": {...}}                          passed over
//!        {"answer": {"ok": true, "rows": hex}}     to a query
//!        {"answer": {"ok": false, "text": "..."}}
//!   out  {"ready": true}
//!        {"query": {"mode", "sql", "count", "params": hex}}
//!        {"file": "pack"}                          it asked for a file
//!        {"end": {"kind": "named", "action", "data"}}
//!        {"end": {"kind": "none"}}
//!        {"end": {"kind": "threw", "text"}}
//!        {"settled": true}
//!
//! A run is what `serve` makes of a CALL: the same function, the same
//! memory, the same rules for the action it names. What is otherwise:
//!
//! - A query is answered from the test's database as it was at the step.
//! - A file is not given (`t.pack`, `t.unpack`): the run is told so, and
//!   fails in those words.
//! - Time is the machine's. A Zig worker is given no clock and no signal,
//!   so nothing here can move one: a request that is never answered is
//!   waited for until the worker's own limit, or until the stand-in stops
//!   the run (`run_limit_ms` there), which it writes down and which fails
//!   nothing. `abort` is read only while a query waits for its answer.

const std = @import("std");
const assert = std.debug.assert;
const project = @import("project");
const protocol = @import("protocol");
const stdx = @import("stdx");

const worker = @import("worker.zig");

const wire = protocol.wire;

/// The variable that names the descriptor answers go to.
pub const answers_variable = "FRAMEWORK_WORKER_RUN_FD";

/// The longest line read: an answer's rows as hex, or a run's data with
/// every byte escaped, and the words around either.
const line_max = 2 * wire.frame_max + 4096;

const id_size = 16;
/// `[tag][request_id: u64][query_id: u16]`, as `worker.zig` writes it.
const query_prefix_size = 1 + 8 + 2;

const no_file = "`kissly check` gives a worker's own code no file: this run is not one of " ++
    "a server's";
const stopped_words = "the run has ended: `kissly check` stopped it";

var line_bytes: [line_max]u8 = @splat(0);
/// What of `line_bytes` is read and not yet taken as a line.
var line_start: usize = 0;
var line_end: usize = 0;
/// What a line's values are read into.
var scratch: [line_max]u8 = @splat(0);
var args_bytes: [wire.frame_max]u8 = @splat(0);
var reply_bytes: [wire.frame_max]u8 = @splat(0);
var result_bytes: [wire.frame_max]u8 = @splat(0);

const Command = struct {
    run: ?struct {
        worker: []const u8,
        id: []const u8,
        data: []const u8,
        now: u64,
        timeout: u32,
    } = null,
    abort: ?bool = null,
    quiet: ?struct { question: u64, activity: u64 } = null,
    answer: ?struct { ok: bool, rows: []const u8 = "", text: []const u8 = "" } = null,
};

pub const Error = error{ InputMalformed, PipeBroken };

const Pipes = struct {
    input: std.fs.File,
    output: std.fs.File,
    /// Set by a pipe that broke while a query waited: the run is stopped,
    /// and the loop ends after it.
    failed: ?Error = null,
};

/// Serve the stand-in until its commands end.
pub fn serve(comptime Runner: type, input: std.fs.File, output: std.fs.File) Error!void {
    var pipes: Pipes = .{ .input = input, .output = output };
    try say(output, "{{\"ready\":true}}\n", .{});
    while (try line_read(input)) |line| {
        const command = try command_read(line);
        // Anything but a run, between runs, is for a run that is over.
        const asked = command.run orelse continue;
        const id = std.fmt.parseInt(u128, asked.id, 16) catch {
            std.debug.print("worker-run: the id `{s}` is not 32 hex digits\n", .{asked.id});
            return error.InputMalformed;
        };
        if (asked.data.len > args_bytes.len - id_size) {
            std.debug.print("worker-run: data of {d} bytes\n", .{asked.data.len});
            return error.InputMalformed;
        }
        const args = args_bytes[0 .. id_size + asked.data.len];
        std.mem.writeInt(u128, args[0..id_size], id, .little);
        stdx.copy_disjoint(.exact, u8, args[id_size..], asked.data);

        const asker: worker.Asker = .{ .context = &pipes, .ask = ask };
        const result = Runner.run_call(asked.worker, 1, args, asker, &result_bytes);
        if (pipes.failed) |err| return err;
        try end_say(output, result);
        try say(output, "{{\"settled\":true}}\n", .{});
        @memset(args, 0);
        if (result) |bytes| @memset(result_bytes[0..bytes.len], 0);
    }
}

/// One QUERY of the run: said as a line, and its answer made the
/// QUERY_RESULT the server would have sent.
fn ask(context: *anyopaque, query: []const u8) worker.Reply {
    const pipes: *Pipes = @ptrCast(@alignCast(context));
    return query_ask(pipes, query) catch |err| {
        pipes.failed = err;
        return .stopped;
    };
}

fn query_ask(pipes: *Pipes, query: []const u8) Error!worker.Reply {
    // [prefix][sql_len: u16 BE][sql][mode][param_count][params]
    assert(query.len >= query_prefix_size + 2 + 2);
    assert(query[0] == @intFromEnum(wire.CallTag.query));
    const sql_size = std.mem.readInt(u16, query[query_prefix_size..][0..2], .big);
    const sql = query[query_prefix_size + 2 ..][0..sql_size];
    const rest = query[query_prefix_size + 2 + sql_size ..];
    const mode: wire.WorkerQueryMode = @enumFromInt(rest[0]);
    const count = rest[1];
    const parameters = rest[2..];

    const reply = &reply_bytes;
    reply[0] = @intFromEnum(wire.CallTag.query_result);
    stdx.copy_disjoint(.exact, u8, reply[1..query_prefix_size], query[1..query_prefix_size]);
    const body = reply[query_prefix_size + 1 ..];

    const read_mode: []const u8 = switch (mode) {
        .query => "query",
        .query_all => "queryAll",
        .pack, .unpack => {
            try say(pipes.output, "{{\"file\":\"{s}\"}}\n", .{@tagName(mode)});
            return .{ .answer = refused(reply, no_file) };
        },
    };
    var buffered = std.io.bufferedWriter(pipes.output.writer());
    query_write(buffered.writer(), read_mode, sql, count, parameters) catch |err|
        return broken("write", err);
    buffered.flush() catch |err| return broken("write", err);

    while (try line_read(pipes.input)) |line| {
        const command = try command_read(line);
        if (command.abort != null) return .stopped;
        const answer = command.answer orelse continue;
        if (!answer.ok) return .{ .answer = refused(reply, answer.text) };
        if (answer.rows.len % 2 != 0 or answer.rows.len / 2 > body.len) {
            std.debug.print("worker-run: rows of {d} hex digits\n", .{answer.rows.len});
            return error.InputMalformed;
        }
        const rows = std.fmt.hexToBytes(body, answer.rows) catch {
            std.debug.print("worker-run: rows that are not hex\n", .{});
            return error.InputMalformed;
        };
        reply[query_prefix_size] = 0;
        return .{ .answer = reply[0 .. query_prefix_size + 1 + rows.len] };
    }
    // The stand-in went: nobody reads this run's end.
    return .stopped;
}

fn query_write(
    writer: anytype,
    mode: []const u8,
    sql: []const u8,
    count: u8,
    parameters: []const u8,
) !void {
    try writer.print("{{\"query\":{{\"mode\":\"{s}\",\"sql\":", .{mode});
    try std.json.encodeJsonString(sql, .{}, writer);
    try writer.print(",\"count\":{d},\"params\":\"{}\"}}}}\n", .{
        count, std.fmt.fmtSliceHexLower(parameters),
    });
}

/// `[1][text_len: u16 BE][text]` after the prefix: the query did not run.
fn refused(reply: *[wire.frame_max]u8, why: []const u8) []const u8 {
    const text = wire.text_cut(if (why.len > 0) why else "refused", wire.query_failure_text_max);
    reply[query_prefix_size] = 1;
    std.mem.writeInt(u16, reply[query_prefix_size + 1 ..][0..2], @intCast(text.len), .big);
    stdx.copy_disjoint(.exact, u8, reply[query_prefix_size + 3 ..][0..text.len], text);
    return reply[0 .. query_prefix_size + 3 + text.len];
}

/// How the run ended, from the RESULT it would have sent the server.
fn end_say(output: std.fs.File, result: ?[]const u8) Error!void {
    var buffered = std.io.bufferedWriter(output.writer());
    const writer = buffered.writer();
    end_write(writer, result) catch |err| return broken("write", err);
    buffered.flush() catch |err| return broken("write", err);
}

fn end_write(writer: anytype, result: ?[]const u8) !void {
    const bytes = result orelse {
        return writer.writeAll("{\"end\":{\"kind\":\"threw\",\"text\":\"" ++ stopped_words ++
            "\"}}\n");
    };
    // The adapter's own bytes, a moment old.
    const frame = wire.parse_sidecar_frame(bytes).?;
    assert(frame.tag == .result);
    switch (wire.parse_worker_result(frame.payload).?) {
        .none => try writer.writeAll("{\"end\":{\"kind\":\"none\""),
        .named => |named| {
            const name = @tagName(@as(project.Operation, @enumFromInt(named.operation)));
            try writer.print("{{\"end\":{{\"kind\":\"named\",\"action\":\"{s}\",", .{name});
            try writer.writeAll("\"data\":");
            try std.json.encodeJsonString(named.data, .{}, writer);
        },
        .failed => |failure| {
            try writer.writeAll("{\"end\":{\"kind\":\"threw\",\"text\":");
            try std.json.encodeJsonString(failure.text, .{}, writer);
        },
    }
    try writer.writeAll("}}\n");
}

fn say(output: std.fs.File, comptime format: []const u8, values: anytype) Error!void {
    var buffer: [128]u8 = undefined;
    const line = std.fmt.bufPrint(&buffer, format, values) catch unreachable;
    output.writeAll(line) catch |err| return broken("write", err);
}

fn command_read(line: []const u8) Error!Command {
    var memory = std.heap.FixedBufferAllocator.init(&scratch);
    return std.json.parseFromSliceLeaky(Command, memory.allocator(), line, .{
        .ignore_unknown_fields = true,
    }) catch {
        std.debug.print("worker-run: a line of {d} bytes that is no command\n", .{line.len});
        return error.InputMalformed;
    };
}

/// The next line without its end, or null when the input ended. It
/// stands until the next is read.
fn line_read(input: std.fs.File) Error!?[]const u8 {
    while (true) {
        const held = line_bytes[line_start..line_end];
        if (std.mem.indexOfScalar(u8, held, '\n')) |size| {
            line_start += size + 1;
            return held[0..size];
        }
        if (line_start > 0) {
            stdx.copy_left(.inexact, u8, &line_bytes, held);
            line_end = held.len;
            line_start = 0;
        }
        if (line_end == line_bytes.len) {
            std.debug.print("worker-run: a line of more than {d} bytes\n", .{line_bytes.len});
            return error.InputMalformed;
        }
        const read = input.read(line_bytes[line_end..]) catch |err| return broken("read", err);
        if (read == 0) return null;
        line_end += read;
    }
}

fn broken(what: []const u8, err: anyerror) Error {
    std.debug.print("worker-run: cannot {s} the pipe: {s}\n", .{ what, @errorName(err) });
    return error.PipeBroken;
}
