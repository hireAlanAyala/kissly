//! The texts that say what is wrong and have no name, counted, and the
//! count may only fall: `testdata/error_texts_unnamed.txt`. A name is what
//! a developer searches for and what a test expects, and it stands when
//! the words are changed (`docs/internal/decision-error-messages.md`). A
//! new error is written with one: `command_error.write`,
//! `start_error.write`, a kind of `build_diagnostic.zig` or of
//! `check_refusal.zig`, a cause of `dte/failure_words.zig`.
//!
//! What is counted, before a file's first test:
//!
//! - in Zig, a text written to `stderr` or by `std.debug.print`, and one
//!   logged as an error or a warning;
//! - in the TypeScript package, a text an `Error` is made with, and one
//!   that `console.error` or `process.stderr.write` is given.
//!
//! Not a text that has its name in it (`error[...]`), nor a note, which
//! says what is so and not what is wrong, nor one with no word of its own.

const std = @import("std");

const error_texts = @import("error_texts_test.zig");

const golden_path = "src/testdata/error_texts_unnamed.txt";
const source_size_max = 1024 * 1024;
const typescript_folders = [_][]const u8{ "packages/ts/src", "packages/ts/src/bin" };

const head =
    \\# How many texts of each file say what is wrong without a name
    \\# (`src/error_texts_unnamed_test.zig`). The whole may only fall.
    \\
;

/// Programs for who works on the framework: none of their texts reaches a
/// developer who uses it.
const tools = [_][]const u8{
    "src/adapter_replay.zig",  "src/docs_check.zig",          "src/kit_runner.zig",
    "src/source_archive.zig",  "src/tidy.zig",                "src/transfer_driver.zig",
    "src/write_ledger.zig",    "src/zig_sidecar.zig",         "src/test_runner.zig",
    "src/compile_compare.zig", "src/compile_compare_app.zig",
};

const Counts = std.StringArrayHashMapUnmanaged(u32);

/// Whether the text of a literal, its quotes included, counts.
fn text_unnamed(literal: []const u8) bool {
    if (std.mem.indexOf(u8, literal, "error[") != null) return false;
    var text = literal;
    while (true) {
        text = std.mem.trimLeft(u8, text, "\"`' ");
        if (!std.mem.startsWith(u8, text, "\\n")) break;
        text = text["\\n".len..];
    }
    if (std.mem.startsWith(u8, text, "note:")) return false;
    // A word: two letters that are no part of a `{s}`.
    var depth: u32 = 0;
    var letters: u32 = 0;
    for (text, 0..) |char, index| switch (char) {
        '{' => depth += 1,
        '}' => depth -|= 1,
        else => {
            const escape = index > 0 and text[index - 1] == '\\';
            const letter = depth == 0 and !escape and std.ascii.isAlphabetic(char);
            letters = if (letter) letters + 1 else 0;
            if (letters == 2) return true;
        },
    };
    return false;
}

test "error texts unnamed: which texts count" {
    for ([_][]const u8{ "\"the disk is full\\n\"", "\"{s}: not read\"", "`no ${name}`" }) |text| {
        errdefer std.debug.print("{s}\n", .{text});
        try std.testing.expect(text_unnamed(text));
    }
    for ([_][]const u8{
        "\"error[disk_full]: the disk is full\"", "\"note: it is new\"", "\"{s}: {d}\\n\"",
        "\"\\n\"",
    }) |text| {
        errdefer std.debug.print("{s}\n", .{text});
        try std.testing.expect(!text_unnamed(text));
    }
}

/// Whether the `(` at token `at` is of a call that says what is wrong.
fn call_says(source: []const u8, tokens: []const std.zig.Token, at: usize) bool {
    if (at < 3 or tokens[at - 2].tag != .period) return false;
    const function = word_of(source, tokens[at - 1]);
    const owner = word_of(source, tokens[at - 3]);
    for ([_][]const u8{ "print", "writeAll" }) |name| {
        if (!std.mem.eql(u8, function, name)) continue;
        return std.mem.eql(u8, owner, "stderr") or std.mem.eql(u8, owner, "debug");
    }
    for ([_][]const u8{ "err", "warn" }) |name| {
        if (!std.mem.eql(u8, function, name)) continue;
        return std.mem.eql(u8, owner, "log") or std.mem.eql(u8, owner, "mark");
    }
    return false;
}

fn word_of(source: []const u8, token: std.zig.Token) []const u8 {
    return source[token.loc.start..token.loc.end];
}

fn zig_count(arena: std.mem.Allocator, source: [:0]const u8) !u32 {
    var tokens: std.ArrayListUnmanaged(std.zig.Token) = .empty;
    var tokenizer = std.zig.Tokenizer.init(source);
    while (true) {
        const token = tokenizer.next();
        try tokens.append(arena, token);
        if (token.tag == .eof or token.tag == .keyword_test) break;
    }
    var count: u32 = 0;
    for (tokens.items, 0..) |token, index| {
        if (token.tag != .l_paren or !call_says(source, tokens.items, index)) continue;
        var depth: u32 = 0;
        for (tokens.items[index..]) |inside| {
            switch (inside.tag) {
                .l_paren => depth += 1,
                .r_paren => depth -= 1,
                // The name is the first word of its text.
                .string_literal, .multiline_string_literal_line => {
                    count += @intFromBool(text_unnamed(word_of(source, inside)));
                    break;
                },
                else => {},
            }
            if (depth == 0) break;
        }
    }
    return count;
}

fn typescript_count(source: []const u8) u32 {
    var count: u32 = 0;
    for ([_][]const u8{ "Error(", "console.error(", "process.stderr.write(" }) |call| {
        var at: usize = 0;
        while (std.mem.indexOfPos(u8, source, at, call)) |found| {
            at = found + call.len;
            const line_start = if (std.mem.lastIndexOfScalar(u8, source[0..found], '\n')) |end|
                end + 1
            else
                0;
            const before = std.mem.trimLeft(u8, source[line_start..found], " \t");
            const comment = std.mem.startsWith(u8, before, "//") or before.len > 0 and
                before[0] == '*';
            if (comment) continue;
            // `Error(` of `new Error(`, `new RangeError(`; `limitError(new
            // Error(` is counted at the inner one.
            if (call[0] == 'E' and std.mem.indexOf(u8, before, "new ") == null) continue;
            const given = std.mem.trimLeft(u8, source[at..], &std.ascii.whitespace);
            if (given.len == 0 or std.mem.indexOfScalar(u8, "\"`'", given[0]) == null) continue;
            const end = std.mem.indexOfScalarPos(u8, given, 1, given[0]) orelse continue;
            count += @intFromBool(text_unnamed(given[0 .. end + 1]));
        }
    }
    return count;
}

test "error texts unnamed: which calls count" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();

    const source =
        \\fn a() void {
        \\    log.mark.warn("one {d}", .{1});
        \\    try stderr.print("error[x]: two\n", .{f("not this")});
        \\    std.debug.print("{s}", .{words});
        \\    log.info("three", .{});
        \\    try stdout.writeAll("four");
        \\    log.err("five " ++ "six", .{});
        \\}
        \\test "b" { std.debug.print("seven", .{}); }
    ;
    try std.testing.expectEqual(2, try zig_count(arena_state.allocator(), source));
    try std.testing.expectEqual(3, typescript_count(
        \\// throw new Error("one");
        \\throw new Error("two");
        \\throw limitError(new RangeError(
        \\  `three ${n}`));
        \\throw new Error(message);
        \\console.error("four");
    ));
}

/// The count of every file that has one, by its path, sorted.
fn counts_read(arena: std.mem.Allocator) !Counts {
    var counts: Counts = .empty;
    files: for (try error_texts.paths_list(arena)) |path| {
        if (error_texts.tests_only(path)) continue;
        for (tools) |tool| if (std.mem.eql(u8, path, tool)) continue :files;
        for ([_][]const u8{ "_fuzz.zig", "_benchmark.zig", "_tests.zig" }) |end| {
            if (std.mem.endsWith(u8, path, end)) continue :files;
        }
        const source = try file_read(arena, path);
        const count = try zig_count(arena, source);
        if (count > 0) try counts.put(arena, path, count);
    }
    for (typescript_folders) |folder| {
        var dir = try std.fs.cwd().openDir(folder, .{ .iterate = true });
        defer dir.close();

        var entries = dir.iterate();
        while (try entries.next()) |entry| {
            if (!std.mem.endsWith(u8, entry.name, ".ts")) continue;
            const path = try std.fmt.allocPrint(arena, "{s}/{s}", .{ folder, entry.name });
            const count = typescript_count(try file_read(arena, path));
            if (count > 0) try counts.put(arena, path, count);
        }
    }
    counts.sort(struct {
        keys: []const []const u8,
        pub fn lessThan(by: @This(), a: usize, b: usize) bool {
            return std.mem.lessThan(u8, by.keys[a], by.keys[b]);
        }
    }{ .keys = counts.keys() });
    return counts;
}

fn file_read(arena: std.mem.Allocator, path: []const u8) ![:0]const u8 {
    const cwd = std.fs.cwd();
    return cwd.readFileAllocOptions(arena, path, source_size_max, null, @alignOf(u8), 0);
}

fn golden_read(arena: std.mem.Allocator, text: []const u8) !Counts {
    var counts: Counts = .empty;
    var lines = std.mem.tokenizeScalar(u8, text, '\n');
    while (lines.next()) |line| {
        if (line[0] == '#') continue;
        const space = std.mem.indexOfScalar(u8, line, ' ') orelse return error.LineUnread;
        try counts.put(arena, line[space + 1 ..], try std.fmt.parseInt(u32, line[0..space], 10));
    }
    return counts;
}

fn total_of(counts: *const Counts) u32 {
    var total: u32 = 0;
    for (counts.values()) |count| total += count;
    return total;
}

test "error texts unnamed: their count only falls" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const counts = try counts_read(arena);
    // The scan finds what there is, in both languages.
    try std.testing.expect(counts.contains("packages/ts/src/dispatch.ts"));
    try std.testing.expect(counts.contains("src/dte/server.zig"));

    const golden = try golden_read(arena, try file_read(arena, golden_path));
    const total = total_of(&counts);
    const total_before = total_of(&golden);
    var differs = counts.count() != golden.count();
    for (counts.keys(), counts.values()) |path, count| {
        const before = golden.get(path) orelse 0;
        if (before == count) continue;
        differs = true;
        if (count > before) std.debug.print("{s}: texts that say what is wrong without a " ++
            "name: {d}, and there were {d}\n", .{ path, count, before });
    }
    if (total > total_before) {
        std.debug.print("give the new text a name: " ++
            "src/error_texts_unnamed_test.zig says how\n", .{});
        return error.TextWithoutName;
    }
    if (!differs) return;
    // Fewer, or moved to another file: the list is written again.
    if (!std.process.hasEnvVarConstant("SNAP_UPDATE")) {
        std.debug.print("fewer texts are without a name, or they moved: write {s} again, with " ++
            "SNAP_UPDATE=1\n", .{golden_path});
        return error.ListNotWritten;
    }
    var text: std.ArrayListUnmanaged(u8) = .empty;
    try text.appendSlice(arena, head);
    for (counts.keys(), counts.values()) |path, count| {
        try text.writer(arena).print("{d} {s}\n", .{ count, path });
    }
    try std.fs.cwd().writeFile(.{ .sub_path = golden_path, .data = text.items });
}
