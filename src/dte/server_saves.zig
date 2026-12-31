//! The server's side of whether it takes saves (`saves.zig`): what it
//! tells that state machine, on its tick and after a save that failed;
//! the question before each save; and what is said of it, in the log, in
//! the failure record and on the page. Functions that take the server
//! (`Server.Saving`).
//!
//! A save that goes in pays one test of four booleans: whatever is asked
//! of the disk, the clock or the lock is asked on the tick, once a
//! second, or after a failure.

const std = @import("std");
const assert = std.debug.assert;
const marks = @import("marks.zig");
const constants = @import("constants.zig");
const disk = @import("disk.zig");
const saves_file = @import("saves.zig");
const failure_record = @import("failure_record.zig");
const stdx = @import("stdx");
// The server's scope: these lines are the server's, wherever they are.
const log = marks.wrap_log(std.log.scoped(.server));

const Cause = failure_record.Cause;
const Moment = saves_file.Moment;
const Day = saves_file.Day;

/// How the server's two clocks stood at the last look: the wall clock,
/// which can be set, and the one that only counts.
pub const Clocks = struct {
    wall_ms: i64,
    counted_ms: u64,
};

pub fn ServerSavingType(comptime Server: type) type {
    return struct {
        /// Each tick, after the time is read and before any save: the lock
        /// while it is waited for, and once a second the disk and the clock.
        pub fn tick(server: *Server) void {
            const saves = &server.saves;
            const storage = server.state_machine.storage;
            const before = saves.refusal();
            if (saves.locked and storage.write_lock_free()) saves.lock_free();
            if (saves.seconds == 0 or server.tick_count % saves_file.look_ticks == 0) {
                clock_jump_report(server);
                const ahead_us = server.state_machine.mutation_committed_us -
                    server.state_machine.now_us;
                saves.look(.{
                    .free_bytes = storage.free_bytes(),
                    .clock_ahead_ms = @divFloor(ahead_us, std.time.us_per_ms),
                });
                if (saves.unsaid_take()) |count| {
                    log.mark.warn("{d} more saves refused: {s}", .{ count, refused_words(
                        saves.refusal(),
                    ) });
                }
            }
            changed(server, before);
        }

        fn refused_words(refusal: ?saves_file.Reason) []const u8 {
            return switch (refusal orelse return "saves are taken again") {
                .disk_low, .disk_failed => "the disk of the database is full",
                .clock => "the last save is ahead of the clock",
                .lock => "another program has the database locked",
            };
        }

        /// The question before each save. Null: it is tried. Else why it
        /// is not, with its text where a write's that failed is
        /// (`Storage.write_failure`): its transaction is not begun.
        pub fn refused(server: *Server) ?Cause {
            const saves = &server.saves;
            const reason = saves.refusal() orelse return null;
            const storage = server.state_machine.storage;
            switch (reason) {
                .disk_low => storage.write_failure_say("not tried: less than {d} MB were " ++
                    "free on the database's disk, and saves are taken again at {d} MB", .{
                    disk.free_min / disk.mb, disk.free_resume / disk.mb,
                }),
                .disk_failed => storage.write_failure_say("not tried: the last save found no " ++
                    "room on the database's disk", .{}),
                .clock => storage.write_failure_say("not tried: the last save was at {}, " ++
                    "and the clock says {}", .{ last_save(server), now(server) }),
                .lock => if (saves.holder) |*holder| {
                    storage.write_failure_say("not tried: the database is locked by {s} " ++
                        "(process {d})", .{ holder.name(), holder.pid });
                } else {
                    storage.write_failure_say("not tried: another program has the database " ++
                        "locked", .{});
                },
            }
            return switch (reason) {
                .disk_low, .disk_failed => .disk_full,
                .clock => .clock_behind,
                .lock => .database_locked,
            };
        }

        /// A save was not made, for `cause`: refused above, or tried. What
        /// its slot is given up with. One that was tried and met a full
        /// disk or a lock ends saves until it is over.
        pub fn failure(server: *Server, cause: Cause) Server.Failures.Failure {
            if (server.saves.refusal() == null) stopped_by(server, cause);
            return .{
                .cause = cause,
                .text = if (cause.of_statement())
                    server.state_machine.storage.write_failure()
                else if (cause.of_pack())
                    server.packs.?.refused_text
                else
                    "",
                .counted = waits(server, cause) and !server.saves.refused_first(),
            };
        }

        /// Whether what `cause` ended is only put off: it is tried again
        /// when saves are taken again, and nothing counts it as a failure
        /// of its own.
        pub fn waits(server: *const Server, cause: Cause) bool {
            if (server.saves.refusal() == null) return false;
            return switch (cause) {
                .disk_full, .database_locked, .clock_behind => true,
                else => false,
            };
        }

        /// The server's own log found no room for an entry outside any
        /// save.
        pub fn log_found_full(server: *Server) void {
            if (server.saves.refusal() == null) stopped_by(server, .disk_full);
        }

        /// A write of the server's own outside any save was refused just
        /// now (`Storage.own_write_failed`): a lock or a full disk ends
        /// saves until it is over, as one that a save met does.
        pub fn own_write_refused(server: *Server) void {
            if (server.saves.refusal() != null) return;
            stopped_by(server, Server.own_write_cause(server.state_machine.storage));
        }

        fn stopped_by(server: *Server, cause: Cause) void {
            assert(server.saves.refusal() == null);
            const storage = server.state_machine.storage;
            switch (cause) {
                .disk_full => server.saves.disk_full(storage.free_bytes()),
                .database_locked => {
                    const holder = lock_holder(server);
                    server.saves.lock_held(holder);
                    if (holder) |*program| storage.write_failure_say(
                        "database is locked by {s} (process {d}), for {d} ms or more",
                        .{ program.name(), program.pid, @TypeOf(storage.*).busy_timeout_ms },
                    );
                },
                else => return,
            }
            changed(server, null);
        }

        fn lock_holder(server: *const Server) ?disk.Holder {
            const files = if (server.state_machine.storage.files) |*files| files else return null;
            return disk.holder_find(&.{files.stat_opened(.shm)}, .sqlite_writer);
        }

        fn last_save(server: *const Server) Moment {
            return .{ .ms = @divFloor(
                server.state_machine.mutation_committed_us,
                std.time.us_per_ms,
            ) };
        }

        fn now(server: *const Server) Moment {
            return .{ .ms = server.state_machine.now_ms };
        }

        /// One line when saves stop, for another reason than before, and
        /// one when they go on.
        fn changed(server: *Server, before: ?saves_file.Reason) void {
            const after = server.saves.refusal();
            if (after == before) return;
            const reason = after orelse {
                log.mark.info("saves are taken again: {d} were refused", .{
                    server.saves.resumed(),
                });
                return;
            };
            const path = if (server.state_machine.storage.files) |*files|
                files.path
            else
                "the database";
            const still = "nothing is saved, and pages are still answered. ";
            switch (reason) {
                .disk_low => log.mark.warn("the disk of {s} is almost full: {d} MB are free. " ++
                    "Until {d} MB are, " ++ still ++ "Make room on that disk (`df -h` shows " ++
                    "what is free): saves go on by themselves. Delete no file whose name " ++
                    "begins with the database's: saved rows are in them", .{
                    path,
                    (server.state_machine.storage.free_bytes() orelse 0) / disk.mb,
                    disk.free_resume / disk.mb,
                }),
                .disk_failed => log.mark.warn("a save found no room on the disk of {s}, which " ++
                    "has {d} MB free: a quota of the server's user (`quota` shows it), or a " ++
                    "limit of the database's own. For {d} s " ++ still ++ "Then one is tried", .{
                    path,
                    (server.state_machine.storage.free_bytes() orelse 0) / disk.mb,
                    server.saves.retry_wait,
                }),
                .clock => log.mark.warn("the clock says {}, and the last save was at {}: one of " ++
                    "the two is wrong, and until it is known which, " ++ still ++ "When the " ++
                    "clock is wrong, set it (`timedatectl` shows it): saves go on by " ++
                    "themselves. When it is right, start the server again with " ++
                    "--clock-is-right={}, which holds for today", .{
                    now(server), last_save(server), Day.of(server.state_machine.now_ms),
                }),
                .lock => lock_report(server, path, still),
            }
        }

        fn lock_report(server: *const Server, path: []const u8, comptime still: []const u8) void {
            const words = " It was waited for {d} ms, with the whole site. Until it lets go, " ++
                still ++ "Saves go on by themselves";
            const waited_ms = std.meta.Child(@FieldType(
                @TypeOf(server.state_machine.*),
                "storage",
            )).busy_timeout_ms;
            if (server.saves.holder) |*holder| {
                log.mark.warn("{s} is locked by another program: {s} (process {d})." ++ words, .{
                    path, holder.name(), holder.pid, waited_ms,
                });
            } else log.mark.warn("{s} is locked by another program, which this machine does " ++
                "not name." ++ words, .{ path, waited_ms });
        }

        /// The wall clock went ahead of the other by more than an hour
        /// since the last look: a machine that was paused, or a clock that
        /// was set. Taken as it is, and said: a clock that is wrong now
        /// gives every save from here a wrong time, and is found when it
        /// is set right.
        fn clock_jump_report(server: *Server) void {
            const clocks: Clocks = .{
                .wall_ms = server.state_machine.now_ms,
                .counted_ms = server.time.monotonic().ns / std.time.ns_per_ms,
            };
            defer server.clocks = clocks;

            const last = server.clocks orelse return;
            assert(clocks.counted_ms >= last.counted_ms);
            const wall = clocks.wall_ms - last.wall_ms;
            stdx.maybe(wall < 0);
            const ahead = wall - @as(i64, @intCast(clocks.counted_ms - last.counted_ms));
            if (ahead <= saves_file.clock_ahead_max_ms) return;
            log.mark.warn("the clock went from {} to {} at once: this machine was paused, or " ++
                "its clock was set. What is saved from here has the new time. If it is " ++
                "wrong, set it right now: later, saves stop until it has come this far again", .{
                Moment{ .ms = last.wall_ms }, Moment{ .ms = clocks.wall_ms },
            });
        }
    };
}

comptime {
    // A line a second at the most, when the clock is set again and again.
    assert(saves_file.look_ticks * constants.tick_ms == std.time.ms_per_s);
}
