//! Nothing a lifecycle is given still holds an earlier request, and none of it
//! can be written on where the next request reads. TypeScript's two
//! contexts are one object each for the life of its process, so a field
//! put on one was found by the next request; here is the same question,
//! for what an action in Zig is given.
//!
//! What stays possible is outside what a lifecycle is given: a `var` outside
//! the functions, and `@constCast`. The README says so.

const std = @import("std");
const assert = std.debug.assert;
const testing = std.testing;
const protocol = @import("protocol");
const adapter = @import("adapter");
const t = @import("kissly");
const app = @import("actions").actions;

const bytes = @import("bytes.zig");
const pipe_test = @import("pipe_test.zig");
const Bytes = bytes.Bytes;

const wire = protocol.wire;

/// The first pointer in `Given` that what it points at can be written
/// through, by the names of the fields it is in; null when there is none.
fn writable(comptime Given: type) ?[]const u8 {
    return switch (@typeInfo(Given)) {
        .pointer => |info| if (!info.is_const) "a pointer" else writable(info.child),
        .optional => |info| writable(info.child),
        .array => |info| writable(info.child),
        .@"struct" => |info| for (info.fields) |field| {
            if (writable(field.type)) |inner| break field.name ++ ": " ++ inner;
        } else null,
        .@"union" => |info| for (info.fields) |field| {
            if (writable(field.type)) |inner| break field.name ++ ": " ++ inner;
        } else null,
        .void, .bool, .int, .float, .@"enum" => null,
        else => @compileError("what a lifecycle is given holds a " ++ @typeName(Given)),
    };
}

test "nothing a lifecycle is given can be written through, to where the next request reads" {
    comptime {
        assert(writable([]u8) != null);
        assert(writable(struct { a: ?[2]struct { b: *u8 } }) != null);
        assert(writable(struct { a: []const u8 }) == null);
        var given: u32 = 0;
        @setEvalBranchQuota(10_000);
        var functions: u32 = 0;
        for (@typeInfo(app).@"struct".decls) |action| {
            const lifecycles = @field(app, action.name);
            for (@typeInfo(lifecycles).@"struct".decls) |lifecycle| {
                const Lifecycle = @TypeOf(@field(lifecycles, lifecycle.name));
                // `unasked` is no function: the contexts of an action that
                // runs with no visitor.
                if (@typeInfo(Lifecycle) != .@"fn") continue;
                functions += 1;
                for (@typeInfo(Lifecycle).@"fn".params) |parameter| {
                    given += 1;
                    // What it does write on is made for its CALL
                    // (`adapter.zig`), and no pointer in it leads to what
                    // is not.
                    const Given = switch (parameter.type.?) {
                        *t.Storage => t.Storage,
                        *t.Db => t.Db,
                        *t.Page => t.Page,
                        *t.ReadDb => t.ReadDb,
                        else => |Other| Other,
                    };
                    const where = writable(Given) orelse continue;
                    @compileError(lifecycle.name ++ " of ." ++ action.name ++ " is given a " ++
                        @typeName(Given) ++ ", which can be written through: " ++ where);
                }
            }
        }
        // Two to each lifecycle, and to a worker.
        assert(given == functions * 2);
        assert(functions > @typeInfo(app).@"struct".decls.len);
        assert(given > 0);
    }
}

/// Answers a CALL as an adapter does, and looks past its bytes: at the
/// rest of the buffer it is in, and at the one it answers in.
const Looking = struct {
    var calls: u32 = 0;
    var found: u32 = 0;

    pub fn answer(
        name: []const u8,
        request_id: u64,
        args: []const u8,
        out: *[wire.frame_max]u8,
    ) []const u8 {
        const header_size = 1 + 8 + 2 + name.len;
        const after = args.ptr[args.len .. wire.frame_max - header_size];
        calls += 1;
        for ([_][]const u8{ after, out }) |buffer| {
            for (buffer) |byte| found += @intFromBool(byte != 0);
        }
        // Another answer than any adapter's, as long as what was asked.
        out[0] = @intFromEnum(wire.CallTag.result);
        std.mem.writeInt(u64, out[1..9], request_id, .big);
        @memset(out[9..][0 .. args.len + 1], 0x11);
        return out[0 .. 9 + args.len + 1];
    }
};

test "what is after a CALL's bytes, and where it is answered, holds nothing of the one before" {
    // Files and not pipes: one thread writes every CALL and then serves
    // them, and how much a pipe holds is the machine's.
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const input = try tmp.dir.createFile("calls", .{ .read = true });
    defer input.close();

    const output = try tmp.dir.createFile("answers", .{});
    defer output.close();

    var frame: Bytes = .{};
    const secret: [9_000]u8 = @splat('s');
    const sizes = [_]usize{ secret.len, 40, 0, 300, 1 };
    for (sizes) |size| {
        pipe_test.call_frame(&frame, 1, "handle_render", secret[0..size]);
        var length: [4]u8 = undefined;
        std.mem.writeInt(u32, &length, @intCast(frame.used), .little);
        try input.writeAll(&length);
        try input.writeAll(frame.slice());
    }
    try input.seekTo(0);
    Looking.calls = 0;
    Looking.found = 0;
    try adapter.replay_pipe.serve(Looking, input, output);
    try testing.expectEqual(sizes.len, Looking.calls);
    try testing.expectEqual(0, Looking.found);
}
