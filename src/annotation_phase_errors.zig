//! A phase passes no error up: every phase says what happens next
//! (`docs/internal/decision-phase-returns.md`). What the build holds a
//! sidecar's route, prefetch, handle and render to:
//!
//! - A `throw` written in the phase is refused (`phase_error_escapes`).
//! - A `catch` that says nothing is refused (`phase_catch_silent`):
//!   one whose block is empty, or holds only a `return` of nothing
//!   (`return;`, `return undefined;`). Any other settles the error: a
//!   route's `catch { return null; }` is one.
//!
//! How far this sees, and no further: the phase's own statements, as
//! `annotation_handle_checks.zig`'s walk reads them. A function written
//! inside the phase, or anywhere else, is a function the phase calls: it
//! may throw as its language likes, and the phase settles it. So is every
//! function of the language (`JSON.parse`). What a called function throws
//! and the phase does not catch is not seen here: it fails the request at
//! run time, with a record (`failure.ts`, class `threw`). `assert` stays,
//! for what can only be a bug. A worker is no phase: it throws to fail.
//!
//! TypeScript only. Zig's phases return no error, so `try` does not
//! compile there.

const std = @import("std");
const assert = std.debug.assert;
const scanner = @import("annotation_scanner.zig");
const handle_checks = @import("annotation_handle_checks.zig");
const diagnostic = @import("build_diagnostic.zig");

const Annotation = scanner.Annotation;
const CodeRecord = scanner.CodeRecord;
const Diagnostics = diagnostic.List;
const Phase = scanner.Phase;

/// Each `throw` and each catch that says nothing in the phases of
/// `file`, refused at it, under its phase's annotation.
pub fn check(
    allocator: std.mem.Allocator,
    diagnostics: *Diagnostics,
    file_index: u16,
    file: CodeRecord,
    annotations: []const Annotation,
) !void {
    const adapter = scanner.find_adapter(file.path) orelse return;
    if (adapter.runtime != .sidecar) return;

    for (annotations) |ann| {
        const function = switch (ann.binding) {
            .function => |function| function,
            .none, .skipped, .refused => continue,
        };
        if (!std.mem.eql(u8, ann.file, file.path)) continue;
        const settled = settled_by(ann.phase) orelse continue;
        assert(ann.file_index == file_index);

        var code = try handle_checks.handle_read(
            allocator,
            file.code,
            function,
            adapter.comment_prefix,
        );
        defer code.deinit();

        for (code.throws.items) |thrown| {
            diagnostics.add(diagnostic.make(.phase_error_escapes, file_index, thrown, .{
                .annotation = ann.span,
                .name = settled,
            }));
        }
        for (code.catches_silent.items) |caught| {
            diagnostics.add(diagnostic.make(.phase_catch_silent, file_index, caught, .{
                .annotation = ann.span,
                .name = settled,
            }));
        }
    }
}

/// How a phase says what happens next where it would have thrown: the
/// line to write. Null for what is no phase.
fn settled_by(phase: Phase) ?[]const u8 {
    return switch (phase) {
        .translate => "turn the request away, `return null;`",
        .prefetch => "return what to read all the same, and let the handle refuse with " ++
            "a status",
        .execute => "refuse with a status, `return \"not_found\";`",
        .render => "write what the person sees, `page.html(\"<p>It could not be " ++
            "shown.</p>\", {}); return;`",
        .worker, .cron => null,
    };
}
