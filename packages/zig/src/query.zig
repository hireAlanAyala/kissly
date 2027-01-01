//! A request's text as an action reads it, and its query's parameters.
//!
//! Two steps, the protocol's: the request's raw bytes are read as UTF-8;
//! then, in each name and value of the query, `+` is a space and `%XX`
//! the byte it names, and the bytes that gives are read as UTF-8 the same
//! way. So a raw C3 with `%a9` after it is two characters replaced, and
//! never one that both make together. What is no UTF-8 becomes U+FFFD,
//! one for each longest start of a character (WHATWG, "UTF-8 decoder").
//!
//! A query of ASCII alone is read by the server's own reader
//! (`src/dte/query_string.zig`), which leaves any other to the adapter.

const std = @import("std");
const assert = std.debug.assert;
const protocol = @import("protocol");

const memory = @import("memory.zig");

/// `bytes` as UTF-8: themselves when they are, else a copy with what is
/// not replaced. Empty when that was refused.
pub fn text_utf8(bytes: []const u8) []const u8 {
    if (std.unicode.utf8ValidateSlice(bytes)) return bytes;
    // `fmtUtf8` is the WHATWG decoder.
    const size = std.fmt.count("{}", .{std.unicode.fmtUtf8(bytes)});
    const text = memory.allocator().alloc(u8, size) catch {
        memory.refuse_full();
        return "";
    };
    return std.fmt.bufPrint(text, "{}", .{std.unicode.fmtUtf8(bytes)}) catch unreachable;
}

/// A request's target: its path, and what is after its first `?`, empty
/// when there is none.
pub fn target_split(target: []const u8) struct { path: []const u8, query: []const u8 } {
    const at = std.mem.indexOfScalar(u8, target, '?') orelse {
        return .{ .path = target, .query = "" };
    };
    return .{ .path = target[0..at], .query = target[at + 1 ..] };
}

/// The value of the first part of `query` (what is after the target's
/// first `?`) named `name`, decoded; null when there is none, or when it
/// was refused.
pub fn param_read(query: []const u8, name: []const u8) ?[]const u8 {
    // Decoded, a value is never longer than its query.
    const buffer = memory.allocator().alloc(u8, query.len) catch {
        memory.refuse_full();
        return null;
    };
    return switch (protocol.query_string.param_read(query, name, buffer)) {
        .absent => null,
        .value => |value| value,
        .unreadable => param_read_text(text_utf8(query), name),
    };
}

/// The same, of a query with characters that are not ASCII.
fn param_read_text(query: []const u8, name: []const u8) ?[]const u8 {
    if (memory.refused() != null) return null;
    const buffer = memory.allocator().alloc(u8, query.len) catch {
        memory.refuse_full();
        return null;
    };
    const text = if (query.len > 0 and query[0] == '?') query[1..] else query;
    var parts = std.mem.splitScalar(u8, text, '&');
    while (parts.next()) |part| {
        if (part.len == 0) continue;
        const equals = std.mem.indexOfScalar(u8, part, '=') orelse part.len;
        // `name` is ASCII, and what is replaced is not: the bytes before
        // the second step are compared.
        if (!std.mem.eql(u8, percent_decode(part[0..equals], buffer), name)) continue;
        const value = part[@min(equals + 1, part.len)..];
        return text_utf8(percent_decode(value, buffer));
    }
    return null;
}

/// `encoded` with `+` a space and `%XX` the byte it names, in `buffer`; a
/// `%` with no two hex digits after it is itself.
fn percent_decode(encoded: []const u8, buffer: []u8) []const u8 {
    assert(buffer.len >= encoded.len);
    var size: usize = 0;
    var pos: usize = 0;
    // Each turn takes a byte at least, and gives one.
    while (pos < encoded.len) : (size += 1) {
        const escaped = encoded[pos] == '%' and encoded.len - pos > 2 and
            std.ascii.isHex(encoded[pos + 1]) and std.ascii.isHex(encoded[pos + 2]);
        if (escaped) {
            buffer[size] = std.fmt.parseInt(u8, encoded[pos + 1 ..][0..2], 16) catch unreachable;
            pos += 3;
        } else {
            buffer[size] = if (encoded[pos] == '+') ' ' else encoded[pos];
            pos += 1;
        }
    }
    assert(size <= encoded.len);
    return buffer[0..size];
}
