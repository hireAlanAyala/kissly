//! A job: text whose words a worker counts. The request keeps the text
//! and starts the worker, the worker reads it and counts, and the action
//! it names keeps the count. A run that fails ends in another action,
//! which keeps why.

const std = @import("std");
const t = @import("kissly");

pub const Status = enum { ok, text_missing, job_missing };

const JobRow = struct { text: []const u8, state: []const u8 };
pub const Prefetch = struct { job: ?JobRow };

const job_sql = "SELECT text, state FROM jobs WHERE id = ?1";

/// Room to read a request's body in.
const body_memory = 4096;

pub const Data = struct { text: []const u8 };
pub const Request = t.RequestContext(Data);
pub const Context = t.HandlerContext(Prefetch, Data, Status);

/// What the worker is given.
pub const Work = struct { text: []const u8 };

// [route] .create_job
// match POST /jobs/:id
pub fn route(params: t.RouteParams, body: []const u8) ?t.Message {
    var buffer: [body_memory]u8 = undefined;
    var memory = std.heap.FixedBufferAllocator.init(&buffer);
    const read = std.json.parseFromSliceLeaky(Data, memory.allocator(), body, .{
        .ignore_unknown_fields = true,
    }) catch return null;
    return t.Message.init(.create_job, params.get("id"), read);
}

// [prefetch] .create_job
pub fn prefetch(ctx: Request, storage: *t.Storage) t.Queries(Prefetch) {
    return .{ .job = storage.query(JobRow, job_sql, .{ctx.id}) };
}

// [handle] .create_job
pub fn handle(ctx: Context, db: *t.Db) t.HandleResult {
    if (ctx.data.text.len == 0) return .{ .status = .text_missing };
    // The same request again: the job is there, and its worker started.
    if (ctx.prefetched.job != null) return .{ .status = .ok };
    db.execute(
        "INSERT INTO jobs (id, text, state) VALUES (?1, ?2, 'counting')",
        .{ ctx.id, ctx.data.text },
        .{},
    );
    // A text that names a file is for the worker whose read fails.
    if (std.mem.startsWith(u8, ctx.data.text, "/")) {
        t.worker.sum_nothing(ctx.id, .{ .text = ctx.data.text });
    } else {
        t.worker.count_words(ctx.id, .{ .text = ctx.data.text });
    }
    return .{ .status = .ok };
}

// [render] .create_job
pub fn render(ctx: Context, page: *t.Page) void {
    switch (ctx.status) {
        .ok => page.html("<p id=\"said\">Counting.</p>", .{}),
        .text_missing => page.html("<p id=\"said\">A job needs text.</p>", .{}),
        .job_missing => page.html("<p id=\"said\">There is no such job.</p>", .{}),
    }
}

// [worker] .count_words
// timeout 10s
// failed .job_failed
pub fn count_words(ctx: t.WorkerContext(Work), db: *t.ReadDb) !void {
    const job = db.query(JobRow, "SELECT text, state FROM jobs WHERE id = ?1", .{ctx.id}) orelse
        return error.JobMissing;
    if (!std.mem.eql(u8, job.text, ctx.data.text)) return error.TextChanged;
    if (std.mem.eql(u8, job.text, "refuse this")) return error.TextRefused;

    var words: u32 = 0;
    var each = std.mem.tokenizeScalar(u8, job.text, ' ');
    while (each.next() != null) words += 1;
    t.action.job_counted(ctx.id, .{ .words = words });
}

// [worker] .sum_nothing
// timeout 2s
// failed .job_failed
pub fn sum_nothing(ctx: t.WorkerContext(Work), db: *t.ReadDb) !void {
    // A run that returns and names no action has failed.
    if (std.mem.eql(u8, ctx.data.text, "/say nothing")) return;
    // Its read gives no row that is there: the database cannot answer
    // it, or the run's time is up before it is asked. What this worker
    // does for "no row" is to leave a file, and it never does: a read
    // that failed ends the run.
    if (std.mem.endsWith(u8, ctx.data.text, "late")) std.time.sleep(2500 * std.time.ns_per_ms);
    const Sum = struct { n: i64 };
    _ = db.query(Sum, "SELECT abs(-9223372036854775807 - 1) AS n", .{}) orelse {
        if (std.fs.createFileAbsolute(ctx.data.text, .{})) |file| file.close() else |_| {}
        return error.NothingSummed;
    };
    t.action.job_counted(ctx.id, .{ .words = 0 });
}

pub const Counted = struct { words: u32 };
pub const CountedRequest = t.RequestContext(Counted);
pub const CountedContext = t.HandlerContext(Prefetch, Counted, Status);

// [prefetch] .job_counted
pub fn counted_prefetch(ctx: CountedRequest, storage: *t.Storage) t.Queries(Prefetch) {
    return .{ .job = storage.query(JobRow, job_sql, .{ctx.id}) };
}

// [handle] .job_counted
pub fn counted_handle(ctx: CountedContext, db: *t.Db) t.HandleResult {
    if (ctx.prefetched.job == null) return .{ .status = .job_missing };
    // Nobody asked: a worker's run ended in this.
    if (ctx.visitor != null) return .{ .status = .job_missing };
    db.execute(
        "UPDATE jobs SET state = 'counted', words = ?2 WHERE id = ?1",
        .{ ctx.id, ctx.data.words },
        .{ .rows = 1 },
    );
    return .{ .status = .ok };
}

/// What the server says of a run that failed, and the data the run had.
pub const Failed = struct {
    worker: []const u8,
    ended: []const u8,
    reason: []const u8,
    data: Work,
};
pub const FailedRequest = t.RequestContext(Failed);
pub const FailedContext = t.HandlerContext(Prefetch, Failed, Status);

// [prefetch] .job_failed
pub fn failed_prefetch(ctx: FailedRequest, storage: *t.Storage) t.Queries(Prefetch) {
    return .{ .job = storage.query(JobRow, job_sql, .{ctx.id}) };
}

// [handle] .job_failed
pub fn failed_handle(ctx: FailedContext, db: *t.Db) t.HandleResult {
    if (ctx.prefetched.job == null) return .{ .status = .job_missing };
    db.execute(
        "UPDATE jobs SET state = 'failed', reason = ?2 WHERE id = ?1",
        .{ ctx.id, ctx.data.reason },
        .{ .rows = 1 },
    );
    return .{ .status = .ok };
}

// A job as it stands: what its worker has done with it.
const ShownRow = struct { state: []const u8, words: u32, reason: []const u8, swept: bool };
pub const Shown = struct { job: ?ShownRow };
pub const NoData = struct {};
pub const ShownStatus = enum { ok, job_missing };

pub const ShownRequest = t.RequestContext(NoData);
pub const ShownContext = t.HandlerContext(Shown, NoData, ShownStatus);

// [route] .get_job
// match GET /jobs/:id
pub fn shown_route(params: t.RouteParams, _: []const u8) ?t.Message {
    return t.Message.init(.get_job, params.get("id"), NoData{});
}

// [prefetch] .get_job
pub fn shown_prefetch(ctx: ShownRequest, storage: *t.Storage) t.Queries(Shown) {
    return .{ .job = storage.query(
        ShownRow,
        "SELECT state, words, reason, swept FROM jobs WHERE id = ?1",
        .{ctx.id},
    ) };
}

// [handle] .get_job
pub fn shown_handle(ctx: ShownContext, _: *t.Db) t.HandleResult {
    // Chosen by an expression, each branch a status written out: the build
    // reads both.
    return .{ .status = if (ctx.prefetched.job == null) .job_missing else .ok };
}

// [render] .get_job
pub fn shown_render(ctx: ShownContext, page: *t.Page) void {
    switch (ctx.status) {
        .ok => {
            const job = ctx.prefetched.job.?;
            // A reason is as long as a failure's text at most, and each
            // byte of it at most five when it is escaped.
            var reason: [5 * 1024]u8 = undefined;
            const shown = job.reason[0..@min(job.reason.len, 1024)];
            const reason_size = t.html.escaped(&reason, shown);
            var buffer: [6 * 1024]u8 = undefined;
            const markup = std.fmt.bufPrint(
                &buffer,
                "<p id=\"job\">{s} {d} swept={d} reason={s}</p>",
                .{ job.state, job.words, @intFromBool(job.swept), reason[0..reason_size] },
            ) catch "<p id=\"job\">too long</p>";
            page.html(markup, .{});
        },
        .job_missing => page.html("<p id=\"job\">none</p>", .{}),
    }
}
