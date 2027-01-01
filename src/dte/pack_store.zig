//! What a store of packed files is (`docs/plans/pack.md`): six
//! operations, small and as weak as the weakest store. The implementers
//! are the cloud (`pack_cloud.zig`), a folder for development
//! (`pack_folder.zig`) and memory for the simulator (`pack_memory.zig`).
//! `pack_contract.zig` is the one set of cases that all of them pass.
//!
//! A store decides nothing. Who may upload, what a commit may name and
//! what is deleted when are the server's to say.
//!
//! **Any call can be slow, and can end in `cannot_tell`.** It means what
//! it says: not "no". What was tried on a real provider
//! (`docs/internal/decision-pack.md`):
//!
//! - A put that failed, was cut, or was answered with an error may have
//!   saved the file. Eight puts at once on one name: nobody was told
//!   "saved", and the file was there.
//! - The file may appear only seconds after that answer, so `not_there`
//!   is "not there yet".
//! - A put that began in time may end, and save, long after the pass it
//!   was given has ended.
//! - A delete does not stop a put that is under way.
//!
//! So a caller that needs to know asks again, and everything here can be
//! asked again: a put never replaces, and the rest change nothing or
//! change it once.
//!
//! An implementer `Store` has these functions. They are called from one
//! thread and never wait:
//!
//!     room(*Store) bool
//!         Whether one more call can be taken.
//!     submit(*Store, *Call) void
//!         Takes the call; there must be room. The call, and the memory
//!         its request names, stay where they are until it is answered.
//!     tick(*Store, now_ms: i64) void
//!         The time, and the only place an answer is given.
//!     link(*const Store, *const Object, download: []const u8,
//!     *[link_size_max]u8) []const u8
//!         An address the file can be read at, until `link_window` says:
//!         shown by the browser, or, with a `download`, saved under that
//!         name (`download_check`).
//!         Arithmetic alone: it does not say that the file is there.

const std = @import("std");
const assert = std.debug.assert;
const stdx = @import("stdx");

const pack_name = @import("pack_name.zig");
const Kind = pack_name.Kind;
const Object = pack_name.Object;

/// The most bytes of one file. What it bounds: the memory of a worker that
/// unpacks one, which holds it whole, and how long one upload may keep a
/// place. Why 16 MiB: a photograph of a phone is 2 to 8 MiB, a scanned
/// contract under 10; what is larger is video, which wants ranges, and is
/// not offered. An excess: refused before the upload begins, in words.
/// Who checks: the server when it gives the pass (the next part), and the
/// store by signing the exact length.
pub const size_max = 16 * 1024 * 1024;

/// How long after its name's time an upload may begin. What it bounds: how
/// long an address that somebody was given can be used to send a file. Why
/// 10 minutes: the page begins at once, and a phone that lost its network
/// for some minutes may still go on. It is no bound on when an upload
/// ends: one that began in time is let finish. Who checks: the store.
pub const pass_ms = 10 * 60 * 1000;

/// How old an upload may be when an action first names it, by its name's
/// time. What it bounds: with `expiry_ms`, the race between a commit and a
/// deletion. Why an hour: somebody fills in the rest of a form in minutes,
/// and seldom in an hour. An excess: the action is refused and the person
/// is told to add the file again. Who checks: the server, where it takes
/// the names of a commit (the next part).
pub const claim_ms = 60 * 60 * 1000;

/// How old an upload that nobody named has to be before it may be deleted.
/// What it bounds: what an attacker can fill, two hours of uploads at the
/// server's limit an hour. Why two hours: one more than `claim_ms`, so no
/// clock and no slow commit brings a claim and a deletion together. An old
/// hour is looked at more than once, because a file can appear late. Who
/// checks: the server (expiry, a later part).
pub const expiry_ms = 2 * 60 * 60 * 1000;

/// The most files one `list` answers with. What it bounds: the answer a
/// provider sends, about 400 bytes a file, which has a fixed buffer
/// (`pack_cloud.list_answer_size_max`), and the work the caller does with
/// one. Why 100: at the server's limit of uploads an hour, a few calls
/// list the hour. More are asked for with `after`.
pub const list_max = 100;

/// Room for the longest address `link` writes: a signed one, with the
/// provider's host, the bucket and the store's key in it.
/// `pack_sign.zig` shows the sum.
pub const link_size_max = 1536;

/// The most bytes of the name that a page gives a file to be saved under.
/// What it bounds: the link that carries it, five bytes for each byte that
/// is no letter or digit. Why 100: a file's name is seldom over 60, and the
/// systems it is saved on take 255. An excess: the render that wrote it
/// fails, in the SDK's words. Who checks: the SDK, then the server
/// (`download_check`).
pub const download_size_max = 100;

/// Whether a file may be saved under `download`: a file's name and not a
/// path, with nothing in it that is not text.
pub fn download_check(download: []const u8) bool {
    if (download.len == 0 or download.len > download_size_max) return false;
    if (!std.unicode.utf8ValidateSlice(download)) return false;
    for (download) |byte| switch (byte) {
        0...31, 127, '/', '\\' => return false,
        else => {},
    };
    return true;
}

/// `Content-Disposition`, for a file that is saved under `download`: as the
/// header itself, or as the part of a query that asks a provider for that
/// header, where each `%` is written once more. RFC 6266's `filename*`,
/// which every browser takes and which holds any text.
pub fn disposition_write(
    writer: anytype,
    download: []const u8,
    into: enum { header, query },
) !void {
    assert(download_check(download));
    try writer.writeAll(switch (into) {
        .header => "attachment; filename*=UTF-8''",
        .query => "attachment%3B%20filename%2A%3DUTF-8%27%27",
    });
    for (download) |byte| switch (byte) {
        'A'...'Z', 'a'...'z', '0'...'9', '-', '.', '_', '~' => try writer.writeByte(byte),
        else => try writer.print("{s}{X:0>2}", .{
            switch (into) {
                .header => "%",
                .query => "%25",
            },
            byte,
        }),
    };
}

/// How long a link to a private file is good, in seconds. What it bounds:
/// how long somebody who was sent the address by the one who may see the
/// file can read it too. Why 5 minutes: the browser follows it at once;
/// the rest is for a slow phone.
pub const link_private_s = 5 * 60;

/// How long a link to a public file is good, in seconds: the longest that
/// a signed address can be. It begins with the day it is given on
/// (`link_window`), so that everybody who asks that day is sent to one
/// address and a browser keeps the picture it has.
pub const link_public_s = 7 * std.time.s_per_day;

/// The most calls a store has at once. What it bounds: its places. Why
/// 16: a "done" takes the provider about 0.1 s, so 16 places answer more
/// than a hundred of them a second. An excess: `room` says no, and the
/// caller asks again at its next tick.
pub const calls_max = 16;

comptime {
    // An upload that began at the last moment has most of an hour to
    // finish and be named.
    assert(pass_ms * 6 <= claim_ms);
    assert(claim_ms * 2 <= expiry_ms);
    assert(size_max <= std.math.maxInt(u32));
    assert(link_public_s == 604_800);
}

pub const Request = union(enum) {
    /// Save `bytes`, exactly `object.size` of them, if the name is free.
    put: struct { object: Object, bytes: []const u8 },
    /// Is it there, and how large is it?
    stat: Object,
    /// Its bytes, into `into`, which has room for `object.size`.
    get: struct { object: Object, into: []u8 },
    /// The files of one kind whose names' time is in one hour, sorted by
    /// `less_than`, those after `after`.
    list: struct { kind: Kind, hour: u32, after: ?Object, into: []Object },
    /// Remove it. Nothing to remove is no failure.
    delete: Object,
};

pub const Answer = union(enum) {
    /// `put`: this call saved the file.
    saved,
    /// `put`: a file has this name, and it stays as it is. Whose bytes it
    /// holds is not said: after a doubtful put, probably one's own.
    exists,
    /// `stat` and `get`: whole, with this many bytes. After `get`, that is
    /// `object.size` and they are in `into`.
    there: u64,
    /// `stat` and `get`: not there yet.
    not_there,
    /// `list`: how many were written to `into`, and whether there are more
    /// after them.
    listed: struct { count: u32, more: bool },
    /// `delete`: it was not there after this. A put under way may still
    /// bring it back.
    deleted,
    /// Any call: neither yes nor no. The memory a request named holds
    /// anything.
    cannot_tell: Doubt,
};

/// Why a call could not be told. For the log and for whoever reads it:
/// nothing is decided by it.
pub const Doubt = struct {
    cause: Cause,
    /// The provider's HTTP status, or zero.
    status: u16 = 0,
    /// What said so, in its own words: the provider's error code, or the
    /// name of the error of the system or the language.
    code: stdx.BoundedArrayType(u8, code_size_max) = .{},

    pub const code_size_max = 48;

    pub const Cause = enum {
        /// The provider's name was not found, or not in time.
        lookup,
        /// No address of the provider took the connection.
        connect,
        /// The connection is not one to be trusted: its certificate.
        certificate,
        /// The time for the call, or for one wait in it, was over.
        time,
        /// The connection ended before the answer did.
        cut,
        /// The provider answered with an error (`status`, `code`).
        refused,
        /// The provider answered with something that is no answer.
        unreadable,
        /// The upload was to begin after its pass had ended.
        pass_ended,
        /// The folder's disk.
        disk,
        /// The memory store's own, on purpose.
        simulated,
    };

    pub fn init(cause: Cause, status: u16, code: []const u8) Doubt {
        var doubt: Doubt = .{ .cause = cause, .status = status };
        // Another program's words, into a line of the log: letters only.
        for (code[0..@min(code.len, code_size_max)]) |character| {
            doubt.code.push(if (std.ascii.isPrint(character)) character else '?');
        }
        return doubt;
    }

    pub fn format(
        doubt: *const Doubt,
        comptime _: []const u8,
        _: std.fmt.FormatOptions,
        writer: anytype,
    ) !void {
        try writer.writeAll(switch (doubt.cause) {
            .lookup => "the store's name was not found",
            .connect => "the store took no connection",
            .certificate => "the store's certificate is not trusted",
            .time => "the store did not answer in time",
            .cut => "the connection to the store broke",
            .refused => "the store refused",
            .unreadable => "the store's answer cannot be read",
            .pass_ended => "the upload began too late",
            .disk => "the folder cannot be used",
            .simulated => "simulated",
        });
        if (doubt.status != 0) try writer.print(", status {d}", .{doubt.status});
        if (doubt.code.count() > 0) try writer.print(": {s}", .{doubt.code.const_slice()});
    }
};

/// One operation, from `submit` until `tick` answers it.
pub const Call = struct {
    request: Request,
    answer: ?Answer = null,

    /// What must hold when a store takes the call.
    pub fn check(call: *const Call) void {
        assert(call.answer == null);
        switch (call.request) {
            .put => |*put| {
                assert(put.bytes.len == put.object.size);
                assert(put.object.size <= size_max);
            },
            .get => |*get| assert(get.into.len >= get.object.size),
            .list => |*list| {
                assert(list.into.len > 0);
                assert(list.into.len <= list_max);
                if (list.after) |*after| {
                    assert(after.kind == list.kind);
                    assert(after.hour() == list.hour);
                }
            },
            .stat, .delete => {},
        }
    }

    /// Gives the answer, which must be one to this request.
    pub fn answered(call: *Call, answer: Answer) void {
        assert(call.answer == null);
        switch (answer) {
            .saved, .exists => assert(call.request == .put),
            .there => |size| switch (call.request) {
                .stat => {},
                .get => |*get| assert(size == get.object.size),
                else => unreachable,
            },
            .not_there => assert(call.request == .stat or call.request == .get),
            .listed => |listed| assert(listed.count <= call.request.list.into.len),
            .deleted => assert(call.request == .delete),
            .cannot_tell => {},
        }
        call.answer = answer;
    }
};

/// The order of a list: that of the stores' keys as text, since every
/// part of one has a fixed width and the extensions are in their order.
pub fn less_than(_: void, a: Object, b: Object) bool {
    if (a.kind != b.kind) return @intFromEnum(a.kind) < @intFromEnum(b.kind);
    if (a.time_ms != b.time_ms) return a.time_ms < b.time_ms;
    if (a.random != b.random) return a.random < b.random;
    if (a.size != b.size) return a.size < b.size;
    return @intFromEnum(a.extension) < @intFromEnum(b.extension);
}

/// Whether an upload may begin now.
pub fn pass_holds(object: *const Object, now_ms: i64) bool {
    return now_ms - object.time_ms <= pass_ms;
}

/// When a link given now begins and how long it is good, in seconds: the
/// same for every store.
pub fn link_window(kind: Kind, now_ms: i64) struct { from_s: i64, for_s: u32 } {
    assert(now_ms > 0);
    const now_s = @divFloor(now_ms, std.time.ms_per_s);
    return switch (kind) {
        .public => .{
            .from_s = now_s - @mod(now_s, std.time.s_per_day),
            .for_s = link_public_s,
        },
        .private => .{ .from_s = now_s, .for_s = link_private_s },
    };
}

// =====================================================================
// Tests
// =====================================================================

const testing = std.testing;

test "pack store: the order of a list is that of the keys as text" {
    var prng = stdx.PRNG.from_seed_testing();
    for (0..2000) |_| {
        var objects: [2]Object = undefined;
        for (&objects) |*object| object.* = .{
            .kind = prng.enum_uniform(Kind),
            .time_ms = prng.range_inclusive(u8, 1, 17),
            .random = prng.range_inclusive(u128, 1, 17),
            .size = prng.range_inclusive(u32, 0, 17),
            .extension = prng.enum_uniform(pack_name.Extension),
        };
        var keys: [2][pack_name.key_size_max]u8 = undefined;
        const order = std.mem.order(
            u8,
            objects[0].key_write(&keys[0]),
            objects[1].key_write(&keys[1]),
        );
        try testing.expectEqual(order == .lt, less_than({}, objects[0], objects[1]));
        try testing.expectEqual(order == .gt, less_than({}, objects[1], objects[0]));
        try testing.expectEqual(order == .eq, objects[0].equal(&objects[1]));
    }
}

test "pack store: a public link is the same all day, a private one is short" {
    const day_ms = std.time.ms_per_day;
    const noon_ms = 20_000 * day_ms + day_ms / 2;
    const public = link_window(.public, noon_ms);
    try testing.expectEqual(20_000 * std.time.s_per_day, public.from_s);
    try testing.expectEqual(public, link_window(.public, 20_001 * day_ms - 1));
    try testing.expect(public.from_s != link_window(.public, 20_001 * day_ms).from_s);

    const private = link_window(.private, noon_ms);
    try testing.expectEqual(@divExact(noon_ms, 1000), private.from_s);
    try testing.expectEqual(300, private.for_s);
}

test "pack store: a doubt as one line of a log" {
    var buffer: [256]u8 = undefined;
    const doubt = Doubt.init(.refused, 403, "RequestTime\nTooSkewed" ++ "x" ** 60);
    try testing.expectEqualStrings(
        "the store refused, status 403: RequestTime?TooSkewed" ++ "x" ** 27,
        try std.fmt.bufPrint(&buffer, "{}", .{&doubt}),
    );
    const cut = Doubt.init(.cut, 0, "");
    try testing.expectEqualStrings(
        "the connection to the store broke",
        try std.fmt.bufPrint(&buffer, "{}", .{&cut}),
    );
}
