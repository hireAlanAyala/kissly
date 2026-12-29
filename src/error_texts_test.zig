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
const folders = [_][]const u8{ "src", "src/framework" };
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

test "error texts: what a start and a command can say is the golden file" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();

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

    var said: std.ArrayListUnmanaged(u8) = .empty;
    var count: u32 = 0;
    for (paths.items) |path| count += try file_write(said.writer(arena), arena, path);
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
