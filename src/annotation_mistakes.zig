//! What a developer writes almost as the build reads it, or as another
//! framework writes it, found and said at its place. Each of these would
//! be passed over in silence, or refused in words about something else,
//! or by the compiler in a file the developer did not write:
//!
//! - an annotation with a slip in it (`// [prefecth] .get_order`), which
//!   is a comment like any other to the walk;
//! - a path written with `{id}`, `[id]` or `*`, a method the server does
//!   not take, a `[route]` with no `// match`, too many parameters;
//! - two functions of one name in a file; one action in two files;
//! - a call `db` does not have, `db` in a render, a worker that is not
//!   `async`, a read not waited for.
//!
//! They read the text as the checks beside them do
//! (`annotation_body_checks.zig`), and check no types: a name that is
//! defined nowhere is the TypeScript compiler's to find
//! (`docs/guide/build-errors.md`). The words are in
//! `build_diagnostic_mistakes.zig`. In a file of its own because the
//! scanner is near the 256 KiB a file may have.

const std = @import("std");
const assert = std.debug.assert;
const body_checks = @import("annotation_body_checks.zig");
const diagnostic = @import("build_diagnostic.zig");
const queries = @import("annotation_queries.zig");
const scanner = @import("annotation_scanner.zig");

const Annotation = scanner.Annotation;
const Diagnostics = diagnostic.List;
const FileRecord = scanner.FileRecord;
const Kind = diagnostic.Kind;
const Phase = scanner.Phase;
const Span = diagnostic.Span;
const CodeTokenIterator = body_checks.CodeTokenIterator;
const is_identifier_char = body_checks.is_identifier_char;

// =====================================================================
// A line of the walk
// =====================================================================

/// The annotation a comment was meant to be.
pub const AnnotationMeant = struct {
    phase: Phase,
    /// A slice of the line.
    operation: []const u8,
    /// The comment, in the file.
    span: Span,
};

/// The most letters a phase's name may be from the one meant. Two is a
/// letter changed with its neighbour, or one left out and one doubled;
/// three makes `render` of `router`.
const phase_distance_max = 2;

/// What `line`, a slice of `content`, was meant to be, when it is not an
/// annotation: `// [prefecth] .get`, `// [Handle] .get`, `/* [handle]
/// .get */`, `// [handle]: .get`, and `// [handle] get` above a
/// function. Null for any other line.
pub fn annotation_meant(content: []const u8, line: []const u8) ?AnnotationMeant {
    const comment = std.mem.trim(u8, line, " \t\r");
    var rest = comment;
    if (std.mem.startsWith(u8, rest, "//")) {
        rest = std.mem.trimLeft(u8, rest, "/");
    } else if (std.mem.startsWith(u8, rest, "/*")) {
        rest = std.mem.trimLeft(u8, rest[1..], "*");
    } else {
        return null;
    }
    if (std.mem.endsWith(u8, rest, "*/")) rest = rest[0 .. rest.len - 2];
    rest = std.mem.trim(u8, rest, " \t");
    if (rest.len == 0 or rest[0] != '[') return null;
    const close = std.mem.indexOfScalar(u8, rest, ']') orelse return null;
    const phase = phase_near(std.mem.trim(u8, rest[1..close], " \t")) orelse return null;

    rest = std.mem.trimLeft(u8, rest[close + 1 ..], " \t:");
    const dotted = rest.len > 0 and rest[0] == '.';
    if (dotted) rest = std.mem.trimLeft(u8, rest[1..], " \t");
    var end: usize = 0;
    while (end < rest.len and is_identifier_char(rest[end])) end += 1;
    if (end == 0) return null;
    // Without its dot it may be a sentence about a phase: it is an
    // annotation when it is one word and a function is under it.
    if (!dotted and (end < rest.len or !function_under(content, line))) return null;
    return .{
        .phase = phase,
        .operation = rest[0..end],
        .span = Span.of(content, comment),
    };
}

/// The first annotation of the action (`phase` null), or the annotation
/// of `phase`, whose name `name` is nearest to and may be a slip of.
pub fn annotation_near(
    annotations: []const Annotation,
    name: []const u8,
    phase: ?Phase,
) ?Annotation {
    assert(name.len > 0);
    var found: ?Annotation = null;
    var nearest: usize = std.math.maxInt(usize);
    for (annotations) |ann| {
        if (phase != null and ann.phase != phase.?) continue;
        const away = name_distance(name, ann.operation) orelse continue;
        if (away >= nearest) continue;
        nearest = away;
        found = ann;
    }
    return found;
}

/// How far `name` is from `candidate` when it may be a slip of it: one
/// letter in four, never the whole of a short name. Null when it is not.
pub fn name_distance(name: []const u8, candidate: []const u8) ?usize {
    if (std.mem.eql(u8, name, candidate)) return null;
    const away = queries.distance(name, candidate) orelse return null;
    if (away * 4 > @min(name.len, candidate.len)) return null;
    return away;
}

/// The phase `word` is a slip of, or is.
fn phase_near(word: []const u8) ?Phase {
    var found: ?Phase = null;
    var nearest: usize = phase_distance_max + 1;
    for (std.enums.values(Phase)) |phase| {
        const name = scanner.user_phase_name(phase);
        const away = queries.distance(word, name) orelse continue;
        // `corn` is one from `cron`; `row` is no slip of `cron`.
        if (away * 2 >= name.len) continue;
        if (away >= nearest) continue;
        nearest = away;
        found = phase;
    }
    return found;
}

/// Whether the first line under `line` that is not blank or a comment
/// begins an export.
fn function_under(content: []const u8, line: []const u8) bool {
    var lines = std.mem.splitScalar(u8, content[Span.of(content, line).end..], '\n');
    _ = lines.next();
    while (lines.next()) |under| {
        const code = std.mem.trim(u8, under, " \t\r");
        if (code.len == 0 or std.mem.startsWith(u8, code, "//")) continue;
        return std.mem.startsWith(u8, code, "export ");
    }
    return false;
}

/// The method of a `// match` whose method is not one of the server's:
/// `PATCH` of `// match PATCH /orders/:id`. A slice of the line. Null
/// when it is something else that is wrong.
pub fn match_method(line: []const u8, line_comment: []const u8) ?[]const u8 {
    const comment = std.mem.trim(u8, line, " \t\r");
    assert(std.mem.startsWith(u8, comment, line_comment));
    var words = std.mem.tokenizeAny(u8, comment[line_comment.len..], " \t");
    if (!std.mem.eql(u8, words.next() orelse return null, "match")) return null;
    const method = words.next() orelse return null;
    const path = words.next() orelse return null;
    if (path[0] != '/') return null;
    for (method) |char| if (!std.ascii.isAlphabetic(char)) return null;
    for ([_][]const u8{ "GET", "POST", "PUT", "DELETE" }) |taken| {
        if (std.ascii.eqlIgnoreCase(method, taken)) return null;
    }
    return method;
}

pub const PatternRefused = struct { kind: Kind, place: []const u8, name: []const u8 = "" };

/// The characters of a path that another framework gives a meaning, or
/// that a path never has.
const pattern_characters = "{}[]<>*?#\"'`\\()|";

/// What `pattern`, all that follows a `// match`'s method, holds that no
/// path may: words after the path, a character that would stand for
/// itself, or too many characters.
pub fn pattern_refused(pattern: []const u8) ?PatternRefused {
    assert(pattern.len > 0);
    assert(pattern[0] == '/');
    const path = pattern[0 .. std.mem.indexOfAny(u8, pattern, " \t") orelse pattern.len];
    if (std.mem.indexOfAny(u8, path, pattern_characters)) |at| {
        // The part of the path it is in; a query, whole.
        var start = at;
        while (path[start - 1] != '/' and path[at] != '?' and path[at] != '#') start -= 1;
        const query = path[at] == '?' or path[at] == '#';
        const end = if (query)
            path.len
        else
            std.mem.indexOfScalarPos(u8, path, at, '/') orelse path.len;
        const part = path[start..end];
        return .{ .kind = .route_path_character, .place = part, .name = part };
    }
    if (path.len < pattern.len) {
        const after = std.mem.trim(u8, pattern[path.len..], " \t");
        if (after.len > 0) return .{ .kind = .match_words_after, .place = after };
    }
    if (path.len > diagnostic.route_pattern_max) {
        return .{ .kind = .route_path_too_long, .place = path };
    }
    return null;
}

/// Whether two patterns match the same paths: the same parts, whatever
/// their parameters are called.
pub fn patterns_same(a: []const u8, b: []const u8) bool {
    var a_parts = std.mem.splitScalar(u8, a, '/');
    var b_parts = std.mem.splitScalar(u8, b, '/');
    while (a_parts.next()) |a_part| {
        const b_part = b_parts.next() orelse return false;
        const a_varies = a_part.len > 0 and a_part[0] == ':';
        const b_varies = b_part.len > 0 and b_part[0] == ':';
        if (a_varies and b_varies) continue;
        if (!std.mem.eql(u8, a_part, b_part)) return false;
    }
    return b_parts.next() == null;
}

/// Whether the action of `a` and `b`, one phase of it in two files, is
/// in both whole: a file copied and kept beside the first. The phases
/// the file of `a` has are the phases the file of `b` has, a [route]
/// among them.
pub fn action_copied(annotations: []const Annotation, a: Annotation, b: Annotation) bool {
    assert(a.phase == b.phase);
    assert(std.mem.eql(u8, a.operation, b.operation));
    if (a.file_index == b.file_index) return false;
    var phases: [2]std.EnumSet(Phase) = .{ .{}, .{} };
    for (annotations) |ann| {
        if (!std.mem.eql(u8, ann.operation, a.operation)) continue;
        if (ann.file_index == a.file_index) phases[0].insert(ann.phase);
        if (ann.file_index == b.file_index) phases[1].insert(ann.phase);
    }
    if (!phases[0].contains(.translate)) return false;
    return phases[0].eql(phases[1]);
}

/// Whether text that begins with an SQL verb is a write, and not words
/// for the page: `Delete`, `Update the page`, `Insert coin`.
pub fn sql_write_shaped(text: []const u8) bool {
    var words = std.mem.tokenizeAny(u8, text, " \t\r\n");
    const verb = words.next() orelse return false;
    const second = words.next() orelse return false;
    if (std.ascii.eqlIgnoreCase(verb, "INSERT")) {
        return std.ascii.eqlIgnoreCase(second, "INTO") or std.ascii.eqlIgnoreCase(second, "OR");
    }
    if (std.ascii.eqlIgnoreCase(verb, "DELETE")) return std.ascii.eqlIgnoreCase(second, "FROM");
    if (std.ascii.eqlIgnoreCase(verb, "UPDATE")) {
        while (words.next()) |word| if (std.ascii.eqlIgnoreCase(word, "SET")) return true;
    }
    return false;
}

// =====================================================================
// A file the build cannot take
// =====================================================================

/// Where a file stops being UTF-8: the byte, or null when it is whole. A
/// file saved as UTF-16 is not from its first.
pub fn utf8_ends(content: []const u8) ?Span {
    var pos: usize = 0;
    while (pos < content.len) {
        const size = std.unicode.utf8ByteSequenceLength(content[pos]) catch break;
        // UTF-16 of plain letters is valid UTF-8, every other byte a zero.
        if (content[pos] == 0) break;
        if (pos + size > content.len) break;
        _ = std.unicode.utf8Decode(content[pos..][0..size]) catch break;
        pos += size;
    } else return null;
    return .{ .start = @intCast(pos), .end = @intCast(pos + 1) };
}

/// Whether a file's name says its author meant it for a handler file:
/// TypeScript or JavaScript by another extension than the build reads.
pub fn file_kind_near(basename: []const u8) bool {
    for ([_][]const u8{ ".tsx", ".jsx", ".mts", ".cts", ".mjs", ".cjs", ".js" }) |extension| {
        if (std.mem.endsWith(u8, basename, extension)) return true;
    }
    return false;
}

/// The line, from 1, of the first annotation of a text.
pub fn annotation_first_line(content: []const u8) ?u32 {
    var lines = std.mem.splitScalar(u8, content, '\n');
    var number: u32 = 0;
    while (lines.next()) |line| {
        number += 1;
        if (scanner.parse_annotation(line, "//") != null) return number;
    }
    return null;
}

/// A character of a path that the files the build writes cannot name.
pub fn path_character(path: []const u8) ?u8 {
    for (path) |char| {
        if (char < 0x20 or char == '"' or char == '\\' or char == '`') return char;
    }
    return null;
}

/// The first line, from 1, of a conflict git left in a file.
pub fn merge_conflict_line(content: []const u8) ?u32 {
    var lines = std.mem.splitScalar(u8, content, '\n');
    var number: u32 = 0;
    while (lines.next()) |line| {
        number += 1;
        if (std.mem.startsWith(u8, line, "<<<<<<< ")) return number;
    }
    return null;
}

/// An error of the file system in words, not in its Zig name.
pub fn error_words(err: anyerror) []const u8 {
    return switch (err) {
        error.AccessDenied, error.PermissionDenied => "permission denied; it may belong to " ++
            "another user, from a build as root or in a container",
        error.FileNotFound => "it is not there",
        error.NotDir => "a file is where a folder is to be",
        error.IsDir => "it is a folder",
        error.NoSpaceLeft => "the disk is full",
        error.ReadOnlyFileSystem => "the disk is read only",
        else => @errorName(err),
    };
}

// =====================================================================
// The whole scan
// =====================================================================

/// Markup that is no string's, where a file stops being read as
/// TypeScript: the first `<` of the line that begins a tag, comes where a
/// value is written, and has its closing tag after it. Null when the line
/// has none.
pub fn markup_outside_string(content: []const u8, at: u32) ?u32 {
    assert(at <= content.len);
    const line_start = if (std.mem.lastIndexOfScalar(u8, content[0..at], '\n')) |before|
        before + 1
    else
        0;
    // A page of markup, in one expression.
    const markup_max = 4096;
    var pos = line_start;
    const line_end = std.mem.indexOfScalarPos(u8, content, at, '\n') orelse content.len;
    while (std.mem.indexOfScalarPos(u8, content[0..line_end], pos, '<')) |found| {
        pos = found + 1;
        const after = content[pos..@min(content.len, pos + markup_max)];
        if (after.len == 0) return null;
        if (!std.ascii.isAlphabetic(after[0]) and after[0] != '>') continue;
        const before = std.mem.trimRight(u8, content[0..found], &std.ascii.whitespace);
        const value = before.len == 0 or std.mem.endsWith(u8, before, "return") or
            std.mem.indexOfScalar(u8, "(=?:&|,[{>", before[before.len - 1]) != null;
        if (!value) continue;
        const closed = std.mem.indexOf(u8, after, "</") != null or
            std.mem.indexOf(u8, after, "/>") != null;
        if (closed) return @intCast(found);
    }
    return null;
}

/// Every check below, over the files and what the walk bound in them.
pub fn check(
    arena: std.mem.Allocator,
    diagnostics: *Diagnostics,
    annotations: []const Annotation,
    files: []const FileRecord,
) !void {
    functions_repeated_check(diagnostics, annotations);
    for (annotations) |ann| {
        const content = files[ann.file_index].content;
        if (ann.phase == .translate) route_check(arena, diagnostics, ann) catch |err| return err;
        const adapter = scanner.find_adapter(ann.file) orelse unreachable;
        if (adapter.runtime != .sidecar) continue;
        if (ann.binding != .function) continue;
        switch (ann.phase) {
            .prefetch, .execute => database_calls_check(diagnostics, ann, content),
            .render => render_database_check(diagnostics, ann, content),
            .worker => worker_check(diagnostics, ann, content),
            .translate, .cron => {},
        }
    }
}

/// Two functions of one name in a file: neither the file nor any action
/// in it would load.
fn functions_repeated_check(diagnostics: *Diagnostics, annotations: []const Annotation) void {
    for (annotations, 0..) |b, index| {
        if (b.binding != .function) continue;
        const name = b.binding.function.name;
        const first = for (annotations[0..index]) |a| {
            if (a.binding != .function or a.file_index != b.file_index) continue;
            if (std.mem.eql(u8, a.binding.function.name, name)) break a;
        } else continue;
        diagnostics.add(diagnostic.make(.function_name_repeated, b.file_index, name_span(b), .{
            .annotation = b.span,
            .name = name,
            .related = .{ .file = first.file_index, .span = name_span(first) },
        }));
    }
}

/// The line a function's name is on, up to its parameters.
fn name_span(ann: Annotation) Span {
    const function = ann.binding.function;
    return .{ .start = function.header.start, .end = function.header.end };
}

/// A [route] with its `// match`, and no more parameters than the
/// server's table holds.
fn route_check(arena: std.mem.Allocator, diagnostics: *Diagnostics, ann: Annotation) !void {
    assert(ann.phase == .translate);
    // A directive refused under it may be the match.
    if (ann.directive_refused) return;
    const match = ann.route_match orelse {
        diagnostics.add(diagnostic.make(.route_without_match, ann.file_index, ann.span, .{
            .annotation = ann.span,
        }));
        return;
    };
    const in_path = scanner.pattern_path_params(arena, match.pattern).len;
    const parameters = in_path + match.query_params.len;
    if (parameters <= diagnostic.query_params_max) return;
    const name = try std.fmt.allocPrint(arena, "{d}, and may have {d}", .{
        parameters, diagnostic.query_params_max,
    });
    diagnostics.add(diagnostic.make(.route_parameters_too_many, ann.file_index, match.span, .{
        .annotation = ann.span,
        .name = name,
    }));
}

/// `db.<name>` where the phase's `db` has no such call. A call it has
/// and the phase may not make (`db.execute` in a prefetch) is one of
/// those.
fn database_calls_check(diagnostics: *Diagnostics, ann: Annotation, content: []const u8) void {
    const calls: []const []const u8 = switch (ann.phase) {
        .prefetch, .worker => &.{ "query", "queryAll" },
        .execute => &.{"execute"},
        else => unreachable,
    };
    const body = ann.binding.function.body.text(content);
    var tokens = CodeTokenIterator{ .body = body, .line_comment = "//" };
    while (tokens.next()) |token| {
        if (token.member) continue;
        if (!std.mem.eql(u8, body[token.start..token.end], "db")) continue;
        const method = member_called(body, token.end) orelse continue;
        const known = for (calls) |call| {
            if (std.mem.eql(u8, call, method)) break true;
        } else false;
        if (known) continue;
        const kind: Kind = .db_method_unknown;
        diagnostics.add(diagnostic.make(kind, ann.file_index, Span.of(content, method), .{
            .annotation = ann.span,
            .name = method,
        }));
    }
}

/// The name of the call `.<name>(` at `from`: null when it is none.
fn member_called(body: []const u8, from: usize) ?[]const u8 {
    if (from >= body.len or body[from] != '.') return null;
    var end = from + 1;
    while (end < body.len and is_identifier_char(body[end])) end += 1;
    if (end == from + 1 or end == body.len or body[end] != '(') return null;
    return body[from + 1 .. end];
}

/// `db.<call>(` in a render that nothing named `db` is given to. A `db`
/// the file declares at its top is the developer's own.
fn render_database_check(diagnostics: *Diagnostics, ann: Annotation, content: []const u8) void {
    const function = ann.binding.function;
    if (body_checks.body_uses_identifier(function.header.text(content), "db", "//")) return;
    if (body_checks.name_imported(content, "db", "//")) return;
    const body = function.body.text(content);
    var tokens = CodeTokenIterator{ .body = body, .line_comment = "//", .template_parts = true };
    var before: []const u8 = "";
    while (tokens.next()) |token| {
        const word = body[token.start..token.end];
        defer before = word;

        if (token.member or !std.mem.eql(u8, word, "db")) continue;
        for ([_][]const u8{ "const", "let", "var" }) |declares| {
            if (std.mem.eql(u8, before, declares)) return;
        }
        if (member_called(body, token.end) == null) continue;
        const kind: Kind = .render_reads_database;
        diagnostics.add(diagnostic.make(kind, ann.file_index, Span.of(content, word), .{
            .annotation = ann.span,
        }));
        return;
    }
}

/// A worker is `async`, and what it reads is waited for before it is
/// used: `const mail = db.query(...)` with no `await mail` after it, and
/// not given to a `Promise`.
fn worker_check(diagnostics: *Diagnostics, ann: Annotation, content: []const u8) void {
    const function = ann.binding.function;
    const header = function.header.text(content);
    // One that says it returns a promise may do so without the word, but
    // not wait for one.
    const waits = !body_checks.body_uses_identifier(header, "async", "//") and
        body_checks.body_uses_identifier(function.body.text(content), "await", "//");
    if (waits or !body_checks.declaration_async(header, "//")) {
        const name = Span.of(content, function.name);
        diagnostics.add(diagnostic.make(.worker_not_async, ann.file_index, name, .{
            .annotation = ann.span,
            .name = function.name,
        }));
        return;
    }
    const body = function.body.text(content);
    if (body_checks.body_uses_identifier(body, "Promise", "//")) return;
    var tokens = CodeTokenIterator{ .body = body, .line_comment = "//" };
    while (tokens.next()) |token| {
        if (token.member or !std.mem.eql(u8, body[token.start..token.end], "db")) continue;
        const name = name_assigned(body, token.start) orelse continue;
        if (name_awaited(body, name)) continue;
        const kind: Kind = .worker_read_not_awaited;
        diagnostics.add(diagnostic.make(kind, ann.file_index, Span.of(content, name), .{
            .annotation = ann.span,
            .name = name,
        }));
    }
}

/// `mail` of `const mail = ` when that is what stands before `at`.
fn name_assigned(body: []const u8, at: usize) ?[]const u8 {
    const before = std.mem.trimRight(u8, body[0..at], &std.ascii.whitespace);
    if (before.len < 2 or before[before.len - 1] != '=') return null;
    const left = std.mem.trimRight(u8, before[0 .. before.len - 1], &std.ascii.whitespace);
    var start = left.len;
    while (start > 0 and is_identifier_char(left[start - 1])) start -= 1;
    if (start == left.len) return null;
    const declares = std.mem.trimRight(u8, left[0..start], &std.ascii.whitespace);
    for ([_][]const u8{ "const", "let", "var" }) |word| {
        if (std.mem.endsWith(u8, declares, word)) return left[start..];
    }
    return null;
}

fn name_awaited(body: []const u8, name: []const u8) bool {
    assert(name.len > 0);
    var tokens = CodeTokenIterator{ .body = body, .line_comment = "//" };
    var before: []const u8 = "";
    while (tokens.next()) |token| {
        const word = body[token.start..token.end];
        if (std.mem.eql(u8, word, name) and std.mem.eql(u8, before, "await")) return true;
        before = word;
    }
    return false;
}
