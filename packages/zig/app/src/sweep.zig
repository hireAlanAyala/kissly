//! A cron: jobs whose count never came are started again, a few at each
//! run. Nobody asks for a cron's run, so it has no visitor.

const t = @import("kissly");

pub const Status = enum { ok };

const StuckRow = struct { id: u128 };
pub const Prefetch = struct { stuck: []const StuckRow };
pub const Data = struct {};

pub const Request = t.RequestContext(Data);
pub const Context = t.HandlerContext(Prefetch, Data, Status);

/// The most jobs one run starts again: as many as a handle dispatches.
const stuck_max = 4;
/// How long a job may be counted before it is started again.
const stuck_after_ms = 60 * 60 * 1000;

// [cron] .sweep_jobs
// every 5m

// [prefetch] .sweep_jobs
pub fn prefetch(ctx: Request, storage: *t.Storage) t.Queries(Prefetch) {
    return .{ .stuck = storage.query_all(
        StuckRow,
        stuck_max,
        "SELECT id FROM jobs WHERE state = 'counting' AND started_at < ?1 ORDER BY id LIMIT ?2",
        .{ ctx.now - stuck_after_ms, stuck_max },
    ) };
}

// [handle] .sweep_jobs
pub fn handle(ctx: Context, db: *t.Db) t.HandleResult {
    for (ctx.prefetched.stuck) |job| {
        db.execute(
            "UPDATE jobs SET started_at = ?2, started_by = ?3 WHERE id = ?1",
            .{ job.id, ctx.now, ctx.visitor },
            .{ .rows = 1 },
        );
        t.worker.count_words(job.id, .{ .text = "" });
    }
    return .{ .status = .ok };
}
