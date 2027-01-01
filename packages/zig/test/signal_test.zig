//! A signal's first value the server gives, as the build's own call
//! encodes it: TypeScript's bytes (`signalValue`), at any placeholder.

const std = @import("std");
const testing = std.testing;
const adapter = @import("adapter");

const memory = adapter.memory;
const signal_value = adapter.signal.value;

test "a signal's first value is its JSON, and ends no script, whatever the placeholder" {
    defer memory.clear();

    var buffer: [256]u8 = undefined;
    const id: u128 = 0xa001;
    const name: []const u8 = "</script>\"\u{2028}";
    const printed = try std.fmt.bufPrint(&buffer, "{s} {d} {} {any} {s} {s}", .{
        signal_value(name, "name"),
        signal_value(@as(u32, 3), "count"),
        signal_value(true, "open"),
        signal_value(@as(f64, 0.5), "part"),
        signal_value(id, "id"),
        signal_value("", "none"),
    });
    try testing.expectEqualStrings("\"\\u003c/script>\\\"\\u2028\" 3 true 0.5 " ++
        "\"0000000000000000000000000000a001\" \"\"", printed);
    try testing.expect(memory.refused() == null);
}

test "a first value no signal holds refuses the request, in the signal's name" {
    const id: ?u128 = null;
    _ = signal_value(id, "chosen");
    try refused_expect("sig chosen: its first value is null");
    _ = signal_value(std.math.nan(f64), "part");
    try refused_expect("part");
    _ = signal_value(@as(u64, 1 << 53), "count");
    try refused_expect("count");
    _ = signal_value(@as([]const u8, "\xff"), "name");
    try refused_expect("name");
}

fn refused_expect(part: []const u8) !void {
    defer memory.clear();

    const refusal = memory.refused() orelse return error.TestNotRefused;
    errdefer std.debug.print("{s}\n", .{refusal.text()});
    try testing.expect(std.mem.indexOf(u8, refusal.text(), part) != null);
}
