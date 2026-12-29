//! Takes the folders of whoever built a program out of it.
//!
//! A program that is handed out (`tiger-web`, and the server a project
//! builds) says where it stopped by file and line, which the compiler
//! writes into its debugging data by the files' whole paths: the
//! builder's home folder, and so their name, 111 times in a `tiger-web`
//! given to someone (2026-12-28). Zig 0.14.1 has no option that writes
//! them otherwise, and without the debugging data a failure is said with
//! addresses alone. So the finished file is changed: in the place of a
//! folder's path stands a name that is nobody's, filled up with slashes to
//! the same size, which as a path means the same. Nothing moves, so
//! nothing else in the file changes.
//!
//!     /home/ada/.cache/tigerweb/source-1f2e/src/main.zig
//!     /kissly//////////////////////////////src/main.zig
//!
//! Only ELF, Linux's: the kernel of a Mac refuses a program changed after
//! it was signed, and what is handed out runs on Linux.

const std = @import("std");
const assert = std.debug.assert;
const elf = std.elf;

pub const Folder = struct {
    /// Absolute, with no slash at its end. Others are passed over.
    path: []const u8,
    /// Begins with a slash, and is cut when the path is shorter.
    name: []const u8,
    /// Not in what the program itself reads: the path is one that a text
    /// of its own may hold, as `/var/lib` is in the help.
    debugging_only: bool = false,
};

/// Write `folders` out of `program`, a whole ELF file. A folder that is in
/// another comes before it.
pub fn neutralize(program: []u8, folders: []const Folder) error{NotElf}!void {
    if (program.len < @sizeOf(elf.Elf64_Ehdr)) return error.NotElf;
    const header: *align(1) const elf.Elf64_Ehdr = @ptrCast(program.ptr);
    if (!std.mem.eql(u8, header.e_ident[0..4], elf.MAGIC)) return error.NotElf;
    if (header.e_ident[elf.EI_CLASS] != elf.ELFCLASS64) return error.NotElf;
    if (header.e_shentsize != @sizeOf(elf.Elf64_Shdr)) return error.NotElf;

    const sections_size = @as(u64, header.e_shnum) * header.e_shentsize;
    if (header.e_shoff > program.len) return error.NotElf;
    if (sections_size > program.len - header.e_shoff) return error.NotElf;
    const section_first: [*]align(1) const elf.Elf64_Shdr = @ptrCast(program[header.e_shoff..]);
    for (section_first[0..header.e_shnum]) |section| {
        // Holds no bytes of the file.
        if (section.sh_type == elf.SHT_NOBITS) continue;
        if (section.sh_offset > program.len) return error.NotElf;
        if (section.sh_size > program.len - section.sh_offset) return error.NotElf;
        const loaded = section.sh_flags & elf.SHF_ALLOC != 0;
        const bytes = program[section.sh_offset..][0..section.sh_size];
        for (folders) |folder| {
            // A path of one part, `/src` in a container, names nobody, and
            // may be in a text of the program's own.
            if (std.mem.lastIndexOfScalar(u8, folder.path, '/') orelse 0 == 0) continue;
            // What the program itself reads: C's `__FILE__` is there.
            if (loaded and folder.debugging_only) continue;
            replace(bytes, folder);
        }
    }
}

fn replace(bytes: []u8, folder: Folder) void {
    assert(folder.name[0] == '/');
    if (!std.fs.path.isAbsolute(folder.path)) return;
    if (std.mem.endsWith(u8, folder.path, "/")) return; // The root, too.
    var start: usize = 0;
    // Each turn goes past what it found.
    while (std.mem.indexOfPos(u8, bytes, start, folder.path)) |found| {
        start = found + folder.path.len;
        // `/home/ada` is not in `/home/adam`.
        if (start < bytes.len and bytes[start] != '/' and bytes[start] != 0) continue;
        const path = bytes[found..start];
        const name = folder.name[0..@min(folder.name.len, path.len)];
        for (path, 0..) |*byte, index| byte.* = if (index < name.len) name[index] else '/';
    }
}

const testing = std.testing;

test "neutral paths: the folders of whoever built it, and nothing else, at the same size" {
    const debugging = "\x00/home/ada/x/src/main.zig\x00/home/ada\x00/home/adam/x" ++
        "\x00/var/lib/a\x00/app/a";
    const loaded = "at /home/ada/x/query.c:1 /home/adam /var/lib/a /app/a";
    // A header, two sections' headers, and what is in them.
    var program: [512]u8 align(8) = @splat(0);
    const sections_offset = @sizeOf(elf.Elf64_Ehdr);
    const debugging_offset = sections_offset + 2 * @sizeOf(elf.Elf64_Shdr);
    const loaded_offset = debugging_offset + debugging.len;
    const header: *elf.Elf64_Ehdr = @ptrCast(&program);
    header.e_ident[0..4].* = elf.MAGIC.*;
    header.e_ident[elf.EI_CLASS] = elf.ELFCLASS64;
    header.e_shentsize = @sizeOf(elf.Elf64_Shdr);
    header.e_shnum = 2;
    header.e_shoff = sections_offset;
    const sections: *[2]elf.Elf64_Shdr = @ptrCast(@alignCast(program[sections_offset..].ptr));
    sections[0].sh_type = elf.SHT_PROGBITS;
    sections[0].sh_offset = debugging_offset;
    sections[0].sh_size = debugging.len;
    sections[1].sh_type = elf.SHT_PROGBITS;
    sections[1].sh_flags = elf.SHF_ALLOC;
    sections[1].sh_offset = loaded_offset;
    sections[1].sh_size = loaded.len;
    program[debugging_offset..][0..debugging.len].* = debugging.*;
    program[loaded_offset..][0..loaded.len].* = loaded.*;

    try neutralize(&program, &.{
        .{ .path = "/home/ada/x", .name = "/kissly" },
        .{ .path = "/home/ada", .name = "/home" },
        .{ .path = "/var/lib", .name = "/project", .debugging_only = true },
        // Each of these may be in a text of the program's own.
        .{ .path = "/app", .name = "/project" },
        .{ .path = "/", .name = "/home" },
        .{ .path = "", .name = "/home" },
    });
    try testing.expectEqualStrings(
        "\x00/kissly/////src/main.zig\x00/home////\x00/home/adam/x\x00/project/a\x00/app/a",
        program[debugging_offset..][0..debugging.len],
    );
    try testing.expectEqualStrings(
        "at /kissly/////query.c:1 /home/adam /var/lib/a /app/a",
        program[loaded_offset..][0..loaded.len],
    );

    // A file that is cut, or another format's, is said to be, and not read.
    try testing.expectError(error.NotElf, neutralize(program[0..10], &.{}));
    try testing.expectError(error.NotElf, neutralize(program[0..loaded_offset], &.{}));
    program[0] = 'M';
    try testing.expectError(error.NotElf, neutralize(&program, &.{}));
}
