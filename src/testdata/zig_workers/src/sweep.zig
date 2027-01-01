//! A cron: the jobs a worker has counted are marked, every second.

const t = @import("kissly");

pub const Status = enum { ok };

const CountedRow = struct { id: u128 };
pub const Prefetch = struct { counted: []const CountedRow };
pub const Data = struct {};

pub const Request = t.RequestContext(Data);
pub const Context = t.HandlerContext(Prefetch, Data, Status);

/// The most jobs one run marks.
const counted_max = 8;

// [cron] .sweep_jobs
// every 1s

// [prefetch] .sweep_jobs
pub fn prefetch(_: Request, storage: *t.Storage) t.Queries(Prefetch) {
    return .{ .counted = storage.query_all(
        CountedRow,
        counted_max,
        "SELECT id FROM jobs WHERE state = 'counted' AND swept = 0 ORDER BY id LIMIT 8",
        .{},
    ) };
}

// [handle] .sweep_jobs
pub fn handle(ctx: Context, db: *t.Db) t.HandleResult {
    // Nobody asks for a cron's run.
    if (ctx.visitor != null) return .{ .status = .ok };
    for (ctx.prefetched.counted) |job| {
        db.execute("UPDATE jobs SET swept = 1 WHERE id = ?1", .{job.id}, .{ .rows = 1 });
    }
    return .{ .status = .ok };
}
