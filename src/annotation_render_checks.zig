//! A `[render]` held to its `[handle]`'s statuses, both ways
//! (`docs/plans/syntax-audit.md`, piece 5): it covers every status the
//! handle returns (`render_status_missing`), and tests for none it does
//! not (`render_status_unreturned`), a typo or a branch left behind.
//!
//! What a sidecar's render tests is read as code, by the walk that reads
//! its handle (`annotation_handle_checks.zig`, `render_read`): a
//! `case "x":` of a `switch (ctx.status)`, or `ctx.status === "x"` with
//! its sides either way round, in the render itself. `ctx.status !== "x"`
//! covers nothing, as it does not say which statuses it is for, and
//! names `x`. Not read: a comment, a string, a `switch` on anything
//! else, a `default`, a status taken into a variable or a parameter
//! (`const { status } = ctx`), and a function, written inside the render
//! or not. `ctx` is whatever name the render gives its first parameter.
//!
//! A handle that returns one status needs no test of it: the render is
//! that status's.
//!
//! A Zig render's arms are read by its adapter's patterns, for the first
//! rule alone: its `switch` is on an enum, which the Zig compiler holds
//! it to, and arms of other enums' switches are among those read.
//!
//! In a file of its own because the scanner is near the 256 KiB a file
//! may have.

const std = @import("std");
const assert = std.debug.assert;
const scanner = @import("annotation_scanner.zig");
const body_checks = @import("annotation_body_checks.zig");
const handle_checks = @import("annotation_handle_checks.zig");
const annotation_queries = @import("annotation_queries.zig");
const diagnostic = @import("build_diagnostic.zig");
const Span = diagnostic.Span;

const Annotation = scanner.Annotation;
const Diagnostics = diagnostic.List;
const CodeRecord = scanner.CodeRecord;
const StatusSet = scanner.StatusSet;

/// An operation's `[handle]`, as read.
pub const Handle = struct {
    handle: Annotation,
    /// What it returns, and `ok`, whether it returns it or not.
    statuses: *const StatusSet,
    /// Every return of it was read: a status not among `statuses` is one
    /// it does not return. False when one was refused, and for a Zig
    /// handle, read by patterns.
    read_whole: bool,
};

/// The render of `read`'s operation, against its statuses. An operation
/// with none (a worker's, a cron's: `phases_check`) or whose render was
/// refused (`file_scan`) has nothing to check.
pub fn check(
    allocator: std.mem.Allocator,
    diagnostics: *Diagnostics,
    annotations: []const Annotation,
    files: []const CodeRecord,
    read: Handle,
) !void {
    const handle = read.handle;
    assert(handle.phase == .execute);
    assert(scanner.has_name(read.statuses, "ok"));
    const render = for (annotations) |ann| {
        if (ann.phase == .render and std.mem.eql(u8, ann.operation, handle.operation)) break ann;
    } else return;
    const function = switch (render.binding) {
        .function => |function| function,
        .refused => return,
        .none, .skipped => unreachable, // A render binds its function.
    };
    const adapter = scanner.find_adapter(render.file) orelse unreachable;
    const content = files[render.file_index].code;
    const returned = statuses_returned(read, files);
    // Never run: nothing to hold it to.
    if (returned.len == 0) return;

    // A Rust render's `match` is held to its enum by its compiler.
    if (std.mem.endsWith(u8, render.file, ".rs")) return;
    if (adapter.runtime == .native) {
        const body = function.body.text(content);
        for (0..returned.len) |index| {
            const status = returned.get(index);
            // Looked for in the body, not in a set of its names: arms of
            // other enums' switches are among those, however many.
            var names: scanner.StatusNameIterator = .{
                .body = body,
                .patterns = adapter.render_patterns,
            };
            const shown = while (names.next()) |name| {
                if (std.mem.eql(u8, name, status)) break true;
            } else returned.len == 1;
            if (shown) continue;
            var meant: Nearest = .init(status);
            names = .{ .body = body, .patterns = adapter.render_patterns };
            while (names.next()) |name| meant.offer(name);
            try missing_say(allocator, diagnostics, handle, render, files, status, meant.one());
        }
        return;
    }

    var code = try handle_checks.render_read(
        allocator,
        content,
        function,
        adapter.comment_prefix,
        context_name(function.header.text(content), adapter.comment_prefix),
    );
    defer code.deinit();

    const tests = code.status_tests.items;
    // Those a status was held to be a misspelling of: one mistake, said once.
    var misspelt: StatusSet = .{};
    for (0..returned.len) |index| {
        const status = returned.get(index);
        const covered = for (tests) |status_test| {
            if (!status_test.covers) continue;
            if (std.mem.eql(u8, status_test.name(content), status)) break true;
        } else returned.len == 1;
        if (covered) continue;
        var meant: Nearest = .init(status);
        for (tests) |status_test| {
            if (status_test.covers) meant.offer(status_test.name(content));
        }
        if (meant.one()) |name| misspelt.add(name);
        try missing_say(allocator, diagnostics, handle, render, files, status, meant.one());
    }
    if (!read.read_whole) return;
    for (tests) |status_test| {
        const name = status_test.name(content);
        if (scanner.has_name(&returned, name) or scanner.has_name(&misspelt, name)) continue;
        var words_buf: [diagnostic.name_size_max]u8 = undefined;
        diagnostics.add(diagnostic.make(
            .render_status_unreturned,
            render.file_index,
            status_test.literal,
            .{
                .annotation = render.span,
                .name = instead(&words_buf, name, &returned),
                .related = .{ .file = handle.file_index, .span = handle.span },
            },
        ));
    }
}

/// The statuses the render may be given: those the handle's code
/// returns. An `ok` the build added is one of them only when it stands
/// for the handle: for one with no function, which answers it, and for a
/// Zig handle, whose status is `ok` unless it says another. Empty for a
/// handle that only throws, or none of whose returns could be read.
fn statuses_returned(read: Handle, files: []const CodeRecord) StatusSet {
    const handle = read.handle;
    const adapter = scanner.find_adapter(handle.file) orelse unreachable;
    if (handle.binding == .skipped or adapter.runtime == .native) return read.statuses.*;
    const content = files[handle.file_index].code;
    var returned: StatusSet = .{};
    for (0..read.statuses.len) |index| {
        const status = read.statuses.get(index);
        if (scanner.status_returned(handle, content, status) == null) {
            assert(std.mem.eql(u8, status, "ok"));
            continue;
        }
        returned.add(status);
    }
    return returned;
}

/// `meant`: the status the render has a branch for that is near this one,
/// which may be a misspelling of it, whether or not the handle returns the
/// other too: it can have two returns of one status, and one misspelt.
fn missing_say(
    allocator: std.mem.Allocator,
    diagnostics: *Diagnostics,
    handle: Annotation,
    render: Annotation,
    files: []const CodeRecord,
    status: []const u8,
    meant: ?[]const u8,
) !void {
    const returned: ?diagnostic.Related = switch (handle.binding) {
        .function => scanner.status_returned(handle, files[handle.file_index].code, status),
        .none, .skipped, .refused => null,
    };
    const name = meant orelse {
        return diagnostics.add(diagnostic.make(
            .render_status_missing,
            render.file_index,
            render.span,
            .{ .annotation = render.span, .name = status, .related = returned },
        ));
    };
    // Said at the handle's word, and the render's place is in the help:
    // either may be the one misspelt.
    const ann = if (returned == null) render else handle;
    const at = if (returned) |place| place.span else render.span;
    const content = files[render.file_index].code;
    const place = Span.of(content, name);
    var said = diagnostic.make(.render_status_missing, ann.file_index, at, .{
        .annotation = ann.span,
        .name = status,
    });
    said.help_code = try std.fmt.allocPrint(
        allocator,
        "did you mean `{s}`, as the render writes it at {s}:{d}? Make the two the same",
        .{ name, render.file, diagnostic.location(content, place.start).line },
    );
    diagnostics.add(said);
}

/// The name a render gives its first parameter, by which its status is
/// read (`ctx.status`). Null when it is not a name (`{ status }`), or
/// there is none.
fn context_name(header: []const u8, line_comment: []const u8) ?[]const u8 {
    const open = std.mem.indexOfScalar(u8, header, '(') orelse return null;
    const start = body_checks.skip_space_and_comments(header, open + 1, line_comment);
    var end = start;
    while (end < header.len and body_checks.is_identifier_char(header[end])) end += 1;
    if (end == start) return null;
    return header[start..end];
}

/// What to write in the place of `name`: the one status near it, or
/// which there are. Those that do not fit are left out, with `...`.
fn instead(buffer: []u8, name: []const u8, returned: *const StatusSet) []const u8 {
    assert(returned.len > 0);
    var stream = std.io.fixedBufferStream(buffer);
    const w = stream.writer();
    if (near(name, returned)) |status| {
        if (w.print("`{s}`, which the handle returns", .{status})) {
            return stream.getWritten();
        } else |_| stream.reset();
    }
    const close = ")";
    const cut = ", ...";
    w.writeAll("a status the handle returns (") catch unreachable;
    for (0..returned.len) |index| {
        const status = returned.get(index);
        const separator = if (index == 0) "" else ", ";
        const size = separator.len + status.len + "``".len;
        if (stream.pos + size + cut.len + close.len > buffer.len) {
            w.writeAll(if (index == 0) "..." else cut) catch unreachable;
            break;
        }
        w.print("{s}`{s}`", .{ separator, status }) catch unreachable;
    }
    w.writeAll(close) catch unreachable;
    return stream.getWritten();
}

/// The one status near `name`, as near as a column's name has to be to
/// be named (`annotation_queries.near_find`). Null when there is none,
/// or two as near: a guess is not named.
fn near(name: []const u8, returned: *const StatusSet) ?[]const u8 {
    var nearest: Nearest = .init(name);
    for (0..returned.len) |index| nearest.offer(returned.get(index));
    return nearest.one();
}

/// Of the names offered, the one near `name`.
const Nearest = struct {
    name: []const u8,
    best: ?[]const u8 = null,
    best_distance: usize,
    ties: bool = false,

    fn init(name: []const u8) Nearest {
        return .{ .name = name, .best_distance = @max(1, name.len / 3) };
    }

    fn offer(nearest: *Nearest, other: []const u8) void {
        if (nearest.best) |best| {
            // The same name again is no second one.
            if (std.mem.eql(u8, best, other)) return;
        }
        const away = annotation_queries.distance(nearest.name, other) orelse return;
        if (away > nearest.best_distance) return;
        nearest.ties = nearest.best != null and away == nearest.best_distance;
        nearest.best = other;
        nearest.best_distance = away;
    }

    fn one(nearest: *const Nearest) ?[]const u8 {
        return if (nearest.ties) null else nearest.best;
    }
};
