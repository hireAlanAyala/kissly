//! WAL replay tool — reads SQL-write WAL entries.
//!
//! Commands:
//!   verify   Validate checksums and hash chain
//!   inspect  Print human-readable entry summaries
//!   replay   Re-execute SQL writes against a database
//!   query    Run SQL against a database after partial replay
//!
//! Each entry is: EntryHeader(80B) + SQL writes (variable size).
//! Entries are read sequentially (forward scan, length-prefixed).

const std = @import("std");

/// Where the project compiled into this binary finds the framework
/// (it imports this file as `host`).
pub const dte = @import("dte.zig");
const assert = std.debug.assert;
const stdx = @import("stdx");
const wal_mod = @import("dte/wal.zig");
const cs = @import("dte/checksum.zig");
const pd = @import("dte/pending_dispatch.zig");
/// For the tests.
const ops = @import("project_names.zig").ops;
const protocol = @import("dte/protocol.zig");
const revocations = @import("dte/revocations.zig");
const pack_fields = @import("dte/pack_fields.zig");
const pack_name = @import("dte/pack_name.zig");
const storage_packs = @import("dte/storage_packs.zig");
const App = @import("app.zig");
const Storage = App.Storage;
const migrations = @import("dte/migrations.zig");
const wal_testing = @import("wal_testing.zig");

const EntryHeader = wal_mod.EntryHeader;
const Wal = App.Wal;

const log = std.log.scoped(.replay);

pub var log_level_runtime: std.log.Level = .info;

pub fn log_runtime(
    comptime message_level: std.log.Level,
    comptime scope: @Type(.enum_literal),
    comptime format: []const u8,
    args: anytype,
) void {
    if (@intFromEnum(message_level) <= @intFromEnum(log_level_runtime)) {
        std.log.defaultLog(message_level, scope, format, args);
    }
}

pub const std_options: std.Options = .{
    .log_level = .debug,
    .logFn = log_runtime,
};

const CliArgs = union(enum) {
    verify: VerifyArgs,
    inspect: InspectArgs,
    replay: ReplayArgs,
    query: QueryArgs,

    pub const help =
        \\Usage: wal-replay <command> [options]
        \\
        \\Commands:
        \\  verify   Validate WAL checksums and hash chain
        \\  inspect  Print human-readable entry summaries
        \\  replay   Replay SQL writes against a database
        \\  query    Run SQL after partial replay
        \\
    ;
};

const VerifyArgs = struct {
    @"--": void,
    path: []const u8,
};

const InspectArgs = struct {
    filter: ?[]const u8 = null,
    after: ?u64 = null,
    before: ?u64 = null,
    verbose: bool = false,
    workers: bool = false,
    @"--": void,
    path: []const u8,
};

const ReplayArgs = struct {
    @"stop-at": ?u64 = null,
    verbose: bool = false,
    @"--": void,
    path: []const u8,
    db: []const u8,
};

const QueryArgs = struct {
    @"stop-at": ?u64 = null,
    @"--": void,
    path: []const u8,
    db: []const u8,
    sql: []const u8,
};

pub const panic = stdx.panic_bounded.panic;

pub fn main() !void {
    stdx.panic_bounded.faults_install();
    var args = std.process.args();
    const cli = stdx.flags(&args, CliArgs);
    // The tables of the project it is compiled with, as every start.
    if (@import("tables_refusal.zig").linked_refused()) std.process.exit(1);
    try @import("dte/tables_prepared.zig").make();

    switch (cli) {
        .verify => |v| verify(v.path),
        .inspect => |i| inspect(i),
        .replay => |r| {
            if (r.verbose) log_level_runtime = .debug;
            replay(r);
        },
        .query => |q| query(q),
    }
}

// =====================================================================
// Verify — validate checksums and hash chain
// =====================================================================

fn verify(path: []const u8) void {
    const fd = open_wal(path);
    defer std.posix.close(fd);

    const file_size = get_file_size(fd);
    if (file_size == 0) fatal("empty file");

    const stdout = std.io.getStdOut().writer();
    var buf = alloc_entry_buf();
    defer free_entry_buf(buf);

    // Verify root: it carries the lineage, the value this log shares
    // with its database.
    // As it is on disk: a log begun at an older version read keeps that
    // version's root, and its first entry's parent is that root's checksum.
    const root = Wal.root_read_entry(fd) orelse fatal_ret(
        "no root entry of a format this tool reads: not a log, or written by another version",
    );
    const lineage = root.lineage;
    const root_hdr = root.header;
    stdout.print("lineage: {x:0>32}\n", .{lineage}) catch {};

    var prev_checksum = root_hdr.checksum;
    var prev_op: u64 = 0;
    var offset: u64 = root_hdr.entry_len; // skip root (no writes)
    var entries: u64 = 1;
    var errors: u64 = 0;
    var gaps: u64 = 0;
    var gap_ops: u64 = 0;
    var first_timestamp: i64 = 0;
    var last_timestamp: i64 = 0;

    while (offset < file_size) {
        const hdr = read_header(fd, offset) orelse break;
        if (hdr.entry_len < @sizeOf(EntryHeader) or hdr.entry_len > wal_mod.entry_max) {
            stdout.print(
                "error: invalid entry_len {d} at offset {d}\n",
                .{ hdr.entry_len, offset },
            ) catch {};
            errors += 1;
            break;
        }
        if (offset + hdr.entry_len > file_size) break;

        // Read full entry for checksum.
        const n = std.posix.pread(fd, buf[0..hdr.entry_len], offset) catch break;
        if (n != hdr.entry_len) break;

        // Checksum.
        const checksum_offset = @offsetOf(EntryHeader, "checksum") + @sizeOf(u128);
        const computed = cs.checksum(buf[checksum_offset..hdr.entry_len]);
        if (computed != hdr.checksum) {
            stdout.print(
                "error: checksum failed at op {d} offset {d}\n",
                .{ hdr.op, offset },
            ) catch {};
            errors += 1;
            offset += hdr.entry_len;
            entries += 1;
            continue;
        }

        // Parent chain.
        if (hdr.parent != prev_checksum) {
            stdout.print(
                "error: hash chain broken at op {d}: parent={x}, expected={x}\n",
                .{ hdr.op, hdr.parent, prev_checksum },
            ) catch {};
            errors += 1;
        }

        // Numbered upwards. A jump is a gap: entries the log could
        // not take, or lost to a machine failure. The server reports
        // the same at every start. It is said, and is not an error of
        // the file: what the file holds is intact.
        if (hdr.op <= prev_op) {
            stdout.print(
                "error: op not above the one before at offset {d}: got {d} after {d}\n",
                .{ offset, hdr.op, prev_op },
            ) catch {};
            errors += 1;
        } else if (hdr.op != prev_op + 1) {
            stdout.print("gap: ops {d} to {d} are not in the log\n", .{
                prev_op + 1,
                hdr.op - 1,
            }) catch {};
            gaps += 1;
            gap_ops += hdr.op - prev_op - 1;
        }

        if (first_timestamp == 0) first_timestamp = hdr.timestamp;
        last_timestamp = hdr.timestamp;

        prev_checksum = hdr.checksum;
        prev_op = hdr.op;
        offset += hdr.entry_len;
        entries += 1;
    }

    if (errors == 0) {
        stdout.print("OK: {d} entries, ops 0..{d}\n", .{ entries, prev_op }) catch {};
        if (gaps > 0) {
            stdout.print("    {d} gaps: {d} ops are not in the log\n", .{ gaps, gap_ops }) catch {};
        }
        if (first_timestamp != 0) {
            stdout.print(
                "    timestamps: {d} .. {d}\n",
                .{ first_timestamp, last_timestamp },
            ) catch {};
        }
    } else {
        stdout.print("{d} errors in {d} entries\n", .{ errors, entries }) catch {};
        std.process.exit(1);
    }
}

// =====================================================================
// Inspect — print human-readable entry summaries
// =====================================================================

fn inspect(args: InspectArgs) void {
    const fd = open_wal(args.path);
    defer std.posix.close(fd);

    const file_size = get_file_size(fd);
    const stdout = std.io.getStdOut().writer();
    var buf = alloc_entry_buf();
    defer free_entry_buf(buf);

    var offset: u64 = 0;
    while (offset < file_size) {
        const hdr = read_header(fd, offset) orelse break;
        if (hdr.entry_len < @sizeOf(EntryHeader) or hdr.entry_len > wal_mod.entry_max) break;
        if (offset + hdr.entry_len > file_size) break;

        // Apply filters.
        if (args.after) |after_op| {
            if (hdr.op <= after_op) {
                offset += hdr.entry_len;
                continue;
            }
        }
        if (args.before) |before_op| {
            if (hdr.op >= before_op) {
                offset += hdr.entry_len;
                continue;
            }
        }

        const op_name = op_name_or_unknown(hdr.operation);
        if (args.filter) |f| {
            if (std.mem.indexOf(u8, op_name, f) == null) {
                offset += hdr.entry_len;
                continue;
            }
        }

        // Summary line — always show flags/dispatch info when present.
        if (entry_resolves(&hdr)) |resolves| {
            stdout.print("op={d} {s} [{s} completes_op={d} index={d}] " ++
                "writes={d} dispatches={d} ts={d} len={d} migration={d}\n", .{
                hdr.op,
                op_name,
                resolves,
                hdr.completes_op,
                hdr.completes_index,
                hdr.write_count,
                hdr.dispatch_count,
                hdr.timestamp,
                hdr.entry_len,
                hdr.migration,
            }) catch {};
        } else if (hdr.dispatch_count > 0) {
            stdout.print("op={d} {s} writes={d} dispatches={d} ts={d} len={d} migration={d}\n", .{
                hdr.op,        op_name,       hdr.write_count, hdr.dispatch_count, hdr.timestamp,
                hdr.entry_len, hdr.migration,
            }) catch {};
        } else {
            stdout.print("op={d} {s} writes={d} ts={d} len={d} migration={d}\n", .{
                hdr.op, op_name, hdr.write_count, hdr.timestamp, hdr.entry_len, hdr.migration,
            }) catch {};
        }

        if (args.verbose and hdr.entry_len > @sizeOf(EntryHeader)) {
            // Read full entry and print SQL writes + dispatches.
            const n = std.posix.pread(fd, buf[0..hdr.entry_len], offset) catch break;
            if (n == hdr.entry_len) {
                const entry = buf[0..hdr.entry_len];
                const body = hdr.body_sections(entry) orelse entry[@sizeOf(EntryHeader)..];
                print_writes(stdout, body, hdr.write_count);
                print_pack_deletes(stdout, hdr.pack_deletes(entry) orelse "");
                if (hdr.revocation(entry)) |cutoff| {
                    stdout.print("  revoke user={x:0>32} before_ms={d}\n", .{
                        cutoff.user,
                        cutoff.before_ms,
                    }) catch {};
                }
                if (hdr.dispatch_count > 0) {
                    // Skip writes to reach dispatch section.
                    if (Wal.skip_writes_section(body, hdr.write_count)) |dstart| {
                        print_dispatches(stdout, body[dstart..], hdr.dispatch_count);
                    }
                }
            }
        }

        offset += hdr.entry_len;
    }

    // Worker summary — rebuild pending index from the WAL and display.
    if (args.workers) {
        const pending = Wal.pending_index_create(std.heap.page_allocator) catch |err| {
            stdout.print("{s}: {s}\n", .{ args.path, @errorName(err) }) catch {};
            return;
        };
        defer pending.destroy(std.heap.page_allocator);
        // Read only: this tool has no database, so it cannot know
        // which entries committed, and it changes nothing. A server
        // starting on this log may hold fewer dispatches pending.
        _ = Wal.inspect(to_sentinel(args.path), pending) catch |err| switch (err) {
            error.NotALog => {
                stdout.print("{s}: not a write-ahead log\n", .{args.path}) catch {};
                return;
            },
            error.LogVersionUnsupported => {
                stdout.print(
                    "{s}: a write-ahead log in another format version than this tool reads\n",
                    .{args.path},
                ) catch {};
                return;
            },
            error.EntryKindUnknown => {
                stdout.print(
                    "{s}: holds an entry of a kind its format version does not have\n",
                    .{args.path},
                ) catch {};
                return;
            },
        };

        stdout.print("\n--- Worker dispatches ---\n", .{}) catch {};
        if (pending.pending_count() == 0) {
            stdout.print("No pending dispatches.\n", .{}) catch {};
        } else {
            stdout.print("{d} pending dispatch(es):\n", .{pending.pending_count()}) catch {};
            for (pending.entries[0..pending.len]) |*entry| {
                stdout.print("  op={d} index={d} worker={s} state={s}\n", .{
                    entry.id.op,
                    entry.id.index,
                    entry.name[0..entry.name_len],
                    @tagName(entry.state),
                }) catch {};
            }
        }
    }
}

// =====================================================================
// Replay — re-execute SQL writes against a database
// =====================================================================

fn replay(args: ReplayArgs) void {
    const fd = open_wal(args.path);
    defer std.posix.close(fd);

    var number: u16 = 0;
    var storage = database_open(to_sentinel(args.db), &number);
    defer storage.deinit();

    const stdout = std.io.getStdOut().writer();
    const replayed = entries_replay(fd, &storage, number, args.@"stop-at", stdout.any());
    const how = if (replayed.migration_other == null) "complete" else "stopped";
    stdout.print("replay {s}: {d} entries applied\n", .{ how, replayed.applied }) catch {};
    if (replayed.migration_other) |*hdr| {
        migration_other_write(std.io.getStdErr().writer(), hdr, number) catch {};
        // A script must not take what was replayed for the whole log.
        std.process.exit(1);
    }
}

/// The database to replay into, and the number of its last migration.
/// One that has tables stays at its number, whatever this tool was built
/// with: the log's SQL is for the tables as they were then. A new one is
/// given this tool's.
fn database_open(path: [:0]const u8, number: *u16) Storage {
    var storage = Storage.open(path, App.schema()) catch fatal("failed to open database");
    number.* = migrations.number_read(storage.db) catch
        fatal("the database's record of its migrations cannot be read");
    if (number.* > 0) {
        if (storage.settings_begin()) |refusal| {
            migrations.refusal_write(
                std.io.getStdErr().writer(),
                &refusal,
                &migrations.Schema.empty,
                path,
            ) catch {};
            std.process.exit(1);
        }
        storage.ready();
        return storage;
    }
    storage.deinit();
    storage = Storage.init(path, App.schema()) catch fatal("failed to open database");
    number.* = @intCast(App.schema().migrations.len);
    return storage;
}

const Replayed = struct {
    applied: u64 = 0,
    /// The entry it stopped before: its SQL was written for the tables
    /// of another migration than the database's.
    migration_other: ?EntryHeader = null,
};

/// Replay the log's entries from the first, up to `op_last` when it is
/// given, onto a database whose last migration is `number`. It stops
/// before the first entry of another one: run on other tables, its SQL
/// would fail, or write a row no server would have.
fn entries_replay(
    fd: std.posix.fd_t,
    storage: *Storage,
    number: u16,
    op_last: ?u64,
    writer: std.io.AnyWriter,
) Replayed {
    const file_size = get_file_size(fd);
    var buf = alloc_entry_buf();
    defer free_entry_buf(buf);

    var result: Replayed = .{};
    const root = read_header(fd, 0) orelse fatal_ret("cannot read root");
    var offset: u64 = root.entry_len;
    while (offset < file_size) {
        const hdr = read_header(fd, offset) orelse break;
        if (hdr.entry_len < @sizeOf(EntryHeader) or hdr.entry_len > wal_mod.entry_max) break;
        if (offset + hdr.entry_len > file_size) break;
        if (op_last) |last| if (hdr.op > last) break;

        if (entry_replays(&hdr)) {
            if (hdr.migration != number) {
                result.migration_other = hdr;
                break;
            }
            const n = std.posix.pread(fd, buf[0..hdr.entry_len], offset) catch break;
            if (n != hdr.entry_len) break;
            // Its reason, if it fails, and no earlier entry's.
            storage.raw_error_len = 0;
            if (replay_entry(storage, buf[0..hdr.entry_len])) {
                result.applied += 1;
                log.debug("op={d} {s} writes={d} pack_deletes_size={d} revoke={d}, applied", .{
                    hdr.op,                op_name_or_unknown(hdr.operation), hdr.write_count,
                    hdr.pack_deletes_size, hdr.revoke,
                });
            } else {
                entry_failed_write(writer, storage, &hdr) catch {};
            }
        }
        offset += hdr.entry_len;
    }
    return result;
}

/// Why nothing of the entry of `hdr` was applied.
fn entry_failed_write(w: anytype, storage: *const Storage, hdr: *const EntryHeader) !void {
    if (packs_missing(storage, hdr)) {
        return w.print("warning: op={d}: it deletes packed files, and this tool has not " ++
            "prepared their tables: nothing of it was applied, its writes neither\n", .{hdr.op});
    }
    try w.print("warning: op={d}: a write failed, all of it rolled back: {s}\n", .{
        hdr.op,
        if (storage.raw_error_len > 0) storage.raw_error() else "not readable",
    });
}

/// The entry deletes packed files, and `storage` has not begun with them
/// (`Storage.packs_begin`): its tables may not even be there.
fn packs_missing(storage: *const Storage, hdr: *const EntryHeader) bool {
    return hdr.pack_deletes_size > 0 and storage.pack_kept.unkeep == null;
}

/// Why the replay stopped before `hdr`, and what to do.
fn migration_other_write(w: anytype, hdr: *const EntryHeader, number: u16) !void {
    assert(hdr.migration != number);
    try w.print("stopped before op {d}: ", .{hdr.op});
    if (hdr.migration == 0) {
        try w.writeAll("the server that wrote it did not record its migration");
    } else {
        try w.print("it was written under migration {d}", .{hdr.migration});
    }
    try w.print(", and the database is at migration {d}: its SQL is for other tables. ", .{
        number,
    });
    if (hdr.migration > 0 and hdr.migration < number) {
        try w.print("Give a copy of the database made before migration {d} was applied\n", .{
            hdr.migration + 1,
        });
    } else {
        // The log is replayed from its first entry, so no database takes
        // both sides of a migration.
        try w.print("`wal-replay inspect --verbose --after={d}` shows it and what follows\n", .{
            hdr.op - 1,
        });
    }
}

/// How an entry resolves a worker's dispatch, by the name of its kind
/// (`wal.EntryFlags`: the named operation committed, neither operation
/// did, the run named none, the failure operation committed), or null
/// for an entry that resolves none. By the byte as read: the entry is
/// read from disk, so a value no server writes is said, not trusted.
fn entry_resolves(hdr: *const EntryHeader) ?[]const u8 {
    const flags: u8 = @intFromEnum(hdr.entry_flags);
    if (flags == @intFromEnum(wal_mod.EntryFlags.normal)) return null;
    inline for (comptime std.enums.values(wal_mod.EntryFlags)) |known| {
        if (flags == @intFromEnum(known)) return @tagName(known);
    }
    return "flags_unknown";
}

/// The entry changes the database when replayed: it has writes, deletes
/// packed files, or revokes a user's sessions.
pub fn entry_replays(hdr: *const EntryHeader) bool {
    if (hdr.entry_len <= @sizeOf(EntryHeader)) return false;
    return hdr.write_count > 0 or hdr.pack_deletes_size > 0 or hdr.revoke != 0;
}

/// Replay one whole entry in a transaction of its own, as the server
/// committed it: its writes, the packed files it deleted, then the
/// revocation it recorded (`framework_revoked`, pruned by what the entry
/// carries, as the server pruned it: `revocations.prune_below_ms`).
/// Rolled back, and false, when a write fails or the entry is not one a
/// server writes. False with nothing begun when it deletes packed files
/// and `storage` has none (`packs_missing`).
pub fn replay_entry(storage: *Storage, entry: []const u8) bool {
    const hdr = std.mem.bytesToValue(EntryHeader, entry[0..@sizeOf(EntryHeader)]);
    assert(hdr.entry_len == entry.len);
    const body = hdr.body_sections(entry) orelse return false;
    const revoke: ?revocations.Cutoff = if (hdr.revoke == 0) null else hdr.revocation(entry) orelse
        return false;
    if (hdr.timestamp < 0) return false;
    if (!hdr.pack_deletes_valid(entry)) return false;
    if (packs_missing(storage, &hdr)) return false;
    storage.begin();
    var ok = execute_entry_writes(storage, body, hdr.write_count) and
        execute_entry_pack_deletes(storage, hdr.pack_deletes(entry).?, hdr.timestamp);
    if (ok) {
        if (revoke) |cutoff| {
            const prune_ms = revocations.prune_below_ms(hdr.timestamp, cutoff.before_ms);
            ok = prune_ms <= cutoff.before_ms and
                storage.revoke_write(cutoff.user, cutoff.before_ms, prune_ms);
        }
    }
    if (ok) storage.commit() else storage.rollback();
    return ok;
}

/// Delete the packed files that an entry names, at the entry's time. A
/// file the database does not keep is passed over: the log does not say
/// which files a save named, so a new database keeps none.
fn execute_entry_pack_deletes(storage: *Storage, section: []const u8, timestamp: i64) bool {
    if (section.len == 0) return true;
    // Read from disk: no server's clock says this.
    if (timestamp <= 0) return false;
    const at_ms = std.math.mul(i64, timestamp, std.time.ms_per_s) catch return false;
    var names: pack_fields.Names = .{ .section = section };
    while (names.next()) |name| {
        const object = pack_name.read_mac_unjudged(name) orelse return false;
        var file_buffer: [pack_name.key_size_max]u8 = undefined;
        const file = object.key_write(&file_buffer);
        switch (storage_packs.delete(storage, file, at_ms)) {
            .deleted, .not_kept => {},
            .refused => return false,
        }
    }
    assert(names.whole); // `pack_deletes_valid`.
    return true;
}

/// Execute SQL writes from a WAL entry against storage.
pub fn execute_entry_writes(storage: *Storage, data: []const u8, write_count: u8) bool {
    var dpos: usize = 0;
    for (0..write_count) |_| {
        // sql: [u16 BE sql_len][sql_bytes]
        if (dpos + 2 > data.len) return false;
        const sql_len = std.mem.readInt(u16, data[dpos..][0..2], .big);
        dpos += 2;
        // The server logs no SQL outside these; a log that holds one
        // is not run (`Storage.prepare_raw` asserts the length).
        if (sql_len == 0 or sql_len > protocol.sql_max) return false;
        if (dpos + sql_len > data.len) return false;
        const sql = data[dpos..][0..sql_len];
        dpos += sql_len;

        // params: [u8 param_count][params...]
        if (dpos >= data.len) return false;
        const param_count = data[dpos];
        dpos += 1;
        const params_start = dpos;

        // Scan past params.
        dpos = protocol.skip_params(data, dpos, param_count) orelse return false;

        if (!storage.execute_raw(sql, data[params_start..dpos], param_count)) {
            return false;
        }
    }
    return true;
}

// =====================================================================
// Query — run SQL after replay
// =====================================================================

fn query(args: QueryArgs) void {
    // First replay all entries, then run the query.
    const fd = open_wal(args.path);
    defer std.posix.close(fd);

    var number: u16 = 0;
    var storage = database_open(to_sentinel(args.db), &number);
    defer storage.deinit();

    const stderr = std.io.getStdErr().writer();
    const replayed = entries_replay(fd, &storage, number, args.@"stop-at", stderr.any());
    // The query is answered from what was replayed, as with --stop-at.
    if (replayed.migration_other) |*hdr| migration_other_write(stderr, hdr, number) catch {};

    // Execute the user's query, which `Storage.prepare_raw` takes
    // only of a length a statement can be.
    if (args.sql.len == 0) fatal("the SQL is empty");
    if (args.sql.len > protocol.sql_max) fatal("the SQL is longer than 4096 bytes");
    comptime assert(protocol.sql_max == 4096);
    const stdout = std.io.getStdOut().writer();
    var out_buf: [protocol.frame_max]u8 = undefined;
    const result = storage.query_raw_worker(args.sql, "", 0, .query_all, &out_buf);
    if (result) |row_data| {
        // Parse and print the row set.
        const hdr = protocol.read_row_set_header(row_data, 0) orelse {
            stdout.print("(no results)\n", .{}) catch {};
            return;
        };
        const rc = protocol.read_row_count(row_data, hdr.pos) orelse return;

        // Print column names.
        for (0..hdr.count) |i| {
            if (i > 0) stdout.print("\t", .{}) catch {};
            stdout.print("{s}", .{hdr.columns[i].name}) catch {};
        }
        stdout.print("\n", .{}) catch {};

        // Print rows.
        var rpos = rc.pos;
        for (0..rc.count) |_| {
            for (0..hdr.count) |i| {
                if (i > 0) stdout.print("\t", .{}) catch {};
                const val = protocol.read_value(row_data, rpos) orelse break;
                rpos = val.pos;
                switch (val.value) {
                    .integer => |v| stdout.print("{d}", .{v}) catch {},
                    .float => |v| stdout.print("{d}", .{v}) catch {},
                    .text => |v| stdout.print("{s}", .{v}) catch {},
                    .blob => |v| stdout.print("(blob {d}B)", .{v.len}) catch {},
                    .null => stdout.print("NULL", .{}) catch {},
                }
            }
            stdout.print("\n", .{}) catch {};
        }
    } else {
        stdout.print("(query failed: {s})\n", .{storage.raw_error()}) catch {};
    }
}

// =====================================================================
// Helpers
// =====================================================================

fn read_header(fd: std.posix.fd_t, offset: u64) ?EntryHeader {
    var hdr_buf: [@sizeOf(EntryHeader)]u8 align(@alignOf(EntryHeader)) = undefined;
    const n = std.posix.pread(fd, &hdr_buf, offset) catch return null;
    if (n < @sizeOf(EntryHeader)) return null;
    const hdr: *const EntryHeader = @ptrCast(@alignCast(&hdr_buf));
    return hdr.*;
}

fn op_name_or_unknown(operation: u16) []const u8 {
    return App.operation_name(App.operation_from_value(operation) orelse return "unknown");
}

fn print_writes(writer: anytype, data: []const u8, write_count: u8) void {
    var dpos: usize = 0;
    for (0..write_count) |i| {
        if (dpos + 2 > data.len) break;
        const sql_len = std.mem.readInt(u16, data[dpos..][0..2], .big);
        dpos += 2;
        if (dpos + sql_len > data.len) break;
        const sql = data[dpos..][0..sql_len];
        dpos += sql_len;

        writer.print("  [{d}] {s}\n", .{ i, sql }) catch {};

        // Skip params.
        if (dpos >= data.len) break;
        const param_count = data[dpos];
        dpos += 1;
        dpos = protocol.skip_params(data, dpos, param_count) orelse break;
    }
}

fn print_pack_deletes(writer: anytype, section: []const u8) void {
    var names: pack_fields.Names = .{ .section = section };
    while (names.next()) |name| writer.print("  pack delete {s}\n", .{name}) catch {};
}

fn print_dispatches(writer: anytype, data: []const u8, dispatch_count: u8) void {
    var pos: usize = 0;
    for (0..dispatch_count) |i| {
        const parsed = pd.parse_one_dispatch(data, &pos) orelse break;
        writer.print("  [dispatch {d}] worker={s} args_len={d}\n", .{
            i, parsed.name, parsed.args.len,
        }) catch {};
    }
}

fn alloc_entry_buf() []align(@alignOf(EntryHeader)) u8 {
    return std.heap.page_allocator.alignedAlloc(u8, @alignOf(EntryHeader), wal_mod.entry_max) catch
        @panic("replay: failed to allocate entry buffer");
}

fn free_entry_buf(buf: []align(@alignOf(EntryHeader)) u8) void {
    std.heap.page_allocator.free(buf);
}

/// Convert a []const u8 from argv to [:0]const u8.
/// CLI args from std.process.args() are null-terminated in memory.
/// The flags parser returns []const u8 but the underlying argv is [:0].
fn to_sentinel(path: []const u8) [:0]const u8 {
    assert(path.ptr[path.len] == 0); // argv is null-terminated
    return path.ptr[0..path.len :0];
}

fn open_wal(path: []const u8) std.posix.fd_t {
    return std.posix.open(to_sentinel(path), .{ .ACCMODE = .RDONLY }, 0) catch {
        fatal("cannot open WAL file");
    };
}

fn get_file_size(fd: std.posix.fd_t) u64 {
    const stat = std.posix.fstat(fd) catch fatal_ret("fstat failed");
    return @intCast(stat.size);
}

fn fatal(msg: []const u8) noreturn {
    std.io.getStdErr().writer().print("fatal: {s}\n", .{msg}) catch {};
    std.process.exit(1);
}

fn fatal_ret(msg: []const u8) noreturn {
    fatal(msg);
}

// =====================================================================
// Tests
// =====================================================================

test "execute_entry_writes round trip" {
    var storage = try Storage.init(":memory:", App.schema());
    defer storage.deinit();

    storage.script_execute("CREATE TABLE t (id INTEGER, name TEXT);");

    // Build a write entry: INSERT INTO t VALUES (?1, ?2) with params (42, "Hello").
    var data: [256]u8 = undefined;
    var pos: usize = 0;

    const sql = "INSERT INTO t VALUES (?1, ?2)";
    std.mem.writeInt(u16, data[pos..][0..2], sql.len, .big);
    pos += 2;
    stdx.copy_disjoint(.exact, u8, data[pos..][0..sql.len], sql);
    pos += sql.len;
    data[pos] = 2; // 2 params
    pos += 1;
    data[pos] = 0x01; // integer
    pos += 1;
    std.mem.writeInt(i64, data[pos..][0..8], 42, .little);
    pos += 8;
    data[pos] = 0x03; // text
    pos += 1;
    std.mem.writeInt(u16, data[pos..][0..2], 5, .big);
    pos += 2;
    stdx.copy_disjoint(.exact, u8, data[pos..][0..5], "Hello");
    pos += 5;

    storage.begin();
    try std.testing.expect(execute_entry_writes(&storage, data[0..pos], 1));
    storage.commit();

    // Verify.
    const Row = struct { id: i64, name: [32]u8 };
    const row = storage.query(Row, "SELECT id, name FROM t;", .{});
    try std.testing.expect(row != null);
    try std.testing.expectEqual(@as(i64, 42), row.?.id);
    try std.testing.expectEqualStrings("Hello", std.mem.sliceTo(&row.?.name, 0));
}

test "replay stops where the log's migration changes, and says why" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    var dir_buffer: [std.fs.max_path_bytes]u8 = undefined;
    const dir = try tmp.dir.realpath(".", &dir_buffer);
    var path_buffer: [std.fs.max_path_bytes]u8 = undefined;
    const path = try std.fmt.bufPrintZ(&path_buffer, "{s}/log.wal", .{dir});

    const sql = "INSERT INTO t VALUES (1)";
    var writes: [2 + sql.len + 1]u8 = undefined;
    std.mem.writeInt(u16, writes[0..2], sql.len, .big);
    stdx.copy_disjoint(.exact, u8, writes[2..][0..sql.len], sql);
    writes[2 + sql.len] = 0; // No parameters.
    var marker = wal_testing.Marker{};
    {
        var wal = try Wal.init(path, null, marker.identity());
        defer wal.deinit();

        var scratch: [1024]u8 = undefined;
        for ([_]u32{ 1, 1, 2, 2, 2 }) |migration| {
            wal.migration = migration;
            const operation = ops.create_product;
            wal_testing.append_writes(&wal, &marker, operation, 9000, &writes, 1, "", 0, &scratch);
        }
    }
    const fd = open_wal(path);
    defer std.posix.close(fd);

    // A copy at migration 1 has the first two entries, and one at 2 has
    // none: the log is replayed from its first.
    for ([_]struct { u16, i64, u64, []const u8 }{
        .{ 1, 2, 3, "stopped before op 3: it was written under migration 2, and the database is " ++
            "at migration 1: its SQL is for other tables. `wal-replay inspect --verbose " ++
            "--after=2` shows it and what follows\n" },
        .{ 2, 0, 1, "stopped before op 1: it was written under migration 1, and the database is " ++
            "at migration 2: its SQL is for other tables. Give a copy of the database made " ++
            "before migration 2 was applied\n" },
    }) |case| {
        const number, const rows, const stopped, const words = case;
        var storage = try Storage.init(":memory:", App.schema());
        defer storage.deinit();

        storage.script_execute("CREATE TABLE t (id INTEGER);");
        const replayed =
            entries_replay(fd, &storage, number, null, std.io.null_writer.any());
        try std.testing.expectEqual(@as(u64, @intCast(rows)), replayed.applied);
        const Row = struct { count: i64 };
        const row = storage.query(Row, "SELECT count(*) AS count FROM t;", .{}).?;
        try std.testing.expectEqual(rows, row.count);
        const hdr = replayed.migration_other.?;
        try std.testing.expectEqual(stopped, hdr.op);
        var said = std.ArrayList(u8).init(std.testing.allocator);
        defer said.deinit();

        try migration_other_write(said.writer(), &hdr, number);
        try std.testing.expectEqualStrings(words, said.items);
    }
}

test "replay passes over the empty entry of an old log" {
    // Until 2026-12-27 a Zig handle that changed nothing left an entry
    // with no body. No server writes one now; logs hold them.
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    var dir_buffer: [std.fs.max_path_bytes]u8 = undefined;
    const dir = try tmp.dir.realpath(".", &dir_buffer);
    var path_buffer: [std.fs.max_path_bytes]u8 = undefined;
    const path = try std.fmt.bufPrintZ(&path_buffer, "{s}/log.wal", .{dir});

    const sql = "INSERT INTO t VALUES (1)";
    var writes: [2 + sql.len + 1]u8 = undefined;
    std.mem.writeInt(u16, writes[0..2], sql.len, .big);
    stdx.copy_disjoint(.exact, u8, writes[2..][0..sql.len], sql);
    writes[2 + sql.len] = 0; // No parameters.
    var marker = wal_testing.Marker{};
    {
        var wal = try Wal.init(path, null, marker.identity());
        defer wal.deinit();

        var scratch: [1024]u8 = undefined;
        for ([_]u8{ 1, 0, 1 }) |count| {
            const data = if (count == 0) "" else &writes;
            const operation = ops.create_product;
            const size_before = (try std.fs.cwd().statFile(path)).size;
            wal_testing.append_writes(&wal, &marker, operation, 9000, data, count, "", 0, &scratch);
            const size = (try std.fs.cwd().statFile(path)).size - size_before;
            try std.testing.expectEqual(@sizeOf(EntryHeader) + data.len, size);
        }
    }
    // A start takes the three as they are.
    {
        var wal = try Wal.init(path, null, marker.identity());
        defer wal.deinit();

        try std.testing.expectEqual(@as(u64, 4), wal.op);
        try std.testing.expectEqual(@as(u64, 0), wal.recovery.aside_bytes);
    }
    const fd = open_wal(path);
    defer std.posix.close(fd);

    var storage = try Storage.init(":memory:", App.schema());
    defer storage.deinit();

    storage.script_execute("CREATE TABLE t (id INTEGER);");
    const replayed = entries_replay(fd, &storage, 0, null, std.io.null_writer.any());
    try std.testing.expectEqual(@as(u64, 2), replayed.applied);
    try std.testing.expect(replayed.migration_other == null);
    const Row = struct { count: i64 };
    const row = storage.query(Row, "SELECT count(*) AS count FROM t;", .{}).?;
    try std.testing.expectEqual(@as(i64, 2), row.count);
}

test "replay deletes the packed files an entry names, or refuses the entry whole" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    var dir_buffer: [std.fs.max_path_bytes]u8 = undefined;
    const dir = try tmp.dir.realpath(".", &dir_buffer);
    var path_buffer: [std.fs.max_path_bytes]u8 = undefined;
    const path = try std.fmt.bufPrintZ(&path_buffer, "{s}/log.wal", .{dir});

    const sql = "INSERT INTO t VALUES (1)";
    var writes: [2 + sql.len + 1]u8 = undefined;
    std.mem.writeInt(u16, writes[0..2], sql.len, .big);
    stdx.copy_disjoint(.exact, u8, writes[2..][0..sql.len], sql);
    writes[2 + sql.len] = 0; // No parameters.
    var section_buffer: [pack_fields.deletes_size_max]u8 = undefined;
    const section = wal_testing.pack_deletes_write(&section_buffer, &.{ 0, 1 });
    var marker = wal_testing.Marker{};
    {
        var wal = try Wal.init(path, null, marker.identity());
        defer wal.deinit();

        // Writes and deletions, then deletions alone, of the same files.
        const operation = ops.create_product;
        var scratch: [1024]u8 = undefined;
        wal.pack_deletes_set(section);
        wal_testing.append_writes(&wal, &marker, operation, 9000, &writes, 1, "", 0, &scratch);
        wal.pack_deletes_set(section);
        wal_testing.append_writes(&wal, &marker, operation, 9001, "", 0, "", 0, &scratch);
    }
    const fd = open_wal(path);
    defer std.posix.close(fd);

    for ([_]bool{ true, false }) |packs| {
        var storage = try Storage.init(":memory:", App.schema());
        defer storage.deinit();

        storage.script_execute("CREATE TABLE t (id INTEGER);");
        var file_buffer: [pack_name.key_size_max]u8 = undefined;
        const file = wal_testing.pack_object(0).key_write(&file_buffer);
        if (packs) {
            const key: [Storage.pack_key_size]u8 = @splat(7);
            try std.testing.expectEqual(null, storage.packs_create(&key));
            _ = try storage.packs_begin();
            storage.begin();
            try std.testing.expect(storage.pack_claim(file));
            storage.commit();
        }
        var said = std.ArrayList(u8).init(std.testing.allocator);
        defer said.deinit();

        const replayed = entries_replay(fd, &storage, 0, null, said.writer().any());
        try std.testing.expectEqual(@as(u64, if (packs) 2 else 0), replayed.applied);
        const Row = struct { count: i64 };
        const row = storage.query(Row, "SELECT count(*) AS count FROM t;", .{}).?;
        try std.testing.expectEqual(@as(i64, @intFromBool(packs)), row.count);
        if (packs) {
            try std.testing.expectEqualStrings("", said.items);
            try std.testing.expectEqual(.deleted, storage_packs.deleted(&storage, file).?);
            // One the database never kept is passed over.
            const other = wal_testing.pack_object(1).key_write(&file_buffer);
            try std.testing.expectEqual(null, storage_packs.deleted(&storage, other));
        } else {
            const words = "it deletes packed files, and this tool has not prepared their " ++
                "tables: nothing of it was applied, its writes neither\n";
            try std.testing.expectEqualStrings(
                "warning: op=1: " ++ words ++ "warning: op=2: " ++ words,
                said.items,
            );
        }
    }
}

test "inspect prints a line for each packed file an entry deleted" {
    var section_buffer: [pack_fields.deletes_size_max]u8 = undefined;
    const section = wal_testing.pack_deletes_write(&section_buffer, &.{ 0, 1 });
    var said = std.ArrayList(u8).init(std.testing.allocator);
    defer said.deinit();

    print_pack_deletes(said.writer(), section);
    var lines = std.mem.splitScalar(u8, said.items, '\n');
    for (0..2) |_| {
        const line = lines.next().?;
        try std.testing.expect(std.mem.startsWith(
            u8,
            line,
            "  pack delete " ++ pack_name.prefix,
        ));
    }
    try std.testing.expectEqualStrings("", lines.next().?);
}
