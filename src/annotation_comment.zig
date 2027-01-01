//! A comment between an annotation and its function. Any comment may
//! stand there, `//`, `///` or `/* ... */`: what is refused is one that
//! was meant as a directive and is not read as one
//! (`comment_under_annotation`). A `// liev` under a [route] that passed
//! for a comment would be a page that is never live, with no word of it.
//!
//! What was meant is told by two things together: the comment's first
//! word is a directive's or a slip from it, and what follows is what that
//! directive takes. `// Match the visitor to an order.` is a comment;
//! `// mtach GET /a` is not.

const std = @import("std");
const assert = std.debug.assert;

const annotation_binding = @import("annotation_binding.zig");
const queries = @import("annotation_queries.zig");
const body_checks = @import("annotation_body_checks.zig");
const scanner = @import("annotation_scanner.zig");

const Directive = annotation_binding.Directive;
const Phase = scanner.Phase;

/// The directive a comment's text was meant as, when it is not one of
/// `phase`'s as it is written: misspelt, another phase's, or in a comment
/// of a form no directive has. `text` is what the comment says, one line
/// of it, with or without the marks it begins with. Null for a comment.
pub fn directive_meant(text: []const u8, phase: Phase) ?Directive {
    const begun = std.mem.trimLeft(u8, text, " \t\r/!*");
    const said = std.mem.trimRight(u8, begun, " \t\r*");
    var end: usize = 0;
    if (end < said.len and said[end] == '@') end += 1;
    while (end < said.len and body_checks.is_identifier_char(said[end])) end += 1;
    const word = said[0..end];
    if (word.len == 0) return null;
    // `timeout: 30s`, `every = 5m`.
    const rest = std.mem.trimLeft(u8, said[end..], " \t:=");
    for (std.enums.values(Directive)) |directive| {
        if (!word_near(word, annotation_binding.directive_word(directive))) continue;
        const own = std.mem.indexOfScalar(
            Directive,
            annotation_binding.phase_directives(phase),
            directive,
        ) != null;
        if (shaped(directive, rest, own)) return directive;
    }
    return null;
}

/// Whether `word` is `wanted` in any case, or one slip from it; two for a
/// long word. A request's method is its own word: `PATCH /a`.
fn word_near(word: []const u8, wanted: []const u8) bool {
    if (std.ascii.eqlIgnoreCase(word, "patch")) return false;
    const slips: usize = if (wanted.len > 6) 2 else 1;
    return (queries.distance(word, wanted) orelse return false) <= slips;
}

/// Whether `rest` is what `directive` takes. Under an annotation that has
/// the directive (`own`), what it takes with a slip of its own counts too.
fn shaped(directive: Directive, rest: []const u8, own: bool) bool {
    var words = std.mem.tokenizeAny(u8, rest, " \t");
    const first = words.next() orelse return directive == .live;
    const second = words.next();
    return switch (directive) {
        .live => false,
        // `GET /a`, or the path alone.
        .match => first[0] == '/' or (second != null and second.?[0] == '/'),
        .query => second == null and identifier(first),
        .param => std.mem.eql(u8, first, "json_array"),
        .failed => first[0] == '.' or (own and second == null and identifier(first)),
        // `30s`: `Every 5 minutes, clears ...` is a sentence elsewhere.
        .timeout, .every => std.ascii.isDigit(first[0]) and
            (own or !std.ascii.isDigit(first[first.len - 1])),
    };
}

fn identifier(word: []const u8) bool {
    assert(word.len > 0);
    for (word) |char| if (!body_checks.is_identifier_char(char)) return false;
    return true;
}

test "a directive meant: a slip with what the directive takes, and no sentence" {
    const Case = struct { []const u8, Phase, ?Directive };
    const cases = [_]Case{
        .{ "mtach POST /", .translate, .match },
        .{ "Match GET /a", .translate, .match },
        .{ "match /a", .execute, .match },
        .{ "qeury before", .translate, .query },
        .{ "liev", .translate, .live },
        .{ "* Live *", .translate, .live },
        .{ "live", .render, .live },
        .{ "tiemout 30s", .worker, .timeout },
        .{ "timeuot: 30", .worker, .timeout },
        .{ "timeout 1m", .execute, .timeout },
        .{ "fialed .charge_failed", .worker, .failed },
        .{ "faild charge_failed", .worker, .failed },
        .{ "failed .b", .execute, .failed },
        .{ "evry 5", .cron, .every },
        .{ "every 5m", .translate, .every },
        .{ "@parm json_array items.id", .prefetch, .param },

        .{ "", .translate, null },
        .{ "---", .translate, null },
        .{ "Adds an item.", .execute, null },
        .{ "nothing to write", .execute, null },
        .{ "Match the visitor to an order.", .translate, null },
        .{ "PATCH /items/:id", .execute, null },
        .{ "live data is read", .render, null },
        .{ "Lives as long as the order.", .translate, null },
        .{ "Query parameters are not read.", .translate, null },
        .{ "Every item, newest first.", .translate, null },
        .{ "Every 5 minutes the carts are emptied.", .execute, null },
        .{ "Failed payments are kept.", .worker, null },
        .{ "Timeout is the bank's.", .worker, null },
        .{ "@param ctx the action", .execute, null },
        .{ "the longest word there is in a comment, whatever its length is", .worker, null },
    };
    for (cases) |case| {
        const text, const phase, const expected = case;
        errdefer std.debug.print("{s}\n", .{text});
        try std.testing.expectEqual(expected, directive_meant(text, phase));
    }
}
