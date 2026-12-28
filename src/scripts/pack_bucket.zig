//! Runs the contract test of packed files against a real bucket: whether
//! this provider, with this key, can keep an application's files.
//!
//!     PACK_ADDRESS=https://<endpoint>/<bucket> PACK_KEY_ID=... \
//!         PACK_SECRET=... zig build scripts -- pack-bucket
//!
//! The same cases that the store in memory and the folder pass in the
//! tests (`src/framework/pack_contract.zig`): about a hundred calls and
//! 10 MB. It removes the files it made and touches nothing else; the names
//! hold 128 random bits. What it left because the provider stopped
//! answering is said at the end, by name.
//!
//! The key is read from the environment and is never printed. Nor is any
//! address: a signed one is a permission.
//!
//! No gate runs this, for it needs an account. The faults that a provider
//! cannot be asked for are tried by the tests of `pack_cloud.zig`.

const std = @import("std");

const Shell = @import("../shell.zig");
const pack_cloud = @import("../framework/pack_cloud.zig");
const pack_contract = @import("../framework/pack_contract.zig");
const pack_name = @import("../framework/pack_name.zig");
const pack_sign = @import("../framework/pack_sign.zig");
const pack_store = @import("../framework/pack_store.zig");

const log = std.log.scoped(.pack_bucket);

/// The most calls that are made. What it bounds: what a run can cost. One
/// that goes well takes about 100. An excess: the rest is told "no", and
/// only what was made is still removed.
const calls_max = 300;

/// The largest file that is tried, as the contract test tries it: half of
/// this. Enough for more than one read and write of a socket, and a
/// second's work.
const bytes_large_size = 8 * 1024 * 1024;

const environment = struct {
    const address = "PACK_ADDRESS";
    const key_id = "PACK_KEY_ID";
    const secret = "PACK_SECRET";
};

pub fn main(_: *Shell, gpa: std.mem.Allocator) !void {
    const account = pack_sign.Account.parse(
        std.posix.getenv(environment.address) orelse return usage(environment.address),
        std.posix.getenv(environment.key_id) orelse return usage(environment.key_id),
        std.posix.getenv(environment.secret) orelse return usage(environment.secret),
    ) catch |err| {
        const variable = switch (err) {
            error.AddressInvalid, error.BucketInvalid => environment.address,
            error.KeyIdInvalid => environment.key_id,
            error.SecretInvalid => environment.secret,
        };
        log.err("{s} cannot be used: {s}", .{ variable, @errorName(err) });
        return err;
    };

    const cloud = try gpa.create(pack_cloud.Cloud);
    defer gpa.destroy(cloud);

    try cloud.start(gpa, std.time.milliTimestamp(), .{ .account = account });
    defer cloud.stop();

    const bytes_large = try gpa.alloc(u8, bytes_large_size);
    defer gpa.free(bytes_large);

    var store: Counted = .{ .cloud = cloud };
    var harness: Harness = .{ .store = &store, .bytes_large = bytes_large };
    const result = pack_contract.ContractType(Harness).run(&harness);
    log.info("{d} calls, {d} ended in a doubt", .{ store.calls, harness.doubts });
    result catch |err| {
        log.err("this bucket cannot be used for packed files: {s}", .{@errorName(err)});
        return err;
    };
    log.info("this bucket holds the contract", .{});
}

fn usage(variable: []const u8) error{NotSet} {
    log.err("{s} is not set. Three are needed: {s} (https://<endpoint>/<bucket>), " ++
        "{s} and {s}, of a key that may read, write, list and delete there", .{
        variable, environment.address, environment.key_id, environment.secret,
    });
    return error.NotSet;
}

/// The cloud store, with a bound on what it is asked.
const Counted = struct {
    cloud: *pack_cloud.Cloud,
    calls: u32 = 0,
    refused: ?*pack_store.Call = null,

    pub fn room(store: *Counted) bool {
        return store.refused == null and store.cloud.room();
    }

    pub fn submit(store: *Counted, call: *pack_store.Call) void {
        if (store.calls >= calls_max and call.request != .delete) {
            store.refused = call;
            return;
        }
        store.calls += 1;
        store.cloud.submit(call);
    }

    pub fn tick(store: *Counted, now_ms: i64) void {
        store.cloud.tick(now_ms);
        if (store.refused) |call| {
            store.refused = null;
            call.answered(.{
                .cannot_tell = pack_store.Doubt.init(.simulated, 0, "the run's own limit of calls"),
            });
        }
    }

    pub fn link(
        store: *const Counted,
        object: *const pack_name.Object,
        download: []const u8,
        buffer: *[pack_store.link_size_max]u8,
    ) []const u8 {
        return store.cloud.link(object, download, buffer);
    }
};

const Harness = struct {
    store: *Counted,
    bytes_large: []u8,
    doubts: u32 = 0,

    /// Each case is begun this often at the most: a provider that is well
    /// ends one call in thousands in a doubt.
    pub const runs_max = 4;

    pub fn now_ms(harness: *Harness) i64 {
        return harness.store.cloud.now_ms;
    }

    pub fn turn(harness: *Harness) void {
        harness.store.tick(std.time.milliTimestamp());
        std.time.sleep(std.time.ns_per_ms);
    }

    pub fn random(_: *Harness) u128 {
        return std.crypto.random.int(u128) | 1;
    }

    pub fn follow(
        harness: *Harness,
        address: []const u8,
        into: []u8,
    ) pack_contract.Followed {
        harness.store.calls += 1;
        return harness.store.cloud.link_follow(address, into);
    }

    pub fn told(harness: *Harness, call: *const pack_store.Call) void {
        const doubt = switch (call.answer.?) {
            .cannot_tell => |*doubt| doubt,
            else => return,
        };
        harness.doubts += 1;
        log.warn("{s}: {}", .{ @tagName(call.request), doubt });
    }
};
