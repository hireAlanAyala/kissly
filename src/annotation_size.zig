//! A project held to the limits of its size (`framework/protocol.zig`,
//! "A project's size"), at the developer's own line, before any Zig is
//! compiled. What the server is compiled with checks the same limits
//! again (`framework/project.zig`), in words of the compiler's; a build
//! never gets there with a project this refused.
//!
//! Elsewhere, beside what they count: the crons (`cron_check`), the
//! project's statuses (`statuses_collect`), a prefetch's queries
//! (`prefetch_declared`), the actions, which are counted in the
//! operations file (`registry_assign`), the project's own files
//! (`annotation_files.zig`) and its migrations
//! (`annotation_migrations.zig`). The words: `build_diagnostic_size.zig`.

const std = @import("std");
const assert = std.debug.assert;
const scanner = @import("annotation_scanner.zig");
const body_checks = @import("annotation_body_checks.zig");
const diagnostic = @import("build_diagnostic.zig");
const parse = @import("framework/parse.zig");
const protocol = @import("framework/protocol.zig");

const Annotation = scanner.Annotation;
const Diagnostics = diagnostic.List;
const Kind = diagnostic.Kind;
const Span = diagnostic.Span;
const StatusSet = scanner.StatusSet;
const WorkerTarget = scanner.WorkerTarget;

/// The project's workers: how many, how long each one's name is, and how
/// many actions each names. The first past a limit is refused; those
/// after it are the same mistake.
pub fn workers_check(
    diagnostics: *Diagnostics,
    annotations: []const Annotation,
    targets: []const WorkerTarget,
) void {
    var workers_count: u32 = 0;
    for (annotations) |worker| {
        if (worker.phase != .worker) continue;
        workers_count += 1;
        if (workers_count == protocol.workers_max + 1) {
            diagnostics.add(scanner.annotation_diagnostic(.workers_too_many, worker, ""));
        }
        if (worker.operation.len > protocol.worker_name_max) {
            diagnostics.add(scanner.annotation_diagnostic(.worker_name_too_long, worker, ""));
        }
        // `targets` holds each action once per worker. The failure
        // action is the framework's to name, and is not counted.
        var named_count: u32 = 0;
        for (targets) |target| {
            if (target.failure) continue;
            if (!std.mem.eql(u8, target.worker, worker.operation)) continue;
            named_count += 1;
            if (named_count != protocol.worker_operations_max + 1) continue;
            diagnostics.add(diagnostic.make(
                .worker_actions_too_many,
                worker.file_index,
                target.site,
                .{ .annotation = worker.span, .name = target.operation },
            ));
        }
    }
}

/// What `handle` returns, against the statuses one action may have. The
/// one refused is the first past the limit as the code is read. False
/// when one was: what the set holds is then not all of them.
pub fn statuses_check(
    diagnostics: *Diagnostics,
    handle: Annotation,
    content: []const u8,
    statuses: *const StatusSet,
) bool {
    assert(handle.phase == .execute);
    const name = statuses.past_limit() orelse return true;
    diagnostics.add(diagnostic.make(
        .action_statuses_too_many,
        handle.file_index,
        Span.of(content, name),
        .{ .annotation = handle.span },
    ));
    return false;
}

/// The names a prefetch gives its queries: each at most the length its
/// answer can say, and none given twice (`project.prefetch_keys_check`
/// checks both again, when the server is compiled).
pub fn prefetch_names_check(
    diagnostics: *Diagnostics,
    prefetch: Annotation,
    content: []const u8,
    keys: []const body_checks.PrefetchKey,
) void {
    assert(prefetch.phase == .prefetch);
    assert(keys.len <= protocol.queries_max);
    for (keys, 0..) |key, index| {
        const taken = for (keys[0..index]) |before| {
            if (std.mem.eql(u8, before.key, key.key)) break true;
        } else false;
        const kind: Kind = if (key.key.len > protocol.prefetch_key_max)
            .prefetch_name_too_long
        else if (taken)
            .prefetch_name_twice
        else
            continue;
        diagnostics.add(diagnostic.make(
            kind,
            prefetch.file_index,
            Span.of(content, key.key),
            .{ .annotation = prefetch.span },
        ));
    }
}

/// A route's path against what the server's compiler takes apart and a
/// request's parameters are held in. Null when it is within both.
pub fn route_pattern_kind(pattern: []const u8) ?Kind {
    assert(pattern.len > 0);
    if (pattern.len > protocol.route_pattern_max) return .route_pattern_too_long;
    if (route_parameters_count(pattern) > parse.max_route_params) {
        return .route_parameters_too_many;
    }
    return null;
}

/// How many parts of a path are parameters (`:id`).
pub fn route_parameters_count(pattern: []const u8) u32 {
    assert(pattern[0] == '/');
    var count: u32 = 0;
    var parts = std.mem.splitScalar(u8, pattern, '/');
    while (parts.next()) |part| {
        if (std.mem.startsWith(u8, part, ":")) count += 1;
    }
    return count;
}
