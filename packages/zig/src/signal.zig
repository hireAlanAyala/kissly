//! A signal's first value the server gives, `sig title = {s};` in a
//! print's format: the encoder for a script. No action calls it. The build
//! writes the call round the value, in the copy of the file that is
//! compiled (`src/client_build.zig`, `encode`), with the signal's name.
//! It is TypeScript's `signalValue` (`packages/ts/src/items.ts`), and
//! writes the same bytes.

const std = @import("std");
const assert = std.debug.assert;

const json = @import("json.zig");
const memory = @import("memory.zig");
const page = @import("page.zig");

/// The JSON of a value, on one line, without a `<`: what the print
/// writes for it, whatever its placeholder says of a text or a number.
pub const Encoded = struct {
    text: []const u8,

    pub fn format(
        encoded: Encoded,
        comptime _: []const u8,
        _: std.fmt.FormatOptions,
        writer: anytype,
    ) !void {
        try writer.writeAll(encoded.text);
    }
};

/// A text's byte takes at most six: `\u003c`.
const escaped_size_max = 6;

pub fn value(given: anytype, comptime name: []const u8) Encoded {
    const Given = @TypeOf(given);
    if (comptime !page.signal_is(Given)) {
        @compileError("sig " ++ name ++ ": its first value is a " ++ @typeName(Given) ++
            "; a signal is a bool, a number, text or an id");
    }
    if (@inComptime()) @compileError("sig " ++ name ++ ": its first value is known when the " ++
        "page is compiled; write it in the script: `sig " ++ name ++ " = 1;`");
    if (Given == ?u128 and given == null) {
        memory.refuse(.threw, "sig {s}: its first value is null; a signal is a bool, a " ++
            "number, text or an id", .{name});
        return .{ .text = "null" };
    }
    const size = if (comptime page.text_is(Given))
        given.len * escaped_size_max + 2
    else
        json.float_size_max + 2;
    const values = memory.allocator();
    const buffer = values.alloc(u8, size) catch {
        memory.refuse_full();
        return .{ .text = "null" };
    };
    var writer: json.Writer = .{
        .audience = .browser,
        .buffer = buffer,
        .what = "a signal's first value",
    };
    writer.value(given, name, 0) catch {
        assert(memory.refused() != null);
        return .{ .text = "null" };
    };
    assert(writer.used <= buffer.len);
    // Nothing else was asked for since: what is left over is given back.
    _ = values.resize(buffer, writer.used);
    return .{ .text = buffer[0..writer.used] };
}
