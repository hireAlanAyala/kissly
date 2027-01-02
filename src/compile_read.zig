//! The facts of one Zig file, from that file's text and nothing else, and
//! the plans of a project from its files' facts. The scan (`scan`,
//! `annotation_scanner.zig`) reads every file of a project and then checks
//! them together; this reads one as the scan does, so that a build can
//! keep a file's facts and read it again only when it changed. A test
//! (`compile_read_test.zig`) holds the two equal, file by file.
//!
//! Nothing here reads the disk, a clock or the environment, and nothing is
//! kept between two calls. No C is reached from it either: not SQLite, which
//! the scan runs migrations with, nor tree-sitter, which reads TypeScript.

const std = @import("std");
const assert = std.debug.assert;

const annotation_placement = @import("annotation_placement.zig");
const annotation_size = @import("annotation_size.zig");
const annotation_zig_plan = @import("annotation_zig_plan.zig");
const body_checks = @import("annotation_body_checks.zig");
const compile_facts_scan = @import("compile_facts_scan.zig");
const diagnostic = @import("build_diagnostic.zig");
const facts = @import("compile").facts;
const mistakes = @import("annotation_mistakes.zig");
const scanner = @import("annotation_scanner.zig");
const zig_phases = @import("annotation_zig_phases.zig");

const Annotation = scanner.Annotation;

/// What one file gave: its own facts, or what is refused in it.
pub const Reading = struct {
    /// Null exactly when something is refused: what the facts would have
    /// said of it is not known.
    file: ?facts.File,
    /// Of this file alone. Its index in them is 0.
    refused: diagnostic.List,
};

/// Read the file `path`, whose text is `text`. `arena` holds what is
/// returned, which points into `text` too.
///
/// Refused is only what these readers refuse: no rule of the scan that is
/// beside them is asked, and none that needs another file.
pub fn file_read(
    arena: std.mem.Allocator,
    zig: @FieldType(facts.Options, "zig"),
    path: []const u8,
    text: []const u8,
) error{ OutOfMemory, LanguageUnread }!Reading {
    if (!std.mem.endsWith(u8, path, ".zig")) return error.LanguageUnread;
    assert(text.len <= diagnostic.file_size_max);

    var refused: diagnostic.List = .{};
    if (mistakes.utf8_ends(text)) |at| {
        refused.add(diagnostic.make(.file_not_utf8, 0, at, .{ .annotation = null }));
        return .{ .file = null, .refused = refused };
    }
    const code: scanner.CodeRecord = .{ .path = path, .code = text };
    var list = std.ArrayList(Annotation).init(arena);
    _ = try scanner.file_scan(arena, &refused, 0, text, path, &list);
    const annotations = list.items;
    if (zig == .process) {
        for (annotations) |*ann| {
            try annotation_placement.process_place(arena, &refused, ann, text);
        }
        try zig_phases.uses_check(arena, &refused, 0, code, annotations, .file);
    }
    const statuses = try statuses_read(arena, &refused, annotations, text);
    if (refused.errors_total > 0) return .{ .file = null, .refused = refused };

    // Both halves of the plan, of this file alone: what the second says is
    // the project's, and is left out below.
    try annotation_zig_plan.plans_set(arena, annotations, &.{code});
    const scan = try compile_facts_scan.scan_make(arena, &.{
        .annotations = annotations,
        .codes = &.{code},
        .files = &.{.{ .path = path, .content = text }},
        .targets = try body_checks.worker_targets(arena, annotations, &.{code}),
        .statuses = statuses,
        .registry = &.{},
        // No fact of a file is of another option.
        .options = .{ .body_max = null, .zig = zig, .development = false },
    });
    const project = try compile_facts_scan.project_of_scan(arena, &scan);
    assert(project.files.len == 1);
    var file = project.files[0];
    assert(file.bytes == text.len);
    assert(std.mem.eql(u8, file.path, path));
    file.facts = facts.facts_own(file.facts);
    // A file has facts exactly when nothing in it is refused.
    assert(refused.errors_total == 0);
    return .{ .file = file, .refused = refused };
}

/// The statuses of each `[handle]`, as `scan` reads a Zig one's.
fn statuses_read(
    arena: std.mem.Allocator,
    refused: *diagnostic.List,
    annotations: []const Annotation,
    text: []const u8,
) error{OutOfMemory}![]const scanner.OperationStatuses {
    var statuses = std.ArrayList(scanner.OperationStatuses).init(arena);
    for (annotations) |*ann| {
        if (ann.phase != .execute) continue;
        const names: []const []const u8 = switch (ann.binding) {
            .function => names: {
                const read = try annotation_placement.statuses_read(arena, text, ann);
                if (!annotation_size.statuses_check(refused, ann.*, text, &read)) continue;
                break :names try read.owned(arena);
            },
            // With no function there is nothing to refuse.
            .skipped => try arena.dupe([]const u8, &.{"ok"}),
            .refused => continue,
            .none => unreachable, // Only a [cron] binds none.
        };
        assert(names.len > 0);
        try statuses.append(.{ .operation = ann.operation, .statuses = names });
    }
    return statuses.items;
}

/// `project`, whose files have their own facts alone, with the project's
/// after them: of each prefetch, whether the server runs its queries, and
/// where it takes each parameter from. Each file's own facts are as they
/// were. The project is one that no rule refuses.
pub fn plans_of(
    arena: std.mem.Allocator,
    project: *const facts.Project,
) error{ OutOfMemory, LanguageUnread }!facts.Project {
    const paths = try arena.alloc([]const u8, project.files.len);
    for (project.files, paths) |*file, *path| {
        // Another language's file does not say yet what it asks.
        if (file.language != .zig) return error.LanguageUnread;
        assert(facts.facts_own(file.facts).len == file.facts.len);
        path.* = file.path;
    }
    var scan = try compile_facts_scan.scan_of_project(arena, project, paths);
    const annotations = try arena.dupe(Annotation, scan.annotations);
    try annotation_zig_plan.plans_join(arena, annotations);
    scan.annotations = annotations;
    const planned = try compile_facts_scan.project_of_scan(arena, &scan);
    assert(planned.files.len == project.files.len);
    for (planned.files, project.files) |*file, *given| {
        var own = file.*;
        own.facts = facts.facts_own(file.facts);
        // Nothing of a file's own follows from the project's.
        assert(own.hash() == given.hash());
    }
    return planned;
}
