//! A request's reference and its new visitor, given from outside: the
//! header `kissly benchmark` adds to every request it forwards and
//! plays, and how a server reads it.
//!
//!     Benchmark-Reference: <32 hex digits reference><32 hex digits visitor>
//!
//! A server draws a reference for each operation, and a visitor for each
//! browser it has not seen: the handlers' `random` follows from the first
//! (`handler_random.zig`) and the cookie names the second. A benchmark
//! plays a developer's requests again on a fresh copy of the rows, and
//! they must draw there what they drew before: the code of a sign-in, an
//! id from `random`. So its servers take both from this header.
//!
//! It is a door, and it is shut on every server a person reaches. With
//! it open, whoever sends a request chooses its random values: the same
//! reference sent twice draws the code that was mailed to someone else.
//! So a server takes the header only when all of these hold
//! (`ServerFailuresType.references_give`, and asserted where each value
//! is taken):
//!
//! - it was started with `--development`;
//! - its key is the published development key (`auth.key_development`),
//!   with which anyone signs a cookie as anyone already, so the door
//!   opens nothing that is not open; a server without `--development`
//!   refuses to start with that key (`start_refusal.key_refused`);
//! - it was told to, over the admin socket, since it started: no flag,
//!   no variable and nothing in the database turns it on, so a copied
//!   start line cannot carry it.
//!
//! A server that does not take the header never looks for it: the parser
//! reads it as any header it does not know.
//!
//! The design: `docs/internal/decision-user-benchmark.md`, "The door".

const std = @import("std");
const assert = std.debug.assert;

pub const header_name = "Benchmark-Reference";

/// The two values, as hex digits.
const value_size = 64;

/// The header's line, with its end.
pub const line_size = header_name.len + ": ".len + value_size + "\r\n".len;

pub const Given = struct {
    /// Never zero: zero is an idle slot's (`reference_take`).
    reference: u128,
    /// Never zero: zero is nobody.
    visitor: u128,
};

/// The header's line for `given`.
pub fn line_write(buffer: *[line_size]u8, given: Given) []const u8 {
    assert(given.reference != 0);
    assert(given.visitor != 0);
    const line = std.fmt.bufPrint(buffer, header_name ++ ": {x:0>32}{x:0>32}\r\n", .{
        given.reference, given.visitor,
    }) catch unreachable;
    assert(line.len == line_size);
    return line;
}

/// Whether a header's line, without its end, is this header's, whatever
/// it says.
pub fn line_named(line: []const u8) bool {
    if (line.len < header_name.len + 1) return false;
    if (line[header_name.len] != ':') return false;
    return std.ascii.eqlIgnoreCase(line[0..header_name.len], header_name);
}

/// What the request whose bytes begin `request` was given: its head is
/// read to the empty line. Null when it has no such header, has it
/// twice, or has one that is not 64 hex digits of two values that are
/// not zero: the server then draws its own, as for any request.
/// Bounded by the head, which the parser held to `http.max_header_size`.
pub fn read(request: []const u8) ?Given {
    var found: ?Given = null;
    var lines = std.mem.splitSequence(u8, request, "\r\n");
    // The request's line.
    _ = lines.first();
    while (lines.next()) |line| {
        if (line.len == 0) break;
        if (!line_named(line)) continue;
        if (found != null) return null;
        found = value_read(std.mem.trim(u8, line[header_name.len + 1 ..], " \t")) orelse
            return null;
    }
    return found;
}

fn value_read(value: []const u8) ?Given {
    if (value.len != value_size) return null;
    // `parseInt` takes a sign and underscores: digits only.
    for (value) |digit| {
        if (!std.ascii.isHex(digit)) return null;
    }
    const reference = std.fmt.parseInt(u128, value[0..32], 16) catch unreachable;
    const visitor = std.fmt.parseInt(u128, value[32..], 16) catch unreachable;
    if (reference == 0 or visitor == 0) return null;
    return .{ .reference = reference, .visitor = visitor };
}

const testing = std.testing;

test "reference given: the line written is the line read" {
    var buffer: [line_size]u8 = undefined;
    const given: Given = .{ .reference = 0xabc, .visitor = std.math.maxInt(u128) };
    const line = line_write(&buffer, given);
    try testing.expectEqualStrings("Benchmark-Reference: " ++ "0" ** 29 ++ "abc" ++
        "f" ** 32 ++ "\r\n", line);
    try testing.expect(line_named(line[0 .. line.len - 2]));

    var request_buffer: [256]u8 = undefined;
    const request = try std.fmt.bufPrint(&request_buffer, "POST /orders HTTP/1.1\r\n" ++
        "Host: a\r\n{s}Content-Length: 2\r\n\r\n{{}}", .{line});
    try testing.expectEqual(given, read(request).?);
}

test "reference given: what is no reference" {
    const value = "1" ** 64;
    const head = "GET / HTTP/1.1\r\nHost: a\r\n";
    // Any case of the name, and blanks about the value.
    try testing.expect(read(head ++ "benchmark-reference:\t" ++ value ++ " \r\n\r\n") != null);
    for ([_][]const u8{
        head ++ "\r\n",
        // In the body, and in the request's line.
        head ++ "\r\nBenchmark-Reference: " ++ value ++ "\r\n\r\n",
        "GET /Benchmark-Reference: " ++ value ++ " HTTP/1.1\r\n\r\n",
        // Twice, also when both say the same.
        head ++ ("Benchmark-Reference: " ++ value ++ "\r\n") ** 2 ++ "\r\n",
        // Too short, too long, not hex, a sign, and each value zero.
        head ++ "Benchmark-Reference: " ++ "1" ** 63 ++ "\r\n\r\n",
        head ++ "Benchmark-Reference: " ++ "1" ** 65 ++ "\r\n\r\n",
        head ++ "Benchmark-Reference: " ++ "g" ** 64 ++ "\r\n\r\n",
        head ++ "Benchmark-Reference: +" ++ "1" ** 63 ++ "\r\n\r\n",
        head ++ "Benchmark-Reference: " ++ "0" ** 32 ++ "1" ** 32 ++ "\r\n\r\n",
        head ++ "Benchmark-Reference: " ++ "1" ** 32 ++ "0" ** 32 ++ "\r\n\r\n",
        // Another header that begins the same.
        head ++ "Benchmark-References: " ++ value ++ "\r\n\r\n",
        "",
    }) |request| {
        errdefer std.debug.print("\nread as one: {s}\n", .{request});
        try testing.expectEqual(null, read(request));
    }
}
