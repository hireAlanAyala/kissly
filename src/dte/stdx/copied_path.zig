//! The developer's own path in place of a copy's. Its test is in
//! `panic_test.zig`.
//!
//! A project's actions written in Zig are compiled from a copy of its
//! `src/` and `plugins/`, in the build's cache, so the compiler and a panic's stack name
//! the copy, which nobody edits:
//!
//!     /home/ada/.cache/kissly/zig-cache/o/05aa96d273692aa3ee15e9b1b28100bd/src/add_vote.zig:37:7
//!     src/add_vote.zig:37:7
//!
//! The lines are the same: the build changes none (`annotation_client.zig`).

const std = @import("std");
const assert = std.debug.assert;

/// The name of a folder in the compiler's cache: a hash in hex.
const hash_len = 32;

/// The project's folders a copy holds.
const folders = [_][]const u8{ "src/", "plugins/" };

/// Write `text`, with each path of a copy as the developer's own.
pub fn write(writer: anytype, text: []const u8) !void {
    var written: usize = 0;
    var at: usize = 0;
    // Each turn goes past what it found.
    while (std.mem.indexOfPos(u8, text, at, "/o/")) |found| {
        const hash_start = found + "/o/".len;
        at = hash_start;
        const own = hash_start + hash_len + 1;
        if (own > text.len) continue;
        for (folders) |folder| {
            if (std.mem.startsWith(u8, text[own..], folder)) break;
        } else continue;
        if (text[own - 1] != '/') continue;
        for (text[hash_start..][0..hash_len]) |char| {
            if (!std.ascii.isHex(char)) break;
        } else {
            const start = path_start(text, written, found);
            try writer.writeAll(text[written..start]);
            written = own;
            at = own;
        }
    }
    assert(written <= text.len);
    try writer.writeAll(text[written..]);
}

/// Where the path begins that has a slash at `within`: the first slash
/// after a space, a quote or a colour.
fn path_start(text: []const u8, from: usize, within: usize) usize {
    assert(from <= within);
    assert(text[within] == '/');
    const before = std.mem.lastIndexOfAny(u8, text[from..within], " \t\n\"'`(=\x1b");
    const start = if (before) |index| from + index + 1 else from;
    return std.mem.indexOfScalarPos(u8, text, start, '/').?;
}
