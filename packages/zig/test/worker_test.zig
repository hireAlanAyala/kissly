//! Workers over the test app (`app/src/jobs.zig`): a handle's dispatch
//! in its answer, a run from its CALL to its RESULT with its queries
//! answered here, and the actions a run ends in, which no visitor asks
//! for. Nobody asks for a cron's run either (`app/src/sweep.zig`).

const std = @import("std");
const testing = std.testing;
const project = @import("project");
const protocol = @import("protocol");
const adapter = @import("adapter");

const bytes = @import("bytes.zig");
const forked = @import("forked.zig");
const Bytes = bytes.Bytes;
const Reader = bytes.Reader;

const wire = protocol.wire;

const Runner = adapter.worker.RunnerType(@import("actions").actions);

const job_sql = "SELECT text, tries FROM jobs WHERE id = ?1";

fn operation(comptime name: []const u8) u16 {
    return @intFromEnum(@field(project.Operation, name));
}

/// The row set of a job, or of none.
fn job_rows(call: *Bytes, text: ?[]const u8, tries: i64) void {
    call.rows(&.{ "text", "tries" }, @intFromBool(text != null));
    if (text) |given| {
        call.cell(.{ .text = given });
        call.cell(.{ .integer = tries });
    }
}

// =====================================================================
// A handle dispatches
// =====================================================================

test "worker: a handle's dispatch is in its answer: the name, the id and the data" {
    var call: Bytes = .{};
    call.handle_render(0, operation("start_job"), bytes.id, "{}");
    call.raw(&.{1});
    job_rows(&call, "one \"two\"", 0);
    const result = try bytes.answer("handle_render", call.slice());
    try testing.expectEqual(wire.ResultFlag.success, result.flag);

    var reader: Reader = .{ .bytes = result.data };
    try testing.expectEqualStrings("ok", reader.sized());
    try testing.expectEqual(0, reader.int(u8, .big)); // session
    try testing.expectEqual(0, reader.int(u8, .big)); // keep
    try testing.expectEqual(1, reader.int(u8, .big)); // writes
    try testing.expectEqual(@intFromEnum(wire.RowsKind.exactly), reader.int(u8, .big));
    try testing.expectEqual(1, reader.int(u32, .big));
    try reader.statement_expect(
        "UPDATE jobs SET state = 'counting' WHERE id = ?1",
        &.{.{ .text = bytes.id_text }},
    );
    try testing.expectEqual(1, reader.int(u8, .big)); // dispatches
    try testing.expectEqualStrings("count_words", reader.take(reader.int(u8, .big)));
    const args = reader.sized();
    try testing.expectEqual(bytes.id, std.mem.readInt(u128, args[0..16], .little));
    try testing.expectEqualStrings("{\"text\":\"one \\\"two\\\"\"}", args[16..]);
    try testing.expectEqual(0, reader.int(u8, .big)); // deletions
    try testing.expectEqual(1, reader.int(u8, .big)); // pieces
}

test "worker: a handle that dispatches nothing answers no dispatch" {
    var call: Bytes = .{};
    call.handle_render(0, operation("start_job"), bytes.id, "{}");
    call.raw(&.{1});
    job_rows(&call, null, 0);
    const result = try bytes.answer("handle_render", call.slice());
    var reader: Reader = .{ .bytes = result.data };
    try bytes.said_expect(&reader, .{ .status = "job_missing" });
    try testing.expectEqual(0, reader.int(u8, .big)); // dispatches
}

// =====================================================================
// A run
// =====================================================================

/// The server's side of a run's queries: what was asked is kept, and
/// each is answered with the next of `answers`.
const Server = struct {
    answers: []const Answer,
    asked_bytes: Bytes = .{},
    asked: [8][]const u8 = undefined,
    count: usize = 0,
    reply: Bytes = .{},

    const Answer = union(enum) {
        /// A row set.
        rows: []const u8,
        /// Why it did not run: an outcome and its words.
        refused: struct { u8, []const u8 },
        stopped,
    };

    fn ask(context: *anyopaque, query: []const u8) adapter.worker.Reply {
        const server: *Server = @ptrCast(@alignCast(context));
        const start = server.asked_bytes.used;
        server.asked_bytes.raw(query);
        server.asked[server.count] = server.asked_bytes.buffer[start..server.asked_bytes.used];
        const answer = server.answers[server.count];
        server.count += 1;

        server.reply = .{};
        // The answer's bytes are the core's, written over by the next.
        @memset(&server.reply.buffer, 0xa5);
        server.reply.raw(&.{@intFromEnum(wire.CallTag.query_result)});
        server.reply.raw(query[1..11]);
        switch (answer) {
            .stopped => return .stopped,
            .rows => |rows| {
                server.reply.raw(&.{0});
                server.reply.raw(rows);
            },
            .refused => |refused| {
                server.reply.raw(&.{refused[0]});
                server.reply.sized(refused[1]);
            },
        }
        return .{ .answer = server.reply.slice() };
    }

    /// The k-th QUERY, after its tag, request id and number.
    fn asked_expect(
        server: *const Server,
        number: u16,
        sql: []const u8,
        mode: wire.QueryMode,
        parameters: []const wire.Value,
    ) !void {
        var reader: Reader = .{ .bytes = server.asked[number] };
        try testing.expectEqual(@intFromEnum(wire.CallTag.query), reader.int(u8, .big));
        try testing.expectEqual(@as(u64, bytes.request_id), reader.int(u64, .big));
        try testing.expectEqual(number, reader.int(u16, .big));
        try testing.expectEqualStrings(sql, reader.sized());
        try testing.expectEqual(@intFromEnum(mode), reader.int(u8, .big));
        try testing.expectEqual(parameters.len, reader.int(u8, .big));
        for (parameters) |parameter| {
            const read = wire.read_value(reader.bytes, reader.pos) orelse
                return error.TestNoValue;
            reader.pos = read.pos;
            try bytes.value_expect(parameter, read.value);
        }
        try reader.end_expect();
    }
};

/// Run `count_words` on `text`, its queries answered by `server`. Null
/// when the run was stopped.
fn run(server: *Server, text: []const u8) !?wire.WorkerResult {
    var args: Bytes = .{};
    args.int(u128, bytes.id, .little);
    args.raw(text);
    return run_call("count_words", args.slice(), server);
}

/// How the last run ended.
var how: forked.How = .unsaid;

fn run_call(name: []const u8, args: []const u8, server: *Server) !?wire.WorkerResult {
    const ended = try forked.run(Runner, name, args, Server, server, Server.ask, null);
    how = ended.how;
    const frame = wire.parse_sidecar_frame(ended.result orelse return null) orelse
        return error.TestNoFrame;
    try testing.expectEqual(wire.CallTag.result, frame.tag);
    try testing.expectEqual(@as(u64, bytes.request_id), frame.request_id);
    return wire.parse_worker_result(frame.payload) orelse error.TestNoResult;
}

fn failed_expect(
    result: ?wire.WorkerResult,
    class: wire.FailureClass,
    text: []const u8,
) !void {
    const failure = result.?.failed;
    try testing.expectEqualStrings(text, failure.text);
    try testing.expectEqual(class, failure.class);
    try testing.expectEqualStrings("", failure.place);
}

test "worker: a run asks its queries in turn and names its action" {
    var job: Bytes = .{};
    job_rows(&job, "kept", 1);
    var others: Bytes = .{};
    others.rows(&.{"id"}, 2);
    others.cell(.{ .text = "000000000000000000000000000000a1" });
    others.cell(.{ .text = "000000000000000000000000000000a2" });
    var server: Server = .{
        .answers = &.{ .{ .rows = job.slice() }, .{ .rows = others.slice() } },
    };

    const result = try run(&server, "{\"text\":\"a b  c\"}");
    try testing.expectEqual(2, server.count);
    try server.asked_expect(0, job_sql, .query, &.{.{ .text = bytes.id_text }});
    try server.asked_expect(
        1,
        "SELECT id FROM jobs WHERE state = 'counting' AND id <> ?1 LIMIT ?2",
        .query_all,
        &.{ .{ .text = bytes.id_text }, .{ .integer = 3 } },
    );
    const named = result.?.named;
    try testing.expectEqual(operation("job_counted"), named.operation);
    try testing.expectEqual(bytes.id, named.id);
    try testing.expectEqualStrings("{\"words\":3,\"beside\":2}", named.data);
}

test "worker: a run that returned and named no action has failed, and says so" {
    var job: Bytes = .{};
    job_rows(&job, "kept", 0);
    var others: Bytes = .{};
    others.rows(&.{"id"}, 0);
    var server: Server = .{
        .answers = &.{ .{ .rows = job.slice() }, .{ .rows = others.slice() } },
    };
    try failed_expect(
        try run(&server, "{\"text\":\"1 2 3 4 5\"}"),
        .threw,
        "returned without naming an action",
    );
    try testing.expectEqual(forked.How.returned, how);

    // Nothing to count is an answer, which it names.
    server = .{ .answers = &.{.{ .rows = job.slice() }} };
    const named = (try run(&server, "{\"text\":\"\"}")).?.named;
    try testing.expectEqual(operation("job_counted"), named.operation);
    try testing.expectEqualStrings("{\"words\":0,\"beside\":0}", named.data);
}

test "worker: an error it returns is a failed run, by the error's name" {
    var job: Bytes = .{};
    job_rows(&job, null, 0);
    var server: Server = .{ .answers = &.{.{ .rows = job.slice() }} };
    try failed_expect(
        try run(&server, "{\"text\":\"a\"}"),
        .threw,
        "the worker returned error.JobMissing",
    );
    try testing.expectEqual(forked.How.returned, how);
}

/// A place for the file `count_words` writes when it finds no job, and
/// the work that names it: what a worker does for "no row" reaches
/// outside, and is seen here.
const Noted = struct {
    folder: testing.TmpDir,
    path_bytes: [std.fs.max_path_bytes]u8 = undefined,
    work_bytes: [std.fs.max_path_bytes + 32]u8 = undefined,
    work: []const u8 = "",

    fn init(noted: *Noted) !void {
        const folder = try noted.folder.dir.realpath(".", &noted.path_bytes);
        noted.work = try std.fmt.bufPrint(&noted.work_bytes, "{{\"text\":\"{s}/noted\"}}", .{
            folder,
        });
    }

    fn written(noted: *Noted) bool {
        noted.folder.dir.access("noted", .{}) catch return false;
        return true;
    }
};

test "worker: no row is no row, and the worker acts on it" {
    var noted: Noted = .{ .folder = testing.tmpDir(.{}) };
    defer noted.folder.cleanup();

    try noted.init();
    var job: Bytes = .{};
    job_rows(&job, null, 0);
    var server: Server = .{ .answers = &.{.{ .rows = job.slice() }} };
    try failed_expect(try run(&server, noted.work), .threw, "the worker returned error.JobMissing");
    try testing.expect(noted.written());
}

test "worker: a query the server refused fails the run with the server's words, there" {
    var noted: Noted = .{ .folder = testing.tmpDir(.{}) };
    defer noted.folder.cleanup();

    try noted.init();
    var server: Server = .{ .answers = &.{.{ .refused = .{ 1, "no such table: jobs" } }} };
    try failed_expect(
        try run(&server, noted.work),
        .threw,
        "db.query: no such table: jobs: " ++ job_sql,
    );
    // The run ended at the read: what the worker does for "no row" was
    // not done.
    try testing.expectEqual(forked.How.read_failed, how);
    try testing.expect(!noted.written());
}

test "worker: a run the server stopped at its first read does nothing after it" {
    var noted: Noted = .{ .folder = testing.tmpDir(.{}) };
    defer noted.folder.cleanup();

    try noted.init();
    var server: Server = .{ .answers = &.{.stopped} };
    try testing.expectEqual(null, try run(&server, noted.work));
    try testing.expectEqual(forked.How.stopped, how);
    try testing.expectEqual(1, server.count);
    try testing.expect(!noted.written());
}

test "worker: rows that are not the row's type fail the run" {
    var job: Bytes = .{};
    job.rows(&.{ "text", "attempts" }, 0);
    var server: Server = .{ .answers = &.{.{ .rows = job.slice() }} };
    try failed_expect(
        try run(&server, "{\"text\":\"a\"}"),
        .threw,
        "`" ++ job_sql ++ "`: the read gives a column `attempts`, and the row's type has no " ++
            "such field",
    );

    var kept: Bytes = .{};
    job_rows(&kept, "kept", 0);
    var many: Bytes = .{};
    many.rows(&.{"id"}, 4);
    for (0..4) |_| many.cell(.{ .text = "000000000000000000000000000000a1" });
    server = .{ .answers = &.{ .{ .rows = kept.slice() }, .{ .rows = many.slice() } } };
    try failed_expect(
        try run(&server, "{\"text\":\"a\"}"),
        .limit,
        "`SELECT id FROM jobs WHERE state = 'counting' AND id <> ?1 LIMIT ?2`: 4 rows, and " ++
            "its db.query_all gives at most 3: give the SQL a LIMIT of no more",
    );
}

test "worker: a second action named is the run's failure" {
    var job: Bytes = .{};
    job_rows(&job, "kept", 0);
    var others: Bytes = .{};
    others.rows(&.{"id"}, 0);
    var server: Server = .{
        .answers = &.{ .{ .rows = job.slice() }, .{ .rows = others.slice() } },
    };
    try failed_expect(
        try run(&server, "{\"text\":\"1 2 3 4 5 6 7\"}"),
        .threw,
        "action.job_counted: a run names one action, and .count_words has named .job_counted",
    );
}

test "worker: a run the server stopped answers nothing" {
    var job: Bytes = .{};
    job_rows(&job, "kept", 0);
    var server: Server = .{ .answers = &.{ .{ .rows = job.slice() }, .stopped } };
    try testing.expectEqual(null, try run(&server, "{\"text\":\"a b\"}"));
    try testing.expectEqual(2, server.count);
}

test "worker: a CALL that is no run of this project's is refused" {
    var server: Server = .{ .answers = &.{} };
    var args: Bytes = .{};
    args.int(u128, bytes.id, .little);
    args.raw("{}");
    try failed_expect(
        try run_call("send_mail", args.slice(), &server),
        .call_unreadable,
        "the server ran the worker `send_mail`, which is not one of this process's: its " ++
            "actions are not the ones the server was built with",
    );
    try failed_expect(
        try run_call("count_words", args.slice()[0..15], &server),
        .call_unreadable,
        "the CALL's args of 15 bytes are not an id and data",
    );
    try failed_expect(
        try run(&server, "{\"words\":3}"),
        .threw,
        "the worker's data has `words`, and Work has no such field",
    );
    try testing.expectEqual(0, server.count);
}

// =====================================================================
// The action a run ends in: nobody asks for it
// =====================================================================

/// `[context, of nobody][operation][id][body]`.
fn submitted_call(call: *Bytes, name: u16, body: []const u8) void {
    call.context_of(0, 0);
    call.int(u16, name, .big);
    call.int(u128, bytes.id, .little);
    call.sized(body);
}

/// A handle_render of nobody's, before its row sets.
fn unasked_call(call: *Bytes, name: u16, body: []const u8) void {
    call.context_of(0, 0);
    call.int(u16, name, .big);
    call.int(u128, bytes.id, .little);
    call.sized(""); // No route section.
    call.sized(""); // No parameters.
    call.sized(body);
    call.sized(""); // No packed files.
}

test "submitted_prefetch: the action's reads, and nothing before them" {
    var call: Bytes = .{};
    submitted_call(&call, operation("job_counted"), "{\"words\":3,\"beside\":2}");
    const result = try bytes.answer("submitted_prefetch", call.slice());
    try testing.expectEqual(wire.ResultFlag.success, result.flag);

    var reader: Reader = .{ .bytes = result.data };
    try testing.expectEqual(1, reader.int(u8, .big));
    try testing.expectEqual(@intFromEnum(wire.QueryMode.query), reader.int(u8, .big));
    try reader.statement_expect(job_sql, &.{.{ .text = bytes.id_text }});
    try testing.expectEqual(1, reader.int(u8, .big));
    try testing.expectEqualStrings("job", reader.take(reader.int(u8, .big)));
    try testing.expectEqual(@intFromEnum(wire.QueryMode.query), reader.int(u8, .big));
    try reader.end_expect();
}

test "handle_render of nobody's: the handle runs with no visitor, and nothing renders" {
    var call: Bytes = .{};
    unasked_call(&call, operation("job_counted"), "{\"words\":3,\"beside\":2}");
    call.raw(&.{1});
    job_rows(&call, "kept", 0);
    const result = try bytes.answer("handle_render", call.slice());
    try testing.expectEqual(wire.ResultFlag.success, result.flag);

    var reader: Reader = .{ .bytes = result.data };
    try testing.expectEqualStrings("ok", reader.sized());
    try testing.expectEqual(0, reader.int(u8, .big)); // session
    try testing.expectEqual(0, reader.int(u8, .big)); // keep
    try testing.expectEqual(1, reader.int(u8, .big)); // writes
    try testing.expectEqual(@intFromEnum(wire.RowsKind.exactly), reader.int(u8, .big));
    try testing.expectEqual(1, reader.int(u32, .big));
    try reader.statement_expect(
        "UPDATE jobs SET state = 'counted', words = ?2, beside = ?3, asked_by = ?4 WHERE id = ?1",
        &.{ .{ .text = bytes.id_text }, .{ .integer = 3 }, .{ .integer = 2 }, .null },
    );
    try testing.expectEqual(0, reader.int(u8, .big)); // dispatches
    try testing.expectEqual(0, reader.int(u8, .big)); // deletions
    try testing.expectEqual(0, reader.int(u8, .big)); // pieces
    try reader.end_expect();
}

const failed_body = "{\"worker\":\"count_words\",\"ended\":\"threw\",\"reason\":\"the worker " ++
    "returned error.JobMissing\",\"data\":{\"text\":\"a b\"}";

test "a failed run's action: what the server adds to its data is passed over" {
    var call: Bytes = .{};
    const named = ",\"named\":{\"operation\":\"job_counted\",\"id\":\"" ++ bytes.id_text ++
        "\",\"data\":{\"words\":1,\"beside\":0}}}";
    unasked_call(&call, operation("job_failed"), failed_body ++ named);
    call.raw(&.{1});
    job_rows(&call, "a b", 0);
    const result = try bytes.answer("handle_render", call.slice());
    try testing.expectEqual(wire.ResultFlag.success, result.flag);

    var reader: Reader = .{ .bytes = result.data };
    try testing.expectEqualStrings("ok", reader.sized());
    try testing.expectEqual(0, reader.int(u8, .big)); // session
    try testing.expectEqual(0, reader.int(u8, .big)); // keep
    try testing.expectEqual(1, reader.int(u8, .big)); // writes
    reader.pos += 5;
    try reader.statement_expect(
        "UPDATE jobs SET tries = tries + 1 WHERE id = ?1",
        &.{.{ .text = bytes.id_text }},
    );
    // The work is started once more, in the place of the run that failed.
    try testing.expectEqual(1, reader.int(u8, .big));
    try testing.expectEqualStrings("count_words", reader.take(reader.int(u8, .big)));
    try testing.expectEqualStrings("{\"text\":\"a b\"}", reader.sized()[16..]);
    try testing.expectEqual(0, reader.int(u8, .big)); // deletions
    try testing.expectEqual(0, reader.int(u8, .big)); // pieces
    try reader.end_expect();
}

test "refused: an action in a run's place dispatches one worker, and no more" {
    var call: Bytes = .{};
    const body = "{\"worker\":\"count_words\",\"ended\":\"no_answer\",\"reason\":\"\"," ++
        "\"data\":{\"text\":\"a b\"}}";
    unasked_call(&call, operation("job_failed"), body);
    call.raw(&.{1});
    job_rows(&call, "a b", 0);
    try bytes.failure_expect("handle_render", call.slice(), .limit, "[handle] .job_failed: " ++
        "worker.count_words: this action runs for a worker's run, and dispatches at most 1 " ++
        "worker (submitted_dispatches_max), in that run's place. Dispatch more from a request " ++
        "or a cron");
}

test "refused: who asks is not who the action is for" {
    // A request's action, and nobody asks.
    var call: Bytes = .{};
    submitted_call(&call, operation("get_item"), "{}");
    try bytes.failure_expect("submitted_prefetch", call.slice(), .call_unreadable, "submitted_" ++
        "prefetch: no worker names .get_item, and it is no cron");
    call = .{};
    unasked_call(&call, operation("get_item"), "{}");
    try bytes.failure_expect("handle_render", call.slice(), .call_unreadable, "handle_render: " ++
        ".get_item: a request has no visitor");

    // A worker's action with no route, and a visitor asks.
    call = .{};
    call.handle_render(0, operation("job_counted"), bytes.id, "{\"words\":3,\"beside\":2}");
    try bytes.failure_expect("handle_render", call.slice(), .call_unreadable, "handle_render: " ++
        ".job_counted: a worker submits it and it has no [route], and a request names a visitor");

    // A worker is no action: its number has no handle.
    call = .{};
    unasked_call(&call, operation("count_words"), "{}");
    try bytes.failure_expect("handle_render", call.slice(), .call_unreadable, "handle_render: " ++
        "the action number 7 has no handlers in this sidecar");

    // Somebody is named.
    call = .{};
    call.context_of(bytes.visitor, 0);
    call.int(u16, operation("job_counted"), .big);
    call.int(u128, bytes.id, .little);
    call.sized("{}");
    try bytes.failure_expect("submitted_prefetch", call.slice(), .call_unreadable, "submitted_" ++
        "prefetch: it names a visitor or a user");
}

// =====================================================================
// A cron's run: nobody asks for it
// =====================================================================

const stuck_sql =
    "SELECT id FROM jobs WHERE state = 'counting' AND started_at < ?1 ORDER BY id LIMIT ?2";

test "cron: its prefetch is asked with no id and no data, and reads by the run's time" {
    var call: Bytes = .{};
    call.context_of(0, 0);
    call.int(u16, operation("sweep_jobs"), .big);
    call.int(u128, 0, .little);
    call.sized("{}");
    const result = try bytes.answer("submitted_prefetch", call.slice());
    try testing.expectEqual(wire.ResultFlag.success, result.flag);

    var reader: Reader = .{ .bytes = result.data };
    try testing.expectEqual(1, reader.int(u8, .big));
    try testing.expectEqual(@intFromEnum(wire.QueryMode.query_all), reader.int(u8, .big));
    const hour_ms = 60 * 60 * 1000;
    try reader.statement_expect(stuck_sql, &.{
        .{ .integer = @divFloor(bytes.now_us, 1000) - hour_ms },
        .{ .integer = 4 },
    });
    try testing.expectEqual(1, reader.int(u8, .big));
    try testing.expectEqualStrings("stuck", reader.take(reader.int(u8, .big)));
    try testing.expectEqual(@intFromEnum(wire.QueryMode.query_all), reader.int(u8, .big));
    try reader.end_expect();
}

/// A cron's handle_render, before its row sets: no id, no body.
fn cron_call(call: *Bytes, visitor: u128) void {
    call.context_of(visitor, 0);
    call.int(u16, operation("sweep_jobs"), .big);
    call.int(u128, 0, .little);
    call.sized(""); // No route section.
    call.sized(""); // No parameters.
    call.sized(""); // No body.
    call.sized(""); // No packed files.
}

test "cron: its handle runs with no visitor, dispatches as a request's, and nothing renders" {
    var call: Bytes = .{};
    cron_call(&call, 0);
    call.raw(&.{1});
    call.rows(&.{"id"}, 2);
    call.cell(.{ .text = "000000000000000000000000000000a1" });
    call.cell(.{ .text = "000000000000000000000000000000a2" });
    const result = try bytes.answer("handle_render", call.slice());
    try testing.expectEqual(wire.ResultFlag.success, result.flag);

    var reader: Reader = .{ .bytes = result.data };
    try testing.expectEqualStrings("ok", reader.sized());
    try testing.expectEqual(0, reader.int(u8, .big)); // session
    try testing.expectEqual(0, reader.int(u8, .big)); // keep
    try testing.expectEqual(2, reader.int(u8, .big)); // writes
    reader.pos += 2 * 5;
    for ([_][]const u8{ "a1", "a2" }) |end| {
        var id: [32]u8 = @splat('0');
        id[30..32].* = end[0..2].*;
        try reader.statement_expect(
            "UPDATE jobs SET started_at = ?2, started_by = ?3 WHERE id = ?1",
            &.{ .{ .text = &id }, .{ .integer = @divFloor(bytes.now_us, 1000) }, .null },
        );
    }
    // Two workers: a cron's run is in no run's place, and dispatches as
    // many as a request.
    try testing.expectEqual(2, reader.int(u8, .big));
    for ([_]u128{ 0xa1, 0xa2 }) |id| {
        try testing.expectEqualStrings("count_words", reader.take(reader.int(u8, .big)));
        const args = reader.sized();
        try testing.expectEqual(id, std.mem.readInt(u128, args[0..16], .little));
        try testing.expectEqualStrings("{\"text\":\"\"}", args[16..]);
    }
    try testing.expectEqual(0, reader.int(u8, .big)); // deletions
    try testing.expectEqual(0, reader.int(u8, .big)); // pieces
    try reader.end_expect();
}

test "refused: a cron's run that names a visitor" {
    var call: Bytes = .{};
    cron_call(&call, bytes.visitor);
    try bytes.failure_expect("handle_render", call.slice(), .call_unreadable, "handle_render: " ++
        ".sweep_jobs: a cron's run names a visitor");
}
