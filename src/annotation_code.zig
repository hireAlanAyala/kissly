//! The two texts of a handler file, and who reads which.
//!
//! - Its `content` (`FileRecord`): the bytes as they were read.
//! - Its `code` (`CodeRecord`): the same bytes, with what each regular
//!   expression holds between its slashes blanked. As long, with the
//!   same line breaks, so a place in one is the same place in the other.
//!
//! Most of the build's checks read a handler as text: they skip strings
//! and comments, count brackets and find words. To them a quote, a
//! backtick, a bracket or a `//` in a regular expression began a string,
//! a block or a comment: valid code was refused, and code after one on
//! its line was not read, a `Date.now()` with it. Whether a `/` divides
//! or begins a regular expression cannot be told from the text before it
//! (`if (x) /"/.test(y)`, `(x) / 2`), so no text reader decides it. The
//! language's own grammar does, here, once, when the file is read.
//!
//! Who reads which, in a scan (`annotation_scanner.zig`, `scan`):
//!
//! - `code`: the walk that finds the annotations and binds their
//!   functions (`file_scan`, `annotation_binding.zig`), and every check
//!   that reads text: `annotation_body_checks.zig`,
//!   `annotation_handle_checks.zig`, `annotation_handle_end.zig`,
//!   `annotation_render_checks.zig`, `annotation_get_writes.zig`,
//!   `annotation_size.zig`, `annotation_mistakes.zig`,
//!   `annotation_query_limit.zig`, `annotation_queries.zig` and
//!   `annotation_sql.zig` for a handler's SQL, and the scanner's own (the
//!   route's trace, the prefetch's plan, whether an action writes).
//! - `content`: what a diagnostic shows (`build_diagnostic.zig`); the
//!   readers of the tree, `annotation_call_shape.zig` and the client's
//!   build (`client_build.zig`, `client_closure.zig`,
//!   `client_literals.zig`); the copy of the handlers that runs
//!   (`annotation_client.zig`), and through it the fingerprint the SDK
//!   takes of what runs.
//! - Both: `annotation_database_use.zig` (the uses of `db` in the tree,
//!   against the calls read in the code) and `annotation_audit.zig` (the
//!   asserts from the tree; the writes, and the statuses kept with
//!   `keep: true`, from the code).
//!
//! The two are two types, so that one is never given for the other: a
//! check that takes `CodeRecord`s cannot be handed the files, nor the
//! diagnostics the code. What a text reader passes on to a generated
//! file is a name, a number or a string's value, and no regular
//! expression is in one: the bytes are the same in both.
//!
//! In a template, the code of a `${...}` is code of the grammar's: a
//! regular expression there is blanked too. A page's own script (a
//! `<script type="kissly">` in a template) is the template's text: it
//! stays, and `client_js.zig` reads it by the grammar.
//!
//! A file that does not parse is refused by the client's checks, and
//! what the text readers said of it is not (`List.unread_alone`), so
//! what its half-read tree blanks is never believed.

const std = @import("std");
const assert = std.debug.assert;

const client_closure = @import("client_closure.zig");
const ts = @import("tree_sitter.zig");

/// A handler file as the text readers have it. In the order of the
/// scan's files: an annotation's `file_index` is of both.
pub const CodeRecord = struct { path: []const u8, code: []const u8 };

/// The code of the file `path`, whose bytes are `content`: `content`
/// itself for a language with no regular expressions (Zig).
pub fn code_read(
    allocator: std.mem.Allocator,
    path: []const u8,
    content: []const u8,
) error{OutOfMemory}!CodeRecord {
    const language = client_closure.grammar_of(path) orelse
        return .{ .path = path, .code = content };
    const tree = ts.parse(switch (language) {
        .typescript => ts.typescript(),
        .javascript => ts.javascript(),
        // `grammar_of` names none for a Zig file, nor for a Rust one.
        .zig, .rust => unreachable,
    }, content) orelse return error.OutOfMemory;
    defer tree.deinit();

    const code = try allocator.dupe(u8, content);
    var cursor = ts.Cursor.init(tree.root());
    defer cursor.deinit();

    // Every node once, as `annotation_call_shape.zig` walks a tree.
    walk: while (true) {
        const node = cursor.current();
        if (std.mem.eql(u8, node.kind(), "regex")) regex_blank(code, node);
        if (cursor.child_first()) continue;
        while (!cursor.sibling_next()) {
            if (!cursor.parent()) break :walk;
        }
    }
    assert(code.len == content.len);
    assert(std.mem.count(u8, code, "\n") == std.mem.count(u8, content, "\n"));
    return .{ .path = path, .code = code };
}

/// What `/.../` holds, made spaces. Its slashes and flags stay: it is
/// still a thing of code, an argument where it was one.
fn regex_blank(code: []u8, regex: ts.Node) void {
    // Missing only in a file that does not parse.
    const pattern = regex.child_by_field("pattern") orelse return;
    if (pattern.start() == pattern.end()) return;
    assert(regex.start() < pattern.start());
    assert(code[pattern.start() - 1] == '/');
    @memset(code[pattern.start()..pattern.end()], ' ');

    // `/a// 2` divides, and a comment may follow at once, `/a//* b */`.
    // With the closing slash before it, either would read as a comment
    // to the end of the line, so there that slash is blanked too.
    const close = pattern.end();
    if (close + 1 < code.len and code[close] == '/' and code[close + 1] == '/') {
        code[close] = ' ';
    }
}
