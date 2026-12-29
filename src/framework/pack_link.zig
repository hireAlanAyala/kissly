//! The address a file can be read at for a time, for the two stores that
//! are not a provider's: the folder (`pack_folder.zig`) and the
//! simulator's memory (`pack_memory.zig`). A provider's is S3's signed
//! address (`pack_sign.zig`).
//!
//!     /engine-pack/<the store's key, after its prefix>?until=<seconds,
//!     16 hex digits>&link=<mac, 32 hex digits>
//!
//! and before the mac, for a file that is to be saved and not shown,
//! `&download=<its name, each byte as two hex digits>`.
//!
//! The mac is the first 16 bytes of HMAC-SHA256(key, "engine-pack.link.v1"
//! ++ [0] ++ everything before "&link="). Whoever serves the address
//! checks that and the time, and nothing else: no cookie, as a provider
//! does not either.

const std = @import("std");
const assert = std.debug.assert;
const stdx = @import("stdx");

const auth = @import("auth.zig");
const pack_name = @import("pack_name.zig");
const pack_store = @import("pack_store.zig");
const Object = pack_name.Object;

/// Another label than a name's, under the same key: a link is never a
/// name, nor the other way round.
pub const mac_label = "engine-pack.link.v1";

const until_mark = "?until=";
const until_digits = 16;
const download_mark = "&download=";
const mac_mark = "&link=";
const mac_size = 16;

/// What the mac is over, at its longest.
const signed_size_max = 1 + pack_name.key_size_max + until_mark.len + until_digits +
    download_mark.len + 2 * pack_store.download_size_max;
const address_size_max = signed_size_max + mac_mark.len + 2 * mac_size;

comptime {
    assert(address_size_max <= pack_store.link_size_max);
    assert(!std.mem.eql(u8, mac_label, pack_name.mac_label));
}

pub fn write(
    buffer: *[pack_store.link_size_max]u8,
    object: *const Object,
    download: []const u8,
    now_ms: i64,
    key: *const auth.Key,
) []const u8 {
    const window = pack_store.link_window(object.kind, now_ms);
    const until_s: u64 = @intCast(window.from_s + window.for_s);
    var key_buffer: [pack_name.key_size_max]u8 = undefined;
    if (download.len > 0) assert(pack_store.download_check(download));
    const signed = std.fmt.bufPrint(buffer, "/{s}" ++ until_mark ++ "{x:0>16}{s}{s}", .{
        object.key_write(&key_buffer),
        until_s,
        if (download.len > 0) download_mark else "",
        std.fmt.fmtSliceHexLower(download),
    }) catch unreachable;
    const mac = mac_of(signed, key);
    const rest = std.fmt.bufPrint(buffer[signed.len..], mac_mark ++ "{s}", .{
        std.fmt.fmtSliceHexLower(&mac),
    }) catch unreachable;
    assert(signed.len + rest.len <= address_size_max);
    return buffer[0 .. signed.len + rest.len];
}

pub const Opened = struct {
    object: Object,
    download_buffer: [pack_store.download_size_max]u8,
    download_size: u8,

    /// Empty: to be shown.
    pub fn download(opened: *const Opened) []const u8 {
        return opened.download_buffer[0..opened.download_size];
    }
};

/// The file `address` may be read from now. Null: ended, or not written
/// here.
pub fn open(address: []const u8, now_ms: i64, key: *const auth.Key) ?Opened {
    if (address.len > address_size_max) return null;
    const signed, const mac_text = stdx.cut(address, mac_mark) orelse return null;
    if (mac_text.len != 2 * mac_size) return null;
    const mac_expected = std.fmt.bytesToHex(mac_of(signed, key), .lower);
    if (!std.crypto.utils.timingSafeEql(
        [2 * mac_size]u8,
        mac_expected,
        mac_text[0 .. 2 * mac_size].*,
    )) return null;

    // Written here, so whole.
    const path, const rest = stdx.cut(signed, until_mark).?;
    const until_s = std.fmt.parseInt(u64, rest[0..until_digits], 16) catch unreachable;
    if (@divFloor(now_ms, std.time.ms_per_s) >= until_s) return null;
    var opened: Opened = .{
        .object = Object.key_read(path[1..]).?,
        .download_buffer = undefined,
        .download_size = 0,
    };
    if (stdx.cut_prefix(rest[until_digits..], download_mark)) |digits| {
        const download = std.fmt.hexToBytes(&opened.download_buffer, digits) catch unreachable;
        assert(pack_store.download_check(download));
        opened.download_size = @intCast(download.len);
    } else assert(rest.len == until_digits);
    return opened;
}

fn mac_of(signed: []const u8, key: *const auth.Key) [mac_size]u8 {
    assert(signed.len > 0);
    assert(signed.len <= signed_size_max);
    var message: [mac_label.len + 1 + signed_size_max]u8 = undefined;
    stdx.copy_disjoint(.exact, u8, message[0..mac_label.len], mac_label);
    message[mac_label.len] = 0;
    stdx.copy_disjoint(.exact, u8, message[mac_label.len + 1 ..][0..signed.len], signed);
    return key.sign(message[0 .. mac_label.len + 1 + signed.len])[0..mac_size].*;
}

const testing = std.testing;
const test_key: *const auth.Key = &auth.Key.init("engine-pack-test-key-0123456789!");

test "pack link: good until its time, and no byte of it can be changed" {
    const now_ms: i64 = 1_798_300_800_123;
    for ([_]pack_name.Kind{ .public, .private }) |kind| {
        const object: Object = .{
            .kind = kind,
            .time_ms = now_ms - 5,
            .random = 7,
            .size = 9,
            .extension = .pdf,
        };
        var buffer: [pack_store.link_size_max]u8 = undefined;
        const download = if (kind == .private) "paye d'août.pdf" else "";
        const address = write(&buffer, &object, download, now_ms, test_key);
        const opened = open(address, now_ms, test_key).?;
        try testing.expect(object.equal(&opened.object));
        try testing.expectEqualStrings(download, opened.download());

        const window = pack_store.link_window(kind, now_ms);
        const end_ms = (window.from_s + window.for_s) * 1000;
        try testing.expect(open(address, end_ms - 1, test_key) != null);
        try testing.expectEqual(null, open(address, end_ms, test_key));

        const other_key: *const auth.Key = &auth.Key.init("engine-pack-test-key-9876543210!");
        try testing.expectEqual(null, open(address, now_ms, other_key));
        for (buffer[0..address.len]) |*byte| {
            byte.* ^= 1;
            try testing.expectEqual(null, open(address, now_ms, test_key));
            byte.* ^= 1;
        }
        for (0..address.len) |size| {
            try testing.expectEqual(null, open(address[0..size], now_ms, test_key));
        }
        // It is no name, and a name is no link.
        try testing.expectEqual(null, pack_name.read(address, test_key));
        var name_buffer: [pack_name.name_size_max]u8 = undefined;
        const name = pack_name.write(&name_buffer, &object, test_key);
        try testing.expectEqual(null, open(name, now_ms, test_key));
    }
}
