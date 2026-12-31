//! The names the core's archive shows to the program it is linked into
//! (`libsidecar_core.a`, `build_core` in build.zig), counted: run by
//! `zig build test-transfer` with the archive it tests.
//!
//! A static library is linked into another program's own names. Every
//! global name it defines is that program's from then on: an archive
//! that carried the compiler's support code gave its host a `memcpy`, a
//! `sin` and, on ARM, a stack guard that is a constant, in place of the
//! C library's, and nothing said so. So the archive defines the
//! `sidecar_*` functions of `sidecar_core.exported` and no other global
//! name, weak ones too, and needs from its host the four names the
//! header says (`needed`) and no other.
//!
//! The TypeScript SDK's native addon (`shm.node`, `build_native_addon`)
//! holds the same core, linked into a shared object, and is held to the
//! same rule by `--addon`: beside the core's functions it shows the
//! three names Node and the SDK load it by (`addon_names`), and it has
//! no copy routine of its own. `memcpy` and `memset` must be among the
//! names it needs: with one of its own inside (the compiler's support
//! code brings a slow one), every copy of a CALL and of an answer would
//! use that, and the file would not ask the C library for it. Run by
//! `zig build native-addon` on each file it makes.
//!
//! It reads the archive itself (the `ar` format and each ELF object's
//! symbol table): no tool of the machine's is asked, so the check is the
//! same wherever the build runs, for whichever target it built.
//!
//! Usage: archive_names <archive>, or archive_names --addon <shm.node>.
//! Exit 0, or 1 with each name that is wrong.

const std = @import("std");
const assert = std.debug.assert;
const elf = std.elf;
const sidecar_core = @import("sidecar_core.zig");

/// What the library takes from the program's C library
/// (`sidecar_core.zig`, "What it links, and what it shows").
const needed = [_][]const u8{ "environ", "getauxval", "memcpy", "memset" };

const prefix = "sidecar_";

/// What the addon shows beside the core: Node's two names for loading
/// it, and the one function the SDK's markup calls.
const addon_names = [_][]const u8{
    "napi_register_module_v1",
    "node_api_module_get_api_version_v1",
    "markup_control_held",
};

/// The copy routines the addon takes from the C library and never holds.
const addon_copies = [_][]const u8{ "memcpy", "memset" };

/// The archive is a megabyte; one a hundred times that is not ours.
const archive_size_max = 128 * 1024 * 1024;

const Kind = enum { defined, undefined };

const Found = struct {
    /// How often each exported function is defined: once.
    defined: [sidecar_core.exported.len]u32 = @splat(0),
    wrong: u32 = 0,
    objects: u32 = 0,
    /// The addon, not the archive: its other names, and what it needs is
    /// Node's and the C library's, held only to the copies.
    addon: bool = false,
    copies_needed: [addon_copies.len]bool = @splat(false),

    fn name(found: *Found, text: []const u8, kind: Kind) void {
        const stderr = std.io.getStdErr().writer();
        switch (kind) {
            .defined => {
                if (std.mem.startsWith(u8, text, prefix)) {
                    for (sidecar_core.exported, &found.defined) |exported, *count| {
                        if (std.mem.eql(u8, text[prefix.len..], exported)) {
                            count.* += 1;
                            return;
                        }
                    }
                }
                if (found.addon) {
                    for (addon_names) |allowed| {
                        if (std.mem.eql(u8, text, allowed)) return;
                    }
                }
                found.wrong += 1;
                stderr.print("archive_names: the archive defines {s}: the program it is " ++
                    "linked into gets that name\n", .{text}) catch {};
            },
            .undefined => {
                if (found.addon) {
                    for (addon_copies, &found.copies_needed) |copy, *is_needed| {
                        if (std.mem.eql(u8, text, copy)) is_needed.* = true;
                    }
                    return;
                }
                for (needed) |allowed| {
                    if (std.mem.eql(u8, text, allowed)) return;
                }
                found.wrong += 1;
                stderr.print("archive_names: the archive needs {s}, which the header does " ++
                    "not say a program gives it\n", .{text}) catch {};
            },
        }
    }
};

pub fn main() !void {
    var arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
    defer arena.deinit();

    const allocator = arena.allocator();
    const args = try std.process.argsAlloc(allocator);
    const addon = args.len == 3 and std.mem.eql(u8, args[1], "--addon");
    if (args.len != 2 and !addon) {
        fatal("usage: archive_names <archive>, or archive_names --addon <shm.node>", .{});
    }
    const path = args[args.len - 1];
    const bytes = std.fs.cwd().readFileAlloc(allocator, path, archive_size_max) catch |err| {
        fatal("{s}: {s}", .{ path, @errorName(err) });
    };

    var found: Found = .{ .addon = addon };
    if (addon) {
        // A shared object: the names it shows and needs are its dynamic
        // table's, which is all that is left in a stripped file.
        try object_read(bytes, &found, elf.SHT_DYNSYM);
        for (addon_copies, found.copies_needed) |copy, is_needed| {
            if (is_needed) continue;
            found.wrong += 1;
            std.io.getStdErr().writer().print("archive_names: the addon does not take {s} " ++
                "from the C library: it has a copy routine of its own\n", .{copy}) catch {};
        }
    } else {
        try archive_read(bytes, &found);
        if (found.objects == 0) fatal("{s}: no object in it", .{path});
    }
    for (sidecar_core.exported, found.defined) |exported, count| {
        if (count == 1) continue;
        found.wrong += 1;
        std.io.getStdErr().writer().print("archive_names: the archive defines " ++ prefix ++
            "{s} {d} times\n", .{ exported, count }) catch {};
    }
    if (found.wrong != 0) std.process.exit(1);
}

fn fatal(comptime format: []const u8, args: anytype) noreturn {
    std.io.getStdErr().writer().print("archive_names: " ++ format ++ "\n", args) catch {};
    std.process.exit(1);
}

/// Every member of an `ar` archive: `!<arch>\n`, then for each a header
/// of 60 bytes (its size in decimal at byte 48, `` `\n `` at 58) and its
/// bytes, padded to an even offset. The members that are no object (the
/// archive's own index, its table of long names) are passed over.
fn archive_read(bytes: []const u8, found: *Found) !void {
    const magic = "!<arch>\n";
    const header_size = 60;
    if (!std.mem.startsWith(u8, bytes, magic)) return error.NotAnArchive;
    var at: usize = magic.len;
    while (at < bytes.len) {
        if (bytes.len - at < header_size) return error.ArchiveCutShort;
        const header = bytes[at..][0..header_size];
        if (!std.mem.eql(u8, header[58..60], "`\n")) return error.ArchiveMemberInvalid;
        const size_text = std.mem.trimRight(u8, header[48..58], " ");
        const size = try std.fmt.parseInt(usize, size_text, 10);
        at += header_size;
        if (bytes.len - at < size) return error.ArchiveCutShort;
        const member = bytes[at..][0..size];
        at += size + size % 2;
        if (std.mem.startsWith(u8, member, elf.MAGIC)) {
            try object_read(member, found, elf.SHT_SYMTAB);
            found.objects += 1;
        }
    }
}

/// Every global name of an ELF file, the weak ones with them, from its
/// table of kind `table` (an object's symbol table, a shared object's
/// dynamic one): defined in it, or needed by it.
fn object_read(object: []const u8, found: *Found, table: u32) !void {
    const Header = elf.Elf64_Ehdr;
    const Section = elf.Elf64_Shdr;
    const Symbol = elf.Elf64_Sym;
    if (object.len < @sizeOf(Header)) return error.ObjectCutShort;
    // Both targets of the library: 64 bits, little-endian.
    if (object[elf.EI_CLASS] != elf.ELFCLASS64) return error.ObjectNot64Bit;
    if (object[elf.EI_DATA] != elf.ELFDATA2LSB) return error.ObjectNotLittleEndian;
    const header = std.mem.bytesToValue(Header, object[0..@sizeOf(Header)]);
    if (header.e_shentsize != @sizeOf(Section)) return error.ObjectSectionsInvalid;

    var tables: u32 = 0;
    for (0..header.e_shnum) |index| {
        const section = try value_at(Section, object, header.e_shoff + index * @sizeOf(Section));
        if (section.sh_type != table) continue;
        tables += 1;
        if (section.sh_entsize != @sizeOf(Symbol)) return error.ObjectSymbolsInvalid;
        const strings_at = header.e_shoff + section.sh_link * @sizeOf(Section);
        const strings_section = try value_at(Section, object, strings_at);
        const strings = try slice_at(object, strings_section.sh_offset, strings_section.sh_size);
        const count = section.sh_size / @sizeOf(Symbol);
        for (0..count) |symbol_index| {
            const symbol_at = section.sh_offset + symbol_index * @sizeOf(Symbol);
            const symbol = try value_at(Symbol, object, symbol_at);
            const binding = symbol.st_info >> 4;
            if (binding != elf.STB_GLOBAL and binding != elf.STB_WEAK) continue;
            if (symbol.st_name >= strings.len) return error.ObjectSymbolsInvalid;
            const text = std.mem.sliceTo(strings[symbol.st_name..], 0);
            const kind: Kind = if (symbol.st_shndx == elf.SHN_UNDEF) .undefined else .defined;
            found.name(text, kind);
        }
    }
    // An object with no symbol table would pass for one with no names.
    if (tables != 1) return error.ObjectSymbolsInvalid;
}

fn slice_at(bytes: []const u8, offset: u64, size: u64) ![]const u8 {
    if (offset > bytes.len) return error.ObjectCutShort;
    if (size > bytes.len - offset) return error.ObjectCutShort;
    return bytes[@intCast(offset)..][0..@intCast(size)];
}

fn value_at(comptime T: type, bytes: []const u8, offset: u64) !T {
    const slice = try slice_at(bytes, offset, @sizeOf(T));
    return std.mem.bytesToValue(T, slice[0..@sizeOf(T)]);
}

comptime {
    // The names are read as the machine that runs this lays them out.
    assert(@import("builtin").cpu.arch.endian() == .little);
}
