//! The contract test of a store of packed files (`pack_store.zig`): one
//! set of cases that every store runs, a real bucket too
//! (`zig build scripts -- pack-bucket`), which is why it is no `test` and
//! says itself what was not held.
//!
//! Any call may end in `cannot_tell`, so a case is a run of steps that
//! ends early with `error.Doubt` when one does, and is run again with new
//! names until it has gone through once without a doubt. What a store may
//! do *with* its doubts is `pack_store_fuzz.zig`'s to check.
//!
//! `Harness` is one store with what a test needs around it:
//!
//!     store: *Store                 the store
//!     bytes_large: []u8             room for the largest file to try
//!     fn now_ms(*Harness) i64       the time given to the store last
//!     fn turn(*Harness) void        lets time go on, and ticks the store
//!     fn random(*Harness) u128      new each time, also between runs
//!     fn follow(*Harness, address: []const u8, into: []u8) Followed
//!                                   what a browser sent to it reads
//!     fn told(*Harness, *const Call) void
//!                                   called with every answer
//!     const runs_max: u32           the most often a case is begun

const std = @import("std");
const assert = std.debug.assert;
const stdx = @import("stdx");

const pack_name = @import("pack_name.zig");
const pack_store = @import("pack_store.zig");
const Object = pack_name.Object;
const Call = pack_store.Call;
const Answer = pack_store.Answer;

pub const Followed = union(enum) { bytes: []const u8, refused, cannot_tell };

/// `runs_max` for a store that fails on purpose. With one call in ten
/// doubtful, the longest case (some 15 calls) goes through one time in
/// five: 200 times without is a store that never goes through.
pub const runs_max_faulty = 200;

/// The most turns one call may take: with a turn of a millisecond of real
/// time or of a second of the simulator's, more than any bound of a store.
const turns_max = 1_000_000;

/// The most pages of a list that a case asks for. Other files of the same
/// moment may be between its own; more than this many are not.
const pages_max = 20;

/// The most files one run of the contract makes that are not yet deleted.
const made_max = 1024;

pub fn ContractType(comptime Harness: type) type {
    return struct {
        const Contract = @This();
        const runs_max: u32 = Harness.runs_max;

        harness: *Harness,
        /// The files of the cases so far, to be cleared away.
        made: stdx.BoundedArrayType(Object, made_max) = .{},

        const Error = error{ Doubt, ContractBroken };
        const Case = struct { name: []const u8, run: *const fn (*Contract) Error!void };

        const cases = [_]Case{
            .{ .name = "saved, and read back", .run = case_saved },
            .{ .name = "a name nobody used", .run = case_absent },
            .{ .name = "never replaced", .run = case_never_replaced },
            .{ .name = "deleted", .run = case_deleted },
            .{ .name = "listed by its hour and kind", .run = case_listed },
            .{ .name = "an upload that begins too late", .run = case_pass_ended },
            .{ .name = "no byte, one byte, many", .run = case_sizes },
            .{ .name = "read at a link", .run = case_link },
        };

        /// Runs every case, then removes every file it made and no other.
        pub fn run(harness: *Harness) !void {
            var contract: Contract = .{ .harness = harness };
            const result = contract.run_cases();
            const cleaned = contract.clean();
            try result;
            try cleaned;
        }

        fn run_cases(contract: *Contract) !void {
            for (cases) |case| {
                for (0..runs_max) |_| {
                    case.run(contract) catch |err| switch (err) {
                        error.Doubt => {
                            try contract.clean();
                            continue;
                        },
                        error.ContractBroken => {
                            std.debug.print("pack contract: not held in the case '{s}'\n", .{
                                case.name,
                            });
                            return error.ContractBroken;
                        },
                    };
                    break;
                } else {
                    std.debug.print("pack contract: '{s}' ended in a doubt {d} times\n", .{
                        case.name, runs_max,
                    });
                    return error.ContractDoubtful;
                }
            }
        }

        /// Every file is tried, also when one cannot be removed, and what is
        /// left is said by name: in a real bucket it is somebody's to remove.
        fn clean(contract: *Contract) !void {
            var left: u32 = 0;
            while (contract.made.count() > 0) {
                const object = contract.made.get(contract.made.count() - 1);
                contract.made.truncate(contract.made.count() - 1);
                for (0..runs_max) |_| {
                    if (contract.ask(.{ .delete = object }) == .deleted) break;
                } else {
                    var buffer: [pack_name.key_size_max]u8 = undefined;
                    std.debug.print("pack contract: perhaps left behind: {s}\n", .{
                        object.key_write(&buffer),
                    });
                    left += 1;
                }
            }
            if (left > 0) return error.ContractLeftFiles;
        }

        // The cases.

        fn case_saved(contract: *Contract) Error!void {
            for ([_]pack_name.Kind{ .public, .private }) |kind| {
                const object = contract.object_new(kind, 9, .jpg);
                try contract.save(&object, "a picture");
                try contract.reads(&object, "a picture");
            }
        }

        fn case_absent(contract: *Contract) Error!void {
            const object = contract.object_new(.public, 5, .pdf);
            var into: [5]u8 = undefined;
            try held((try contract.sure(.{ .stat = object })) == .not_there, "stat: not there");
            const get = try contract.sure(.{ .get = .{ .object = object, .into = &into } });
            try held(get == .not_there, "get: not there");
            try held(
                (try contract.sure(.{ .delete = object })) == .deleted,
                "to delete what is not there is no failure",
            );
        }

        fn case_never_replaced(contract: *Contract) Error!void {
            const object = contract.object_new(.private, 5, .txt);
            try contract.save(&object, "first");
            // The other bytes last: the first ones would hide a store that
            // replaces.
            for ([_][]const u8{ "first", "other" }) |bytes| {
                const again = try contract.sure(.{ .put = .{ .object = object, .bytes = bytes } });
                try held(again == .exists, "a second put is told that the name is taken");
            }
            try contract.reads(&object, "first");
        }

        fn case_deleted(contract: *Contract) Error!void {
            const object = contract.object_new(.public, 4, .png);
            const other = contract.object_new(.public, 4, .png);
            try contract.save(&object, "gone");
            try contract.save(&other, "kept");
            try held((try contract.sure(.{ .delete = object })) == .deleted, "deleted");
            try held((try contract.sure(.{ .stat = object })) == .not_there, "it is gone");
            try contract.reads(&other, "kept");
        }

        fn case_listed(contract: *Contract) Error!void {
            // Of one moment, so that they are beside each other in the
            // list also where other people's are.
            const time_ms = contract.harness.now_ms();
            var objects: [5]Object = undefined;
            for (&objects, 0..) |*object, index| {
                object.* = contract.object_new(.private, @intCast(index), .csv);
                object.time_ms = time_ms;
            }
            const public = contract.object_new(.public, 0, .csv);
            for (&objects) |*object| try contract.save(object, "12345"[0..object.size]);
            try contract.save(&public, "");
            std.mem.sort(Object, &objects, {}, pack_store.less_than);

            // Two at a time, from the first one on.
            const hour = objects[0].hour();
            var after = objects[0];
            var found: u32 = 1;
            for (0..pages_max) |_| {
                var page: [2]Object = undefined;
                const listed = (try contract.sure(.{ .list = .{
                    .kind = .private,
                    .hour = hour,
                    .after = after,
                    .into = &page,
                } })).listed;
                for (page[0..listed.count]) |*object| {
                    try held(object.kind == .private, "listed: only the kind asked for");
                    try held(object.hour() == hour, "listed: only the hour asked for");
                    try held(pack_store.less_than({}, after, object.*), "listed: in order");
                    after = object.*;
                    if (found < objects.len and object.equal(&objects[found])) found += 1;
                }
                if (found == objects.len) break;
                try held(listed.more, "listed: every file, or told that there are more");
            }
            try held(found == objects.len, "listed: every file");

            // From the start of the hour, and the hours beside it, which hold
            // none of them.
            for ([_]u32{ hour - 1, hour, hour + 1 }) |hour_asked| {
                var page: [pack_store.list_max]Object = undefined;
                const listed = (try contract.sure(.{ .list = .{
                    .kind = .private,
                    .hour = hour_asked,
                    .after = null,
                    .into = &page,
                } })).listed;
                var ours: u32 = 0;
                for (page[0..listed.count]) |*object| {
                    try held(object.hour() == hour_asked, "listed: only the hour asked for");
                    for (&objects) |*our| ours += @intFromBool(our.equal(object));
                }
                if (hour_asked == hour and !listed.more) {
                    try held(ours == objects.len, "listed: every file of the hour");
                }
            }
        }

        fn case_pass_ended(contract: *Contract) Error!void {
            var object = contract.object_new(.public, 4, .gif);
            object.time_ms -= pack_store.pass_ms + 60_000;
            contract.made.slice()[contract.made.count() - 1] = object;
            const answer = contract.ask(.{ .put = .{ .object = object, .bytes = "late" } });
            try held(answer != .saved, "an upload that begins too late is not saved");
            try held(answer != .exists, "an upload that begins too late finds nothing there");
            try held(
                (try contract.sure(.{ .stat = object })) == .not_there,
                "an upload that began too late is not there",
            );
        }

        fn case_sizes(contract: *Contract) Error!void {
            const large = contract.harness.bytes_large;
            for (large, 0..) |*byte, index| byte.* = @truncate(index *% 31 +% (index >> 8));
            for ([_]usize{ 0, 1, large.len / 2 }) |size| {
                const object = contract.object_new(.private, @intCast(size), .zip);
                try contract.save(&object, large[0..size]);
                try contract.reads(&object, large[0..size]);
            }
        }

        fn case_link(contract: *Contract) Error!void {
            const harness = contract.harness;
            for ([_]pack_name.Kind{ .public, .private }) |kind| {
                const object = contract.object_new(kind, 6, .webp);
                try contract.save(&object, "linked");
                var buffer: [pack_store.link_size_max]u8 = undefined;
                const download = if (kind == .private) "a b.webp" else "";
                const address = harness.store.link(&object, download, &buffer);
                var into: [64]u8 = undefined;
                switch (harness.follow(address, &into)) {
                    .bytes => |bytes| try held(
                        std.mem.eql(u8, bytes, "linked"),
                        "a link: the file's bytes",
                    ),
                    .refused => try held(false, "a link: read by whoever has it"),
                    .cannot_tell => return error.Doubt,
                }
                // Turned to another file.
                const place = std.mem.indexOf(u8, address, pack_name.key_prefix).?;
                const digit = &buffer[place + pack_name.key_prefix.len + 20];
                digit.* = if (digit.* == '0') '1' else '0';
                switch (harness.follow(buffer[0..address.len], &into)) {
                    .bytes => try held(false, "a link: good for one file only"),
                    .refused => {},
                    .cannot_tell => return error.Doubt,
                }
            }
        }

        // The steps.

        fn object_new(
            contract: *Contract,
            kind: pack_name.Kind,
            size: u32,
            extension: pack_name.Extension,
        ) Object {
            const object: Object = .{
                .kind = kind,
                .time_ms = contract.harness.now_ms(),
                .random = contract.harness.random(),
                .size = size,
                .extension = extension,
            };
            contract.made.push(object);
            return object;
        }

        fn save(contract: *Contract, object: *const Object, bytes: []const u8) Error!void {
            assert(bytes.len == object.size);
            const answer = try contract.sure(.{ .put = .{ .object = object.*, .bytes = bytes } });
            // A store that asks twice, by itself, finds what its first try
            // saved. Always is another matter: this case then never ends.
            if (answer == .exists) return error.Doubt;
            try held(answer == .saved, "a put to a new name saves");
        }

        /// The file is there, whole.
        fn reads(contract: *Contract, object: *const Object, bytes: []const u8) Error!void {
            const large = contract.harness.bytes_large;
            const stat = try contract.sure(.{ .stat = object.* });
            try held(stat == .there, "stat: a saved file is there");
            try held(stat.there == bytes.len, "stat: with its size");
            // The upper half, since the lower may be what was put.
            const into = large[large.len / 2 ..];
            const get = try contract.sure(.{ .get = .{ .object = object.*, .into = into } });
            try held(get == .there, "get: a saved file is there");
            try held(std.mem.eql(u8, into[0..bytes.len], bytes), "get: its bytes, unchanged");
        }

        fn sure(contract: *Contract, request: pack_store.Request) Error!Answer {
            const answer = contract.ask(request);
            if (answer == .cannot_tell) return error.Doubt;
            return answer;
        }

        fn ask(contract: *Contract, request: pack_store.Request) Answer {
            const harness = contract.harness;
            var call: Call = .{ .request = request };
            for (0..turns_max) |_| {
                if (harness.store.room()) break;
                harness.turn();
            } else @panic("pack contract: the store never has room");
            harness.store.submit(&call);
            for (0..turns_max) |_| {
                if (call.answer) |answer| {
                    harness.told(&call);
                    return answer;
                }
                harness.turn();
            }
            // Not an error: the store still holds this frame's memory.
            @panic("pack contract: a call was never answered");
        }

        fn held(condition: bool, what: []const u8) Error!void {
            if (condition) return;
            std.debug.print("pack contract: not held: {s}\n", .{what});
            return error.ContractBroken;
        }
    };
}
