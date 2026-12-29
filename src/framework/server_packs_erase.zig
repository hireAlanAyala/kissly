//! What erases the bytes of packed files that are kept no more
//! (`storage_packs.zig`, `tiger_web_packs_deleted`): those an action
//! deleted, once the days the site's owner gave have passed
//! (`--pack-delete-days`), and those a worker was given, at once after its
//! end, when no row named them.
//!
//! **Shown no more is not this.** A deleted file stops being shown with the
//! commit that deletes it (`server_packs.zig`, `shown`). This is only about
//! the bytes in the store, which are kept the owner's days so that a
//! database put back from a backup still finds the files its rows name.
//!
//! **When.** Every `rest_ticks`, and only after the database was synced:
//! what is erased is what was due before that sync. So a server that loses
//! power cannot come back with a row that names a file, from a commit that
//! its journal had not yet given to the database's file, whose bytes this
//! has erased.
//!
//! **How.** One call of the store at a time, once a tick at most, beside
//! the "done"s of pages and the expiry's calls. A delete of what is not
//! there is no failure, so every call here can be made twice, and a server
//! that dies begins again. A file that could not be erased is tried again
//! at the next round; the others go on.
//!
//! **A database that was put back** (`restore`) is a copy, and a copy does
//! not know whether it is alone. The site it was made of may run still on
//! the same bucket (a trial that was given the site's bucket by mistake),
//! and the database it replaced is kept, to be put back. Either may name
//! a file that this one would erase: one that it deletes, or one that a
//! worker held when the copy was made, which the start lets go since no
//! worker of the copy is run (`server_packs.zig`, `holds_sweep`). So for
//! `restored_wait_ms` after it was put back, it erases no file that is
//! older than that: the expiry's rule (`server_packs_expiry.zig`, "only
//! those this server let in"), with an end, since the days a site's owner
//! stated are a promise to the people the files are about. Which files
//! wait is read off their names, and nothing is written for it; when the
//! time is over they are erased as any other, in the round that finds
//! them. A file added after the restore is this database's alone, and
//! never waits. `docs/plans/files-for-good-design.md`, "A database that
//! was put back".
//!
//! A site that deletes nothing and gives no worker a file has an empty
//! table: two reads every ten minutes.
//!
//! Functions that take the server, and their state, `Erase`.

const std = @import("std");
const assert = std.debug.assert;

const constants = @import("constants.zig");
const marks = @import("marks.zig");
const pack_name = @import("pack_name.zig");
const pack_store = @import("pack_store.zig");
const storage_packs = @import("storage_packs.zig");
// The server's scope: these lines are the server's, wherever they are.
const log = marks.wrap_log(std.log.scoped(.server));

/// How long nothing is done between two rounds. What it bounds: how often
/// the database is synced for this, and how late bytes are erased. Why 10
/// minutes: a sync costs as much as a commit's own, and nobody waits for
/// the bytes of a deleted file to go: the least the owner can give is a
/// day's part, `0`, which then means "within ten minutes".
pub const rest_ticks = @divExact(10 * std.time.ms_per_min, constants.tick_ms);

/// The most days the bytes of a deleted file are kept
/// (`--pack-delete-days`). What it bounds: the flag's value, so that the
/// time in milliseconds fits and a slip (a number of seconds) is refused.
/// Why 3,650: ten years, past any backup's age. More is "never", which is
/// said by not deleting.
pub const days_max = 3_650;

/// How long a database that was put back from a copy erases no file older
/// than its restore. What it bounds: how long after a restore the bytes of
/// a file stay past the time they were due, and so how long somebody has
/// to see that a trial was given the site's bucket, to look at what the
/// unfinished workers were given, and to put back the database that was
/// replaced, with nothing lost. Why 7 days: a trial of a new version and a
/// restore of the wrong backup are over, or noticed, within days; a week
/// has every day of one in it; and longer would be a second answer to "how
/// long do deleted bytes stay", which is the owner's (`--pack-delete-days`).
/// A site whose days are 7 or more erases nothing later for it but what
/// was due when it was put back. An excess: none, a file older than the
/// restore is passed over until then, and `restore` and every start in
/// those days say so. No flag: it is said in
/// `docs/plans/files-for-good-design.md` which word of the operator's
/// would take its place.
pub const restored_wait_ms = 7 * std.time.ms_per_day;

pub const Erase = struct {
    /// How long the bytes of a file that an action deleted are kept. Null:
    /// the application deletes none (`App.uses_pack_delete`).
    days: ?u32 = null,
    /// Since when nothing is done. Null: a round is under way, or the
    /// first has not begun.
    rest_tick: ?u32 = null,
    /// A round is under way: what was due at these times is erased.
    round: ?Round = null,
    call: pack_store.Call = undefined,
    /// Whether the store has `call`.
    asked: bool = false,
    /// The file `call` is for, and after which the round goes on.
    file_buffer: [pack_name.key_size_max]u8 = undefined,
    file_size: u8 = 0,

    erased: u32 = 0,
    /// The files of this round that were due and wait: older than the
    /// restore of a database that was put back not long ago.
    waiting: u32 = 0,
    /// Whether this start has said that the database was put back.
    restored_said: bool = false,
    /// A call of this round that could not be told: the last.
    doubt: ?pack_store.Doubt = null,

    const Round = struct {
        deleted_max_ms: i64,
        unheld_max_ms: i64,
        /// No file added at or before this is erased in this round. Zero:
        /// every file may be, for no file is that old.
        waits_max_ms: i64,
    };

    fn file(erase: *const Erase) []const u8 {
        return erase.file_buffer[0..erase.file_size];
    }
};

pub fn ServerPacksEraseType(comptime App: type, comptime Server: type) type {
    return struct {
        /// Once a tick, after the store's own (`Server.Packing.tick`).
        pub fn tick(server: *Server) void {
            if (comptime !App.uses_pack) unreachable;
            const erase = &server.packs.?.erase;
            if (erase.asked) {
                if (erase.call.answer == null) return;
                erase.asked = false;
                told(server, &erase.call.answer.?);
            }
            if (erase.round == null and !round_begin(server)) return;
            if (!server.packs.?.store.room()) return;
            next(server);
        }

        /// Whether a round begins now: it is time, and the database is
        /// synced.
        fn round_begin(server: *Server) bool {
            const erase = &server.packs.?.erase;
            assert(erase.round == null);
            assert(!erase.asked);
            if (erase.rest_tick) |since| {
                if (server.tick_count -% since < rest_ticks) return false;
            }
            erase.rest_tick = server.tick_count;
            const storage = server.state_machine.storage;
            // A transaction is open only inside a dispatch, never at a tick.
            assert(!storage.in_transaction());
            const now_ms = server.state_machine.now_ms;
            if (!storage_packs.sync(storage)) {
                log.mark.warn("pack: the database could not be synced, so no deleted file " ++
                    "is erased now. It is tried again in {d} minutes", .{
                    @divExact(rest_ticks * constants.tick_ms, std.time.ms_per_min),
                });
                return false;
            }
            const days: i64 = erase.days orelse 0;
            assert(days <= days_max);
            erase.round = .{
                .deleted_max_ms = now_ms - days * std.time.ms_per_day,
                .unheld_max_ms = now_ms,
                .waits_max_ms = restored_waits_max(server, now_ms),
            };
            erase.rest_tick = null;
            erase.file_size = 0;
            erase.erased = 0;
            erase.waiting = 0;
            erase.doubt = null;
            return true;
        }

        /// The time at or before which a file was added that this round
        /// does not erase: that of the restore, for `restored_wait_ms`
        /// after it. Read at every round, so that nothing is kept of it
        /// here that a start would have to bring back. A clock that was
        /// set back makes the wait longer, never shorter than it was
        /// said.
        fn restored_waits_max(server: *Server, now_ms: i64) i64 {
            const erase = &server.packs.?.erase;
            assert(now_ms > 0);
            const restored_ms = storage_packs.restored_read(server.state_machine.storage) orelse
                return 0;
            const left_ms = restored_ms + restored_wait_ms - now_ms;
            if (left_ms <= 0) return 0;
            if (!erase.restored_said) {
                erase.restored_said = true;
                log.mark.warn("pack: this database was put back from a backup. For {d} more " ++
                    "day(s) it erases no file that was added before that, so that nothing " ++
                    "is lost if another database names it still. If this is a trial of a " ++
                    "site that runs, give it a bucket of its own (--pack) before then: " ++
                    "after it, a file that the trial deletes is erased in the site's bucket", .{
                    std.math.divCeil(i64, left_ms, std.time.ms_per_day) catch unreachable,
                });
            }
            return restored_ms;
        }

        /// What the last call was told.
        fn told(server: *Server, answer: *const pack_store.Answer) void {
            const erase = &server.packs.?.erase;
            assert(erase.round != null);
            assert(erase.file_size > 0);
            switch (answer.*) {
                .deleted => {
                    // Not written: erased once more at the next round.
                    if (storage_packs.erased(server.state_machine.storage, erase.file())) {
                        erase.erased += 1;
                    }
                },
                // One file that stays keeps no other.
                .cannot_tell => |doubt| erase.doubt = doubt,
                else => unreachable, // The answers to a delete.
            }
        }

        /// The next file's call, or the round ends.
        fn next(server: *Server) void {
            const packs = server.packs.?;
            const erase = &packs.erase;
            const round = &erase.round.?;
            assert(!erase.asked);
            const storage = server.state_machine.storage;
            var buffer: [pack_name.key_size_max]u8 = undefined;
            const file = storage_packs.erase_next(
                storage,
                erase.file(),
                round.deleted_max_ms,
                round.unheld_max_ms,
                &buffer,
            ) orelse return round_end(server);
            erase.file_buffer = buffer;
            erase.file_size = @intCast(file.len);
            // Written by this server alone, from names whose mac held.
            const object = pack_name.Object.key_read(file).?;
            if (object.time_ms <= round.waits_max_ms) {
                // Passed over, a file a tick: the round goes on after it.
                erase.waiting += 1;
                return;
            }
            erase.call = .{ .request = .{ .delete = object } };
            erase.asked = true;
            packs.store.submit(&erase.call);
        }

        fn round_end(server: *Server) void {
            const erase = &server.packs.?.erase;
            assert(!erase.asked);
            erase.round = null;
            erase.rest_tick = server.tick_count;
            if (erase.erased > 0) {
                log.mark.info("pack: {d} file(s) erased that were deleted, or that only a " ++
                    "worker was given", .{erase.erased});
            }
            if (erase.waiting > 0) {
                log.mark.debug("pack: {d} file(s) that are due wait to be erased: they are " ++
                    "older than the backup's putting back", .{erase.waiting});
            }
            if (erase.doubt) |*doubt| {
                log.mark.warn("pack: deleted files could not all be erased: {}. It is tried " ++
                    "again in {d} minutes", .{
                    doubt.*,
                    @divExact(rest_ticks * constants.tick_ms, std.time.ms_per_min),
                });
            }
        }
    };
}
