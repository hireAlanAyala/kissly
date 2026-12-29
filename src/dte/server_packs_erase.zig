//! What erases the bytes of packed files that are kept no more
//! (`storage_packs.zig`, `framework_packs_deleted`): those an action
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
//! and it would erase files that the site shows. Only the operator knows
//! which it is, so `restore` asks (`--as=site` or `--as=trial`, with no
//! default) and writes the answer into the copy
//! (`storage_packs.zig`, `framework_pack_restored`). What the eraser does
//! with a file that is not newer than the restore (`waits`):
//!
//! - **A trial** never erases it, for as long as it lives. A file that is
//!   deleted on the trial is shown no more by the trial, and its bytes
//!   stay: the site may show them.
//! - **The site** erases it on the owner's days, as it would have without
//!   the restore. But for the files that only a worker was given which
//!   had not finished in the copy: no worker of a copy is run, so the
//!   start lets them go (`server_packs.zig`, `holds_sweep`), and they
//!   would be erased at once. The worker may have saved the name in a row
//!   after the copy was made, in the database that this one replaced,
//!   which is kept to be put back. So they wait the owner's days from
//!   when they were let go, as a deleted file does. An application that
//!   deletes none has no days, and keeps them.
//! - **No word**: put back by a build that did not ask. Taken for a trial,
//!   which loses no file, and every start says how to say which it is.
//!
//! Which files are older is read off their names, and nothing is written
//! for it. A file added after the restore is this database's alone, and
//! is erased as any other. `docs/plans/files-for-good-design.md`, "A
//! database that was put back".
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
    /// The files of this round that were due and wait: not newer than the
    /// restore of a database that was put back (`waits`).
    waiting: u32 = 0,
    /// Whether this start has said that the database was put back.
    restored_said: bool = false,
    /// A call of this round that could not be told: the last.
    doubt: ?pack_store.Doubt = null,

    const Round = struct {
        deleted_max_ms: i64,
        unheld_max_ms: i64,
        /// The restore of a database that was put back; null for one that
        /// never was, of which no file waits.
        restored: ?storage_packs.Restored,
    };

    fn file(erase: *const Erase) []const u8 {
        return erase.file_buffer[0..erase.file_size];
    }
};

/// A file that is due, and what decides whether a database that was put
/// back erases it.
pub const Waits = struct {
    restored: ?storage_packs.Restored,
    /// When the file was added: the time in its name.
    added_ms: i64,
    /// How it left, and when.
    state: storage_packs.State,
    left_ms: i64,
    /// The owner's days; null when the application deletes no file.
    days: ?u32,
    /// The round's: a file deleted at or before this has had its days.
    deleted_max_ms: i64,
};

/// Whether a file that is due is passed over, since this database was put
/// back from a copy and the file is not newer than that (the rules: the
/// top of this file). In doubt, it waits: a file kept too long costs its
/// room, and one erased too soon is gone.
pub fn waits(file: *const Waits) bool {
    assert(file.added_ms > 0);
    assert(file.left_ms > 0);
    assert(file.state != .erased);
    if (file.days) |days| assert(days <= days_max);
    const restored = file.restored orelse return false;
    assert(restored.at_ms > 0);
    // Added since: this database's alone. A clock that was set back makes
    // a new file look old, and it is kept.
    if (file.added_ms > restored.at_ms) return false;
    switch (restored.as orelse .trial) {
        .trial => return true,
        .site => switch (file.state) {
            // An action of the site's deleted it: its days, as ever.
            .deleted => return false,
            // Only a worker was given it. The owner's days, from when it
            // was let go; with no days, kept.
            .unheld => {
                if (file.days == null) return true;
                return file.left_ms > file.deleted_max_ms;
            },
            .erased => unreachable,
        },
    }
}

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
                .restored = restored_read(server),
            };
            erase.rest_tick = null;
            erase.file_size = 0;
            erase.erased = 0;
            erase.waiting = 0;
            erase.doubt = null;
            return true;
        }

        /// What the operator said this database is, when it was put back:
        /// read at every round, so that nothing is kept of it here that a
        /// start would have to bring back. Said once a start.
        fn restored_read(server: *Server) ?storage_packs.Restored {
            const erase = &server.packs.?.erase;
            const restored = storage_packs.restored_read(server.state_machine.storage) orelse
                return null;
            assert(restored.at_ms > 0);
            if (erase.restored_said) return restored;
            erase.restored_said = true;
            const as = restored.as orelse {
                log.mark.warn("pack: this database was put back from a backup by a build " ++
                    "that did not ask whether it is the site or a trial of it. It is taken " ++
                    "for a trial: it erases no file that was added before it was put back, " ++
                    "so the days of --pack-delete-days do not hold for those. To say which " ++
                    "it is: stop it, `kissly backup --data=<folder> <file>`, then `kissly " ++
                    "restore --as=<site|trial> --data=<folder> <file>`. Put back as the site, " ++
                    "what was deleted on it until then is never erased", .{});
                return restored;
            };
            switch (as) {
                .site => log.mark.debug("pack: this database was put back as the site " ++
                    "(restore --as=site)", .{}),
                // A warning, since a site that was put back as a trial by
                // mistake keeps every deleted file, and nothing else says so.
                .trial => log.mark.warn("pack: this database is a trial (restore --as=trial): " ++
                    "it erases no file that was added before it was put back, so the days " ++
                    "of --pack-delete-days do not hold for those: deleted here, such a file " ++
                    "is shown no more and its bytes stay. Its crons run and its actions " ++
                    "start their workers, as a site's do. If it is the site: stop it, " ++
                    "`kissly backup --data=<folder> <file>`, then `kissly restore --as=site " ++
                    "--data=<folder> <file>`; what was deleted on it until then is never " ++
                    "erased", .{}),
            }
            return restored;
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
            const due = storage_packs.erase_next(
                storage,
                erase.file(),
                round.deleted_max_ms,
                round.unheld_max_ms,
                &buffer,
            ) orelse return round_end(server);
            erase.file_buffer = buffer;
            erase.file_size = @intCast(due.file.len);
            // Written by this server alone, from names whose mac held.
            const object = pack_name.Object.key_read(due.file).?;
            const waits_now = waits(&.{
                .restored = round.restored,
                .added_ms = object.time_ms,
                .state = due.state,
                .left_ms = due.at_ms,
                .days = erase.days,
                .deleted_max_ms = round.deleted_max_ms,
            });
            if (round.restored == null) assert(!waits_now);
            if (waits_now) {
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
                log.mark.debug("pack: {d} file(s) that are due are not erased: they were " ++
                    "added before this database was put back", .{erase.waiting});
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
