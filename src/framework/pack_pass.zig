//! What a page and the server say to each other about an upload, as text
//! (`docs/plans/pack.md`, ruling 4: permission, upload, "done", then the
//! action). `server_packs.zig` decides; here is only what is written and
//! read.
//!
//!   POST /engine-pack        {"size":48213,"type":"image/jpeg","ending":"jpg","public":true}
//!     {"put":"<address>","headers":{...},"pass":"<pass>"}
//!   PUT <address>            the bytes, with those headers
//!   POST /engine-pack/done   {"pass":"<pass>"}
//!     {"name":"/engine-pack/..."}
//!     {"again_ms":500,"why":"not_there"}
//!
//! and in the place of either answer:
//!
//!     {"refused":"too_large","words":"...","after_s":0}
//!
//! Between the browser's engine and the server alone: no handler sees any
//! of it, and it may change with the two.
//!
//! **The pass** is the store's key of the file and a mac over it and over
//! whose it is:
//!
//!     <key>~<32 hex digits>
//!     HMAC-SHA256(key, "engine-pack.pass.v1" ++ [0] ++ visitor (16 bytes,
//!       big-endian) ++ key)
//!
//! so "done" is taken only from the visitor who was given it, and nothing
//! has to be remembered between the two.
//!
//! **The address** is the provider's (`pack_sign.zig`), or, for a store
//! that is not a provider's, one of the server's own:
//!
//!     /<key>?put=<32 hex digits>
//!     HMAC-SHA256(key, "engine-pack.put.v1" ++ [0] ++ key)

const std = @import("std");
const assert = std.debug.assert;
const stdx = @import("stdx");

const auth = @import("auth.zig");
const pack_link = @import("pack_link.zig");
const pack_name = @import("pack_name.zig");
const pack_store = @import("pack_store.zig");
const parse = @import("parse.zig");
const Object = pack_name.Object;
const Extension = pack_name.Extension;

/// Where permission is asked. The framework's address: a request to it
/// never reaches a route.
pub const path = "/engine-pack";
pub const path_done = "/engine-pack/done";

const pass_label = "engine-pack.pass.v1";
const put_label = "engine-pack.put.v1";
const random_label = "engine-pack.random.v1";
const mac_size = 16;
const pass_mark = "~";
const put_mark = "?put=";

pub const pass_size_max = pack_name.key_size_max + pass_mark.len + 2 * mac_size;

comptime {
    // One key, five labels: what is signed as one is never taken as
    // another.
    const labels = [_][]const u8{
        pass_label, put_label, random_label, pack_name.mac_label, pack_link.mac_label,
    };
    for (labels, 0..) |a, index| {
        assert(std.mem.indexOfScalar(u8, a, 0) == null);
        for (labels[index + 1 ..]) |b| assert(!std.mem.eql(u8, a, b));
    }
}

/// Why a page is not given a pass or a name.
pub const Refused = enum {
    /// It is not one of ours: the engine sends no such request.
    unreadable,
    too_large,
    type_not_taken,
    /// One person's limits, those of everyone who is not signed in, or
    /// everybody's (`pack_admission.zig`).
    visitor_limit,
    strangers_limit,
    site_limit,
    /// The pass is not one the server gave to this visitor.
    pass_invalid,
    /// Its upload was allowed to begin over an hour ago.
    too_late,
    /// The store has another size than was stated.
    size_differs,

    /// For the person who added the file.
    pub fn words(refused: Refused) []const u8 {
        comptime assert(pack_store.size_max == 16 * 1024 * 1024);
        return switch (refused) {
            .too_large => "This file is larger than 16 MB. Choose a smaller one.",
            .type_not_taken => "Files of this kind cannot be added here.",
            .visitor_limit => "You have added many files in the last hour. " ++
                "Please try again later.",
            .strangers_limit => "Too many files are being added right now by people who are " ++
                "not signed in. Sign in to add files, or try again later.",
            .site_limit => "Too many files are being added right now. Please try again later.",
            .too_late => "This file was added too long ago. Please add it again.",
            .unreadable, .pass_invalid, .size_differs => "The file could not be added. " ++
                "Please add it again.",
        };
    }
};

/// What a page wants to upload.
pub const Ask = struct {
    kind: pack_name.Kind,
    size: u32,
    extension: Extension,
};

pub fn ask_read(body: []const u8) union(enum) { ask: Ask, refused: Refused } {
    // Digits that are no u32 are a size all the same.
    const size_start = parse.json_value_find(body, "size") orelse return .{
        .refused = .unreadable,
    };
    if (size_start == body.len) return .{ .refused = .unreadable };
    if (!std.ascii.isDigit(body[size_start])) return .{ .refused = .unreadable };
    const size = parse.json_u32_field(body, "size") orelse return .{ .refused = .too_large };
    const public = parse.json_bool_field(body, "public") orelse return .{
        .refused = .unreadable,
    };
    var type_buffer: [type_size_max]u8 = undefined;
    var ending_buffer: [pack_name.extension_size_max]u8 = undefined;
    // By its name where its type says nothing: a browser asks the system,
    // which may know a photo's type not at all (.heic), and a table's by
    // the program that opens it (.csv). A file is served as what its name
    // here says, and neither word is proof of what is in it.
    const extension = extension_of(
        parse.json_string_field(body, "type", &type_buffer) orelse "",
    ) orelse std.meta.stringToEnum(
        Extension,
        parse.json_string_field(body, "ending", &ending_buffer) orelse "",
    ) orelse return .{ .refused = .type_not_taken };
    if (size > pack_store.size_max) return .{ .refused = .too_large };
    return .{ .ask = .{
        .kind = if (public) .public else .private,
        .size = size,
        .extension = extension,
    } };
}

const type_size_max = longest: {
    var longest: usize = 0;
    for (std.enums.values(Extension)) |extension| {
        longest = @max(longest, extension.content_type().len);
    }
    break :longest longest;
};

pub fn extension_of(content_type: []const u8) ?Extension {
    for (std.enums.values(Extension)) |extension| {
        if (std.mem.eql(u8, extension.content_type(), content_type)) return extension;
    }
    return null;
}

pub fn pass_write(
    buffer: *[pass_size_max]u8,
    object: *const Object,
    visitor: u128,
    key: *const auth.Key,
) []const u8 {
    var key_buffer: [pack_name.key_size_max]u8 = undefined;
    const store_key = object.key_write(&key_buffer);
    return std.fmt.bufPrint(buffer, "{s}" ++ pass_mark ++ "{s}", .{
        store_key,
        pass_mac(store_key, visitor, key),
    }) catch unreachable;
}

/// The file of the pass in the body of a "done". Null: not one that was
/// given to `visitor`.
pub fn done_read(body: []const u8, visitor: u128, key: *const auth.Key) ?Object {
    var pass_buffer: [pass_size_max]u8 = undefined;
    const pass = parse.json_string_field(body, "pass", &pass_buffer) orelse return null;
    const store_key, const mac = stdx.cut(pass, pass_mark) orelse return null;
    // Before the mac, whose message has room for a key and no more.
    const object = Object.key_read(store_key) orelse return null;
    if (!mac_equal(mac, pass_mac(store_key, visitor, key))) return null;
    return object;
}

/// The address of the server's own that takes the file.
pub fn put_address_write(
    buffer: *[pack_store.link_size_max]u8,
    object: *const Object,
    key: *const auth.Key,
) []const u8 {
    var key_buffer: [pack_name.key_size_max]u8 = undefined;
    const store_key = object.key_write(&key_buffer);
    return std.fmt.bufPrint(buffer, "/{s}" ++ put_mark ++ "{s}", .{
        store_key,
        mac_of(put_label, store_key, key),
    }) catch unreachable;
}

/// The file that may be sent to `address`; whether it still may is the
/// store's to say (`pack_store.pass_holds`). Null: not written here.
pub fn put_address_read(address: []const u8, key: *const auth.Key) ?Object {
    if (!std.mem.startsWith(u8, address, pack_name.prefix)) return null;
    const store_key, const mac = stdx.cut(address[1..], put_mark) orelse return null;
    const object = Object.key_read(store_key) orelse return null;
    if (!mac_equal(mac, mac_of(put_label, store_key, key))) return null;
    return object;
}

/// The random part of a file whose upload is allowed now: first `tag`,
/// which says who let it in and in which hour
/// (`server_packs_expiry.zig`), then 64 bits that no other file of the
/// same millisecond has. `drawn` is from the server's own generator, which
/// is good for no two alike and not for a secret: under the key, nobody
/// who saw some can tell the others.
pub fn random_of(now_ms: i64, drawn: u128, tag: u64, key: *const auth.Key) u128 {
    assert(now_ms > 0);
    assert(tag != 0);
    var message: [24]u8 = undefined;
    std.mem.writeInt(i64, message[0..8], now_ms, .big);
    std.mem.writeInt(u128, message[8..24], drawn, .big);
    const digits = mac_of(random_label, &message, key);
    const last = std.fmt.parseInt(u64, digits[0..16], 16) catch unreachable;
    return @as(u128, tag) << 64 | last;
}

/// What `random_of` was given.
pub fn tag_of(object: *const Object) u64 {
    return @intCast(object.random >> 64);
}

fn pass_mac(store_key: []const u8, visitor: u128, key: *const auth.Key) [2 * mac_size]u8 {
    assert(visitor != 0);
    assert(store_key.len <= pack_name.key_size_max);
    var message: [16 + pack_name.key_size_max]u8 = undefined;
    std.mem.writeInt(u128, message[0..16], visitor, .big);
    stdx.copy_disjoint(.exact, u8, message[16..][0..store_key.len], store_key);
    return mac_of(pass_label, message[0 .. 16 + store_key.len], key);
}

fn mac_of(
    comptime label: []const u8,
    message: []const u8,
    key: *const auth.Key,
) [2 * mac_size]u8 {
    assert(message.len <= 16 + pack_name.key_size_max);
    var buffer: [label.len + 1 + 16 + pack_name.key_size_max]u8 = undefined;
    stdx.copy_disjoint(.exact, u8, buffer[0..label.len], label);
    buffer[label.len] = 0;
    stdx.copy_disjoint(.exact, u8, buffer[label.len + 1 ..][0..message.len], message);
    const mac = key.sign(buffer[0 .. label.len + 1 + message.len]);
    return std.fmt.bytesToHex(mac[0..mac_size].*, .lower);
}

fn mac_equal(text: []const u8, expected: [2 * mac_size]u8) bool {
    if (text.len != expected.len) return false;
    return std.crypto.utils.timingSafeEql(
        [2 * mac_size]u8,
        expected,
        text[0 .. 2 * mac_size].*,
    );
}

/// What the server answers, as JSON. Nothing put into it needs an escape:
/// addresses, passes and names are written here and in `pack_sign.zig`,
/// and the words above have no quote.
pub const Answer = union(enum) {
    pass: struct { address: []const u8, content_type: []const u8, pass: []const u8 },
    name: []const u8,
    again: Again,
    refused: struct { why: Refused, after_s: u32 },

    /// Why the store's word is not there yet. The page asks again.
    pub const Again = enum {
        /// A cut upload may still be saved, seconds later.
        not_there,
        cannot_tell,
        /// Every call the store takes is under way.
        busy,
    };

    /// How long the page waits before it asks again. Why half a second: a
    /// call to a provider takes 0.1 s, and a person waits.
    const again_ms = 500;

    /// The longest: a pass.
    pub const size_max = 256 + pack_store.link_size_max + type_size_max + pass_size_max;

    pub fn write(answer: *const Answer, buffer: *[size_max]u8) []const u8 {
        return switch (answer.*) {
            // What `pack_sign.PutHeaders` signs, but the length, which a
            // browser says by itself and lets nobody else say.
            .pass => |*pass| std.fmt.bufPrint(buffer, "{{\"put\":\"{s}\",\"headers\":{{" ++
                "\"content-encoding\":\"identity\",\"content-type\":\"{s}\"," ++
                "\"if-none-match\":\"*\"}},\"pass\":\"{s}\"}}", .{
                pass.address, pass.content_type, pass.pass,
            }),
            .name => |name| std.fmt.bufPrint(buffer, "{{\"name\":\"{s}\"}}", .{name}),
            .again => |why| std.fmt.bufPrint(buffer, "{{\"again_ms\":{d},\"why\":\"{s}\"}}", .{
                again_ms, @tagName(why),
            }),
            .refused => |*refused| std.fmt.bufPrint(buffer, "{{\"refused\":\"{s}\"," ++
                "\"words\":\"{s}\",\"after_s\":{d}}}", .{
                @tagName(refused.why), refused.why.words(), refused.after_s,
            }),
        } catch unreachable;
    }
};

const testing = std.testing;
const test_key: *const auth.Key = &auth.Key.init("engine-pack-test-key-0123456789!");
const test_object: Object = .{
    .kind = .private,
    .time_ms = 1_798_300_800_123,
    .random = 7,
    .size = 9,
    .extension = .docx,
};

test "pack pass: taken back from its visitor alone, with no byte changed" {
    var buffer: [pass_size_max]u8 = undefined;
    const pass = pass_write(&buffer, &test_object, 5, test_key);
    try testing.expectEqual(pass_size_max, pass.len);
    var body_buffer: [256]u8 = undefined;
    const body = try std.fmt.bufPrint(&body_buffer, "{{\"pass\":\"{s}\"}}", .{pass});
    try testing.expect(test_object.equal(&done_read(body, 5, test_key).?));
    try testing.expectEqual(null, done_read(body, 6, test_key));
    const other_key: *const auth.Key = &auth.Key.init("engine-pack-test-key-9876543210!");
    try testing.expectEqual(null, done_read(body, 5, other_key));

    const start = std.mem.indexOf(u8, body, pass).?;
    for (body_buffer[start..][0..pass.len]) |*byte| {
        byte.* ^= 1;
        try testing.expectEqual(null, done_read(body, 5, test_key));
        byte.* ^= 1;
    }
    for ([_][]const u8{ "", "{}", "{\"pass\":5}", "{\"pass\":\"\"}", "{\"pass\":\"~\"}" }) |text| {
        try testing.expectEqual(null, done_read(text, 5, test_key));
    }
    // It is no name, and no address.
    try testing.expectEqual(null, pack_name.read(pass, test_key));
    try testing.expectEqual(null, put_address_read(pass, test_key));
}

test "pack pass: an address of ours takes one file" {
    var buffer: [pack_store.link_size_max]u8 = undefined;
    const address = put_address_write(&buffer, &test_object, test_key);
    try testing.expect(test_object.equal(&put_address_read(address, test_key).?));
    for (buffer[0..address.len]) |*byte| {
        byte.* ^= 1;
        try testing.expectEqual(null, put_address_read(address, test_key));
        byte.* ^= 1;
    }
    for (0..address.len) |size| {
        try testing.expectEqual(null, put_address_read(address[0..size], test_key));
    }
    // A link to read the file is another thing.
    var link_buffer: [pack_store.link_size_max]u8 = undefined;
    const now_ms = test_object.time_ms;
    const link = pack_link.write(&link_buffer, &test_object, "", now_ms, test_key);
    try testing.expectEqual(null, put_address_read(link, test_key));
    try testing.expectEqual(null, pack_link.open(address, now_ms, test_key));
}

test "pack pass: what a page asks" {
    const good = ask_read("{\"size\":48213,\"type\":\"image/jpeg\",\"public\":true}").ask;
    try testing.expectEqual(Ask{ .kind = .public, .size = 48213, .extension = .jpg }, good);
    const private = ask_read(" { \"public\" : false, \"type\":\"text\\/csv\", \"size\" : 0 }").ask;
    try testing.expectEqual(Ask{ .kind = .private, .size = 0, .extension = .csv }, private);
    // The type of a table, where another program opens it.
    const table = ask_read("{\"size\":1,\"type\":\"application/vnd.ms-excel\"," ++
        "\"ending\":\"csv\",\"public\":true}").ask;
    try testing.expectEqual(.csv, table.extension);
    const cases = [_]struct { []const u8, Refused }{
        .{
            "{\"size\":5,\"type\":\"\",\"ending\":\"svg\",\"public\":true}",
            .type_not_taken,
        },
        .{
            "{\"size\":5,\"type\":\"\",\"ending\":\"heicheic\",\"public\":true}",
            .type_not_taken,
        },
        .{ "", .unreadable },
        .{ "{\"size\":", .unreadable },
        .{ "{\"size\":\"5\",\"type\":\"image/png\",\"public\":true}", .unreadable },
        .{ "{\"size\":-5,\"type\":\"image/png\",\"public\":true}", .unreadable },
        // Which of the two it is, is never guessed.
        .{ "{\"size\":5,\"type\":\"image/png\"}", .unreadable },
        .{ "{\"size\":5,\"type\":\"image/png\",\"public\":1}", .unreadable },
        .{ "{\"size\":5,\"public\":true}", .type_not_taken },
        .{ "{\"size\":5,\"type\":\"\",\"public\":true}", .type_not_taken },
        // It would run in the browser that opens it.
        .{ "{\"size\":5,\"type\":\"text/html\",\"public\":true}", .type_not_taken },
        .{ "{\"size\":5,\"type\":\"image/svg+xml\",\"public\":true}", .type_not_taken },
        .{ "{\"size\":16777217,\"type\":\"image/png\",\"public\":true}", .too_large },
        .{ "{\"size\":99999999999,\"type\":\"image/png\",\"public\":true}", .too_large },
    };
    for (cases) |case| {
        try testing.expectEqual(case[1], ask_read(case[0]).refused);
    }
}

test "pack pass: every answer is JSON, and fits" {
    const longest: [pack_store.link_size_max]u8 = @splat('a');
    var buffer: [Answer.size_max]u8 = undefined;
    var answers: [1 + 1 + 3 + std.enums.values(Refused).len]Answer = undefined;
    answers[0] = .{ .pass = .{
        .address = &longest,
        .content_type = Extension.xlsx.content_type(),
        .pass = longest[0..pass_size_max],
    } };
    answers[1] = .{ .name = longest[0..pack_name.name_size_max] };
    for (std.enums.values(Answer.Again), answers[2..5]) |why, *answer| {
        answer.* = .{ .again = why };
    }
    for (std.enums.values(Refused), answers[5..]) |why, *answer| {
        answer.* = .{ .refused = .{ .why = why, .after_s = std.math.maxInt(u32) } };
    }
    for (&answers) |*answer| {
        const text = answer.write(&buffer);
        try testing.expect(try std.json.validate(testing.allocator, text));
    }
}
