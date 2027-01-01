//! Packed files: `ctx.packs`, what the server knows of the files an
//! action's data names; `t.pack_delete`, a handle's; and a worker's own
//! `t.pack` and `t.unpack`, whose bytes go to the store (`store.zig`).
//! (`page.pack` is the page's, `page.zig`.) The rules are the TypeScript
//! SDK's (`packages/ts/src/packs.ts`, `pack.ts`).
//!
//! Whether a name in the data is a file of this server only the server
//! can tell, so it says which are with the CALL: a section of names. Each
//! text of the data that is one of them, whole, is a field of `ctx.packs`
//! of the same name, and every other one is null there:
//!
//!     const photo = ctx.packs.photo orelse return .{ .status = .not_a_photo };

const std = @import("std");
const assert = std.debug.assert;
const stdx = @import("stdx");
const protocol = @import("protocol");

const memory = @import("memory.zig");
const worker = @import("worker.zig");

/// What the server knows of a packed file, all of it from its name.
pub const Pack = struct {
    /// To save in a row.
    name: []const u8,
    /// Its bytes.
    size: u32,
    /// Its ending, as `"jpg"`.
    kind: []const u8,
    /// Whether anybody who has the name may see it.
    public: bool,
};

const prefix = "/engine-pack/";

/// A name's parts, or null for what has not the shape of one:
/// `/engine-pack/<p|v><time: 12 hex>-<random: 32 hex>-<size: 8 hex>-<mac:
/// 32 hex>.<kind>` (`src/dte/pack_name.zig`). Whose it is, the server
/// says, which made it.
pub fn shape(name: []const u8, kind_digits: bool) ?Pack {
    const kind_at = prefix.len + 1 + 12 + 1 + 32 + 1 + 8 + 1 + 32 + 1;
    if (name.len < kind_at + 3 or name.len > kind_at + 4) return null;
    comptime assert(kind_at + 4 == protocol.pack_limits.name_max);
    if (!std.mem.startsWith(u8, name, prefix)) return null;
    var at: usize = prefix.len;
    if (name[at] != 'p' and name[at] != 'v') return null;
    at += 1;
    const size_at = at + 12 + 1 + 32 + 1;
    for ([_]u8{ 12, 32, 8, 32 }, [_]u8{ '-', '-', '-', '.' }) |digits, after| {
        for (name[at..][0..digits]) |digit| switch (digit) {
            '0'...'9', 'a'...'f' => {},
            else => return null,
        };
        at += digits;
        if (name[at] != after) return null;
        at += 1;
    }
    assert(at == kind_at);
    for (name[at..]) |letter| switch (letter) {
        'a'...'z' => {},
        '0'...'9' => if (!kind_digits) return null,
        else => return null,
    };
    return .{
        .name = name,
        .size = std.fmt.parseInt(u32, name[size_at..][0..8], 16) catch unreachable,
        .kind = name[at..],
        .public = name[prefix.len] == 'p',
    };
}

/// Whether a CALL's section of packed files is what the server writes,
/// `[name_len: u8][name]` each; a section that is not is a CALL that was
/// not read.
pub fn section_check(section: []const u8) bool {
    var names = Names{ .section = section };
    var count: u32 = 0;
    while (names.pos < section.len) : (count += 1) {
        const size = section[names.pos];
        const left = section.len - names.pos - 1;
        if (size == 0 or size > protocol.pack_limits.name_max or size > left) {
            memory.refuse(.call_unreadable, "the CALL's packed files: a name of {d} bytes, " ++
                "{d} left", .{ size, left });
            return false;
        }
        const name = names.next().?;
        if (shape(name, true) == null) {
            memory.refuse(.call_unreadable, "the CALL's packed files: \"{s}\" has not the " ++
                "shape of a name", .{name});
            return false;
        }
    }
    if (count > protocol.pack_limits.fields_max) {
        memory.refuse(.call_unreadable, "the CALL's packed files: {d} names; the most is {d}", .{
            count, protocol.pack_limits.fields_max,
        });
        return false;
    }
    return true;
}

/// The names of a section that was checked.
const Names = struct {
    section: []const u8,
    pos: usize = 0,

    fn next(names: *Names) ?[]const u8 {
        if (names.pos == names.section.len) return null;
        const size = names.section[names.pos];
        defer names.pos += 1 + size;

        return names.section[names.pos + 1 ..][0..size];
    }
};

fn text_is(comptime Field: type) bool {
    return Field == []const u8 or Field == ?[]const u8;
}

/// `ctx.packs` for an action's data: a field for each text of the data,
/// the file it names, or null when it names none.
pub fn PacksType(comptime Data: type) type {
    var fields: []const std.builtin.Type.StructField = &.{};
    const none: ?Pack = null;
    for (@typeInfo(Data).@"struct".fields) |field| {
        if (!text_is(field.type)) continue;
        fields = fields ++ [_]std.builtin.Type.StructField{.{
            .name = field.name,
            .type = ?Pack,
            .default_value_ptr = &none,
            .is_comptime = false,
            .alignment = @alignOf(?Pack),
        }};
    }
    return @Type(.{ .@"struct" = .{
        .layout = .auto,
        .fields = fields,
        .decls = &.{},
        .is_tuple = false,
    } });
}

/// `ctx.packs` for `data`, given the section of names the server vouched
/// for in this CALL.
pub fn of(comptime Data: type, data: Data, section: []const u8) PacksType(Data) {
    var packs: PacksType(Data) = .{};
    if (section.len == 0) return packs;
    inline for (@typeInfo(PacksType(Data)).@"struct".fields) |field| {
        const given: ?[]const u8 = @field(data, field.name);
        if (given) |text| {
            var names = Names{ .section = section };
            while (names.next()) |name| {
                if (!std.mem.eql(u8, name, text)) continue;
                @field(packs, field.name) = shape(text, true).?;
                break;
            }
        }
    }
    return packs;
}

/// In a handle: the file of `name` is deleted with this action's save, or
/// not at all. `name` is the whole of a column of a row that the action's
/// prefetch read. A name that was deleted before changes nothing.
pub fn pack_delete(name: []const u8, options: anytype) void {
    comptime {
        const info = @typeInfo(@TypeOf(options));
        if (info != .@"struct" or info.@"struct".fields.len > 0) {
            @compileError("t.pack_delete(name, options): options is `.{}`; this is " ++
                @typeName(@TypeOf(options)));
        }
    }
    if (memory.refused() != null) return;
    if (memory.dispatching == .closed) {
        return memory.refuse(.threw, "t.pack_delete: only a [handle] can delete a file, " ++
            "with what it saves. This call is not inside one: a worker names an action, " ++
            "and that action's handle deletes", .{});
    }
    if (shape(name, true) == null) {
        return memory.refuse(.threw, "t.pack_delete: name is \"{s}\"; it is a file's name " ++
            "as a row holds it (/engine-pack/...), read by this action's prefetch. For a " ++
            "row with no file, ask first: `if (row.photo) |photo| t.pack_delete(photo, " ++
            ".{{}})`", .{name[0..@min(name.len, 120)]});
    }
    var names = Names{ .section = memory.deletes[0..memory.deletes_used] };
    while (names.next()) |before| {
        if (std.mem.eql(u8, before, name)) return;
    }
    const most = protocol.pack_limits.deletes_max;
    if (memory.deletes_count == most) {
        return memory.refuse(.limit, "t.pack_delete: a handle deletes at most {d} files " ++
            "(pack_deletes_max). Delete the rest in further runs: a cron that takes {d} " ++
            "rows at a time", .{ most, most });
    }
    memory.deletes[memory.deletes_used] = @intCast(name.len);
    const target = memory.deletes[memory.deletes_used + 1 ..][0..name.len];
    stdx.copy_disjoint(.exact, u8, target, name);
    memory.deletes_used += @intCast(1 + name.len);
    memory.deletes_count += 1;
}

/// In a worker: keep `bytes` in the store, and give the name to save in a
/// row. Who may see the file is always said: `.public = false` for one
/// that only an action shows (`page.pack`), `.public = true` for one that
/// anybody who has its name may see. One that was refused ends the run
/// there, as failed.
pub fn pack_bytes(bytes: []const u8, options: anytype) []const u8 {
    comptime {
        const words = "t.pack(bytes, options): options is `.{ .type = \"image/jpeg\", " ++
            ".public = false }`";
        const info = @typeInfo(@TypeOf(options));
        if (info != .@"struct") @compileError(words);
        if (!@hasField(@TypeOf(options), "type")) @compileError(words);
        if (!@hasField(@TypeOf(options), "public")) {
            @compileError("t.pack(bytes, options): it is not said who may see the file. " ++
                "Write `.public = false`, for one that only an action of yours shows, or " ++
                "`.public = true`, for one that anybody who has its address may see");
        }
        if (info.@"struct".fields.len != 2) @compileError(words);
    }
    const content_type: []const u8 = options.type;
    const public: bool = options.public;
    return worker.pack("t.pack", bytes, content_type, public);
}

/// In a worker: the file of `name`, whole, at most 16 MiB, in the run's
/// memory. One that was refused ends the run there, as failed.
pub fn unpack(name: []const u8, options: anytype) []const u8 {
    comptime options_none("t.unpack(name, options)", @TypeOf(options));
    return worker.unpack("t.unpack", name);
}

fn options_none(comptime call: []const u8, comptime Options: type) void {
    const info = @typeInfo(Options);
    if (info != .@"struct" or info.@"struct".fields.len > 0) {
        @compileError(call ++ ": options is `.{}`; this is " ++ @typeName(Options));
    }
}
