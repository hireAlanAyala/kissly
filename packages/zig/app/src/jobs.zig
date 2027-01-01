//! Work given to a worker: a request starts it, the worker counts, and
//! the action it names keeps the count. The action of a run that failed
//! starts the work once more.

const std = @import("std");
const t = @import("kissly");

pub const Status = enum { ok, job_missing };

const JobRow = struct { text: []const u8, tries: u32 };
const OtherRow = struct { id: u128 };

pub const Prefetch = struct { job: ?JobRow };

/// The most other jobs a run looks at.
const others_max = 3;
/// The most times a job is started again after a run that failed.
const tries_max = 2;

const job_sql = "SELECT text, tries FROM jobs WHERE id = ?1";

pub const Data = struct {};
pub const Request = t.RequestContext(Data);
pub const Context = t.HandlerContext(Prefetch, Data, Status);

/// What the worker is given.
pub const Work = struct { text: []const u8 };

// [route] .start_job
// match POST /jobs/:id/start
pub fn route(params: t.RouteParams, _: []const u8) ?t.Message {
    return t.Message.init(.start_job, params.get("id"), Data{});
}

// [prefetch] .start_job
pub fn prefetch(ctx: Request, storage: *t.Storage) t.Queries(Prefetch) {
    return .{ .job = storage.query(JobRow, job_sql, .{ctx.id}) };
}

// [handle] .start_job
pub fn handle(ctx: Context, db: *t.Db) t.HandleResult {
    const job = ctx.prefetched.job orelse return .{ .status = .job_missing };
    db.execute("UPDATE jobs SET state = 'counting' WHERE id = ?1", .{ctx.id}, .{ .rows = 1 });
    t.worker.count_words(ctx.id, .{ .text = job.text });
    return .{ .status = .ok };
}

// [render] .start_job
pub fn render(ctx: Context, page: *t.Page) void {
    switch (ctx.status) {
        .ok => page.sig(.{ .message = "Counting." }),
        .job_missing => page.sig(.{ .message = "There is no such job." }),
    }
}

// [worker] .count_words
// timeout 30s
// failed .job_failed
pub fn count_words(ctx: t.WorkerContext(Work), db: *t.ReadDb) !void {
    const job = db.query(JobRow, "SELECT text, tries FROM jobs WHERE id = ?1", .{ctx.id}) orelse {
        // What a worker does when there is no such row reaches outside:
        // here a file, where the work names a place for one. It is not
        // done after a read that failed, which is not "no row".
        if (std.mem.startsWith(u8, ctx.data.text, "/")) {
            if (std.fs.createFileAbsolute(ctx.data.text, .{})) |file| file.close() else |_| {}
        }
        return error.JobMissing;
    };
    if (job.tries > tries_max) return error.TriedTooOften;
    // No words is an answer, and named as any other.
    if (ctx.data.text.len == 0) {
        return t.action.job_counted(ctx.id, .{ .words = 0, .beside = 0 });
    }

    const others = db.query_all(
        OtherRow,
        others_max,
        "SELECT id FROM jobs WHERE state = 'counting' AND id <> ?1 LIMIT ?2",
        .{ ctx.id, others_max },
    );
    var words: u32 = 0;
    var each = std.mem.tokenizeScalar(u8, ctx.data.text, ' ');
    while (each.next() != null) words += 1;
    // A run that returns and has named none has failed.
    if (words == 5) return;
    t.action.job_counted(ctx.id, .{ .words = words, .beside = @as(u32, @intCast(others.len)) });
    // A run names one action: the second is its failure.
    if (words == 7) t.action.job_counted(ctx.id, .{ .words = 0, .beside = 0 });
}

pub const Counted = struct { words: u32, beside: u32 };
pub const CountedRequest = t.RequestContext(Counted);
pub const CountedContext = t.HandlerContext(Prefetch, Counted, Status);

// [prefetch] .job_counted
pub fn counted_prefetch(ctx: CountedRequest, storage: *t.Storage) t.Queries(Prefetch) {
    return .{ .job = storage.query(JobRow, job_sql, .{ctx.id}) };
}

// [handle] .job_counted
pub fn counted_handle(ctx: CountedContext, db: *t.Db) t.HandleResult {
    if (ctx.prefetched.job == null) return .{ .status = .job_missing };
    db.execute(
        "UPDATE jobs SET state = 'counted', words = ?2, beside = ?3, asked_by = ?4 WHERE id = ?1",
        .{ ctx.id, ctx.data.words, ctx.data.beside, ctx.visitor },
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
    const job = ctx.prefetched.job orelse return .{ .status = .job_missing };
    if (job.tries >= tries_max) {
        db.execute(
            "UPDATE jobs SET state = 'failed', reason = ?2 WHERE id = ?1",
            .{ ctx.id, ctx.data.reason },
            .{ .rows = 1 },
        );
        return .{ .status = .ok };
    }
    db.execute("UPDATE jobs SET tries = tries + 1 WHERE id = ?1", .{ctx.id}, .{ .rows = 1 });
    t.worker.count_words(ctx.id, ctx.data.data);
    // A run the server gave up on is started twice: one more than an
    // action in a run's place may.
    if (std.mem.eql(u8, ctx.data.ended, "no_answer")) t.worker.count_words(ctx.id, ctx.data.data);
    return .{ .status = .ok };
}
