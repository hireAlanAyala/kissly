//! Where the application is that keeps the record of builds
//! (`compile_record.zig`): `zig build compiler-app -- --record` says it, and each
//! build asks. Its own file, as who says it has nothing of the scan in it.

const std = @import("std");
const assert = std.debug.assert;

const facts = @import("compile").facts;

/// `compiler-<id>`, a folder of the cache (`compiler_app.zig`).
pub const Id = [32]u8;
pub const app_prefix = "compiler-";

/// The file of the cache that names the application which keeps the record,
/// for the Kissly whose facts it takes: another's would refuse each build.
pub fn pointer_name() [app_prefix.len + "record-".len + 16]u8 {
    var name: [app_prefix.len + "record-".len + 16]u8 = undefined;
    _ = std.fmt.bufPrint(&name, app_prefix ++ "record-{x:0>16}", .{
        facts.made_by(),
    }) catch unreachable; // 63 bits.
    return name;
}

/// Have the builds of every project that uses this cache be kept by the
/// application in `compiler-<id>`.
pub fn pointer_write(cache: std.fs.Dir, id: Id) !void {
    assert(id_valid(&id));
    var file = try cache.atomicFile(&pointer_name(), .{});
    defer file.deinit();

    try file.file.writeAll(&id);
    try file.finish();
}

/// The application that keeps the record, or null: none was built for it, or
/// it is gone.
pub fn pointer_read(cache: std.fs.Dir) ?Id {
    var buffer: [@sizeOf(Id) + 1]u8 = undefined;
    const text = cache.readFile(&pointer_name(), &buffer) catch return null;
    if (text.len != @sizeOf(Id)) return null;
    const id: Id = text[0..@sizeOf(Id)].*;
    if (!id_valid(&id)) return null;
    cache.access(app_prefix ++ id, .{}) catch return null;
    return id;
}

pub fn id_valid(text: []const u8) bool {
    if (text.len != @sizeOf(Id)) return false;
    for (text) |byte| switch (byte) {
        '0'...'9', 'a'...'f' => {},
        else => return false,
    };
    return true;
}

const testing = std.testing;

test "compile record place: an application is named, and one that is gone is none" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const id: Id = "0123456789abcdef0123456789abcdef".*;
    try testing.expectEqual(null, pointer_read(tmp.dir));
    try pointer_write(tmp.dir, id);
    try testing.expectEqual(null, pointer_read(tmp.dir));
    try tmp.dir.makeDir(app_prefix ++ id);
    try testing.expectEqualStrings(&id, &pointer_read(tmp.dir).?);
    // Another's word, half a word, and one that would lead out of the cache.
    for ([_][]const u8{ "", id[0..31], id ++ "\n", "../" ++ id[0..29], "A" ++ id[0..31] }) |text| {
        try tmp.dir.writeFile(.{ .sub_path = &pointer_name(), .data = text });
        try testing.expectEqual(null, pointer_read(tmp.dir));
    }
}
