//! Workers: what a handle calls to dispatch one (`t.worker.<name>`), what
//! a worker's function is given and calls (`t.ReadDb`, `t.action.<name>`),
//! and a run from its CALL to its RESULT. `packages/ts/src/worker.ts`,
//! `action.ts` and `worker_host.ts` are the TypeScript adapter's.
//!
//! A worker runs in a process of workers (`serve.zig`), one run at a
//! time, and blocks: its queries go to the server and wait for their
//! answers. Its values are the machine's, held until the run ends
//! (`memory.run_begin`). A run is a function here, given something that
//! answers its queries (`Asker`), so a test runs one with no server.
//!
//! What a worker calls returns no error to it, as what a lifecycle calls
//! returns none: a query that failed, or an action named wrongly, is kept
//! (`memory.refuse`), what follows it does nothing, and the run has failed
//! when its function returns. An error the function returns is a failed
//! run too.

const std = @import("std");
const assert = std.debug.assert;
const actions = @import("actions").actions;
const project = @import("project");
const protocol = @import("protocol");
const stdx = @import("stdx");

const action_check = @import("action_check.zig");
const branches = @import("branches.zig");
const encode = @import("encode.zig");
const json = @import("json.zig");
const memory = @import("memory.zig");
const Rows = @import("rows.zig").Rows;
const statement = @import("statement.zig");
const store = @import("store.zig");
const storage = @import("storage.zig");

const wire = protocol.wire;
const Frame = encode.Frame;

/// The bytes of an id where a frame has one.
const id_size = 16;

/// `[tag][request_id: u64 BE][query_id: u16 BE]`, which begins a QUERY,
/// and with one byte more, whether it ran, its answer.
const query_prefix_size = 1 + 8 + 2;
const reply_prefix_size = query_prefix_size + 1;

comptime {
    assert(wire.worker_args_max > id_size);
    assert(wire.submitted_dispatches_max <= wire.dispatches_per_handle_max);
    assert(wire.worker_result_max >= "{}".len);
}

// ---------------------------------------------------------------------
// A handle dispatches a worker
// ---------------------------------------------------------------------

/// `t.worker`: a function for each of the project's workers, by its
/// name, that takes the id the work is about and the worker's data. A
/// name that is no worker's, and data of another type, do not compile.
pub const workers: CallsType(.worker) = .{};

/// `t.action`: a function for each of the project's actions, by its name,
/// that takes the id and the action's data: what a worker's run ends in.
pub const named: CallsType(.action) = .{};

const Calls = enum { worker, action };

/// A struct with a function for a field, for each worker or each action
/// of the table. A field's value is known when the project is compiled,
/// so a call through it is a call of the function.
fn CallsType(comptime calls: Calls) type {
    @setEvalBranchQuota(branches.project_max);
    const names = std.meta.declarations(actions);
    var fields: [names.len]std.builtin.Type.StructField = undefined;
    var count: usize = 0;
    for (names) |name| {
        const Phases = @field(actions, name.name);
        if (@hasDecl(Phases, "worker") != (calls == .worker)) continue;
        const function = switch (calls) {
            .worker => DispatchType(name.name, action_check.worker_data(name.name, Phases)).call,
            .action => NameType(name.name, action_check.action_data(name.name, Phases)).call,
        };
        fields[count] = .{
            .name = name.name,
            .type = @TypeOf(function),
            .default_value_ptr = @ptrCast(&function),
            .is_comptime = true,
            .alignment = 0,
        };
        count += 1;
    }
    return @Type(.{ .@"struct" = .{
        .layout = .auto,
        .fields = fields[0..count],
        .decls = &.{},
        .is_tuple = false,
    } });
}

fn DispatchType(comptime name: []const u8, comptime Data: type) type {
    return struct {
        fn call(id: ?u128, data: Data) void {
            dispatch(name, id orelse 0, data);
        }
    };
}

fn NameType(comptime name: []const u8, comptime Data: type) type {
    return struct {
        fn call(id: ?u128, data: Data) void {
            action_name(@field(project.Operation, name), id orelse 0, data);
        }
    };
}

/// Keep one dispatch for the handle's answer, as the answer has it:
/// `[name_len: u8][name][args_len: u16 BE][id: 16 LE][data: JSON]`. It is
/// written at the call: the data may be in memory of the handle's own.
pub fn dispatch(comptime name: []const u8, id: u128, data: anytype) void {
    comptime assert(name.len > 0 and name.len <= wire.worker_name_max);
    if (memory.refused() != null) return;
    switch (memory.dispatching) {
        .closed => return memory.refuse(.threw, "worker.{s}: only a [handle] can dispatch a " ++
            "worker. This call is not inside one (a worker, a render, a route and a prefetch " ++
            "cannot dispatch)", .{name}),
        .handle => {},
        // The server gives the one it dispatches the place of the run that
        // ended: a second would need a place only another's end can free.
        .handle_submitted => if (memory.dispatches_count >= wire.submitted_dispatches_max) {
            return memory.refuse(.limit, "worker.{s}: this action runs for a worker's run, " ++
                "and dispatches at most {d} worker (submitted_dispatches_max), in that run's " ++
                "place. Dispatch more from a request or a cron", .{
                name, wire.submitted_dispatches_max,
            });
        },
    }
    if (memory.dispatches_count >= wire.dispatches_per_handle_max) {
        return memory.refuse(.limit, "worker.{s}: a handle dispatches at most {d} workers " ++
            "(dispatches_per_handle_max)", .{ name, wire.dispatches_per_handle_max });
    }
    if (id == 0) {
        return memory.refuse(.threw, "worker.{s}: the first argument is the id of what the " ++
            "work is about, and this is none", .{name});
    }

    const start = memory.dispatches_used;
    const head = 1 + name.len + 2 + id_size;
    const entry = memory.dispatches[start..][0 .. head + (wire.worker_args_max - id_size)];
    var writer: json.Writer = .{
        .audience = .data,
        .buffer = entry[head..],
        .what = "worker." ++ name ++ ": the data, with the id (worker_args_max)",
    };
    writer.value(data, "data", 0) catch {
        @memset(entry[head..], 0);
        return;
    };
    entry[0] = @intCast(name.len);
    stdx.copy_disjoint(.exact, u8, entry[1..][0..name.len], name);
    std.mem.writeInt(u16, entry[1 + name.len ..][0..2], @intCast(id_size + writer.used), .big);
    std.mem.writeInt(u128, entry[1 + name.len + 2 ..][0..id_size], id, .little);
    memory.dispatches_used += @intCast(head + writer.used);
    memory.dispatches_count += 1;
}

// ---------------------------------------------------------------------
// A worker's run
// ---------------------------------------------------------------------

/// What answers a run's queries: the server, through the core, or a
/// test.
pub const Asker = struct {
    context: *anyopaque,
    /// Hand one QUERY over and wait for its answer, which is read before
    /// the next is asked.
    ask: *const fn (context: *anyopaque, query: []const u8) Reply,
    /// Send one request to the store of packed files. Null where there is
    /// no store to reach.
    fetch: ?*const fn (context: *anyopaque, request: *const store.Request) store.Answer = null,
    /// The run goes no further: a read of its failed, or the server
    /// stopped it. Whoever asked for the run is given `result`, its
    /// failure as a RESULT, or null for a run that was stopped, and the
    /// process ends. It does not return, so nothing of the worker runs
    /// after such a read: a worker that went on would take "the read
    /// failed" for "there is no row", and act on it.
    end: *const fn (context: *anyopaque, result: ?[]const u8) noreturn,
};

pub const Reply = union(enum) {
    /// The QUERY_RESULT whole.
    answer: []const u8,
    /// The server gave the run up: nothing more of it is read.
    stopped,
};

/// The run that is on: one at a time in a process.
const Run = struct {
    worker: project.Operation,
    request_id: u64,
    asker: Asker,
    /// Where its RESULT is written.
    out: *[wire.frame_max]u8,
    /// The queries handed over: the next one's id.
    queries: u8 = 0,
    stopped: bool = false,
    /// The action it named.
    action: ?Named = null,
};

const Named = struct { operation: project.Operation, id: u128, data: []const u8 };

var run: ?Run = null;
/// The QUERY being handed over. Static, as one stands at a time.
var query_bytes: [wire.frame_max]u8 = @splat(0);

/// What a worker reads the database by. The server runs each read while
/// the worker waits, and its rows live until the run ends.
pub const ReadDb = struct {
    /// One row, or null when there is none, and for nothing else. A read
    /// that failed ends the run there, as failed: the worker's code does
    /// not go on after it.
    pub inline fn query(
        _: *ReadDb,
        comptime Row: type,
        sql: []const u8,
        parameters: anytype,
    ) ?Row {
        statement.sql_known("db.query", sql);
        return row_read(Row, sql, parameters);
    }

    fn row_read(comptime Row: type, sql: []const u8, parameters: anytype) ?Row {
        comptime storage.row_check(Row);
        defer read_settle();

        const call = "db.query";
        var rows = ask(call, .query, sql, statement.encode(call, sql, parameters)) orelse
            return null;
        const row = rows.one(Row, statement.sql_shown(sql));
        rows.end(statement.sql_shown(sql));
        return if (memory.refused() == null) row else null;
    }

    /// Every row, at most `max` of them: one more fails the run, so the
    /// SQL has a LIMIT of no more than `max`. A read that failed ends the
    /// run there, as `query`'s does.
    pub inline fn query_all(
        _: *ReadDb,
        comptime Row: type,
        comptime max: u32,
        sql: []const u8,
        parameters: anytype,
    ) []const Row {
        statement.sql_known("db.query_all", sql);
        return list_read(Row, max, sql, parameters);
    }

    fn list_read(
        comptime Row: type,
        comptime max: u32,
        sql: []const u8,
        parameters: anytype,
    ) []const Row {
        comptime storage.row_check(Row);
        if (max == 0) @compileError("db.query_all: a list of at most 0 rows holds none");
        defer read_settle();

        const call = "db.query_all";
        var rows = ask(call, .query_all, sql, statement.encode(call, sql, parameters)) orelse
            return &.{};
        rows.asked = call;
        const list = rows.list(Row, statement.sql_shown(sql), max);
        rows.end(statement.sql_shown(sql));
        return if (memory.refused() == null) list else &.{};
    }
};

/// A read has been asked. When it failed, or the server stopped the run,
/// the run ends here and this does not return (`Asker.end`): what the
/// read gave back is never seen by the worker.
fn read_settle() void {
    const running = if (run) |*running| running else return;
    if (running.stopped) running.asker.end(running.asker.context, null);
    if (memory.refused() == null) return;
    const result = failure_write(running.out, running.request_id);
    running.asker.end(running.asker.context, result);
}

/// The RESULT of a run that failed, from the refusal that stands. No
/// name goes before the text: the server knows which worker it ran.
fn failure_write(out: *[wire.frame_max]u8, request_id: u64) []const u8 {
    const refusal = memory.refused().?;
    var words: [wire.failure_text_max]u8 = undefined;
    const text = words[0..refusal.text().len];
    stdx.copy_disjoint(.exact, u8, text, refusal.text());
    const class = refusal.class.?;
    memory.refusal_clear();
    var frame: Frame = .{ .buffer = out };
    encode.result_begin(&frame, request_id, .failure);
    encode.failure(&frame, class, "", text);
    assert(memory.refused() == null);
    return out[0..frame.used];
}

/// Hand the read over and give the rows of its answer, in the run's
/// memory. Null when it was refused, here or by the server, or when the
/// run was stopped: the caller's `read_settle` ends the run then.
fn ask(
    call: []const u8,
    mode: wire.WorkerQueryMode,
    sql: []const u8,
    encoded: ?statement.Statement,
) ?Rows {
    const given = encoded orelse return null;
    assert(memory.refused() == null);
    // Its bytes go into the QUERY, and the next read's take their place.
    defer memory.statements_drop();

    const running = if (run) |*running| running else {
        memory.refuse(.threw, "{s}: only a [worker] reads the database itself. A handle is " ++
            "given the rows its prefetch asked for", .{call});
        return null;
    };
    if (running.stopped) return null;
    if (running.queries >= wire.worker_queries_max) {
        memory.refuse(.limit, "{s}: a worker may make {d} queries (worker_queries_max), and " ++
            "this one has", .{ call, wire.worker_queries_max });
        return null;
    }

    const query = query_write(
        &query_bytes,
        running.request_id,
        running.queries,
        mode,
        given,
    ) orelse {
        memory.refuse(.limit, "{s}: the statement, with its parameters, is more than the {d} " ++
            "bytes a frame holds (frame_max)", .{ call, query_bytes.len });
        return null;
    };
    defer @memset(query, 0);

    running.queries += 1;

    const reply = switch (running.asker.ask(running.asker.context, query)) {
        .stopped => {
            running.stopped = true;
            return null;
        },
        .answer => |reply| reply,
    };
    const rows = switch (reply_read(reply, query)) {
        .unreadable => {
            memory.refuse(.call_unreadable, "{s}: the server's answer of {d} bytes is not " ++
                "this query's", .{ call, reply.len });
            return null;
        },
        .failed => |why| {
            if (sql.len == 0) {
                memory.refuse(.threw, "{s}: {s}", .{ call, why });
            } else {
                memory.refuse(.threw, "{s}: {s}: {s}", .{ call, why, statement.sql_shown(sql) });
            }
            return null;
        },
        .rows => |rows| rows,
    };
    // The answer's own bytes are the core's, and the next answer's: the
    // texts of the rows are kept here.
    const kept = memory.allocator().dupe(u8, rows) catch {
        memory.refuse_full();
        return null;
    };
    return .{ .bytes = kept, .pos = 0 };
}

/// A QUERY whole, in `into`:
///
///     [tag: u8][request_id: u64 BE][query_id: u16 BE][sql_len: u16 BE][sql]
///     [mode: u8][param_count: u8][params]
///
/// Null when `into` has no room for it.
pub fn query_write(
    into: []u8,
    request_id: u64,
    query_id: u16,
    mode: wire.WorkerQueryMode,
    given: statement.Statement,
) ?[]u8 {
    const bytes = given.bytes();
    const parameters = given.parameters();
    const sql_part = bytes[0 .. bytes.len - parameters.len];
    const size = query_prefix_size + sql_part.len + 1 + parameters.len;
    if (size > into.len) return null;
    const query = into[0..size];
    query[0] = @intFromEnum(wire.CallTag.query);
    std.mem.writeInt(u64, query[1..9], request_id, .big);
    std.mem.writeInt(u16, query[9..11], query_id, .big);
    stdx.copy_disjoint(.exact, u8, query[query_prefix_size..][0..sql_part.len], sql_part);
    query[query_prefix_size + sql_part.len] = @intFromEnum(mode);
    stdx.copy_disjoint(.exact, u8, query[query.len - parameters.len ..], parameters);
    return query;
}

/// What a QUERY_RESULT says.
pub const Answered = union(enum) {
    /// Its rows, as a row set.
    rows: []const u8,
    /// Why the query did not run.
    failed: []const u8,
    /// It is no answer to the query.
    unreadable,
};

/// A QUERY_RESULT read as the answer of `query`:
/// `[tag: u8][request_id: u64 BE][query_id: u16 BE][outcome: u8]`, and
/// then the rows, or why there are none.
pub fn reply_read(reply: []const u8, query: []const u8) Answered {
    assert(query.len >= query_prefix_size);
    if (reply.len < reply_prefix_size) return .unreadable;
    if (reply[0] != @intFromEnum(wire.CallTag.query_result)) return .unreadable;
    if (!std.mem.eql(u8, reply[1..query_prefix_size], query[1..query_prefix_size])) {
        return .unreadable;
    }
    if (reply[reply_prefix_size - 1] != 0) {
        return .{ .failed = failure_text(reply[reply_prefix_size..]) };
    }
    return .{ .rows = reply[reply_prefix_size..] };
}

/// `[text_len: u16 BE][text]`: why a query did not run, in the database's
/// words or the server's.
fn failure_text(bytes: []const u8) []const u8 {
    const unsaid = "the server refused it and said nothing";
    if (bytes.len < 2) return unsaid;
    const size = std.mem.readInt(u16, bytes[0..2], .big);
    if (size == 0 or size != bytes.len - 2) return unsaid;
    return wire.text_cut(bytes[2..], wire.query_failure_text_max);
}

// =====================================================================
// A run's files
// =====================================================================

/// How long to wait before each further try of the store. Two: a store
/// that could not answer three times in a second and a half is down, and
/// the run's own failure says so sooner than its timeout would. That is
/// safe, for a name means the same bytes for ever: nothing is replaced.
const again_ms = [_]u32{ 250, 1000 };

const Sent = struct { address: []const u8, type: []const u8, name: []const u8 };
const Kept = struct { address: []const u8, type: []const u8, size: u32 };

/// Keep `bytes` in the store, and give the name to save in a row: once
/// the store has said that it holds them, and not before. In a run, one
/// that was refused ends the run there, as failed; empty only where no
/// run is on.
pub fn pack(
    call: []const u8,
    bytes: []const u8,
    content_type: []const u8,
    public: bool,
) []const u8 {
    if (!files_run(call)) return "";
    defer read_settle();

    const size: u64 = bytes.len;
    const asked = statement.question(call, .{ size, content_type, public });
    var rows = ask(call, .pack, "", asked) orelse return "";
    const to = rows.one(Sent, call);
    rows.end(call);
    if (memory.refused() != null) return "";
    const sent = to orelse return row_missing(call);
    _ = tried(call, .{
        .method = .put,
        .address = sent.address,
        .content_type = sent.type,
        .body = bytes,
    }) orelse return "";
    return sent.name;
}

/// The file of `name`, whole, in the run's memory. In a run, one that
/// was refused ends the run there, as failed.
pub fn unpack(call: []const u8, name: []const u8) []const u8 {
    if (!files_run(call)) return "";
    defer read_settle();

    var rows = ask(call, .unpack, "", statement.question(call, .{name})) orelse return "";
    const at = rows.one(Kept, call);
    rows.end(call);
    if (memory.refused() != null) return "";
    const kept = at orelse return row_missing(call);
    return tried(call, .{ .method = .get, .address = kept.address, .size = kept.size }) orelse "";
}

/// The server answered a file's question with no row: not an answer of
/// its protocol.
fn row_missing(call: []const u8) []const u8 {
    memory.refuse(.call_unreadable, "{s}: the server's answer has no row: where the file " ++
        "is was not said", .{call});
    return "";
}

fn files_run(call: []const u8) bool {
    if (run != null) {
        // What was refused before, and is not a read's, stands.
        if (memory.refused() != null) read_settle();
        return true;
    }
    if (memory.refused() != null) return false;
    memory.refuse(.threw, "{s}: only a worker packs and unpacks a file, and this call is not " ++
        "inside one. A handle asks a worker to, t.worker.<name>(id, data), and a page packs " ++
        "its own", .{call});
    return false;
}

/// Until the store has done it, or cannot, or the tries are used up: what
/// it sent, of `size` bytes for a file that is fetched. The address is in
/// no message: for some minutes it opens the file to who has it.
fn tried(call: []const u8, request: store.Request) ?[]const u8 {
    const size = request.size;
    const running = &run.?;
    if (running.stopped) return null;
    const fetch = running.asker.fetch orelse {
        memory.refuse(.threw, "{s}: this process has no way to the store", .{call});
        return null;
    };
    var why_buffer: [96]u8 = undefined;
    var why: []const u8 = "";
    var sending = request;
    for (0..again_ms.len + 1) |index| {
        sending.after_ms = if (index == 0) 0 else again_ms[index - 1];
        switch (fetch(running.asker.context, &sending)) {
            .stopped => {
                running.stopped = true;
                return null;
            },
            // No further try would have more: what the run holds is held
            // until it ends.
            .memory_full => {
                memory.refuse_full();
                return null;
            },
            .unanswered => |word| why = std.fmt.bufPrint(
                &why_buffer,
                "the store did not answer ({s})",
                .{word[0..@min(word.len, 48)]},
            ) catch unreachable,
            .answered => |answer| {
                const status = answer.status;
                const put = request.method == .put;
                // 412: it is there already, from a try whose answer was
                // lost. Its name is this call's alone, so the bytes are.
                if (put and (status == 200 or status == 412)) return "";
                if (!put and status == 200 and answer.body.len == size) return answer.body;
                if (!put and status == 200) {
                    why = std.fmt.bufPrint(&why_buffer, "the store sent {d} of its {d} bytes", .{
                        answer.body.len, size,
                    }) catch unreachable;
                } else if (!put and status == 404) {
                    memory.refuse(.threw, "{s}: the store has no such file. One that no " ++
                        "action saved within an hour of its upload is deleted", .{call});
                    return null;
                } else if (status >= 500 or status == 408 or status == 409 or status == 429) {
                    // 409 is a bucket's for two uploads of one file at once.
                    why = std.fmt.bufPrint(&why_buffer, "the store answered {d}", .{status}) catch
                        unreachable;
                } else {
                    memory.refuse(.threw, "{s}: the store answered {d}", .{ call, status });
                    return null;
                }
            },
        }
    }
    memory.refuse(.threw, "{s}: {s}, asked {d} times", .{ call, why, again_ms.len + 1 });
    return null;
}

/// Keep the action the run names, for its RESULT.
fn action_name(comptime operation: project.Operation, id: u128, data: anytype) void {
    const name = @tagName(operation);
    if (memory.refused() != null) return;
    const running = if (run) |*running| running else {
        return memory.refuse(.threw, "action.{s}: only a worker can name an action. This " ++
            "call is not inside a [worker]'s run (a handle, a prefetch, a route and a render " ++
            "cannot)", .{name});
    };
    if (running.stopped) return;
    if (running.action) |already| {
        return memory.refuse(.threw, "action.{s}: a run names one action, and .{s} has " ++
            "named .{s}", .{ name, @tagName(running.worker), @tagName(already.operation) });
    }
    const allowed = project.worker_operations[@intFromEnum(running.worker)];
    if (std.mem.indexOfScalar(project.Operation, allowed, operation) == null) {
        return memory.refuse(.threw, "action.{s}: .{s}'s body does not name .{s}: a worker " ++
            "may name only the actions written in its own body, t.action.{s}(id, data)", .{
            name, @tagName(running.worker), name, name,
        });
    }
    if (id == 0) {
        return memory.refuse(.threw, "action.{s}: the first argument is the id of what the " ++
            "action is about, and this is none", .{name});
    }
    const buffer = memory.allocator().alloc(u8, wire.worker_result_max) catch
        return memory.refuse_full();
    var writer: json.Writer = .{
        .audience = .data,
        .buffer = buffer,
        .what = "action." ++ name ++ ": the data (worker_result_max)",
    };
    writer.value(data, "data", 0) catch return;
    assert(writer.used >= "{}".len);
    running.action = .{ .operation = operation, .id = id, .data = buffer[0..writer.used] };
}

/// What a worker's CALL gives its run.
pub const Args = struct { id: u128, data: []const u8 };

/// A worker's args, `[id: 16 LE][data: JSON]`, as the handle dispatched
/// them. Null for bytes that are not both.
pub fn args_read(args: []const u8) ?Args {
    if (args.len < id_size + "{}".len) return null;
    return .{
        .id = std.mem.readInt(u128, args[0..id_size], .little),
        .data = args[id_size..],
    };
}

/// The action a run named, as its RESULT says it.
pub const Ended = struct { operation: u16, id: u128, data: []const u8 };

/// The RESULT of a run that did not fail: `[operation: u16 BE]`, then the
/// action's `[id: 16 LE][data: JSON]`.
pub fn result_write(frame: *Frame, request_id: u64, action: Ended) void {
    encode.result_begin(frame, request_id, .success);
    assert(action.operation != 0);
    assert(action.id != 0);
    frame.int(u16, action.operation);
    frame.id(action.id);
    frame.raw(action.data);
}

/// `actions` is the table the build writes (`actions.generated.zig`).
pub fn RunnerType(comptime table: type) type {
    @setEvalBranchQuota(branches.project_max);
    const names = std.meta.declarations(table);
    return struct {
        /// Whether the project has a worker: a process of workers of one
        /// that has none was started by a server of another build.
        pub const workers_count = count: {
            @setEvalBranchQuota(branches.project_max);
            var count: usize = 0;
            for (names) |name| count += @intFromBool(@hasDecl(@field(table, name.name), "worker"));
            break :count count;
        };

        /// Run the worker a CALL names, and write its RESULT into `out`.
        /// A run that a read of its failed in, or that the server
        /// stopped, does not come back: `asker.end` is given its end.
        /// What the run used of the adapter's memory is zeros again, and
        /// what it took of the machine is given back.
        pub fn run_call(
            call_name: []const u8,
            request_id: u64,
            args: []const u8,
            asker: Asker,
            out: *[wire.frame_max]u8,
        ) []const u8 {
            assert(run == null);
            memory.run_begin();
            defer memory.run_end();
            defer run = null;

            function_run(call_name, request_id, args, asker, out);
            if (run) |*ended| {
                // A read that saw the stop ended the run there.
                assert(!ended.stopped);
                // Every run ends by naming an action, on every path: one
                // that returned without has failed.
                if (ended.action == null) memory.refuse(.threw, wire.worker_named_none_text, .{});
                if (memory.refused() == null) {
                    var frame: Frame = .{ .buffer = out };
                    const action = ended.action.?;
                    result_write(&frame, request_id, .{
                        .operation = @intFromEnum(action.operation),
                        .id = action.id,
                        .data = action.data,
                    });
                    assert(memory.refused() == null);
                    return out[0..frame.used];
                }
            }
            return failure_write(out, request_id);
        }

        /// `[id: 16 LE][data: JSON]`, as the handle dispatched them.
        fn function_run(
            call_name: []const u8,
            request_id: u64,
            args: []const u8,
            asker: Asker,
            out: *[wire.frame_max]u8,
        ) void {
            @setEvalBranchQuota(branches.project_max);
            inline for (names) |name| {
                const Phases = @field(table, name.name);
                if (@hasDecl(Phases, "worker") and std.mem.eql(u8, call_name, name.name)) {
                    const Worker = action_check.WorkerType(name.name, Phases);
                    const given = args_read(args) orelse {
                        return memory.refuse(.call_unreadable, "the CALL's args of {d} bytes " ++
                            "are not an id and data", .{args.len});
                    };
                    const id = given.id;
                    if (id == 0) {
                        return memory.refuse(.call_unreadable, "the CALL's id is none", .{});
                    }
                    const data = json.read(Worker.Data, given.data, "the worker's data") catch
                        return;
                    run = .{
                        .worker = Worker.operation,
                        .request_id = request_id,
                        .asker = asker,
                        .out = out,
                    };
                    var db: ReadDb = .{};
                    Worker.run(.{ .id = id, .data = data }, &db) catch |err| {
                        memory.refuse(.threw, "the worker returned error.{s}", .{@errorName(err)});
                    };
                    return;
                }
            }
            memory.refuse(.call_unreadable, "the server ran the worker `{s}`, which is not one " ++
                "of this process's: its actions are not the ones the server was built with", .{
                wire.text_cut(call_name, wire.worker_name_max),
            });
        }
    };
}
