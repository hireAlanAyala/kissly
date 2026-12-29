//! What ends the packed files that nobody saved (`docs/plans/pack.md`): an
//! upload whose form was never sent, or whose save was refused. A file that
//! a save has named is never deleted here.
//!
//! **Which files.** Only those this server let in, which their names say: a
//! server draws one random number for each hour in which it lets files in,
//! writes it into the database (`tiger_web_pack_hours`), and begins the
//! random part of every name with it (`pack_pass.random_of`). A bucket may
//! be shared by mistake, by a site and a trial of it, and each would then
//! find files there that its own database knows nothing of. It leaves them.
//! A copy of a database has the hours of the site it was made of, so a
//! restore forgets them (`Storage.pack_hours_forget`): too few files are
//! deleted then, and never one too many.
//!
//! **When.** Each hour is gone through twice. First when its last file is
//! `pack_store.expiry_ms` old, an hour after the last save that could have
//! named it (`pack_store.claim_ms`). Then a day after, for the upload that a
//! store ended late: no store says how late it can be. Then the hour is
//! forgotten.
//!
//! **How.** One call of the store at a time, once a tick at most, beside
//! the "done"s of pages: a list of up to `pack_store.list_max` files, and a
//! delete for each that is one of ours and was not saved. An hour with any
//! call that could not be told is gone through again later, whole: every
//! call here can be made twice. A server that dies begins the hour again.
//!
//! An hour without an upload has no row, so a site where nobody adds files
//! asks its store nothing.
//!
//! Functions that take the server (`Server.PackExpiry`), and their state,
//! `Expiry`.

const std = @import("std");
const assert = std.debug.assert;

const constants = @import("constants.zig");
const marks = @import("marks.zig");
const pack_name = @import("pack_name.zig");
const pack_pass = @import("pack_pass.zig");
const pack_store = @import("pack_store.zig");
const storage_packs = @import("storage_packs.zig");
const Object = pack_name.Object;
// The server's scope: these lines are the server's, wherever they are.
const log = marks.wrap_log(std.log.scoped(.server));

/// How long nothing is done once every hour that was due has been gone
/// through. What it bounds: what is asked of a store that refuses, and how
/// late a deletion is. Why 10 minutes: files go two hours after their
/// upload, to the hour, and nobody waits for it.
const rest_ticks = @divExact(10 * std.time.ms_per_min, constants.tick_ms);

/// How many hours after its own an hour is gone through first, and last.
const first_hours: i64 = @divExact(pack_store.expiry_ms, pack_name.hour_ms) + 1;
const last_hours: i64 = first_hours + 24;

comptime {
    // Its youngest file, of its last moment, can no longer be saved.
    assert((first_hours - 1) * pack_name.hour_ms >= 2 * pack_store.claim_ms);
}

pub const Expiry = struct {
    /// The hour that files are let in now, and the number their names begin
    /// with. The hour is none before the first.
    hour: ?u32 = null,
    tag: u64 = 0,

    /// The hour gone through now: between two, the last one, so that one
    /// that failed keeps no other waiting.
    row: ?Row = null,
    looking: bool = false,
    /// Since when nothing is done.
    rest_tick: ?u32 = null,

    kind: pack_name.Kind = .public,
    call: pack_store.Call = undefined,
    /// Whether the store has `call`.
    asked: bool = false,
    /// The last list, of which those before `index` are done with.
    objects: [pack_store.list_max]Object = undefined,
    count: u32 = 0,
    index: u32 = 0,
    more: bool = false,

    deleted: u32 = 0,
    /// A call of this hour that could not be told: the last.
    doubt: ?pack_store.Doubt = null,

    /// `Storage.PackHour`, which every project's storage has its own of.
    const Row = struct { hour: u32, tag: u64, looked: bool };
};

pub fn ServerPacksExpiryType(comptime App: type, comptime Server: type) type {
    return struct {
        /// A file that is let in now.
        pub fn object_make(
            server: *Server,
            kind: pack_name.Kind,
            size: u32,
            extension: pack_name.Extension,
        ) Object {
            const packs = server.packs.?;
            const now_ms = server.state_machine.now_ms;
            const drawn = server.state_machine.prng.int(u128);
            const hour: u32 = @intCast(@divFloor(now_ms, pack_name.hour_ms));
            const tag = tag_of_hour(server, hour);
            const object: Object = .{
                .kind = kind,
                .time_ms = now_ms,
                .random = pack_pass.random_of(now_ms, drawn, tag, &packs.key),
                .size = size,
                .extension = extension,
            };
            assert(object.hour() == hour);
            assert(pack_pass.tag_of(&object) == tag);
            return object;
        }

        /// The number that names of this hour begin with, written down
        /// before the first of them is given.
        fn tag_of_hour(server: *Server, hour: u32) u64 {
            const expiry = &server.packs.?.expiry;
            if (expiry.hour) |hour_now| {
                if (hour_now == hour) return expiry.tag;
            }
            expiry.hour = hour;
            expiry.tag = server.state_machine.prng.int(u64) | 1; // Never zero.
            if (!server.state_machine.storage.pack_hour_begin(hour, expiry.tag)) {
                // Uploads go on: a save says on its own that the disk is full.
                log.mark.warn("pack: the database could not be written, so files that are " ++
                    "added in this hour and never saved stay in the store", .{});
            }
            return expiry.tag;
        }

        /// Once a tick, after the store's own (`Server.Packing.tick`).
        pub fn tick(server: *Server) void {
            if (comptime !App.uses_pack) return;
            const expiry = &server.packs.?.expiry;
            if (expiry.asked) {
                if (expiry.call.answer == null) return;
                expiry.asked = false;
                told(server, &expiry.call.answer.?);
            }
            if (!expiry.looking and !row_take(server)) return;
            if (!server.packs.?.store.room()) return;
            next(server);
        }

        /// Whether there is an hour to go through now.
        fn row_take(server: *Server) bool {
            const expiry = &server.packs.?.expiry;
            assert(!expiry.looking);
            if (expiry.rest_tick) |since| {
                if (server.tick_count -% since < rest_ticks) return false;
                expiry.rest_tick = null;
            }
            const storage = server.state_machine.storage;
            const hour_now = @divFloor(server.state_machine.now_ms, pack_name.hour_ms);
            const row = storage.pack_hour_next(
                if (expiry.row) |row| .{
                    .hour = row.hour,
                    .tag = row.tag,
                    .looked = row.looked,
                } else null,
                hour_now - first_hours,
                hour_now - last_hours,
            ) orelse {
                expiry.row = null;
                expiry.rest_tick = server.tick_count;
                return false;
            };
            expiry.row = .{ .hour = row.hour, .tag = row.tag, .looked = row.looked };
            expiry.looking = true;
            expiry.deleted = 0;
            expiry.doubt = null;
            expiry.kind = .public;
            list_ask(expiry, null);
            return true;
        }

        /// What the last call was told.
        fn told(server: *Server, answer: *const pack_store.Answer) void {
            const expiry = &server.packs.?.expiry;
            assert(expiry.looking);
            switch (answer.*) {
                .listed => |listed| {
                    expiry.count = listed.count;
                    expiry.more = listed.more;
                    expiry.index = 0;
                },
                .deleted => {
                    expiry.deleted += 1;
                    expiry.index += 1;
                },
                .cannot_tell => |doubt| {
                    expiry.doubt = doubt;
                    switch (expiry.call.request) {
                        // One file that stays keeps no other.
                        .delete => expiry.index += 1,
                        // What was not listed cannot be gone through.
                        .list => return row_end(server),
                        else => unreachable,
                    }
                },
                else => unreachable, // The answers to a list and a delete.
            }
        }

        /// The next call: to delete the next file of the list that is to
        /// go, or for the next list; or the hour ends.
        fn next(server: *Server) void {
            const expiry = &server.packs.?.expiry;
            assert(!expiry.asked);
            if (!expiry.looking) return;
            // Submitted once there was room (`list_ask`).
            if (expiry.call.answer == null) return submit(server);
            while (expiry.index < expiry.count) : (expiry.index += 1) {
                const object = &expiry.objects[expiry.index];
                if (!to_go(server, object)) continue;
                expiry.call = .{ .request = .{ .delete = object.* } };
                return submit(server);
            }
            if (expiry.more) {
                assert(expiry.count > 0);
                list_ask(expiry, expiry.objects[expiry.count - 1]);
                return submit(server);
            }
            if (expiry.kind == .public) {
                expiry.kind = .private;
                list_ask(expiry, null);
                return submit(server);
            }
            row_end(server);
        }

        fn list_ask(expiry: *Expiry, after: ?Object) void {
            assert(!expiry.asked);
            expiry.count = 0;
            expiry.index = 0;
            expiry.more = false;
            expiry.call = .{ .request = .{ .list = .{
                .kind = expiry.kind,
                .hour = expiry.row.?.hour,
                .after = after,
                .into = &expiry.objects,
            } } };
        }

        fn submit(server: *Server) void {
            const packs = server.packs.?;
            assert(packs.expiry.call.answer == null);
            packs.expiry.asked = true;
            packs.store.submit(&packs.expiry.call);
        }

        /// Whether nobody can save the file any more, nobody has, no action
        /// deleted it, and this server let it in.
        fn to_go(server: *Server, object: *const Object) bool {
            const expiry = &server.packs.?.expiry;
            const row = &expiry.row.?;
            assert(object.kind == expiry.kind);
            assert(object.hour() == row.hour);
            if (pack_pass.tag_of(object) != row.tag) return false;
            // Else the clock was set back while the hour was gone through.
            const age_ms = server.state_machine.now_ms - object.time_ms;
            if (age_ms < pack_store.expiry_ms) {
                expiry.doubt = pack_store.Doubt.init(.time, 0, "the clock was set back");
                return false;
            }
            var key_buffer: [pack_name.key_size_max]u8 = undefined;
            const file = object.key_write(&key_buffer);
            const storage = server.state_machine.storage;
            // A file that an action deleted is neither kept nor held, and
            // is the eraser's alone: its bytes stay the owner's days
            // (`server_packs_erase.zig`). Not one whose bytes are erased:
            // what a late upload puts back after that goes here, as any
            // upload nobody saved. Bytes that arrive before the eraser's
            // turn go with it, whenever this hour was forgotten; after
            // both, they arrive later than this file takes any upload to.
            if (storage_packs.deleted(storage, file) == .deleted) return false;
            // What a worker was given ends with the worker
            // (`storage_packs.holds_end`), not here.
            return !storage.pack_claimed(file) and !storage_packs.held(storage, file);
        }

        /// The hour is gone through, or it could not be.
        fn row_end(server: *Server) void {
            const expiry = &server.packs.?.expiry;
            assert(expiry.looking);
            assert(!expiry.asked);
            expiry.looking = false;
            const row = &expiry.row.?;
            if (expiry.deleted > 0) {
                log.mark.info("pack: {d} file(s) deleted that were added {d} hours ago and that " ++
                    "nobody saved", .{
                    expiry.deleted,
                    @divFloor(server.state_machine.now_ms, pack_name.hour_ms) - row.hour,
                });
            }
            if (expiry.doubt) |*doubt| {
                log.mark.warn("pack: files that nobody saved could not all be deleted: {}. " ++
                    "It is tried again in {d} minutes", .{
                    doubt.*,
                    @divExact(rest_ticks * constants.tick_ms, std.time.ms_per_min),
                });
                return;
            }
            const storage = server.state_machine.storage;
            // Not written: gone through once more, and nothing is lost.
            _ = if (row.looked)
                storage.pack_hour_end(row.hour, row.tag)
            else
                storage.pack_hour_looked(row.hour, row.tag);
        }
    };
}
