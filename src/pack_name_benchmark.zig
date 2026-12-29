//! What it costs to look for the names of files in a handler's answer
//! (`Finder` of `framework/pack_name.zig`): every answer of a project that
//! uses `pack` is searched, inside the one thread of the server.
//!
//! Four texts:
//!
//! - **small**, 256 bytes of prose, a thousand times: the save of a form
//!   with no name in it, which is nearly every save.
//! - **ordinary**, 60 KiB: JSON of prose with a real name every 4 KiB, a
//!   large page's worth of rows.
//! - **lookalikes**, 256 KiB: nothing but names whose mac does not hold,
//!   end to end. The dearest text there is, one HMAC for each 105 bytes,
//!   and one that a visitor can send.
//! - **near**, 256 KiB: the word itself end to end with no slash after it,
//!   the dearest text without an HMAC.
//!
//! **Actionability:** if `ordinary` rises, look at `word_find`, whose 32
//! places at once are what makes it cheap; if `lookalikes` does, at
//! `mac_of`, whose message must stay within one block of SHA-256.
//!
//! **Budget:** `docs/internal/benchmark-budgets.md#pack_name_benchmarkzig`.

const std = @import("std");
const assert = std.debug.assert;
const stdx = @import("stdx");

const Bench = @import("framework/bench.zig");
const auth = @import("framework/auth.zig");
const pack_name = @import("framework/pack_name.zig");

const repetitions = 35;

const small_size = 256;
const small_count = 1_000;
const ordinary_size = 60 * 1024;
const worst_size = 256 * 1024;
const name_every = 4 * 1024;

// Budgets: see docs/internal/benchmark-budgets.md.
const budget_ns_small_max: stdx.Duration = .{ .ns = 10_000_000 };
const budget_ns_ordinary_max: stdx.Duration = .{ .ns = 600_000 };
const budget_ns_lookalikes_max: stdx.Duration = .{ .ns = 100_000_000 };
const budget_ns_near_max: stdx.Duration = .{ .ns = 8_000_000 };

const prose = "{\"title\":\"A week-end market in Kirkwall\",\"body\":\"We took the ferry back " ++
    "at six, and the sky kept its light until ten. Ask for the smoked fish - the cook knows.\"},";

const object: pack_name.Object = .{
    .kind = .private,
    .time_ms = 1_798_300_800_123,
    .random = 0x0123_4567_89ab_cdef_0123_4567_89ab_cdef,
    .size = 2_345_678,
    .extension = .jpg,
};

fn fill(text: []u8, part: []const u8) void {
    for (text, 0..) |*byte, index| byte.* = part[index % part.len];
}

test "benchmark: pack_name" {
    var bench: Bench = .init();
    defer bench.deinit();

    const key = auth.Key.init("a benchmark's key, 32 bytes long");
    const other = auth.Key.init("another key, also 32 bytes long.");
    var name_buffer: [pack_name.name_size_max]u8 = undefined;
    var forged_buffer: [pack_name.name_size_max]u8 = undefined;
    const name = pack_name.write(&name_buffer, &object, &key);
    const forged = pack_name.write(&forged_buffer, &object, &other);

    const text = try std.testing.allocator.alloc(u8, worst_size);
    defer std.testing.allocator.free(text);

    fill(text[0..small_size], prose);
    const small_took = measure_small(&bench, text[0..small_size], &key);

    const ordinary = text[0..ordinary_size];
    fill(ordinary, prose);
    var names: u32 = 0;
    var at: usize = 0;
    while (at + name.len < ordinary.len) : (at += name_every) {
        stdx.copy_disjoint(.exact, u8, ordinary[at..][0..name.len], name);
        names += 1;
    }
    const ordinary_took = measure(&bench, ordinary, &key, names, 0);

    fill(text, forged);
    const lookalikes: u32 = @intCast(worst_size / forged.len + 1);
    const lookalikes_took = measure(&bench, text, &key, 0, lookalikes);

    fill(text, "engine-pack");
    const near_took = measure(&bench, text, &key, 0, 0);

    bench.report("pack_name small, {d} times = {d} ns", .{ small_count, small_took.ns });
    bench.report("pack_name ordinary = {d} ns", .{ordinary_took.ns});
    bench.report("pack_name lookalikes = {d} ns", .{lookalikes_took.ns});
    bench.report("pack_name near = {d} ns", .{near_took.ns});
    bench.assert_budget(small_took, budget_ns_small_max, "pack_name small");
    bench.assert_budget(ordinary_took, budget_ns_ordinary_max, "pack_name ordinary");
    bench.assert_budget(lookalikes_took, budget_ns_lookalikes_max, "pack_name lookalikes");
    bench.assert_budget(near_took, budget_ns_near_max, "pack_name near");
}

fn measure_small(bench: *Bench, text: []const u8, key: *const auth.Key) stdx.Duration {
    var samples: [repetitions]stdx.Duration = undefined;
    for (&samples) |*sample| {
        bench.start();
        for (0..small_count) |_| {
            var finder: pack_name.Finder = .{ .text = text };
            // Not worked out once for all of them.
            std.mem.doNotOptimizeAway(&finder);
            assert(finder.next(key) == null);
        }
        sample.* = bench.stop();
    }
    return bench.estimate(&samples);
}

fn measure(
    bench: *Bench,
    text: []const u8,
    key: *const auth.Key,
    names_expected: u32,
    lookalikes_expected: u32,
) stdx.Duration {
    var samples: [repetitions]stdx.Duration = undefined;
    for (&samples) |*sample| {
        var names: u32 = 0;
        var finder: pack_name.Finder = .{ .text = text };
        bench.start();
        while (finder.next(key)) |_| names += 1;
        sample.* = bench.stop();
        // It measured the work it says it did.
        assert(names == names_expected);
        assert(finder.lookalikes == lookalikes_expected);
    }
    return bench.estimate(&samples);
}
