//! Write-ahead log — append-only event log of committed mutations.
//!
//! **One role: durable event log.** Each entry records one mutation's
//! effects — SQL writes plus any worker dispatches it declared — along
//! with the kind of event (`EntryFlags`). Replay
//! re-executes the SQL; no handlers or sidecar needed.
//!
//! Do **not** think of this module as "a WAL plus a dispatch queue" —
//! it is a log. The pending-dispatch queue is a derived in-memory index
//! (dte/pending_dispatch.zig) built by filtering this log on
//! recovery. Separating the log (source of truth) from the queue
//! (derived state) is deliberate; an earlier framing that called the
//! WAL a "dispatch queue" conflated the two and hid when dispatches
//! become durable (at log append) versus observable (at index rebuild).
//!
//! Entry kinds (entry_flags):
//!   - normal             — mutation: SQL writes + optional dispatches, packed
//!                          files deleted, or a revoke. A mutation that did none of these has
//!                          no entry. Logs from before 2026-12-27 hold
//!                          empty ones, header and no body, of Zig
//!                          handles that changed nothing: they say
//!                          nothing, and every reader passes over them
//!   - completion         — the operation a worker's run named committed:
//!                          its SQL writes, the dispatches it made, and
//!                          which dispatch it ends (completes_op,
//!                          completes_index)
//!   - dead_dispatch      — neither the named operation nor the worker's
//!                          failure operation committed. Read in logs of
//!                          format 4; no longer written (held instead,
//!                          `docs/internal/lifecycles.md`)
//!   - run_named_none     — the run returned having named no operation
//!   - completion_failure — the worker's failure operation committed: as
//!                          `completion`, for the failure operation
//!   - run_ended          — how a run ended (named, or failed), so that a
//!                          restart submits what it came to; it resolves
//!                          nothing (`RunEnded`)
//! Every dispatch is resolved by exactly one entry of kinds 1 to 4.
//!
//! A dispatch is known by the entry that recorded it and its place
//! among that entry's dispatches: (op, index). One handler can dispatch
//! several workers, and they share an entry.
//!
//! The first entry is the root: op 0, and its body is the lineage.
//!
//! Entry header: 80 bytes (extern struct, no padding).
//!   [u128 checksum]       Aegis128L over everything after checksum
//!   [u128 parent]         previous entry's checksum (hash chain)
//!   [u64 op]              sequential counter
//!   [i64 timestamp]       seconds since the epoch: the operation's time
//!                         (`PipelineSlot.now_us`), which never goes back
//!                         from one mutation to the next, or the server's
//!                         clock for a dispatch's end it records itself
//!   [u64 completes_op]    dispatch op this entry resolves (0 = none)
//!   [u32 entry_len]       total bytes including this header
//!   [u16 operation]       Operation enum value
//!   [u8 write_count]      number of SQL write statements
//!   [u8 dispatch_count]   number of worker dispatch entries
//!   [u8 entry_flags]      `EntryFlags`: 0 to 5; 0 to 4 in a version-4 entry,
//!                         0 to 2 in a version-3
//!   [u8 completes_index]  with completes_op: which of that entry's dispatches
//!   [u8 version]          the format version the entry was written in
//!   [u8 revoke]           1: the body ends with a revocation; else 0
//!   [u32 migration]       the last migration of the tables its SQL was
//!                         written for (`migrations.zig`); 0 in the root
//!                         and in an entry of a version before 6
//!   [u16 pack_deletes_size] bytes of the body that name the packed files
//!                         the handle deleted; 0 when it deleted none, and
//!                         in an entry of a version before 8
//!   [6 bytes reserved]    zero
//!
//! Body: variable-size, sections in order.
//!   [writes...]           write_count × { u16 sql_len, sql, u8 param_count, params }
//!   [dispatches...]       dispatch_count × { u8 name_len, name, u16 args_len, args }
//!   [pack deletes...]     pack_deletes_size bytes: { u8 name_len, name } for
//!                         each file (`pack_fields.Names`)
//!   [revocation]          with `revoke`: { u128 user LE, i64 before_ms LE }
//!                         (`revocations.record_size`, 24): the cutoff the
//!                         handle's transaction wrote to `framework_revoked`
//! A `run_ended` entry's body is its own (`RunEnded`), and no writes or
//! dispatches.
//!
//! Design decisions:
//!
//! **SQL writes, not handler inputs.** The original WAL stored Messages
//! (operation + id + typed body). Replay re-executed handlers. This
//! required the sidecar to serialize typed bodies — bringing per-type
//! serde back into the protocol. SQL-write WAL eliminates the body
//! format question: replay re-executes SQL, no handlers needed.
//!
//! **Two kinds of consumers, one log.** Two independent views read
//! these entries, but they share the file:
//!   - `replay.zig`     — diagnostic: inspect what actually committed.
//!   - `PendingIndex`   — operational: rebuild the in-flight dispatch
//!                        set at startup by filtering dispatch and
//!                        completion entries.
//! SQLite is the authority for *data*; the WAL is the authority for
//! *dispatch lifecycle observability*. Neither role makes the WAL
//! a queue — the queue is reconstructed, not stored.
//!
//! **No fsync per entry.** The kernel flushes on its own schedule, and
//! SQLite syncs at its checkpoints: after a machine failure either
//! file may have lost its end. A process that dies loses nothing of
//! either. See docs/internal/decision-wal-dispatch-crash.md.
//!
//! **Why not input replay?** TigerBeetle stores inputs because replay
//! IS the replication protocol. We don't replicate. SQLite handles
//! crash recovery. This log is for replay/debug and dispatch recovery.
//!
//! **The order of a transaction:** its SQL; for an entry that
//! dispatches or completes a worker, the marker (`Identity`), in the
//! same transaction; the entry, written here; COMMIT. So an entry can
//! be in the log while its transaction is not in the database (the
//! process died before COMMIT), and the marker is what tells: it names
//! the last worker entry whose transaction committed. The next start
//! reads the log against it before the server accepts work (`recover`):
//! a worker runs only for a dispatch the database holds, and counts as
//! done only when the database holds its completion. Entries that
//! touch no worker do not move the marker and cost the database
//! nothing.
//!
//! **One history.** The database and the log are given the same
//! `lineage` when they begin, in the database's row and in the log's
//! root entry. A start on two files that do not share it is refused.

const std = @import("std");
const builtin = @import("builtin");
const stdx = @import("stdx");
const assert = std.debug.assert;
const cs = @import("checksum.zig");
const pd = @import("pending_dispatch.zig");
const protocol = @import("protocol.zig");
const constants = @import("constants.zig");
const revocations = @import("revocations.zig");
const pack_fields = @import("pack_fields.zig");

const marks = @import("marks.zig");
const log = marks.wrap_log(std.log.scoped(.wal));

/// The most bytes of an entry's body: what one handle wrote and
/// dispatched, a sidecar's or a native handler's, and nothing else.
///
/// Why `frame_max`: a sidecar's writes and dispatches are logged as
/// the bytes its RESULT frame carried. `WriteView.execute_raw` records
/// each write in its wire form (`[sql_len u16][sql][param_count u8]
/// [params]`, nothing added), and the dispatches are copied as they
/// came, without their count byte. A RESULT is at most
/// `protocol.frame_max` bytes: the shared-memory slot that holds it,
/// where `shm_bus` refuses a longer one. At least 14 bytes of every
/// RESULT are not logged (tag, request id, flag, status length,
/// session change, write count), and the dispatch count, which the
/// server's parser requires, makes 15: the bound has 15 to spare. They
/// are not subtracted: one bound for the frame and the entry body is
/// simpler to check than a figure that follows the RESULT's layout.
/// A revocation's record (24 bytes) is logged for a RESULT whose
/// session byte names a user (16 bytes, not logged as such): such a
/// RESULT has 31 bytes not logged, so its body fits the bound too.
/// The names of the packed files a handle deletes are logged as the
/// bytes its RESULT carried too, each after its length and without
/// their count: the RESULT pays for them as it does for the writes and
/// the dispatches.
/// The operation submitted for a worker's run answers with a RESULT of
/// the same layout. An entry that ends a dispatch outside a transaction
/// (`run_named_none`) has no body, the root entry 16 bytes, and an
/// entry that says how a run ended (`run_ended`) at most
/// `RunEnded.size_max`, 4,134.
///
/// A native handler is held to the same bound: its writes, as they
/// are recorded (`WriteView.writes_size_max`, this size), and its
/// dispatches together (it deletes no packed files); a handle over it fails its request before
/// anything is logged (`native_handle_refused` in `server.zig`).
///
/// What a body over it gets: the server stops. Entries are made only
/// from handles within the budget, so a longer one is a bug, and
/// `entry_prepare` asserts it fits the buffer (`wal_scratch`, of
/// `entry_max`). Checked again where entries are read (`entry_read`,
/// `replay.zig`): a length over `entry_max` is not an entry. The
/// statements about it are asserted in `protocol.zig`.
pub const body_max = protocol.frame_max;

/// The most bytes of an entry: its header and the largest body,
/// 80 + 262,144 = 262,224. It sizes the server's scratch buffer and
/// every reader's. Nothing on disk records it: a larger bound reads
/// every entry a smaller one wrote.
pub const entry_max = @sizeOf(EntryHeader) + body_max;

/// The kind of an entry. Every kind but `normal` and `run_ended`
/// resolves the dispatch `completes_op`, `completes_index` names: the
/// log says which way each dispatch ended, explicitly. `completion` and
/// `completion_failure` are written in the transaction of the
/// operation's writes (`prepare_completion`) and move the marker;
/// `run_named_none` and `run_ended` belong to no transaction
/// (`append_dispatch_end`, `append_run_ended`), and `dead_dispatch` is
/// read, and no longer written.
pub const EntryFlags = enum(u8) {
    /// A mutation: writes only, or writes and dispatches.
    normal = 0,
    /// The operation a worker's run named committed.
    completion = 1,
    /// Neither the named operation nor the failure operation committed.
    dead_dispatch = 2,
    /// The run returned having named no operation.
    run_named_none = 3,
    /// The worker's failure operation committed.
    completion_failure = 4,
    /// How the run of the dispatch named ended: it named an operation,
    /// or it failed (`RunEnded`). Resolves nothing: the dispatch waits
    /// for the operation submitted for that end, and a restart submits
    /// it again with the end recorded, not `no_answer`.
    run_ended = 5,

    /// Written in the transaction of an operation's writes.
    pub fn in_transaction(flags: EntryFlags) bool {
        return flags == .completion or flags == .completion_failure;
    }
};

/// The kinds `append_dispatch_end` writes: a dispatch resolved outside
/// any transaction. `dead_dispatch` is not one: no server of this
/// version writes it (a failure operation that does not commit is held,
/// `PendingDispatch.held`), so the type cannot say it.
pub const DispatchEnd = enum(u8) {
    run_named_none = @intFromEnum(EntryFlags.run_named_none),

    pub fn flags(end: DispatchEnd) EntryFlags {
        return @enumFromInt(@intFromEnum(end));
    }
};

/// The body of a `run_ended` entry: how a run ended, written when its
/// end is set (`Workers.run_end`, `recovered_end`, and its named
/// operation failing for good), so that a restart submits what the run
/// came to and not `no_answer`. Little-endian, as a handle_render
/// CALL's id is:
///
///   [u8 end]            1 named, 2 failed
///   [u128 reference]    the run's reference, so records after a restart join up
///   named:  [u16 operation][u128 id][u16 data_len][data]
///   failed: [u8 WorkerEnded]
///           with operation_failed: [u16 operation][u128 id][u16 data_len][data]
///           with any other: [u16 reason_len][reason], since version 7
///
/// The reason is what the failure operation is told of why the run
/// failed (`protocol.worker_failure_envelope`): a restart submits that
/// operation again, and tells it the same.
/// A lost one degrades to `no_answer` at the next start; it never makes
/// a second record.
pub const RunEnded = struct {
    reference: u128,
    end: pd.PendingDispatch.End,
    /// The named operation's data, or why the run failed (empty only
    /// when read from an entry before `format_version_reason`).
    data: []const u8,

    const end_named: u8 = 1;
    const end_failed: u8 = 2;
    const named_size = 2 + 16 + 2;

    /// The most bytes of the body: a failure that keeps what it named,
    /// at the most data.
    pub const size_max = 1 + 16 + 1 + named_size + constants.worker_result_max;

    comptime {
        assert(size_max == 4_134);
        // A failure with its reason is shorter.
        assert(1 + 16 + 1 + 2 + protocol.failure_text_max < size_max);
    }

    /// Write the body into `buf`, and return its length.
    pub fn write(run_ended: RunEnded, buf: []u8) usize {
        assert(buf.len >= size_max);
        assert(run_ended.reference != 0);
        assert(pd.PendingDispatch.end_valid(run_ended.end, run_ended.data));
        var pos: usize = 0;
        buf[pos] = if (run_ended.end == .named) end_named else end_failed;
        pos += 1;
        std.mem.writeInt(u128, buf[pos..][0..16], run_ended.reference, .little);
        pos += 16;
        const named: ?pd.PendingDispatch.Named = switch (run_ended.end) {
            .none => unreachable,
            .named => |named| named,
            .failed => |failed| named: {
                buf[pos] = @intFromEnum(failed.ended);
                pos += 1;
                break :named failed.named;
            },
        };
        if (named) |call| {
            std.mem.writeInt(u16, buf[pos..][0..2], call.operation, .little);
            std.mem.writeInt(u128, buf[pos + 2 ..][0..16], call.id, .little);
            std.mem.writeInt(u16, buf[pos + 18 ..][0..2], @intCast(run_ended.data.len), .little);
            pos += named_size;
            stdx.copy_disjoint(.exact, u8, buf[pos..][0..run_ended.data.len], run_ended.data);
            pos += run_ended.data.len;
        } else {
            assert(run_ended.data.len <= protocol.failure_text_max);
            std.mem.writeInt(u16, buf[pos..][0..2], @intCast(run_ended.data.len), .little);
            pos += 2;
            stdx.copy_disjoint(.exact, u8, buf[pos..][0..run_ended.data.len], run_ended.data);
            pos += run_ended.data.len;
        }
        assert(pos <= size_max);
        return pos;
    }

    /// The body of an entry of `version` read back, or null when it is
    /// not one: read from disk, so checked. `data` is a slice of `body`.
    pub fn read(version: u8, body: []const u8) ?RunEnded {
        assert(version_read(version));
        if (body.len < 1 + 16) return null;
        const kind = body[0];
        const reference = std.mem.readInt(u128, body[1..17], .little);
        if (reference == 0) return null;
        var pos: usize = 17;
        var ended: ?protocol.WorkerEnded = null;
        switch (kind) {
            end_named => {},
            end_failed => {
                if (body.len < pos + 1) return null;
                ended = std.meta.intToEnum(protocol.WorkerEnded, body[pos]) catch return null;
                pos += 1;
                if (ended.? != .operation_failed) {
                    const end: pd.PendingDispatch.End = .{ .failed = .{ .ended = ended.? } };
                    if (version < format_version_reason) {
                        if (body.len != pos) return null;
                        return .{ .reference = reference, .end = end, .data = "" };
                    }
                    if (body.len < pos + 2) return null;
                    const reason_len = std.mem.readInt(u16, body[pos..][0..2], .little);
                    if (body.len != pos + 2 + reason_len) return null;
                    const reason = body[pos + 2 ..];
                    if (!pd.PendingDispatch.end_valid(end, reason)) return null;
                    return .{ .reference = reference, .end = end, .data = reason };
                }
            },
            else => return null,
        }
        if (body.len < pos + named_size) return null;
        const named: pd.PendingDispatch.Named = .{
            .operation = std.mem.readInt(u16, body[pos..][0..2], .little),
            .id = std.mem.readInt(u128, body[pos + 2 ..][0..16], .little),
        };
        const data_len = std.mem.readInt(u16, body[pos + 18 ..][0..2], .little);
        pos += named_size;
        if (body.len != pos + data_len) return null;
        const data = body[pos..][0..data_len];
        const end: pd.PendingDispatch.End = if (ended) |failed_ended|
            .{ .failed = .{ .ended = failed_ended, .named = named } }
        else
            .{ .named = named };
        if (!pd.PendingDispatch.end_valid(end, data)) return null;
        return .{ .reference = reference, .end = end, .data = data };
    }
};

/// The layout of an entry: this header, the body's sections, and the
/// entry kinds. It changes whenever a byte of any of them means
/// something else, a kind included: a server that read a kind it does
/// not have would resolve a dispatch wrongly, or not at all, and run a
/// worker again. Version 1 was the first to be numbered: the 80-byte
/// header with a two-byte operation. Version 2: the root entry carries
/// the lineage. Version 3: the `revoke` byte and the revocation that
/// ends a body. Version 4: kinds 3 and 4 (`run_named_none`,
/// `completion_failure`); kind 1 is the operation a run named, and
/// kind 2 a dispatch whose named and failure operations did not
/// commit, where in 3 they were a worker's completion handler and a
/// dispatch that would not complete. To recovery both do what they
/// did: resolve the dispatch named, and kind 1 adds its own
/// dispatches. Version 5: kind 5 (`run_ended`), how a run ended; kind
/// 2 is read and no longer written. A server of version 4 reads a log
/// this server appended to up to its first entry of version 5, which
/// it does not take for an entry, and sets it and all after it aside
/// (`kind_unknown` refuses a whole entry of a kind its version lacks;
/// an entry of a version it does not read is not whole to it): a
/// downgrade is not supported. Version 6: the `migration` field, of
/// bytes that were zero until then. A start reads it and does nothing
/// with it: `wal-replay` stops where it changes (`replay.zig`),
/// because the SQL after it was written for other tables. Version 7: a
/// `run_ended` entry of a run that failed holds why (`RunEnded`); an
/// entry of 5 or 6 is read without. Version 8: `pack_deletes_size`, of
/// bytes that were zero until then, and the names of the packed files a
/// handle deleted, after its dispatches. A start checks them and does
/// nothing with them: the database holds what the deletion did.
///
/// Entries are written in this version. A log is read when its root
/// and each of its entries are of a version from
/// `format_version_oldest_read` to this one (`version_read`), each
/// entry holding only the kinds of its own version
/// (`entry_kind_known`). A log a server of version 3 began keeps its
/// root, and the entries this server appends to it are of version 4:
/// one log can hold both.
///
/// A server of version 3 refuses a log this server began: it reads a
/// root of its own version only, and says `LogVersionUnsupported`. On
/// a log it began and this server appended to, it reads up to the
/// first entry of version 4, which it does not take for an entry, and
/// sets that entry and all after it aside: a downgrade on such a log
/// is not supported.
pub const format_version: u8 = 8;

/// The oldest version a log is read in: 3, the version of the logs
/// written before the entry kinds of 4 (`format_version`), which a
/// start reads as it reads its own. Their dispatches that no entry
/// resolves are ended at the start as any others.
pub const format_version_oldest_read: u8 = 3;

/// The first version whose entries say the migration of their tables.
pub const format_version_migration: u8 = 6;

/// The first version whose entries say why a run failed (`RunEnded`).
pub const format_version_reason: u8 = 7;

/// The first version whose entries name the packed files a handle
/// deleted (`EntryHeader.pack_deletes_size`).
pub const format_version_pack_deletes: u8 = 8;

/// A log, or an entry, of `version` is read.
pub fn version_read(version: u8) bool {
    return version >= format_version_oldest_read and version <= format_version;
}

/// `flags`, read from disk, is an entry kind of `version`. A kind past
/// them is not skipped: a start that meets one refuses
/// (`EntryKindUnknown`).
pub fn entry_kind_known(version: u8, flags: u8) bool {
    assert(version_read(version));
    const last: EntryFlags = switch (version) {
        3 => .dead_dispatch,
        4 => .completion_failure,
        5, 6, 7, 8 => .run_ended,
        else => unreachable,
    };
    return flags <= @intFromEnum(last);
}

comptime {
    assert(format_version_oldest_read <= format_version);
    // A kind added to `EntryFlags` is a kind of no version until the
    // version that writes it is named above: bump `format_version`.
    for (std.enums.values(EntryFlags)) |kind| {
        assert(entry_kind_known(format_version, @intFromEnum(kind)));
    }
    assert(!entry_kind_known(format_version, std.enums.values(EntryFlags).len));
    assert(!entry_kind_known(3, @intFromEnum(EntryFlags.run_named_none)));
    assert(!entry_kind_known(4, @intFromEnum(EntryFlags.run_ended)));
}

/// What the database says about this log (`storage.zig`,
/// `LogIdentity`), given to `init`.
pub const Identity = struct {
    /// The value this log's root entry must carry. Not zero.
    lineage: u128,
    /// The last entry that dispatched or completed a worker and whose
    /// transaction committed; 0 when there has been none.
    marker_op: u64,
    /// That entry's checksum; 0 when the log could not take the entry.
    marker_checksum: u128,
};

/// What a start found in the log and did about it.
pub const Recovery = struct {
    /// Entries kept, the root among them.
    entries: u64 = 0,
    /// Places where the numbering jumps, and how many entries those
    /// jumps leave out: entries a log that could not be written never
    /// took, or a tail that a machine failure took. Found and reported
    /// at every start.
    gaps: u32 = 0,
    gap_ops: u64 = 0,
    /// The database committed worker work whose entry is not in the
    /// log: a dispatch that will not run, or the operation that ended a
    /// dispatch, which then ends again (`no_answer`). It cannot be
    /// rebuilt: what was dispatched is only in the entry that is
    /// missing.
    marker_missing: bool = false,
    /// Entries that resolve a dispatch that no entry before them left
    /// unresolved: resolved already (I1: a dispatch is resolved once),
    /// or skipped by recovery (not a worker of this project, no room).
    resolves_unmatched: u32 = 0,
    /// Bytes moved from the end of the log to a file of their own.
    aside_bytes: u64 = 0,
    /// The first entry moved, when the tail began with a worker entry
    /// whose transaction did not commit; 0 when it was unreadable.
    aside_op: u64 = 0,
};

/// Setting a tail aside, in the order it must happen: the copy is on
/// disk under its final name before a byte of the log is given up.
/// The order is data so that tests can stop after any step, as a
/// crash would, and start again.
pub const SetAsideStep = enum {
    archive_write,
    archive_sync,
    archive_rename,
    directory_sync,
    log_truncate,
    log_sync,
};

pub const set_aside_steps = [_]SetAsideStep{
    .archive_write,
    .archive_sync,
    .archive_rename,
    .directory_sync,
    .log_truncate,
    .log_sync,
};

comptime {
    // The log is cut only after the copy's bytes, its name and the
    // directory entry of that name are synced.
    const cut = std.mem.indexOfScalar(SetAsideStep, &set_aside_steps, .log_truncate).?;
    for ([_]SetAsideStep{ .archive_write, .archive_sync, .archive_rename, .directory_sync }) |s| {
        assert(std.mem.indexOfScalar(SetAsideStep, &set_aside_steps, s).? < cut);
    }
    assert(std.mem.indexOfScalar(SetAsideStep, &set_aside_steps, .archive_write).? <
        std.mem.indexOfScalar(SetAsideStep, &set_aside_steps, .archive_sync).?);
    assert(std.mem.indexOfScalar(SetAsideStep, &set_aside_steps, .archive_sync).? <
        std.mem.indexOfScalar(SetAsideStep, &set_aside_steps, .archive_rename).?);
    assert(std.mem.indexOfScalar(SetAsideStep, &set_aside_steps, .archive_rename).? <
        std.mem.indexOfScalar(SetAsideStep, &set_aside_steps, .directory_sync).?);
    assert(set_aside_steps.len == std.enums.values(SetAsideStep).len);
}

/// What follows the log's path in the name of a file of set-aside
/// entries. Such a file does not begin with a root entry, and no
/// server opens a path it did not derive from `--data`: it is read by
/// people, never by recovery.
pub const aside_suffix = ".aside-";

/// The log of a database is beside it, under its name with this after it.
pub const file_suffix = ".wal";

/// WAL entry header. Extern struct, largest-alignment-first to avoid padding.
/// 80 bytes: all fields packed, no tail padding.
pub const EntryHeader = extern struct {
    checksum: u128, // 16 bytes, @0, align 16
    parent: u128, // 16 bytes, @16
    op: u64, // 8 bytes, @32
    timestamp: i64, // 8 bytes, @40
    completes_op: u64, // 8 bytes, @48 — dispatch op this entry resolves (0 = none)
    entry_len: u32, // 4 bytes, @56
    operation: protocol.OperationValue, // 2 bytes, @60
    write_count: u8, // 1 byte, @62
    dispatch_count: u8 = 0, // 1 byte, @63 — number of worker dispatch entries
    entry_flags: EntryFlags = .normal, // 1 byte, @64
    /// With `completes_op`: which of that entry's dispatches this
    /// entry resolves. Zero in a normal entry.
    completes_index: u8 = 0, // 1 byte, @65
    /// The format version the entry was written in: `format_version`
    /// for every entry this server writes. The root entry carries the
    /// version the log was begun in, so a log begun in a version this
    /// server does not read is refused whole
    /// (`error.LogVersionUnsupported`), not misread.
    version: u8 = format_version, // 1 byte, @66
    /// 1: the handle revoked a user's sessions, and the body ends with
    /// the revocation (`revocations.record_size`); 0 otherwise. Only a
    /// normal entry, or one in an operation's transaction, has one. Read
    /// from disk as a number.
    revoke: u8 = 0, // 1 byte, @67
    /// The last migration of the tables the entry's SQL was written
    /// for (`Wal.migration`). Zero in the root, which is written before
    /// the migrations are applied, and in an entry of a version before
    /// `format_version_migration`.
    migration: u32 = 0, // 4 bytes, @68
    /// The bytes of the body, after its dispatches and before its
    /// revocation, that name the packed files the handle deleted: at
    /// most `pack_fields.deletes_size_max`. Zero when it deleted none,
    /// and in an entry of a version before
    /// `format_version_pack_deletes`. Only a normal entry, or one in an
    /// operation's transaction, has any.
    pack_deletes_size: u16 = 0, // 2 bytes, @72
    /// Zero. Room for the header to grow without moving a field.
    reserved: [6]u8 = [_]u8{0} ** 6, // 6 bytes, @74

    comptime {
        // Fields: 16+16+8+8+8+4+2+1+1+1+1+1+1+4+2+6 = 80 bytes, no tail padding.
        assert(@sizeOf(EntryHeader) == 80);
        assert(@offsetOf(EntryHeader, "operation") == 60);
        assert(@offsetOf(EntryHeader, "completes_index") == 65);
        assert(@offsetOf(EntryHeader, "version") == 66);
        assert(@offsetOf(EntryHeader, "revoke") == 67);
        assert(@offsetOf(EntryHeader, "migration") == 68);
        assert(@offsetOf(EntryHeader, "pack_deletes_size") == 72);
        assert(@offsetOf(EntryHeader, "reserved") == 74);
        assert(stdx.no_padding(EntryHeader));
    }

    /// The dispatch an entry of any kind but `normal` resolves.
    pub fn completes(self: *const EntryHeader) pd.DispatchId {
        assert(self.entry_flags != .normal);
        return .{ .op = self.completes_op, .index = self.completes_index };
    }

    /// The entry dispatches a worker, or ends a dispatch in its
    /// operation's transaction: the kinds whose transaction moves the
    /// marker. The two kinds that end a dispatch outside a transaction
    /// do not: the database knows nothing of them, so recovery must not
    /// hold one past the marker to be uncommitted. Read from disk too,
    /// so the flag is compared as a number.
    pub fn worker_related(self: *const EntryHeader) bool {
        if (self.dispatch_count > 0) return true;
        const flags = @intFromEnum(self.entry_flags);
        return flags == @intFromEnum(EntryFlags.completion) or
            flags == @intFromEnum(EntryFlags.completion_failure);
    }

    /// The entry is a mutation's, written in its transaction: its
    /// timestamp is the operation's time. The others are the server's
    /// own, at its clock's. Read from disk too, so the flag is compared
    /// as a number.
    pub fn of_mutation(self: *const EntryHeader) bool {
        const flags = @intFromEnum(self.entry_flags);
        return flags == @intFromEnum(EntryFlags.normal) or
            flags == @intFromEnum(EntryFlags.completion) or
            flags == @intFromEnum(EntryFlags.completion_failure);
    }

    /// The body's writes and dispatches: the body without the names of
    /// deleted files and the revocation that end it. Null when the
    /// entry, read from disk, is too short for those it says it has, or
    /// has a `revoke` byte that is neither 0 nor 1.
    pub fn body_sections(self: *const EntryHeader, full_entry: []const u8) ?[]const u8 {
        assert(full_entry.len == self.entry_len);
        assert(self.entry_len >= @sizeOf(EntryHeader));
        const body = full_entry[@sizeOf(EntryHeader)..];
        const record_size: usize = switch (self.revoke) {
            0 => 0,
            1 => revocations.record_size,
            else => return null,
        };
        const end_size = record_size + self.pack_deletes_size;
        if (body.len < end_size) return null;
        return body[0 .. body.len - end_size];
    }

    /// The names of the packed files the handle deleted, as
    /// `pack_fields.Names` reads them; empty when it deleted none. Null
    /// when `body_sections` is.
    pub fn pack_deletes(self: *const EntryHeader, full_entry: []const u8) ?[]const u8 {
        const sections = self.body_sections(full_entry) orelse return null;
        const start = @sizeOf(EntryHeader) + sections.len;
        assert(start + self.pack_deletes_size <= full_entry.len);
        return full_entry[start..][0..self.pack_deletes_size];
    }

    /// What the entry, read from disk, says of deleted files is what a
    /// server of its version writes.
    pub fn pack_deletes_valid(self: *const EntryHeader, full_entry: []const u8) bool {
        if (self.pack_deletes_size == 0) return true;
        if (self.version < format_version_pack_deletes) return false;
        if (self.pack_deletes_size > pack_fields.deletes_size_max) return false;
        if (!self.of_mutation()) return false;
        return pack_deletes_whole(self.pack_deletes(full_entry) orelse return false);
    }

    /// The revocation the entry's transaction wrote, or null when it
    /// has none or the record is not one (`revocations.record_read`).
    pub fn revocation(self: *const EntryHeader, full_entry: []const u8) ?revocations.Cutoff {
        assert(full_entry.len == self.entry_len);
        if (self.revoke != 1) return null;
        if (full_entry.len < @sizeOf(EntryHeader) + revocations.record_size) return null;
        const record = full_entry[full_entry.len - revocations.record_size ..];
        return revocations.record_read(record[0..revocations.record_size]);
    }

    pub fn valid_checksum(self: *const EntryHeader, full_entry: []const u8) bool {
        assert(full_entry.len >= @sizeOf(EntryHeader));
        assert(full_entry.len == self.entry_len);
        // Checksum covers everything after the checksum field.
        const checksum_offset = @offsetOf(EntryHeader, "checksum") + @sizeOf(u128);
        const checksummed = full_entry[checksum_offset..];
        return self.checksum == cs.checksum(checksummed);
    }
};

/// `section` is names from its first byte to its last, and no more of
/// them than a handle deletes.
fn pack_deletes_whole(section: []const u8) bool {
    var names: pack_fields.Names = .{ .section = section };
    var count: u32 = 0;
    // Bounded by the section: every name takes a byte of it at the least.
    while (names.next()) |_| count += 1;
    return names.whole and count <= pack_fields.deletes_max;
}

pub fn WalType(comptime Operation: type) type {
    comptime {
        // An entry stores the operation's number in a field of this
        // width; a narrower enum would be stored as if it were this.
        assert(@typeInfo(Operation).@"enum".tag_type == protocol.OperationValue);
    }
    comptime {
        // A revoke's record is logged after the RESULT's writes and
        // dispatches (`body_max`): the RESULT's bytes that are not
        // logged pay for it. Tag, request id, flag, status length,
        // session byte, keep byte, write count, dispatch count, delete count
        // and item count (`result_prefix_size`, `handle_result_min_size`), and the user
        // the session byte names, which the record holds again. Here,
        // in the type, and not at the top of the file: a file that
        // takes `EntryHeader` alone (`project_tests.zig`) is compiled
        // without the build's options, which `revocations.zig` reaches.
        const result_unlogged = protocol.result_prefix_size + protocol.handle_result_min_size +
            protocol.session_user_size;
        assert(result_unlogged == 34);
        assert(result_unlogged >= revocations.record_size);
        // The names of deleted files need none of those bytes: they are
        // logged as the RESULT carried them. A handle that deletes the
        // most files still has writes for its rows.
        assert(pack_fields.deletes_max < protocol.writes_max);
    }
    return struct {
        const Wal = @This();
        /// The operations its entries name.
        pub const EntryOperation = Operation;
        fd: std.posix.fd_t,
        /// The place the next entry takes. It advances with every
        /// entry, written or not: see `disabled`.
        op: u64,
        parent: u128,
        /// A write to the file failed, and from then on nothing is
        /// written to it by this process: the server runs on without
        /// its log (owner, 2026-12-05; TigerBeetle stops here, and a
        /// cluster carries on without the replica, which one server
        /// cannot). Every entry still takes its place: `op` goes on
        /// counting, because a dispatch is known by the place of its
        /// entry, and two entries with one place would be two
        /// dispatches with one identity. While it is set the server
        /// refuses a handle that dispatches (`dispatches_have_log` in
        /// `server.zig`): the only entry past `op_unwritten_first` that
        /// dispatches is the one at it, whose write failed.
        ///
        /// The file ends before `op_unwritten_first`. What that costs
        /// is in `decision-wal-dispatch-crash.md`.
        disabled: bool,
        /// The place of the first entry that was not written; 0 while
        /// the log is being written.
        op_unwritten_first: u64,
        /// How many entries took a place and were not written.
        entries_unwritten: u64,
        /// The bytes of the file's whole entries: where it is cut when
        /// the disk had no room for the next (`entry_room_refused`).
        file_size: u64,

        /// What this start found in the file (`Recovery`).
        recovery: Recovery,
        /// The number of the last migration of the database's tables,
        /// put in every entry: set once, when a start has applied its
        /// migrations and before it appends anything. 0 in a test that
        /// has none.
        migration: u32,
        /// An entry assembled and not yet written: between
        /// `prepare_*` and `commit_prepared`.
        prepared: ?Prepared,
        /// The names of the packed files deleted in the transaction
        /// under way, for its entry (`pack_deletes_set`). Empty when
        /// there are none, and once the entry is prepared.
        pack_deletes_next: []const u8 = "",
        /// The entry appended inside the transaction that is open:
        /// its COMMIT has not returned. 0 when there is none. No other
        /// entry is appended until it has (`transaction_committed`).
        op_uncommitted: u64,
        /// What the log was before that entry, for a COMMIT that failed
        /// with nothing saved (`transaction_commit_failed`).
        uncommitted_before: Before,

        /// The timestamp of the last mutation's entry (`of_mutation`):
        /// in the file at the start, among the entries kept, and since
        /// then of the transactions that commit, their entry written or
        /// not (`disabled`). Seconds; 0 when there is none. No later
        /// mutation's entry is before it, but when a person said that
        /// the clock is right and it is not (`clock_is_right`).
        mutation_timestamp_s: i64,

        /// Test only: the next write of an entry finds no room.
        test_room_none: bool = false,

        pub const Before = struct {
            parent: u128,
            file_size: u64,
            mutation_timestamp_s: i64,
        };

        /// An assembled entry: its place, and the checksum the marker
        /// is given (0 while the log takes no writes).
        pub const Prepared = struct {
            op: u64,
            checksum: u128,
            entry_len: u32,
            worker: bool,
            timestamp: i64,
        };

        /// The first entry: a sentinel at op 0 that carries the
        /// lineage. Its checksum anchors the chain, so every entry
        /// after it belongs to this lineage and no other.
        pub const RootEntry = extern struct {
            header: EntryHeader,
            lineage: u128,

            comptime {
                assert(@sizeOf(RootEntry) == 96);
                assert(@offsetOf(RootEntry, "lineage") == @sizeOf(EntryHeader));
                assert(stdx.no_padding(RootEntry));
            }
        };

        pub fn root_entry(lineage: u128) RootEntry {
            return root_entry_of_version(lineage, format_version);
        }

        /// The root entry a server of `version` begins a log with: but
        /// for the version byte and the checksum, the same in every
        /// version read.
        pub fn root_entry_of_version(lineage: u128, version: u8) RootEntry {
            assert(lineage != 0);
            assert(version_read(version));
            var root = RootEntry{
                .header = .{
                    .entry_len = @sizeOf(RootEntry),
                    .checksum = 0,
                    .parent = 0,
                    .op = 0,
                    .timestamp = 0,
                    .completes_op = 0,
                    .operation = @intFromEnum(@as(Operation, .root)),
                    .write_count = 0,
                    .version = version,
                },
                .lineage = lineage,
            };
            const checksum_offset = @offsetOf(EntryHeader, "checksum") + @sizeOf(u128);
            const bytes = std.mem.asBytes(&root);
            root.header.checksum = cs.checksum(bytes[checksum_offset..]);
            // The root's checksum anchors the parent chain — a zero
            // checksum would clash with the uninitialized disk region.
            assert(root.header.checksum != 0);
            return root;
        }

        pub const PendingIndex = pd.PendingIndexType(pd.entries_max(Operation));

        /// The format this log writes, and the oldest it reads, for
        /// whoever reports `error.LogVersionUnsupported`.
        pub const entry_format_version = format_version;
        pub const entry_format_version_oldest_read = format_version_oldest_read;

        /// Static recovery buffer — avoids heap allocation during init.
        /// Sized to entry_max. Used only during recovery scan.
        var recovery_buffer: [entry_max]u8 align(@alignOf(EntryHeader)) = undefined;

        /// Recovery state returned by `recover` and `create_new`.
        const RecoveryResult = struct {
            op: u64,
            parent: u128,
            recovery: Recovery,
            mutation_timestamp_s: i64,
            file_size: u64,
        };

        /// Nothing was changed by a start that ends in one of these.
        ///
        /// - `NotALog`: the file does not begin with a root entry.
        /// - `LogVersionUnsupported`: it is a log, in the format of
        ///   another version of the server, not one this server reads.
        /// - `EntryKindUnknown`: it is a log of a version this server
        ///   reads, and an entry in it is of a kind its version does
        ///   not have. What that entry did to a dispatch cannot be
        ///   known: skipped, its dispatch would be ended wrongly, or a
        ///   dispatch it made lost.
        /// - `LineageMismatch`: it is a log, of another database.
        /// - `HistoryMismatch`: it is this database's log, and at the
        ///   marker's place it holds another entry than the one the
        ///   database committed: the two went separate ways.
        /// - `SetAsideFailed`: entries had to be moved out of the log
        ///   and could not be (the copy could not be written or
        ///   synced). The log still holds them.
        pub const InitError = error{
            NotALog,
            LogVersionUnsupported,
            EntryKindUnknown,
            LineageMismatch,
            HistoryMismatch,
            SetAsideFailed,
        };

        pub const OpenError = InitError || error{
            /// The database's row about its log is not one this
            /// server wrote.
            LogIdentityUnreadable,
            /// There is a log, and the database has never had one.
            DatabaseNotOfThisLog,
        };

        /// Open the log of the database `storage`, at `path`: the one
        /// way a server gets its log.
        ///
        /// A database that has never had a log is given `lineage_new`
        /// (synced to disk), and then its log is begun. One that has
        /// is given no choice: the log must be its own (`init`).
        pub fn open(
            path: [:0]const u8,
            pending: ?*PendingIndex,
            storage: anytype,
            lineage_new: ?u128,
        ) OpenError!Wal {
            if (lineage_new) |lineage| assert(lineage != 0);
            if (try storage.log_identity_read()) |row| {
                return init(path, pending, .{
                    .lineage = row.lineage,
                    .marker_op = row.marker_op,
                    .marker_checksum = row.marker_checksum,
                });
            }
            switch (try probe(path)) {
                .absent => {},
                .log => {
                    log.mark.warn("{s}: is a log, and the database has never had one. They " ++
                        "are not one history. Nothing was changed", .{path});
                    return error.DatabaseNotOfThisLog;
                },
            }
            // The database first, and on disk: see
            // `Storage.log_identity_create`.
            const lineage = lineage_new orelse return error.LogIdentityUnreadable;
            storage.log_identity_create(lineage);
            return init(path, pending, .{
                .lineage = lineage,
                .marker_op = 0,
                .marker_checksum = 0,
            });
        }

        /// What is at the log's path, without changing it.
        const FormatError = error{ NotALog, LogVersionUnsupported };

        fn probe(path: [:0]const u8) FormatError!enum { absent, log } {
            const read_fd = std.posix.open(path, .{ .ACCMODE = .RDONLY }, 0) catch |err| {
                switch (err) {
                    error.FileNotFound => return .absent,
                    else => {
                        log.warn("{s}: cannot be read ({}). It is left as it is", .{ path, err });
                        return error.NotALog;
                    },
                }
            };
            defer std.posix.close(read_fd);

            const stat = std.posix.fstat(read_fd) catch return error.NotALog;
            if (stat.size == 0) return .absent;
            if (root_read(read_fd) != null) return .log;
            return format_refused(path, read_fd, @intCast(stat.size));
        }

        /// Why a file that does not begin with this version's root
        /// entry is not read, said in the log output: it is a log in
        /// another version's format, or it is not a log.
        fn format_refused(path: []const u8, read_fd: std.posix.fd_t, file_size: u64) FormatError {
            if (root_version_other(read_fd, file_size)) |version| {
                log.mark.warn("{s}: a write-ahead log in format version {d}. This server " ++
                    "reads versions {d} to {d}. The file is left as it is", .{
                    path,
                    version,
                    format_version_oldest_read,
                    format_version,
                });
                return error.LogVersionUnsupported;
            }
            log.warn("{s}: not a write-ahead log of this server: it does not begin with " ++
                "the root entry. The file is left as it is", .{path});
            return error.NotALog;
        }

        /// The format version of a log that another version of the
        /// server wrote: its first entry is whole and is a root entry
        /// (every version's header begins the same way, up to and
        /// including the version byte), and says a version not read.
        fn root_version_other(read_fd: std.posix.fd_t, file_size: u64) ?u8 {
            if (file_size == 0) return null;
            const hdr = entry_read_any_version(read_fd, 0, file_size) orelse return null;
            if (hdr.op != 0) return null;
            if (hdr.operation != @intFromEnum(@as(Operation, .root))) return null;
            if (version_read(hdr.version)) return null;
            return hdr.version;
        }

        /// Initialize a WAL from the given path. If `pending` is non-null,
        /// the recovery scan populates the pending dispatch index.
        ///
        /// The log is checked against `identity` before the server
        /// accepts work (`recover`). See `InitError`: a file that is
        /// not this database's log is left as it is. (It used to be
        /// deleted and a new log begun: whatever was at the path was
        /// destroyed.)
        pub fn init(
            path: [:0]const u8,
            pending: ?*PendingIndex,
            identity: Identity,
        ) InitError!Wal {
            assert(path.len > 0);
            assert(identity.lineage != 0);
            if (identity.marker_op == 0) assert(identity.marker_checksum == 0);
            const fd = std.posix.open(
                path,
                .{ .ACCMODE = .WRONLY, .CREAT = true, .APPEND = true, .CLOEXEC = true },
                0o600,
            ) catch |err| {
                log.err("open failed: {}", .{err});
                @panic("wal: failed to open file");
            };

            const stat = std.posix.fstat(fd) catch |err| {
                log.err("fstat failed: {}", .{err});
                @panic("wal: failed to stat file");
            };
            const file_size: u64 = @intCast(stat.size);

            const result = if (file_size > 0)
                recover(path, fd, file_size, pending, identity) catch |err| {
                    std.posix.close(fd);
                    return err;
                }
            else
                create_new(path, fd, identity);

            var wal = Wal{
                .fd = fd,
                .op = result.op,
                .parent = result.parent,
                .disabled = false,
                .op_unwritten_first = 0,
                .entries_unwritten = 0,
                .file_size = result.file_size,
                .recovery = result.recovery,
                .prepared = null,
                .op_uncommitted = 0,
                .uncommitted_before = undefined,
                .migration = 0,
                .mutation_timestamp_s = result.mutation_timestamp_s,
            };
            wal.invariants();
            return wal;
        }

        pub const InspectError = FormatError || error{EntryKindUnknown};

        /// Read a log without changing it and without a database: for
        /// tools. The marker is not known, so nothing is held to be
        /// uncommitted, and an unreadable tail is counted, not cut. An
        /// entry of a kind its version does not have is refused, as a
        /// start refuses it.
        pub fn inspect(path: [:0]const u8, pending: ?*PendingIndex) InspectError!Recovery {
            assert(path.len > 0);
            const read_fd = std.posix.open(path, .{ .ACCMODE = .RDONLY }, 0) catch {
                return error.NotALog;
            };
            defer std.posix.close(read_fd);

            const stat = std.posix.fstat(read_fd) catch return error.NotALog;
            const file_size: u64 = @intCast(stat.size);
            if (root_read(read_fd) == null) return format_refused(path, read_fd, file_size);
            const scan = scan_entries(read_fd, file_size, pending, null);
            if (scan.kind_unknown) |unknown| {
                kind_unknown_report(path, unknown);
                return error.EntryKindUnknown;
            }
            return .{
                .entries = scan.entries,
                .gaps = scan.gaps,
                .gap_ops = scan.gap_ops,
                .aside_bytes = file_size - scan.end,
                .resolves_unmatched = scan.resolves_unmatched,
            };
        }

        /// Fill `pending` with the dispatches that were unresolved in the
        /// database whose row about its log is `identity`: a copy of it,
        /// made a moment ago, while its server may be writing on. Reads
        /// only. An error when the log does not say: it is not there, is
        /// not that database's, or lacks the marker's entry.
        pub fn pending_read(
            path: [:0]const u8,
            pending: *PendingIndex,
            identity: Identity,
        ) error{LogUnreadable}!void {
            assert(path.len > 0);
            assert(identity.lineage != 0);
            assert(pending.len == 0);
            const read_fd = std.posix.open(
                path,
                .{ .ACCMODE = .RDONLY, .CLOEXEC = true },
                0,
            ) catch return error.LogUnreadable;
            defer std.posix.close(read_fd);

            const stat = std.posix.fstat(read_fd) catch return error.LogUnreadable;
            const lineage = root_read(read_fd) orelse return error.LogUnreadable;
            if (lineage != identity.lineage) return error.LogUnreadable;
            const scan = scan_entries(read_fd, @intCast(stat.size), pending, .{
                .op = identity.marker_op,
                .checksum = identity.marker_checksum,
            });
            if (scan.kind_unknown != null) return error.LogUnreadable;
            if (scan.marker_conflict) return error.LogUnreadable;
            if (identity.marker_op > 0 and !scan.marker_found) return error.LogUnreadable;
        }

        /// Create a new WAL file: write the root entry, and sync it
        /// and its name. A database whose marker is past the
        /// beginning has lost its whole log.
        fn create_new(path: [:0]const u8, fd: std.posix.fd_t, identity: Identity) RecoveryResult {
            assert(fd > 0);
            const root = root_entry(identity.lineage);
            write_all(fd, std.mem.asBytes(&root)) catch |err| {
                log.err("root write failed: {}", .{err});
                @panic("wal: failed to write root entry");
            };
            std.posix.fsync(fd) catch |err| {
                log.err("root sync failed: {}", .{err});
                @panic("wal: failed to sync root entry");
            };
            directory_sync(path) catch |err| {
                log.warn("{s}: its directory could not be synced ({}): a machine failure " ++
                    "now may lose the new log's name", .{ path, err });
            };
            log.debug("created new WAL", .{});

            var recovery = Recovery{ .entries = 1 };
            if (identity.marker_op > 0) {
                recovery.marker_missing = true;
                marker_missing_report(identity.marker_op, 0);
            }
            // First user op is 1; op 0 is the root sentinel. A marker
            // names places that were given out: they are not given
            // out again.
            return .{
                .op = identity.marker_op + 1,
                .parent = root.header.checksum,
                .recovery = recovery,
                .mutation_timestamp_s = 0,
                .file_size = @sizeOf(RootEntry),
            };
        }

        /// Recover an existing log, before the server accepts work.
        ///
        /// 1. The root must carry the database's lineage.
        /// 2. Entries are read while they are whole, chained and
        ///    numbered upwards. A jump in the numbering is a gap,
        ///    reported.
        /// 3. The entry at the marker's place must be the one the
        ///    database committed (its checksum).
        /// 4. The first entry past the marker that dispatches or
        ///    completes a worker did not commit: the database keeps a
        ///    prefix of its commits, and the marker would have moved.
        ///    Neither did anything after it. From there the log is
        ///    moved to a file of its own (`set_aside`), so that no
        ///    later start can read it as committed once the marker has
        ///    moved past its number. An unreadable tail goes the same
        ///    way.
        /// 5. A marker whose entry the log does not hold: committed
        ///    worker work is missing. Reported; the server starts.
        /// 6. Numbering goes on after the larger of the log's last
        ///    entry and the marker.
        ///
        /// Nothing is written to the database, and step 4 is a copy
        /// followed by a cut, so a start that is interrupted anywhere
        /// is followed by the same recovery.
        ///
        /// What this rests on, and is not checked here (it is asserted
        /// where it is made true): one transaction at a time
        /// (`Server.mutation_turn`); an entry is written only after
        /// its transaction's SQL and marker succeeded, and no other
        /// until its COMMIT has returned (`commit_prepared`,
        /// `op_uncommitted`); a COMMIT that fails stops the process
        /// (`Storage.commit`), or saved nothing for want of room, and
        /// then its entry is cut from the file before another is written
        /// (`transaction_commit_failed`); and SQLite and this file each
        /// keep a prefix of what they were given.
        fn recover(
            path: [:0]const u8,
            fd: std.posix.fd_t,
            file_size: u64,
            pending: ?*PendingIndex,
            identity: Identity,
        ) InitError!RecoveryResult {
            assert(fd > 0);
            assert(file_size > 0);
            const read_fd = std.posix.open(
                path,
                .{ .ACCMODE = .RDONLY },
                0,
            ) catch |err| {
                log.err("open for recovery failed: {}", .{err});
                @panic("wal: failed to open file for recovery");
            };
            defer std.posix.close(read_fd);

            if (root_unfinished(read_fd, file_size, identity.lineage)) {
                // The server died while it wrote the first entry of a
                // new log. Nothing was in it: begin it again.
                log.warn("{s}: holds {d} bytes of an unfinished root entry, starting it again", .{
                    path,
                    file_size,
                });
                std.posix.ftruncate(fd, 0) catch |err| {
                    log.err("ftruncate failed: {}", .{err});
                    @panic("wal: failed to truncate an unfinished log");
                };
                return create_new(path, fd, identity);
            }

            const lineage = root_read(read_fd) orelse {
                return format_refused(path, read_fd, file_size);
            };
            if (lineage != identity.lineage) {
                log.mark.warn("{s}: is the log of another database (lineage {x:0>32}, and " ++
                    "this database's is {x:0>32}). Nothing was changed", .{
                    path,
                    lineage,
                    identity.lineage,
                });
                return error.LineageMismatch;
            }

            const scan = scan_entries(read_fd, file_size, pending, .{
                .op = identity.marker_op,
                .checksum = identity.marker_checksum,
            });
            if (scan.kind_unknown) |unknown| {
                kind_unknown_report(path, unknown);
                return error.EntryKindUnknown;
            }
            if (scan.marker_conflict) {
                log.mark.warn("{s}: at op {d} the log holds another entry than the one the " ++
                    "database committed. The two files are of one beginning and went " ++
                    "separate ways (one of them was restored from a copy). Nothing was " ++
                    "changed", .{ path, identity.marker_op });
                return error.HistoryMismatch;
            }
            return recover_finish(path, file_size, identity, &scan);
        }

        /// Steps 4 to 6 of `recover`.
        fn recover_finish(
            path: [:0]const u8,
            file_size: u64,
            identity: Identity,
            scan: *const Scan,
        ) InitError!RecoveryResult {
            assert(scan.kind_unknown == null);
            assert(!scan.marker_conflict);
            assert(scan.end <= file_size);
            var recovery = Recovery{
                .entries = scan.entries,
                .gaps = scan.gaps,
                .gap_ops = scan.gap_ops,
                .resolves_unmatched = scan.resolves_unmatched,
            };
            if (scan.end < file_size) {
                try set_aside(path, scan.end, file_size, set_aside_steps.len);
                recovery.aside_bytes = file_size - scan.end;
                recovery.aside_op = scan.uncommitted_op;
            }
            if (identity.marker_op > 0 and !scan.marker_found) {
                recovery.marker_missing = true;
                marker_missing_report(identity.marker_op, scan.op_last);
            }
            const op_last = @max(scan.op_last, identity.marker_op);
            log.debug("recovered: entries={d} next_op={d}", .{ scan.entries, op_last + 1 });
            return .{
                .op = op_last + 1,
                .parent = scan.checksum_last,
                .recovery = recovery,
                .mutation_timestamp_s = scan.mutation_timestamp_s,
                .file_size = scan.end,
            };
        }

        fn marker_missing_report(marker_op: u64, op_last: u64) void {
            assert(marker_op > 0);
            log.mark.warn("the database committed worker work at op {d} that the log does " ++
                "not hold (the log's last entry is op {d}). What is missing cannot be " ++
                "rebuilt: a worker dispatched there will not run, and a dispatch whose end " ++
                "was recorded there ends again, with no answer. Look for rows left in a " ++
                "waiting state", .{
                marker_op,
                op_last,
            });
        }

        /// The file is shorter than a root entry and is the beginning
        /// of this lineage's, in a version read: a log whose creation
        /// was cut short. Any other short file is not ours.
        fn root_unfinished(read_fd: std.posix.fd_t, file_size: u64, lineage: u128) bool {
            assert(read_fd > 0);
            assert(file_size > 0);
            if (file_size >= @sizeOf(RootEntry)) return false;
            var prefix: [@sizeOf(RootEntry)]u8 = undefined;
            const read = std.posix.pread(read_fd, prefix[0..file_size], 0) catch return false;
            if (read != file_size) return false;
            for (format_version_oldest_read..format_version + 1) |version| {
                const expected = root_entry_of_version(lineage, @intCast(version));
                if (std.mem.eql(u8, prefix[0..read], std.mem.asBytes(&expected)[0..read])) {
                    return true;
                }
            }
            return false;
        }

        /// The lineage of the log that begins this file, or null when
        /// no log of a version read does.
        pub fn root_read(read_fd: std.posix.fd_t) ?u128 {
            const root = root_read_entry(read_fd) orelse return null;
            return root.lineage;
        }

        /// The root entry that begins this file, as it is there, or
        /// null when no log of a version read begins it. Its checksum
        /// is the parent of the first entry after it.
        pub fn root_read_entry(read_fd: std.posix.fd_t) ?RootEntry {
            assert(read_fd > 0);
            var root_buf: [@sizeOf(RootEntry)]u8 align(@alignOf(RootEntry)) = undefined;
            const root_n = std.posix.pread(read_fd, &root_buf, 0) catch 0;
            if (root_n < @sizeOf(RootEntry)) return null;

            // Every byte: but for its lineage and its version the root
            // entry is a constant, so anything else at the start of the
            // file is not it.
            const found: *const RootEntry = @ptrCast(&root_buf);
            if (found.lineage == 0) return null;
            if (!version_read(found.header.version)) return null;
            const expected = root_entry_of_version(found.lineage, found.header.version);
            if (!std.mem.eql(u8, &root_buf, std.mem.asBytes(&expected))) return null;
            return found.*;
        }

        const Marker = struct { op: u64, checksum: u128 };

        const Scan = struct {
            op_last: u64 = 0,
            checksum_last: u128,
            /// Where the kept entries end.
            end: u64,
            entries: u64 = 1,
            gaps: u32 = 0,
            gap_ops: u64 = 0,
            marker_found: bool = false,
            marker_conflict: bool = false,
            /// The worker entry past the marker that ended the scan.
            uncommitted_op: u64 = 0,
            /// `Recovery.resolves_unmatched`.
            resolves_unmatched: u32 = 0,
            /// `Wal.mutation_timestamp_s`, of the entries kept.
            mutation_timestamp_s: i64 = 0,
            /// The entry of a kind its version does not have that ended
            /// the scan: the start is refused.
            kind_unknown: ?KindUnknown = null,
        };

        const KindUnknown = struct { op: u64, version: u8, flags: u8 };

        fn kind_unknown_report(path: []const u8, unknown: KindUnknown) void {
            assert(version_read(unknown.version));
            assert(!entry_kind_known(unknown.version, unknown.flags));
            log.mark.warn("{s}: the entry at op {d} is of kind {d}, which format version " ++
                "{d} does not have: what it did to a dispatch is not known. Nothing was " ++
                "changed", .{ path, unknown.op, unknown.flags, unknown.version });
        }

        /// Forward-scan the entries after the root: checksums, the
        /// parent chain, the numbering, each entry's kind against its
        /// version, and, when `marker` is given, the entry at its place
        /// and the first worker entry past it. Rebuilds the pending
        /// dispatch index from the entries kept. Reads only.
        fn scan_entries(
            read_fd: std.posix.fd_t,
            file_size: u64,
            pending: ?*PendingIndex,
            marker: ?Marker,
        ) Scan {
            assert(read_fd > 0);
            assert(file_size >= @sizeOf(RootEntry)); // `root_read` passed.
            const root = entry_read(read_fd, 0, file_size).?;
            assert(root.op == 0);
            var scan = Scan{ .checksum_last = root.checksum, .end = root.entry_len };
            var gone: Gone = .{};
            defer gone.report();

            while (scan.end < file_size) {
                const hdr = entry_read(read_fd, scan.end, file_size) orelse break;
                if (hdr.parent != scan.checksum_last) break;
                // Numbered upwards: an entry at a place already seen
                // was not written by this log's server.
                if (hdr.op <= scan.op_last) break;

                // Pair-assertion (read side): every accepted entry has a
                // non-zero checksum, anchoring the chain. Matches the
                // write-side assertion in `entry_prepare`.
                assert(hdr.checksum != 0);
                assert(hdr.parent != 0);

                // A whole entry of this log, of a kind its version does
                // not have: not a tail to set aside, and not one to
                // skip. Before the marker's checks, which read the kind.
                const flags = @intFromEnum(hdr.entry_flags);
                if (!entry_kind_known(hdr.version, flags)) {
                    scan.kind_unknown = .{ .op = hdr.op, .version = hdr.version, .flags = flags };
                    return scan;
                }

                if (marker) |m| {
                    if (hdr.op == m.op and hdr.checksum != m.checksum) {
                        scan.marker_conflict = true;
                        return scan;
                    }
                    if (hdr.op > m.op and hdr.worker_related()) {
                        scan.uncommitted_op = hdr.op;
                        break;
                    }
                    if (hdr.op == m.op) scan.marker_found = true;
                }
                if (hdr.op != scan.op_last + 1) scan_gap(&scan, hdr.op);
                if (pending) |idx| {
                    if (!recover_dispatches(idx, &gone, hdr, recovery_buffer[0..hdr.entry_len])) {
                        scan.resolves_unmatched += 1;
                    }
                }

                // The last, and not the latest: an earlier one after a
                // later is a clock that was ahead, and a person's word
                // that it is right since (`clock_is_right`).
                if (hdr.of_mutation()) scan.mutation_timestamp_s = hdr.timestamp;
                scan.checksum_last = hdr.checksum;
                scan.op_last = hdr.op;
                scan.entries += 1;
                scan.end += hdr.entry_len;
            }
            return scan;
        }

        /// The dispatches a scan skips, as their worker is not one of
        /// this project: its action was taken out, or the plugin it was
        /// in (`docs/guide/plugins.md`). Ours, not TigerBeetle's. The log
        /// is read from its beginning at every start, and nearly all of
        /// them ended long ago, each with an entry that resolves it: only
        /// one that nothing resolved is work that was lost, and is said.
        const Gone = struct {
            /// The most kept at once. A site has few workers in flight
            /// when one is taken out. One past this is said when it is
            /// read, whether or not it ended.
            const gone_max = 64;

            entries: [gone_max]struct {
                id: pd.DispatchId,
                name: [constants.worker_name_max]u8,
                name_len: u8,
            } = undefined,
            len: u32 = 0,

            fn add(gone: *Gone, id: pd.DispatchId, name: []const u8) void {
                assert(id.valid());
                assert(name.len <= constants.worker_name_max);
                if (gone.len == gone_max) return lost_say(id, name);
                const entry = &gone.entries[gone.len];
                entry.id = id;
                entry.name_len = @intCast(name.len);
                stdx.copy_disjoint(.exact, u8, entry.name[0..name.len], name);
                gone.len += 1;
            }

            fn index_of(gone: *const Gone, id: pd.DispatchId) ?usize {
                assert(gone.len <= gone_max);
                for (gone.entries[0..gone.len], 0..) |*entry, index| {
                    if (entry.id.eql(id)) return index;
                }
                return null;
            }

            /// Whether `id` was one of them: its end is in the log.
            fn resolve(gone: *Gone, id: pd.DispatchId) bool {
                const index = gone.index_of(id) orelse return false;
                gone.len -= 1;
                gone.entries[index] = gone.entries[gone.len];
                return true;
            }

            fn report(gone: *const Gone) void {
                for (gone.entries[0..gone.len]) |*entry| {
                    lost_say(entry.id, entry.name[0..entry.name_len]);
                }
            }

            fn lost_say(id: pd.DispatchId, name: []const u8) void {
                log.mark.warn("recovery: op={d} dispatches '{s}', which is not a worker " ++
                    "of this project. Skipped: it can never complete", .{ id.op, name });
            }
        };

        /// The numbering jumps from the last entry kept to `op`.
        fn scan_gap(scan: *Scan, op: u64) void {
            assert(op > scan.op_last + 1);
            scan.gaps += 1;
            scan.gap_ops += op - scan.op_last - 1;
            // A line for each of the first few; the count says the rest.
            if (scan.gaps <= 8) {
                log.mark.warn("log gap: ops {d} to {d} are not in the log (it could not be " ++
                    "written then, or lost its end to a machine failure)", .{
                    scan.op_last + 1,
                    op - 1,
                });
            }
        }

        /// The whole entry at `offset`, in the recovery buffer, or
        /// null when what is there is not one: cut short, of a wrong
        /// length, with a wrong checksum, of a format not read, or with
        /// names of deleted files that no server writes.
        fn entry_read(read_fd: std.posix.fd_t, offset: u64, file_size: u64) ?*const EntryHeader {
            const hdr = entry_read_any_version(read_fd, offset, file_size) orelse return null;
            if (!version_read(hdr.version)) return null;
            // Of a kind its version does not have: the scan refuses the
            // log, whatever else the entry says.
            if (!entry_kind_known(hdr.version, @intFromEnum(hdr.entry_flags))) return hdr;
            if (!hdr.pack_deletes_valid(recovery_buffer[0..hdr.entry_len])) return null;
            return hdr;
        }

        /// An entry that is whole, in whichever version's format.
        fn entry_read_any_version(
            read_fd: std.posix.fd_t,
            offset: u64,
            file_size: u64,
        ) ?*const EntryHeader {
            assert(offset < file_size);
            const entry_buf = &recovery_buffer;
            const n = std.posix.pread(
                read_fd,
                entry_buf[0..@sizeOf(EntryHeader)],
                offset,
            ) catch return null;
            if (n < @sizeOf(EntryHeader)) return null;

            const hdr: *const EntryHeader = @ptrCast(@alignCast(entry_buf.ptr));
            if (hdr.entry_len < @sizeOf(EntryHeader) or hdr.entry_len > entry_max) return null;
            if (offset + hdr.entry_len > file_size) return null;

            const full_n = std.posix.pread(
                read_fd,
                entry_buf[0..hdr.entry_len],
                offset,
            ) catch return null;
            if (full_n != hdr.entry_len) return null;

            const checksum_offset = @offsetOf(EntryHeader, "checksum") + @sizeOf(u128);
            const computed = cs.checksum(entry_buf[checksum_offset..hdr.entry_len]);
            if (computed != hdr.checksum) return null;
            // Written as zero by every version that writes this
            // header; anything else was not written by one.
            if (!stdx.zeroed(&hdr.reserved)) return null;
            if (hdr.version < format_version_migration and hdr.migration != 0) return null;
            return hdr;
        }

        /// The path of the file a tail is set aside to. It names what
        /// it holds (where it began, how long, and a checksum of its
        /// beginning), so setting the same tail aside again writes the
        /// same file, and another tail never replaces it.
        fn aside_path(
            buf: *[std.fs.max_path_bytes]u8,
            path: [:0]const u8,
            read_fd: std.posix.fd_t,
            offset: u64,
            file_size: u64,
        ) error{SetAsideFailed}![:0]const u8 {
            assert(offset < file_size);
            const head_len: usize = @intCast(@min(file_size - offset, entry_max));
            const read = std.posix.pread(read_fd, recovery_buffer[0..head_len], offset) catch {
                return error.SetAsideFailed;
            };
            if (read != head_len) return error.SetAsideFailed;
            return std.fmt.bufPrintZ(buf, "{s}" ++ aside_suffix ++ "{d}-{d}-{x:0>32}", .{
                path,
                offset,
                file_size - offset,
                cs.checksum(recovery_buffer[0..head_len]),
            }) catch error.SetAsideFailed;
        }

        /// Move the log from `offset` to its end into a file of its
        /// own, in the order of `set_aside_steps`. `steps_count` is
        /// all of them, except in tests, which stop early as a crash
        /// would.
        ///
        /// What a machine failure can leave is the reason for the
        /// order. Until `directory_sync` has returned, the copy may be
        /// missing, short, or without its name; the log is untouched,
        /// and the next start does all of it again. From then on the
        /// copy is on disk, and losing the cut (it is synced last)
        /// only means cutting again.
        pub fn set_aside(
            path: [:0]const u8,
            offset: u64,
            file_size: u64,
            steps_count: usize,
        ) error{SetAsideFailed}!void {
            assert(offset >= @sizeOf(RootEntry));
            assert(offset < file_size);
            assert(steps_count <= set_aside_steps.len);
            const read_fd = std.posix.open(path, .{ .ACCMODE = .RDONLY }, 0) catch {
                return error.SetAsideFailed;
            };
            defer std.posix.close(read_fd);

            var final_buf: [std.fs.max_path_bytes]u8 = undefined;
            const final = try aside_path(&final_buf, path, read_fd, offset, file_size);
            var temp_buf: [std.fs.max_path_bytes]u8 = undefined;
            const temp = std.fmt.bufPrintZ(
                &temp_buf,
                "{s}" ++ aside_suffix ++ "tmp",
                .{path},
            ) catch return error.SetAsideFailed;

            for (set_aside_steps[0..steps_count]) |step| {
                const result = switch (step) {
                    .archive_write => archive_write(temp, read_fd, offset, file_size),
                    .archive_sync => file_sync(temp),
                    .archive_rename => std.posix.rename(temp, final),
                    .directory_sync => directory_sync(path),
                    .log_truncate => log_truncate(path, offset),
                    .log_sync => file_sync(path),
                };
                result catch |err| {
                    log.mark.warn("{s}: entries from byte {d} must be set aside, and could " ++
                        "not be ({s}: {}). The log still holds them", .{
                        path,
                        offset,
                        @tagName(step),
                        err,
                    });
                    return error.SetAsideFailed;
                };
            }
            if (steps_count == set_aside_steps.len) {
                log.mark.warn("set aside {d} bytes of the log, from byte {d}, to {s}: a " ++
                    "worker entry whose transaction is not in the database and what " ++
                    "followed it, or an unreadable end. Kept for reading; no start reads it", .{
                    file_size - offset,
                    offset,
                    final,
                });
            }
        }

        fn archive_write(
            temp: [:0]const u8,
            read_fd: std.posix.fd_t,
            offset: u64,
            file_size: u64,
        ) !void {
            const temp_fd = try std.posix.open(
                temp,
                .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true },
                0o600,
            );
            defer std.posix.close(temp_fd);

            var at = offset;
            while (at < file_size) {
                const want: usize = @intCast(@min(file_size - at, recovery_buffer.len));
                const read = try std.posix.pread(read_fd, recovery_buffer[0..want], at);
                if (read == 0) return error.WroteNothing;
                try write_all(temp_fd, recovery_buffer[0..read]);
                at += read;
            }
        }

        fn log_truncate(path: [:0]const u8, offset: u64) !void {
            const fd = try std.posix.open(path, .{ .ACCMODE = .WRONLY }, 0);
            defer std.posix.close(fd);

            try std.posix.ftruncate(fd, offset);
        }

        fn file_sync(path: [:0]const u8) !void {
            const fd = try std.posix.open(path, .{ .ACCMODE = .RDONLY }, 0);
            defer std.posix.close(fd);

            try std.posix.fsync(fd);
        }

        /// Sync the directory `path` is in: what makes a new name, or
        /// a rename, outlast a machine failure.
        fn directory_sync(path: [:0]const u8) !void {
            const directory = std.fs.path.dirname(path) orelse ".";
            const fd = try std.posix.open(directory, .{ .ACCMODE = .RDONLY, .DIRECTORY = true }, 0);
            defer std.posix.close(fd);

            try std.posix.fsync(fd);
        }

        /// Update the pending index from one entry: a normal entry adds
        /// its dispatches; the other four resolve the dispatch they
        /// name, and the two written in an operation's transaction add
        /// that operation's dispatches too. Called by the recovery scan
        /// for each entry kept. False when the entry resolves a
        /// dispatch the index does not hold (`resolves_unmatched`, I1).
        fn recover_dispatches(
            idx: *PendingIndex,
            gone: *Gone,
            hdr: *const EntryHeader,
            entry_data: []const u8,
        ) bool {
            assert(entry_data.len == hdr.entry_len);
            assert(entry_data.len >= @sizeOf(EntryHeader));
            // Switch on raw u8 — entry_flags is read from disk (untrusted).
            // An exhaustive enum switch would be UB on a corrupt value.
            // `scan_entries` refused the log before an entry of a kind
            // its version does not have came here. A version-3 entry of
            // kind 1 or 2 is read as one of version 4.
            const flags = @intFromEnum(hdr.entry_flags);
            assert(entry_kind_known(hdr.version, flags));
            switch (flags) {
                @intFromEnum(EntryFlags.normal) => {
                    recover_entry_dispatches(idx, gone, hdr, entry_data, null);
                    return true;
                },
                @intFromEnum(EntryFlags.completion),
                @intFromEnum(EntryFlags.completion_failure),
                => {
                    const completes = recover_completes(hdr) orelse return true;
                    const place = recover_resolve(idx, gone, hdr, completes);
                    // The operation may have dispatched the next worker:
                    // its entry carries dispatches of its own, in the
                    // place it gave up. Its own worker's, when that one
                    // is not here (a worker of the project no more).
                    recover_entry_dispatches(idx, gone, hdr, entry_data, place);
                    return place != null;
                },
                @intFromEnum(EntryFlags.dead_dispatch),
                @intFromEnum(EntryFlags.run_named_none),
                => {
                    const completes = recover_completes(hdr) orelse return true;
                    return recover_resolve(idx, gone, hdr, completes) != null;
                },
                @intFromEnum(EntryFlags.run_ended) => {
                    const completes = recover_completes(hdr) orelse return true;
                    return recover_run_ended(idx, gone, hdr, entry_data, completes);
                },
                else => unreachable,
            }
        }

        /// The end a `run_ended` entry gives the dispatch it names
        /// (`PendingIndex.end_recovered`), and the run's reference.
        /// False, with a warning, when the body is not one, no
        /// unresolved dispatch has the id, or the end is not one it can
        /// take: it resolves nothing either way.
        fn recover_run_ended(
            idx: *PendingIndex,
            gone: *const Gone,
            hdr: *const EntryHeader,
            entry_data: []const u8,
            completes: pd.DispatchId,
        ) bool {
            assert(completes.valid());
            assert(completes.op < hdr.op);
            // How it ended is not whether it did: the action it named, or
            // its failure's, is still to come.
            if (gone.index_of(completes) != null) return false;
            const body = hdr.body_sections(entry_data[0..hdr.entry_len]) orelse return false;
            const run_ended = if (hdr.write_count == 0 and hdr.dispatch_count == 0)
                RunEnded.read(hdr.version, body)
            else
                null;
            if (run_ended) |ended| {
                if (idx.end_recovered(completes, ended.end, ended.data)) {
                    idx.find_mut(completes).?.reference = ended.reference;
                    return true;
                }
            }
            log.warn("recovery: op={d} says how the run of dispatch op={d} index={d} ended, " ++
                "and is not taken (not unresolved, an end it cannot come to, or not read)", .{
                hdr.op,
                completes.op,
                completes.index,
            });
            return false;
        }

        /// Resolve the dispatch an entry names: the place it gave up
        /// (`PendingDispatch.place`). Null, with a warning, when no
        /// unresolved dispatch has its id; without one when it is of a
        /// worker that is gone, whose end is all there is to know.
        fn recover_resolve(
            idx: *PendingIndex,
            gone: *Gone,
            hdr: *const EntryHeader,
            completes: pd.DispatchId,
        ) ?@FieldType(pd.PendingDispatch, "place") {
            assert(completes.valid());
            assert(completes.op < hdr.op);
            if (idx.resolve_recovered(completes)) |place| return place;
            if (gone.resolve(completes)) return null;
            log.warn("recovery: op={d} resolves dispatch op={d} index={d}, which is not " ++
                "unresolved (resolved before, or skipped)", .{
                hdr.op,
                completes.op,
                completes.index,
            });
            return null;
        }

        /// The dispatch an entry of any kind but `normal` resolves, or
        /// null (with a warning) when the entry names none that can
        /// exist: read from disk, so checked and not asserted.
        fn recover_completes(hdr: *const EntryHeader) ?pd.DispatchId {
            const completes: pd.DispatchId = .{
                .op = hdr.completes_op,
                .index = hdr.completes_index,
            };
            if (!completes.valid() or completes.op >= hdr.op) {
                log.warn("corrupt entry at op={d}: it resolves dispatch op={d} index={d}, " ++
                    "which cannot exist. Skipping", .{ hdr.op, completes.op, completes.index });
                return null;
            }
            return completes;
        }

        /// Add the dispatches an entry carries to the pending index, in
        /// `place` when the entry gave one up, else each in its own
        /// worker's.
        fn recover_entry_dispatches(
            idx: *PendingIndex,
            gone: *Gone,
            hdr: *const EntryHeader,
            entry_data: []const u8,
            place: ?@FieldType(pd.PendingDispatch, "place"),
        ) void {
            // Entries with zero dispatches are common (most are pure
            // SQL writes). Document the non-determinism instead of
            // leaving the early-return implicit.
            stdx.maybe(hdr.dispatch_count == 0);
            if (hdr.dispatch_count == 0) return;
            if (hdr.dispatch_count > constants.dispatches_per_handle_max) {
                log.warn("corrupt entry at op={d}: {d} dispatches, the limit is {d}. Skipping", .{
                    hdr.op,
                    hdr.dispatch_count,
                    constants.dispatches_per_handle_max,
                });
                return;
            }
            // Skip past the writes section to reach dispatches.
            const body = hdr.body_sections(entry_data[0..hdr.entry_len]) orelse return;
            var pos = skip_writes_section(body, hdr.write_count) orelse return;
            for (0..hdr.dispatch_count) |index| {
                const parsed = pd.parse_one_dispatch(body, &pos) orelse break;
                const id: pd.DispatchId = .{ .op = hdr.op, .index = @intCast(index) };
                // Read from disk, so not trusted: a server refuses such
                // a dispatch before it is logged, but this log may be
                // another project's, or from before a worker was
                // removed.
                const dispatch = pd.PendingDispatch.init(
                    Operation,
                    id,
                    parsed,
                    hdr.timestamp,
                    place,
                ) orelse {
                    gone.add(id, parsed.name);
                    continue;
                };
                if (!idx.add(dispatch)) {
                    // A log of a project with more workers than this one
                    // may hold more than the index does (or it holds one
                    // dispatch twice: a corrupt log).
                    log.mark.warn("recovery: op={d} index={d}: the worker '{s}' it asked for " ++
                        "is dropped: there is no room for it. The log is of a project with " ++
                        "more workers. It never runs, and its failure action does not", .{
                        id.op,
                        id.index,
                        parsed.name,
                    });
                    break;
                }
            }
        }

        /// Skip past write_count SQL write entries in the body, returning the
        /// offset where the dispatch section begins. Returns null on malformed data.
        pub fn skip_writes_section(body: []const u8, write_count: u8) ?usize {
            // A non-zero write_count requires at least one byte to parse;
            // zero writes return 0 without reading. Either way pos stays ≤ body.len.
            // Both branches occur in normal operation: completion entries
            // legitimately carry zero writes (the original mutation already
            // wrote them); regular mutation entries always carry writes.
            stdx.maybe(write_count == 0);
            if (write_count > 0) assert(body.len > 0);
            var pos: usize = 0;
            for (0..write_count) |_| {
                // sql: [u16 BE sql_len][sql_bytes]
                if (pos + 2 > body.len) return null;
                const sql_len = std.mem.readInt(u16, body[pos..][0..2], .big);
                pos += 2 + sql_len;
                if (pos >= body.len) return null;

                // params: [u8 param_count][params...]
                const param_count = body[pos];
                pos += 1;
                pos = protocol.skip_params(body, pos, param_count) orelse return null;
            }
            assert(pos <= body.len);
            return pos;
        }

        pub fn deinit(wal: *Wal) void {
            assert(wal.fd > 0);
            std.posix.close(wal.fd);
            wal.* = undefined;
        }

        /// The packed files that the transaction under way deleted, for
        /// the entry it prepares next, which names them (`section`, as
        /// `pack_fields.Names` reads it). The bytes are not copied: they
        /// stay as they are until that entry is prepared, or the
        /// transaction is rolled back.
        pub fn pack_deletes_set(wal: *Wal, section: []const u8) void {
            assert(wal.prepared == null);
            assert(wal.op_uncommitted == 0);
            assert(wal.pack_deletes_next.len == 0);
            assert(section.len > 0);
            assert(section.len <= pack_fields.deletes_size_max);
            if (constants.verify) assert(pack_deletes_whole(section));
            wal.pack_deletes_next = section;
        }

        /// Assemble a mutation's entry (writes + optional dispatches).
        /// It is written by `commit_prepared`.
        pub fn prepare_writes(
            wal: *Wal,
            operation: Operation,
            timestamp: i64,
            writes_data: []const u8,
            write_count: u8,
            dispatches_data: []const u8,
            dispatch_count: u8,
            revoke: ?revocations.Cutoff,
            buf: []u8,
        ) void {
            assert(operation.is_mutation());
            assert(wal.op > 0);
            assert(dispatch_count <= constants.dispatches_per_handle_max);
            // Buffer must hold the full entry — header plus the body's sections.
            const record_len: usize = if (revoke == null) 0 else revocations.record_size;
            assert(buf.len >= @sizeOf(EntryHeader) + writes_data.len + dispatches_data.len +
                wal.pack_deletes_next.len + record_len);
            var hdr = EntryHeader{
                .entry_len = undefined, // set by entry_prepare
                .checksum = 0,
                .parent = wal.parent,
                .op = wal.op,
                .timestamp = timestamp,
                .completes_op = 0,
                .operation = @intFromEnum(operation),
                .write_count = write_count,
                .dispatch_count = dispatch_count,
                .entry_flags = .normal,
            };
            wal.entry_prepare(&hdr, writes_data, dispatches_data, revoke, buf);
        }

        /// Assemble the entry of an operation submitted for a worker's
        /// run: the operation it named (`completion`), or its failure
        /// operation (`completion_failure`). Carries the writes, the
        /// dispatches it made, and the dispatch it ends. It is written
        /// by `commit_prepared`.
        pub fn prepare_completion(
            wal: *Wal,
            operation: Operation,
            timestamp: i64,
            writes_data: []const u8,
            write_count: u8,
            dispatches_data: []const u8,
            dispatch_count: u8,
            completes: pd.DispatchId,
            flags: EntryFlags,
            revoke: ?revocations.Cutoff,
            buf: []u8,
        ) void {
            assert(operation.is_mutation());
            assert(flags.in_transaction());
            assert(completes.valid());
            assert(completes.op < wal.op);
            assert(dispatch_count <= constants.dispatches_per_handle_max);
            var hdr = EntryHeader{
                .entry_len = undefined,
                .checksum = 0,
                .parent = wal.parent,
                .op = wal.op,
                .timestamp = timestamp,
                .completes_op = completes.op,
                .completes_index = completes.index,
                .operation = @intFromEnum(operation),
                .write_count = write_count,
                .dispatch_count = dispatch_count,
                .entry_flags = flags,
            };
            wal.entry_prepare(&hdr, writes_data, dispatches_data, revoke, buf);
        }

        /// Write the prepared entry, inside the transaction it
        /// records and after that transaction's SQL succeeded. This
        /// is the one place the order is made:
        ///
        /// 1. An entry that dispatches or completes a worker first
        ///    moves the marker to its own place, in the transaction
        ///    (`Storage.log_marker_advance`). Any other entry does not
        ///    touch the database.
        /// 2. The entry is written to the file.
        /// 3. The caller commits, and says so (`transaction_committed`).
        ///
        /// `marker_refused`: the marker could not be written. Nothing
        /// was logged and the caller rolls back. `log_off`: the entry
        /// dispatches or completes a worker, and the file takes no
        /// writes, or its write failed now: the caller rolls back, so
        /// that nothing worker-related commits without its entry
        /// (`docs/internal/decision-wal-dispatch-crash.md`, part D of
        /// the worker gaps). A failed write of any other entry is not a
        /// failure of the transaction (`disabled`): its writes are in
        /// the database, which is their record.
        pub fn commit_prepared(wal: *Wal, storage: anytype, buf: []const u8) CommitPrepared {
            const prepared = wal.prepared.?;
            assert(prepared.op == wal.op);
            assert(wal.op_uncommitted == 0);
            assert(storage.in_transaction());
            if (prepared.worker and wal.disabled) {
                // Not given a place: nothing of it is anywhere.
                wal.prepared = null;
                return .log_off;
            }
            if (prepared.worker) {
                if (!storage.log_marker_advance(prepared.op, prepared.checksum)) {
                    wal.prepared = null;
                    return .marker_refused;
                }
            }
            const before: Before = .{
                .parent = wal.parent,
                .file_size = wal.file_size,
                .mutation_timestamp_s = wal.mutation_timestamp_s,
            };
            if (!wal.entry_write(buf)) return .no_room;
            if (prepared.worker and wal.disabled) {
                // Its own write failed: it took its place unwritten, and
                // the marker moved with the transaction that rolls back.
                assert(wal.op_unwritten_first == prepared.op);
                return .log_off;
            }
            wal.op_uncommitted = prepared.op;
            wal.uncommitted_before = before;
            // Only its COMMIT is left. An entry refused above leaves
            // this as it was.
            assert(prepared.timestamp >= wal.mutation_timestamp_s);
            wal.mutation_timestamp_s = prepared.timestamp;
            return .written;
        }

        /// `no_room`: the disk is full, and the file is as it was: the
        /// entry has no place in it.
        pub const CommitPrepared = enum { written, marker_refused, log_off, no_room };

        /// The COMMIT of the open transaction failed, with nothing of it
        /// saved (`Storage.commit_or_full`): its entry, if it has one, is
        /// cut from the file, and its place is given to the next. On the
        /// disk before anything else is written: a machine that stopped
        /// with the old entry in the file, and the next at its place in
        /// the database, would leave two histories (`HistoryMismatch`).
        ///
        /// A file that cannot be cut stops the process, as a COMMIT that
        /// fails in any other way does: recovery finds the entry last.
        pub fn transaction_commit_failed(wal: *Wal) void {
            assert(wal.prepared == null);
            if (wal.op_uncommitted == 0) return;
            assert(wal.op_uncommitted == wal.op - 1);
            const before = &wal.uncommitted_before;
            wal.mutation_timestamp_s = before.mutation_timestamp_s;
            if (wal.disabled) {
                // Not in the file. Its place stays taken, as any other's
                // that was not written.
                assert(wal.file_size == before.file_size);
                wal.op_uncommitted = 0;
                return;
            }
            assert(before.file_size < wal.file_size);
            if (!file_cut(wal.fd, before.file_size)) {
                @panic("wal: the entry of a save that failed cannot be taken out of the log");
            }
            std.posix.fsync(wal.fd) catch
                @panic("wal: the log without the entry of a save that failed cannot be synced");
            wal.file_size = before.file_size;
            wal.parent = before.parent;
            wal.op = wal.op_uncommitted;
            wal.op_uncommitted = 0;
            if (constants.verify) wal.invariants();
        }

        /// A person said that the clock is right and that the last save's
        /// time, ahead of it, is not (`start --clock-is-right`): the next
        /// mutation has the clock's time, `now_s`. Before anything is
        /// written, and before the server reads the time from here.
        pub fn clock_is_right(wal: *Wal, now_s: i64) void {
            assert(now_s > 0);
            assert(wal.mutation_timestamp_s > now_s);
            assert(wal.prepared == null);
            assert(wal.op_uncommitted == 0);
            // One second less: `StateMachine.mutations_resume` takes the
            // end of the second it is given.
            wal.mutation_timestamp_s = now_s - 1;
        }

        /// The transaction of the entry last written has committed.
        /// A mutation that logged nothing (no writes, no workers)
        /// commits too; one that deleted packed files has its entry.
        pub fn transaction_committed(wal: *Wal) void {
            assert(wal.prepared == null);
            assert(wal.pack_deletes_next.len == 0);
            stdx.maybe(wal.op_uncommitted == 0);
            if (wal.op_uncommitted != 0) assert(wal.op_uncommitted == wal.op - 1);
            wal.op_uncommitted = 0;
        }

        /// A transaction is rolled back only before its entry is
        /// written: afterwards there is the COMMIT and nothing else,
        /// and one that fails stops the process or has its entry taken
        /// back first (`transaction_commit_failed`). The files it
        /// deleted are deleted no more, and no entry names them.
        pub fn transaction_rolled_back(wal: *Wal) void {
            assert(wal.prepared == null);
            assert(wal.op_uncommitted == 0);
            wal.pack_deletes_next = "";
        }

        /// Append the entry that ends a dispatch outside a transaction:
        /// its run named no operation (`run_named_none`). It belongs to
        /// no transaction and does not move the marker: the database
        /// knows nothing of it. False when the disk has no room for it:
        /// it is nowhere.
        pub fn append_dispatch_end(
            wal: *Wal,
            operation: Operation,
            timestamp: i64,
            completes: pd.DispatchId,
            end: DispatchEnd,
            buf: []u8,
        ) bool {
            const flags = end.flags();
            assert(flags == .run_named_none);
            assert(!flags.in_transaction());
            assert(completes.valid());
            assert(completes.op < wal.op);
            var hdr = EntryHeader{
                .entry_len = undefined,
                .checksum = 0,
                .parent = wal.parent,
                .op = wal.op,
                .timestamp = timestamp,
                .completes_op = completes.op,
                .completes_index = completes.index,
                .operation = @intFromEnum(operation),
                .write_count = 0,
                .dispatch_count = 0,
                .entry_flags = flags,
            };
            wal.entry_prepare(&hdr, "", "", null, buf);
            assert(!wal.prepared.?.worker);
            return wal.entry_write(buf);
        }

        /// Append the entry that says how the run of a dispatch ended
        /// (`run_ended`), outside any transaction: it moves no marker
        /// and resolves nothing. Written where the end is set, so that
        /// a restart submits what the run came to. Not written while the
        /// file takes no writes (it takes its place, as any entry), or
        /// when the disk has no room (false: it takes none): the end is
        /// then in memory only, and `no_answer` after a restart.
        pub fn append_run_ended(
            wal: *Wal,
            operation: Operation,
            timestamp: i64,
            completes: pd.DispatchId,
            run_ended: RunEnded,
            buf: []u8,
        ) bool {
            assert(operation.is_worker());
            assert(completes.valid());
            assert(completes.op < wal.op);
            assert(buf.len >= @sizeOf(EntryHeader) + RunEnded.size_max);
            var hdr = EntryHeader{
                .entry_len = undefined,
                .checksum = 0,
                .parent = wal.parent,
                .op = wal.op,
                .timestamp = timestamp,
                .completes_op = completes.op,
                .completes_index = completes.index,
                .operation = @intFromEnum(operation),
                .write_count = 0,
                .dispatch_count = 0,
                .entry_flags = .run_ended,
            };
            var body: [RunEnded.size_max]u8 = undefined;
            const body_len = run_ended.write(&body);
            wal.entry_prepare(&hdr, body[0..body_len], "", null, buf);
            assert(!wal.prepared.?.worker);
            return wal.entry_write(buf);
        }

        /// Shared entry assembly: header + body sections → checksum.
        fn entry_prepare(
            wal: *Wal,
            hdr: *EntryHeader,
            section_a: []const u8,
            section_b: []const u8,
            revoke: ?revocations.Cutoff,
            buf: []u8,
        ) void {
            assert(wal.op > 0);
            assert(hdr.op == wal.op);
            assert(wal.prepared == null);
            assert(hdr.revoke == 0);
            assert(hdr.pack_deletes_size == 0);
            assert(hdr.migration == 0);
            hdr.migration = wal.migration;
            // Pair: `StateMachine.mutation_committed` asserts the same of
            // the times in microseconds, strictly.
            if (hdr.of_mutation()) assert(hdr.timestamp >= wal.mutation_timestamp_s);
            if (revoke) |cutoff| {
                assert(hdr.entry_flags == .normal or hdr.entry_flags.in_transaction());
                assert(cutoff.user != 0);
                assert(cutoff.before_ms > 0);
                hdr.revoke = 1;
            }
            // Taken whether or not the file takes writes: they are this
            // entry's, and never the next one's.
            const pack_deletes = wal.pack_deletes_next;
            wal.pack_deletes_next = "";
            if (pack_deletes.len > 0) {
                assert(hdr.entry_flags == .normal or hdr.entry_flags.in_transaction());
                hdr.pack_deletes_size = @intCast(pack_deletes.len);
            }
            // The entry before this one is committed: were it not, a
            // crash now would leave two entries the database does not
            // hold, and recovery reads the first as the last.
            assert(wal.op_uncommitted == 0);

            if (wal.disabled) {
                wal.prepared = .{
                    .op = wal.op,
                    .checksum = 0,
                    .entry_len = 0,
                    .worker = hdr.worker_related(),
                    .timestamp = hdr.timestamp,
                };
                return;
            }

            const record_len: usize = if (revoke == null) 0 else revocations.record_size;
            const body_len = section_a.len + section_b.len + pack_deletes.len + record_len;
            const entry_len: u32 = @intCast(@sizeOf(EntryHeader) + body_len);
            assert(entry_len <= buf.len);
            hdr.entry_len = entry_len;

            // Assemble entry in buf: header + sections.
            stdx.copy_disjoint(.exact, u8, buf[0..@sizeOf(EntryHeader)], std.mem.asBytes(hdr));
            body_write(
                buf[@sizeOf(EntryHeader)..entry_len],
                &.{ section_a, section_b, pack_deletes },
                revoke,
            );

            // Compute checksum over everything after the checksum field.
            const checksum_offset = @offsetOf(EntryHeader, "checksum") + @sizeOf(u128);
            hdr.checksum = cs.checksum(buf[checksum_offset..entry_len]);

            // Pair-assertion (write side): every non-zero entry produces
            // a non-zero checksum, anchoring the parent chain. The
            // matching read-side assertion lives in `scan_entries`.
            // A zero checksum here means our checksum function is broken
            // OR the body is empty AND zero-prefix-collides with
            // Aegis-128L's all-zero output — neither should happen.
            assert(hdr.checksum != 0);
            assert(hdr.parent != 0); // chained from root_entry's non-zero checksum.

            // Write checksum back into buf.
            stdx.copy_disjoint(
                .exact,
                u8,
                buf[@offsetOf(EntryHeader, "checksum")..][0..@sizeOf(u128)],
                std.mem.asBytes(&hdr.checksum),
            );
            wal.prepared = .{
                .op = wal.op,
                .checksum = hdr.checksum,
                .entry_len = entry_len,
                .worker = hdr.worker_related(),
                .timestamp = hdr.timestamp,
            };
        }

        /// An entry's body: its sections one after another, and the
        /// revocation that ends it.
        fn body_write(
            body: []u8,
            sections: *const [3][]const u8,
            revoke: ?revocations.Cutoff,
        ) void {
            var pos: usize = 0;
            for (sections) |section| {
                if (section.len == 0) continue;
                stdx.copy_disjoint(.exact, u8, body[pos..][0..section.len], section);
                pos += section.len;
            }
            if (revoke) |cutoff| {
                revocations.record_write(body[pos..][0..revocations.record_size], cutoff);
                pos += revocations.record_size;
            }
            assert(pos == body.len);
        }

        /// Write the prepared entry to the file, or count it when the
        /// file takes no writes. False when the disk has no room for it:
        /// the file is as it was, and the entry took no place.
        fn entry_write(wal: *Wal, buf: []const u8) bool {
            defer if (constants.verify) wal.invariants();

            const prepared = wal.prepared.?;
            wal.prepared = null;
            assert(prepared.op == wal.op);

            if (wal.disabled) {
                wal.entry_unwritten();
                return true;
            }
            assert(prepared.checksum != 0);
            assert(prepared.entry_len <= buf.len);

            wal.entry_bytes_write(buf[0..prepared.entry_len]) catch |err| {
                if (wal.entry_room_refused(err)) return false;
                log.mark.warn("write failed ({}) at op {d}: the server keeps running without " ++
                    "its log, and nothing more is written to it until the server is " ++
                    "started again. Until then: a request whose handler dispatches a " ++
                    "worker is refused, nothing of it applied; no worker runs, and nothing " ++
                    "is submitted for one that ended, so that nothing of a worker's is " ++
                    "committed without its entry: each waits for the restart (a run out " ++
                    "now ends no_answer there); and the log holds no write from op {d} on. " ++
                    "The next start reports worker work that is missing from it", .{
                    err,
                    wal.op,
                    wal.op,
                });
                wal.disabled = true;
                wal.op_unwritten_first = wal.op;
                wal.entry_unwritten();
                return true;
            };

            wal.parent = prepared.checksum;
            wal.file_size += prepared.entry_len;
            wal.op += 1;
            return true;
        }

        fn entry_bytes_write(wal: *Wal, bytes: []const u8) !void {
            if (builtin.is_test and wal.test_room_none) {
                wal.test_room_none = false;
                // A part of it, as a disk that fills in the middle does.
                try write_all(wal.fd, bytes[0..@divFloor(bytes.len, 2)]);
                return error.NoSpaceLeft;
            }
            try write_all(wal.fd, bytes);
        }

        /// Whether a write that failed did so for want of room, with what
        /// was written of the entry cut away again: the log goes on when
        /// there is room, where any other error is its end (`disabled`).
        fn entry_room_refused(wal: *const Wal, err: anyerror) bool {
            switch (err) {
                error.NoSpaceLeft, error.DiskQuota => {},
                else => return false,
            }
            return file_cut(wal.fd, wal.file_size);
        }

        /// The file is `size` bytes long, cut to that when it was longer.
        /// False when it cannot be: it is no file that has a length
        /// (/dev/full in the tests), or the disk failed.
        fn file_cut(fd: std.posix.fd_t, size: u64) bool {
            assert(size >= @sizeOf(RootEntry));
            const stat = std.posix.fstat(fd) catch return false;
            // Cutting never makes a file longer.
            if (stat.size < size) return false;
            std.posix.ftruncate(fd, size) catch return false;
            return true;
        }

        /// An entry that is not written takes its place all the same.
        fn entry_unwritten(wal: *Wal) void {
            assert(wal.disabled);
            assert(wal.op_unwritten_first > 0);
            assert(wal.op == wal.op_unwritten_first + wal.entries_unwritten);
            wal.entries_unwritten += 1;
            wal.op += 1;
        }

        pub fn invariants(wal: *const Wal) void {
            assert(wal.fd > 0);
            assert(wal.op > 0);
            assert(wal.parent != 0);
            assert(wal.file_size >= @sizeOf(RootEntry));
            if (wal.prepared) |prepared| {
                assert(prepared.op == wal.op);
                assert(wal.pack_deletes_next.len == 0);
            }
            if (wal.op_uncommitted != 0) assert(wal.pack_deletes_next.len == 0);
            if (wal.op_uncommitted != 0) assert(wal.op_uncommitted == wal.op - 1);
            if (wal.disabled) {
                assert(wal.op_unwritten_first > 0);
                assert(wal.entries_unwritten > 0);
                assert(wal.op == wal.op_unwritten_first + wal.entries_unwritten);
            } else {
                assert(wal.op_unwritten_first == 0);
                assert(wal.entries_unwritten == 0);
            }
        }

        fn write_all(
            fd: std.posix.fd_t,
            bytes: []const u8,
        ) (std.posix.WriteError || error{WroteNothing})!void {
            assert(fd > 0);
            assert(bytes.len > 0);
            var written: usize = 0;
            while (written < bytes.len) {
                const n = try std.posix.write(fd, bytes[written..]);
                if (n == 0) return error.WroteNothing;
                written += n;
            }
        }
    };
}
