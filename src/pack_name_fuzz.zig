//! Packed files' names fuzzer: the search for names in a text
//! (`framework/pack_name.zig`, `Finder`), which reads what a visitor may
//! have typed, against the same rule written the plain way.
//!
//! A text is made of names, whole ones, names of another key, names cut or
//! with one byte changed, pieces of names, runs of backslashes and other
//! bytes, glued in any order, so that they touch and overlap. The model
//! looks at every place, one byte at a time, asks `read` whether the text
//! there, with the prefix put back before it, is a name of each length a
//! name can have, and goes on behind it. Both must find the same names in
//! the same order, and count the same look-alikes.
//!
//! Beside that, any name is written, read back, and read as a store's key.

const std = @import("std");
const assert = std.debug.assert;
const stdx = @import("stdx");
const PRNG = stdx.PRNG;

const auth = @import("framework/auth.zig");
const pack_name = @import("framework/pack_name.zig");
const Object = pack_name.Object;
const FuzzArgs = @import("fuzz_lib.zig").FuzzArgs;

const log = std.log.scoped(.fuzz);

const text_size_max = 2048;
const word = "engine-pack";

const Text = stdx.BoundedArrayType(u8, text_size_max);

const Seen = struct { names: u32 = 0, lookalikes: u32 = 0, escaped: u32 = 0 };

fn object_random(prng: *PRNG) Object {
    return .{
        .kind = prng.enum_uniform(pack_name.Kind),
        .time_ms = prng.range_inclusive(u48, 1, pack_name.time_ms_max),
        .random = prng.int(u128) | 1,
        .size = prng.int(u32),
        .extension = prng.enum_uniform(pack_name.Extension),
    };
}

fn push(text: *Text, bytes: []const u8) void {
    const room = text.unused_capacity_slice().len;
    text.push_slice(bytes[0..@min(room, bytes.len)]);
}

fn piece_push(prng: *PRNG, text: *Text, key: *const auth.Key, key_other: *const auth.Key) void {
    var buffer: [pack_name.name_size_max]u8 = undefined;
    const object = object_random(prng);
    const name = pack_name.write(&buffer, &object, key);
    switch (prng.chances(.{
        .whole = 6,
        .escaped = 4,
        .other_key = 2,
        .changed = 3,
        .piece = 4,
        .backslashes = 2,
        .word = 2,
        .any = 3,
    })) {
        .whole => push(text, name),
        .escaped => {
            // The slashes as JSON writes them, some levels deep, and one
            // more than is taken.
            const slashes = [_][]const u8{ "/", "u002f", "u002F", "u002e" };
            for ([_][]const u8{ word, name[pack_name.prefix.len..] }) |part| {
                for (0..prng.range_inclusive(u32, 0, 17)) |_| push(text, "\\");
                push(text, slashes[prng.index(slashes)]);
                push(text, part);
            }
        },
        .other_key => push(text, pack_name.write(&buffer, &object, key_other)),
        .changed => {
            buffer[prng.index(name)] = prng.int(u8);
            push(text, buffer[0..name.len]);
        },
        .piece => {
            const start = prng.index(name);
            push(text, name[start..][0..prng.range_inclusive(u64, 0, name.len - start)]);
        },
        .backslashes => for (0..prng.range_inclusive(u32, 1, 20)) |_| push(text, "\\"),
        .word => push(text, word),
        .any => for (0..prng.range_inclusive(u32, 1, 40)) |_| {
            push(text, &.{if (prng.boolean()) prng.int(u8) else 'k'});
        },
    }
}

/// How many bytes after `word` are a slash, by the rule read again: up to
/// 15 backslashes and `/`, or 1 to 15 of them and `u002f`.
fn model_slash(rest: []const u8) ?usize {
    for (0..16) |backslashes| {
        if (rest.len <= backslashes) return null;
        const after = rest[backslashes..];
        if (after[0] == '/') return backslashes + 1;
        if (backslashes > 0) {
            for ([_][]const u8{ "u002f", "u002F", "U002f", "U002F" }) |escape| {
                if (std.mem.startsWith(u8, after, escape)) return backslashes + escape.len;
            }
        }
        if (after[0] != '\\') return null;
    }
    return null;
}

fn check(text: []const u8, key: *const auth.Key, seen: *Seen) void {
    var finder: pack_name.Finder = .{ .text = text };
    var lookalikes: u32 = 0;
    var at: usize = 0;
    while (at < text.len) {
        if (!std.mem.startsWith(u8, text[at..], word)) {
            at += 1;
            continue;
        }
        at += word.len;
        const slash = model_slash(text[at..]) orelse continue;
        const rest = text[at + slash ..];
        const found: ?struct { object: Object, size: usize } = for (1..rest.len + 1) |size| {
            var buffer: [pack_name.name_size_max]u8 = undefined;
            const name = std.fmt.bufPrint(&buffer, pack_name.prefix ++ "{s}", .{
                rest[0..size],
            }) catch break null;
            if (pack_name.read(name, key)) |object| break .{ .object = object, .size = size };
        } else null;
        if (found) |name| {
            const object = finder.next(key).?;
            assert(object.equal(&name.object));
            at += slash + name.size;
            seen.names += 1;
            if (slash > 1) seen.escaped += 1;
        } else {
            lookalikes += 1;
        }
    }
    assert(finder.next(key) == null);
    assert(finder.lookalikes == lookalikes);
    seen.lookalikes += lookalikes;
}

pub fn main(_: std.mem.Allocator, args: FuzzArgs) !void {
    const events_max = args.events_max orelse 50_000;
    var prng = PRNG.from_seed(args.seed);
    var secrets: [2][auth.key_length]u8 = undefined;
    for (&secrets) |*secret| prng.fill(secret);
    const key = auth.Key.init(&secrets[0]);
    const key_other = auth.Key.init(&secrets[1]);

    var seen: Seen = .{};
    for (0..events_max) |_| {
        const object = object_random(&prng);
        var name_buffer: [pack_name.name_size_max]u8 = undefined;
        var key_buffer: [pack_name.key_size_max]u8 = undefined;
        const name = pack_name.write(&name_buffer, &object, &key);
        assert(object.equal(&pack_name.read(name, &key).?));
        assert(pack_name.read(name, &key_other) == null);
        assert(object.equal(&Object.key_read(object.key_write(&key_buffer)).?));

        var text: Text = .{};
        for (0..prng.range_inclusive(u32, 0, 8)) |_| {
            piece_push(&prng, &text, &key, &key_other);
        }
        check(text.const_slice(), &key, &seen);
    }
    log.info("pack name: {}", .{seen});
    if (events_max < 1000) return;
    assert(seen.names > events_max / 4);
    assert(seen.lookalikes > events_max / 4);
    assert(seen.escaped > 0);
}
