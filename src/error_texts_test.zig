//! Every error a start or a command can write, in one file, as the code
//! has it: `testdata/error_texts.txt`. Many of them need a machine that is
//! broken in one way (a disk that fails, an old kernel, another version's
//! log), so no test meets them. This holds their words all the same: a
//! wording that is changed is a change of that file, and is read there
//! beside every other. That an error is written when it should be is for
//! the tests of what it is about. What a build and `check` refuse with has
//! files of its own (`build-errors`, `check-errors`).

const std = @import("std");
const assert = std.debug.assert;

const golden_path = "src/testdata/error_texts.txt";
const folders = [_][]const u8{ "src", "src/dte" };
const source_size_max = 1024 * 1024;

/// The error of the call `<list>.write(writer, .name, "text", ...)` whose
/// `write` is token `at`. An argument spliced in at comptime is written
/// as its source, between angle brackets.
fn text_write(
    writer: anytype,
    arena: std.mem.Allocator,
    source: []const u8,
    tokens: []const std.zig.Token,
    at: usize,
) !void {
    assert(tokens[at + 1].tag == .l_paren);
    var argument: u32 = 0;
    var depth: u32 = 0;
    var spliced = false;
    for (tokens[at + 2 ..]) |token| {
        const word = source[token.loc.start..token.loc.end];
        switch (token.tag) {
            .l_paren, .l_brace, .l_bracket => depth += 1,
            .r_paren, .r_brace, .r_bracket => depth -= 1,
            .comma => if (depth == 0) {
                argument += 1;
                if (argument == 3 and spliced) try writer.writeAll(">");
                if (argument == 3) return writer.writeAll("\n");
                continue;
            },
            else => {},
        }
        if (argument == 1 and token.tag == .identifier) try writer.print("error[{s}]: ", .{word});
        if (argument != 2) continue;
        const splice = token.tag != .string_literal and token.tag != .plus_plus;
        if (spliced and !splice) try writer.writeAll(">");
        if (splice and !spliced) try writer.writeAll("<");
        spliced = splice;
        if (splice) {
            try writer.writeAll(word);
        } else if (token.tag == .string_literal) {
            try writer.writeAll(try std.zig.string_literal.parseAlloc(arena, word));
        }
    }
    return error.CallNotEnded;
}

/// The errors of one file, under its path. None: nothing is written.
fn file_write(writer: anytype, arena: std.mem.Allocator, path: []const u8) !u32 {
    const source = try std.fs.cwd().readFileAllocOptions(
        arena,
        path,
        source_size_max,
        null,
        @alignOf(u8),
        0,
    );
    var tokens: std.ArrayListUnmanaged(std.zig.Token) = .empty;
    var tokenizer = std.zig.Tokenizer.init(source);
    while (true) {
        const token = tokenizer.next();
        try tokens.append(arena, token);
        if (token.tag == .eof) break;
    }
    var count: u32 = 0;
    for (tokens.items, 0..) |token, index| {
        if (index < 2 or token.tag != .identifier) continue;
        if (!std.mem.eql(u8, source[token.loc.start..token.loc.end], "write")) continue;
        const list = tokens.items[index - 2].loc;
        const name = source[list.start..list.end];
        const ours = std.mem.eql(u8, name, "start_error") or
            std.mem.eql(u8, name, "command_error");
        if (!ours) continue;
        if (count == 0) try writer.print("# {s}\n\n", .{path});
        count += 1;
        try text_write(writer, arena, source, tokens.items, index);
    }
    return count;
}

fn less_than(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.lessThan(u8, a, b);
}

/// Every source file a text can be written in, sorted.
pub fn paths_list(arena: std.mem.Allocator) ![]const []const u8 {
    var paths: std.ArrayListUnmanaged([]const u8) = .empty;
    try paths.append(arena, "cli.zig");
    for (folders) |folder| {
        var dir = try std.fs.cwd().openDir(folder, .{ .iterate = true });
        defer dir.close();

        var entries = dir.iterate();
        while (try entries.next()) |entry| {
            if (!std.mem.endsWith(u8, entry.name, ".zig")) continue;
            try paths.append(arena, try std.fmt.allocPrint(arena, "{s}/{s}", .{
                folder, entry.name,
            }));
        }
    }
    std.mem.sort([]const u8, paths.items, {}, less_than);
    assert(paths.items.len > folders.len);
    return paths.items;
}

test "error texts: what a start and a command can say is the golden file" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();

    const paths = try paths_list(arena);

    var said: std.ArrayListUnmanaged(u8) = .empty;
    var count: u32 = 0;
    for (paths) |path| count += try file_write(said.writer(arena), arena, path);
    // The lists have more names than a hundred, and each is written once
    // at the least.
    try std.testing.expect(count > 100);
    // To write the file again after a wording is changed on purpose, and
    // read its diff: SNAP_UPDATE=1.
    if (std.process.hasEnvVarConstant("SNAP_UPDATE")) {
        return std.fs.cwd().writeFile(.{ .sub_path = golden_path, .data = said.items });
    }
    const golden = try std.fs.cwd().readFileAlloc(arena, golden_path, source_size_max);
    try std.testing.expectEqualStrings(golden, said.items);
}

/// The files whose texts may say `--as=site` or `--as=trial`, each because
/// the word is known where it is said. Every other text that gives a
/// `restore` to type says `--as=<site|trial>`, which a shell refuses when
/// it is pasted as it is, or the word it was given (`--as={s}`): a text
/// that named one of the two would choose for the operator, and `restore`
/// has no default on purpose (`restore_command.zig`).
const as_known = [_][]const u8{
    // What the command was told, and the refusal that asks for the word:
    // it gives one command for each, under what each means.
    "src/restore_command.zig",
    // `restore --help`: both, each with what it means.
    "src/server_arguments.zig",
    // What a start says of a database that was put back: its own word, or
    // both when it has none.
    "src/dte/server_packs_erase.zig",
    // What a start says of a trial, and of `--run` on a database that is
    // not one: only a trial takes `--run`, so whoever gave it is told how a
    // copy to look at is made one, and the site's start is told to take
    // the flag away.
    "src/start_runs.zig",
    // The benchmark makes its own copies, always trials, so that nothing
    // outside is reached: the argument it gives `restore`, and the words
    // of the server's log that it holds the copy to. No operator is told.
    "src/benchmark_round.zig",
};

/// Whether `path` is a file of tests only, whose texts are what a test
/// types and expects.
pub fn tests_only(path: []const u8) bool {
    const name = std.fs.path.basename(path);
    if (std.mem.endsWith(u8, name, "_test.zig")) return true;
    for ([_][]const u8{ "integration_tests", "project_tests", "sim_" }) |prefix| {
        if (std.mem.startsWith(u8, name, prefix)) return true;
    }
    return false;
}

/// How many texts of one file say one of the two words, before the file's
/// first test: the tests come after the code, and expect what a known
/// word gives.
fn as_named_count(arena: std.mem.Allocator, path: []const u8) !u32 {
    const source = try std.fs.cwd().readFileAllocOptions(
        arena,
        path,
        source_size_max,
        null,
        @alignOf(u8),
        0,
    );
    var count: u32 = 0;
    var tokenizer = std.zig.Tokenizer.init(source);
    while (true) {
        const token = tokenizer.next();
        if (token.tag == .eof or token.tag == .keyword_test) break;
        const literal = token.tag == .string_literal or token.tag == .multiline_string_literal_line;
        if (!literal) continue;
        const text = source[token.loc.start..token.loc.end];
        for ([_][]const u8{ "--as=site", "--as=trial" }) |word| {
            if (std.mem.indexOf(u8, text, word) == null) continue;
            count += 1;
            if (!known(path)) std.debug.print("{s}: a text says `{s}` where nothing says " ++
                "which the database is: write `--as=<site|trial>`\n  {s}\n", .{ path, word, text });
        }
    }
    return count;
}

fn known(path: []const u8) bool {
    for (as_known) |file| {
        if (std.mem.eql(u8, file, path)) return true;
    }
    return false;
}

test "error texts: no text chooses between site and trial for the operator" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();

    var named: u32 = 0;
    var named_unknown: u32 = 0;
    var files_known: u32 = 0;
    for (try paths_list(arena)) |path| {
        if (tests_only(path)) continue;
        const count = try as_named_count(arena, path);
        named += count;
        if (known(path)) {
            // A file in the table for nothing would hide a text put there
            // later.
            try std.testing.expect(count > 0);
            files_known += 1;
        } else {
            named_unknown += count;
        }
    }
    try std.testing.expectEqual(@as(u32, 0), named_unknown);
    try std.testing.expectEqual(@as(u32, as_known.len), files_known);
    // The scan reads the texts: the ones that may say a word are found.
    try std.testing.expect(named >= as_known.len);
}
