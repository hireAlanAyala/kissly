//! The database's tables and the server's: the project's numbered
//! migrations, compiled into the server, against the record of them the
//! database keeps (`docs/internal/decision-database.md`).
//!
//! A server runs on exactly one schema, the one its migrations make.
//! Before it serves anything it reads the record and does one of three
//! things: goes on (every migration is applied), applies what is
//! missing (each migration and its row in the record in one
//! transaction), or refuses with nothing changed (`Refusal`). It never
//! guesses what a database it has no record of is.
//!
//! The model is TigerBeetle's data file: the version is in the file, a
//! file of another version is refused as it is
//! (`src/vsr/superblock.zig`), and only an explicit step changes it.
//!
//! Two tables, both the framework's own (`protocol.
//! table_name_reserved_prefix`, denied to every statement of a project):
//!
//! - `framework_migrations`: a row per migration applied, 1 to n with
//!   none missing, with the SHA-256 of the file that was applied.
//! - `framework_schema`: the project's rows of `sqlite_master` as the
//!   last migration left them. A copy and not a digest of it: it finds
//!   the same, and it can say which table was changed since.
//!
//! The build runs the same functions on databases in memory
//! (`annotation_migrations.zig`), so what a migration may not hold is a
//! build error first (`Purpose.build`).
//!
//! Knows no project, prints nothing by itself but to the writer it is
//! given, and does not know the storage: it is given a connection.

const std = @import("std");
const assert = std.debug.assert;
const stdx = @import("stdx");

const authorizer = @import("authorizer.zig");
const disk = @import("disk.zig");
const protocol = @import("protocol.zig");
const sqlite = @import("sqlite.zig");
const start_error = @import("start_error.zig");
const c = sqlite.c;

const log = std.log.scoped(.migrations);

// =====================================================================
// Limits
// =====================================================================

/// The migrations a project may have. What it bounds: the rows of the
/// record and the files the build runs one after the other at every
/// save under `dev`. Why this number: one a week for 19 years, and the
/// file name has four digits. What the next one gets: the build refuses
/// the project. Who checks: `annotation_migrations.zig`; `Schema.check`
/// asserts it.
pub const migrations_max = 1_000;

/// The bytes of one migration, and of `schema.sql`. What it bounds: the
/// text SQLite is given for one transaction. Why this number: what
/// `schema apply` read before there were migrations; the largest schema
/// of this repository is 6 KiB. A larger one is loading data, which is a
/// worker's work and not a step of every start. What an excess gets: the
/// build refuses the project. Who checks: `annotation_migrations.zig`;
/// `Schema.check` asserts it.
pub const file_size_max = 1024 * 1024;

/// The bytes of all of them, `schema.sql` included. What it bounds: what
/// they add to the server's binary, and what a start hashes
/// (`digests_verify`, about 2 ms). Why this number: a quarter of what a
/// project's assets may take (`files.zig`). What an excess gets: the
/// build refuses the project. Who checks: as `file_size_max`.
pub const total_size_max = 4 * 1024 * 1024;

/// The part of a file's name between its number and `.sql`: enough for a
/// phrase, short enough for a line of a refusal.
pub const label_size_max = 64;
pub const name_size_max = "0001_".len + label_size_max + ".sql".len;

/// The objects, or the kinds of missing rows, a refusal names before it
/// counts the rest. What it bounds: the refusal's size, which is on the
/// stack. A person reads it: more than ten lines are not read.
const listed_max = 10;

/// The rowids a refusal names per kind of missing row: enough to look at
/// one, not enough to need scrolling.
const rowids_max = 3;

pub const digest_size = std.crypto.hash.sha2.Sha256.digest_length;
/// The digest as one number, its first byte the highest: printed in
/// hexadecimal it is what `sha256sum` prints of the file.
pub const Digest = u256;

comptime {
    assert(migrations_max < 10_000);
    assert(file_size_max < total_size_max);
    assert(digest_size == 32);
}

pub fn digest_of(sql: []const u8) Digest {
    var bytes: [digest_size]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(sql, &bytes, .{});
    return std.mem.readInt(Digest, &bytes, .big);
}

// =====================================================================
// What the server was built with
// =====================================================================

pub const Migration = struct {
    /// 1 to n: its place in `Schema.migrations`, plus one.
    number: u16,
    /// The file's name, `0002_add_weight.sql`. Only shown: the number
    /// and the bytes are what a migration is.
    name: []const u8,
    sql: []const u8,
    digest: Digest,
};

/// A project's tables, as the scanner writes them into the project file
/// (`annotation_migrations.zig`). A project with none has an empty `sql`
/// and no migrations, and its server refuses a database that has tables.
pub const Schema = struct {
    /// `schema.sql`: makes a new database. The build proved that it makes
    /// what the migrations make, one after the other.
    sql: []const u8,
    digest: Digest,
    migrations: []const Migration,

    pub const empty: Schema = .{
        .sql = "",
        .digest = empty_digest,
        .migrations = &.{},
    };

    const empty_digest: Digest = blk: {
        @setEvalBranchQuota(100_000);
        break :blk digest_of("");
    };

    pub fn check(schema: *const Schema) void {
        assert(schema.migrations.len <= migrations_max);
        assert(schema.sql.len <= file_size_max);
        assert((schema.sql.len == 0) == (schema.migrations.len == 0));
        for (schema.migrations, 1..) |migration, number| {
            assert(migration.number == number);
            assert(name_valid(migration.name));
            assert(migration.sql.len > 0);
            assert(migration.sql.len <= file_size_max);
        }
    }
};

/// For tests that bring their own tables: a schema of one migration,
/// which is `schema.sql` itself.
pub fn test_schema(comptime sql: []const u8) Schema {
    comptime {
        @setEvalBranchQuota(10_000 + 1_000 * sql.len);
        const digest = digest_of(sql);
        const list = [_]Migration{
            .{ .number = 1, .name = "0001_initial.sql", .sql = sql, .digest = digest },
        };
        return .{ .sql = sql, .digest = digest, .migrations = &list };
    }
}

/// The first file whose bytes are not the ones the build read and
/// checked, or null. As `files.verify`: a copy beside the project file
/// was edited, or replaced between the scan and the compile, and would
/// be applied unchecked.
pub fn digests_verify(schema: *const Schema) ?[]const u8 {
    if (digest_of(schema.sql) != schema.digest) return "schema.sql";
    for (schema.migrations) |*migration| {
        if (digest_of(migration.sql) != migration.digest) return migration.name;
    }
    return null;
}

/// A migration's file name: four digits, `_`, 1 to `label_size_max` of
/// lower case letters, digits and `_`, `.sql`.
pub fn name_valid(name: []const u8) bool {
    if (name.len > name_size_max) return false;
    if (!std.mem.endsWith(u8, name, ".sql")) return false;
    const stem = name[0 .. name.len - ".sql".len];
    if (stem.len < "0001_a".len) return false;
    for (stem[0..4]) |byte| if (!std.ascii.isDigit(byte)) return false;
    if (stem[4] != '_') return false;
    for (stem[5..]) |byte| {
        if (byte == '_' or std.ascii.isDigit(byte) or std.ascii.isLower(byte)) continue;
        return false;
    }
    return true;
}

/// The number a valid name begins with. Zero for `0000_x.sql`, which is
/// no migration.
pub fn name_number(name: []const u8) u16 {
    assert(name_valid(name));
    return std.fmt.parseInt(u16, name[0..4], 10) catch unreachable;
}

// =====================================================================
// Refusals
// =====================================================================

/// A text kept by value, cut to its room: what SQLite said, a table's
/// name. A refusal outlives the statement it was read from.
pub fn TextType(comptime size_max: u16) type {
    return struct {
        const Text = @This();

        buffer: [size_max]u8 = undefined,
        len: u16 = 0,

        pub fn init(text: []const u8) Text {
            var result: Text = .{};
            const len = @min(text.len, size_max);
            stdx.copy_disjoint(.exact, u8, result.buffer[0..len], text[0..len]);
            result.len = @intCast(len);
            return result;
        }

        pub fn slice(text: *const Text) []const u8 {
            return text.buffer[0..text.len];
        }
    };
}

const message_size_max = 256;
pub const Message = TextType(message_size_max);
const ObjectName = TextType(128);

/// A row of the record.
pub const Applied = struct {
    number: u16,
    name: TextType(name_size_max),
    digest: Digest,
    recorded_at_ms: i64,
};

/// Why a script was not run to its end.
pub const ScriptFailure = struct {
    reason: Reason,
    /// The line of the script it is about, from 1.
    line: u32,
    /// The byte of the script, for the build's span.
    offset: u32,
    message: Message,

    pub const Reason = enum {
        /// The rows break a constraint of the script.
        constraint,
        /// No room on the disk.
        disk_full,
        /// SQLite could not run the statement.
        statement,
        /// The authorizer denied it (`authorize`).
        denied,
        /// It made an object whose name is the framework's, by a rename:
        /// SQLite does not show the authorizer the new name.
        reserved_name,
        /// The build only: it works on an empty table and not on one
        /// with rows.
        needs_empty_table,
    };
};

/// Rows whose foreign key names no row, by child and parent table.
pub const Violations = struct {
    groups: [listed_max]Group = undefined,
    groups_count: u32 = 0,
    /// Rows of the tables that did not fit in `groups`.
    rows_unlisted: u64 = 0,

    const Group = struct {
        table: ObjectName,
        parent: ObjectName,
        rows: u64,
        /// Null for a table WITHOUT ROWID, which has none.
        rowids: [rowids_max]?i64,
    };
};

pub const ObjectChange = struct {
    type: ObjectName,
    name: ObjectName,
    change: enum { added, changed, gone },
};

/// What SQLite and the system say of a fault of the file or its disk.
pub const DiskFault = struct {
    fault: sqlite.Fault,
    message: Message,
    /// The system's error under it, `SUCCESS` when SQLite had none.
    errno: std.posix.E = .SUCCESS,
    /// The program that holds a locked database, when it was found.
    holder: ?disk.Holder = null,
};

/// Why the server does not start on a database.
pub const Refusal = struct {
    reason: Reason,
    /// The migration being applied, rolled back whole; 1 while a new
    /// database was being made; null when nothing had been changed.
    applying: ?u16 = null,

    pub const Reason = union(enum) {
        newer: Applied,
        changed: Applied,
        replaced: Applied,
        failed: ScriptFailure,
        foreign_keys: Violations,
        unrecorded: struct { first: ObjectName, count: u64 },
        record_unreadable: Message,
        schema_differs: struct {
            applied: u16,
            objects: [listed_max]ObjectChange,
            objects_count: u32,
            unlisted: u64,
        },
        /// The file or its disk, and not what the file holds.
        disk: DiskFault,
        /// SQLite did not take a setting the server's safety rests on.
        setting: struct {
            setting: *const Setting,
            /// What it answers for the setting instead.
            kept: Message,
            /// Its error, empty when it gave none.
            message: Message,
        },
    };
};

/// Write a refusal as a person reads it: what is wrong, where, why, and
/// what to do. Always the last thing a start says.
pub fn refusal_write(
    w: anytype,
    refusal: *const Refusal,
    schema: *const Schema,
    db: []const u8,
) !void {
    const outcome: Outcome = .{ .applying = refusal.applying, .db = db };
    const restore: Restore = .{ .folder = folder_of(db) };
    switch (refusal.reason) {
        .newer => |*row| try start_error.write(w, .database_newer, "{s} is newer than this " ++
            "server\n" ++
            "  --> migration {d} ({s}), applied {}\n" ++
            "  = saved: {}\n" ++
            "  = why: this server was built with {}, and runs only on the schema it was built " ++
            "with\n" ++
            "  = help: start the build that has migration {d}, or a newer one. To run this one, " ++
            "{}. The backup must be from before migration {d}." ++ reset_help ++
            "\n", .{
            db,
            row.number,
            row.name.slice(),
            Time{ .ms = row.recorded_at_ms },
            outcome,
            Built{ .count = schema.migrations.len },
            row.number,
            restore,
            row.number,
        }),
        .changed => |*row| try start_error.write(w, .migration_changed, "migration {d} has " ++
            "changed since it was applied to {s}\n" ++
            "  --> {s}, applied {}: SHA-256 {x:0>8}..., this server's is {x:0>8}...\n" ++
            "  = saved: {}\n" ++
            "  = why: a migration runs once, so what was changed in the file never reached " ++
            "this database\n" ++
            "  = help: put the file back as it was and write the change as a new migration, " ++
            "then build." ++ reset_help ++ "\n", .{
            row.number,
            db,
            row.name.slice(),
            Time{ .ms = row.recorded_at_ms },
            row.digest >> (256 - 32),
            schema.migrations[row.number - 1].digest >> (256 - 32),
            outcome,
        }),
        .replaced => |*row| {
            const other = schema.migrations[row.number - 1].name;
            try start_error.write(w, .migration_replaced, "migration {d} of {s} is not this " ++
                "server's migration {d}\n" ++
                "  --> applied: {s}; this server's: {s}\n" ++
                "  = saved: {}\n" ++
                "  = why: two branches gave two migrations one number, or a file was replaced\n" ++
                "  = help: keep {s} as {d}, give {s} the next free number, then build." ++
                reset_help ++ "\n", .{
                row.number, db,               row.number, row.name.slice(), other,
                outcome,    row.name.slice(), row.number, other,
            });
        },
        .unrecorded => |*tables| try start_error.write(w, .database_unrecorded, "{s} has " ++
            "tables and no record of migrations\n" ++
            "  --> `{s}`{}\n" ++
            "  = saved: {}\n" ++
            "  = why: this server did not make them, so it cannot tell what they are\n" ++
            "  = help: if this is the wrong folder, correct --data. A new site is made in a " ++
            "folder of its own: `kissly create --data=<folder>`\n", .{
            db, tables.first.slice(), More{ .word = " and", .count = tables.count - 1 }, outcome,
        }),
        .record_unreadable => |*message| try start_error.write(w, .database_unrecorded, "{s}'s " ++
            "record of migrations cannot be read\n" ++
            "  --> the table framework_migrations\n" ++
            "  = saved: {}\n" ++
            "  = cause: {s}\n" ++
            "  = why: the table is the server's own, and it did not write it so: it cannot " ++
            "tell what was applied\n" ++
            "  = help: {}\n", .{ db, outcome, message.slice(), restore }),
        .schema_differs => |*differs| try start_error.write(w, .tables_changed, "the tables of " ++
            "{s} are not as migration {d} left them\n" ++
            "  --> {}{}\n" ++
            "  = saved: {}\n" ++
            "  = why: something other than a migration changed them, and the server and its " ++
            "next migration were written for the tables as they were\n" ++
            "  = help: undo it with the sqlite3 tool (the table framework_schema has each as " ++
            "it was), and write the change as a migration\n", .{
            db,
            differs.applied,
            Changes{ .objects = differs.objects[0..differs.objects_count] },
            More{ .word = "; and", .count = differs.unlisted },
            outcome,
        }),
        .disk => |*said| try disk_write(w, said, outcome, db),
        .setting => |*refused| try start_error.write(w, .database_setting, "{s} does not take " ++
            "the setting {s} = {s}\n" ++
            "  --> {s} stayed {s}\n" ++
            "  = saved: {}{}\n" ++
            "  = why: {s}\n" ++
            "  = help: {s}\n", .{
            db,
            refused.setting.name,
            refused.setting.value,
            refused.setting.name,
            refused.kept.slice(),
            outcome,
            SaidLine{ .message = &refused.message },
            refused.setting.why,
            refused.setting.help,
        }),
        .failed => |*failure| try failure_write(w, failure, refusal.applying, outcome, schema, db),
        .foreign_keys => |*violations| try violations_write(w, violations, outcome, db),
    }
}

/// The cause's line, after the one before it: SQLite's own words, and the
/// system's name for them. None when there are neither: an empty line is
/// left out.
const SaidLine = struct {
    message: *const Message,
    errno: std.posix.E = .SUCCESS,

    pub fn format(line: SaidLine, comptime _: []const u8, _: anytype, w: anytype) !void {
        const said = line.message.slice();
        if (said.len == 0 and line.errno == .SUCCESS) return;
        try w.print("\n  = cause: {s}", .{said});
        if (line.errno == .SUCCESS) return;
        if (said.len == 0) try w.print("E{s}", .{@tagName(line.errno)}) else {
            try w.print(" (E{s})", .{@tagName(line.errno)});
        }
    }
};

/// A fault of the file or its disk. Six causes and six texts: each has
/// a cure of its own, and none is a mistake in the project's SQL.
fn disk_write(w: anytype, said: *const DiskFault, outcome: Outcome, db: []const u8) !void {
    const cause: SaidLine = .{ .message = &said.message, .errno = said.errno };
    const middle = "  = saved: {}{}\n";
    switch (said.fault) {
        .disk_full => try start_error.write(w, .disk_full, "the disk of {s} is full\n" ++ middle ++
            "  = why: nothing is wrong with the database: every row that was saved is there\n" ++
            "  = help: " ++ room_help ++ "\n", .{ db, outcome, cause }),
        .locked => try start_error.write(w, .database_locked, "{s} is locked by another " ++
            "program{}\n" ++ middle ++ "  = why: something other than a server holds it: the " ++
            "sqlite3 tool with a transaction open, or a backup being made\n" ++
            "  = help: end it, then start again\n", .{
            db,
            disk.HolderSaid{ .holder = if (said.holder) |*holder| holder else null },
            outcome,
            cause,
        }),
        .not_writable => try start_error.write(w, .database_not_writable, "this user may not " ++
            "write {s}\n" ++ middle ++
            "  = why: the server saves to it, and to files it makes beside it\n" ++
            "  = help: `ls -la {s}` says whose they are: run the server as that user. If the " ++
            "disk is read-only, `findmnt -T {s}` says so\n", .{
            db, outcome, cause, folder_of(db), db,
        }),
        .damaged => try start_error.write(w, .database_damaged, "{s} is damaged\n" ++ middle ++
            "  = why: part of the file is not what SQLite wrote: the disk changed it, or a " ++
            "program wrote over it\n" ++
            "  = help: {}\n", .{ db, outcome, cause, Restore{ .folder = folder_of(db) } }),
        .not_a_database => try start_error.write(w, .not_a_database, "{s} is not a database\n" ++
            middle ++
            "  = why: the file does not begin as an SQLite database does: another file is in " ++
            "its place, or its beginning was written over\n" ++
            "  = help: if this is the wrong folder, correct --data. If it is the right one, " ++
            "{}\n", .{ db, outcome, cause, Restore{ .folder = folder_of(db) } }),
        .disk_error => try start_error.write(w, .database_fault, "the disk of {s} failed\n" ++
            middle ++
            "  = why: the system could not read or write the file, which says nothing of the " ++
            "rows in it\n" ++
            "  = help: `dmesg` says what the disk answered. When it works again, start again\n", .{
            db, outcome, cause,
        }),
    }
}

/// What to do about a full disk. The files beside a database are part of
/// it: rows are in them that are nowhere else, and whoever makes room is
/// told so.
pub const room_help = "make room on that disk (`df -h` shows what is free), then start again. " ++
    "Delete no file whose name begins with the database's: saved rows are in them";

/// The way out of a database that cannot be used. No text says to delete,
/// move or copy a file of one: rows were lost by doing what one of ours
/// said (`docs/internal/decision-database.md`). The command moves what is there
/// aside, all of it together.
pub const Restore = struct {
    folder: []const u8,

    pub fn format(restore: Restore, comptime _: []const u8, _: anytype, w: anytype) !void {
        try w.print("put your last backup in its place: `kissly restore --as=<site|trial> " ++
            "--data={s} " ++
            "<your " ++
            "backup>` (`site` when this database is the site from now on, `trial` for a copy to " ++
            "look at). It keeps what is there now, in a folder " ++
            "beside it", .{restore.folder});
    }
};

/// Which it is, the command itself asks: it deletes no site's data.
const reset_help = " If it is development data, whose every row can be lost: `kissly reset`";

/// The folder of a database, as `--data` names it.
fn folder_of(db: []const u8) []const u8 {
    return std.fs.path.dirname(db) orelse ".";
}

/// What the database holds now.
const Outcome = struct {
    applying: ?u16,
    db: []const u8,

    pub fn format(outcome: Outcome, comptime _: []const u8, _: anytype, w: anytype) !void {
        const number = outcome.applying orelse return w.writeAll("nothing was changed");
        assert(number >= 1);
        if (number == 1) {
            return w.print("nothing: it was rolled back whole, and {s} has no tables yet", .{
                outcome.db,
            });
        }
        try w.print("nothing of migration {d}: it was rolled back whole, and the database is as " ++
            "migration {d} left it", .{ number, number - 1 });
    }
};

/// The migrations a server has.
const Built = struct {
    count: usize,

    pub fn format(built: Built, comptime _: []const u8, _: anytype, w: anytype) !void {
        if (built.count == 0) return w.writeAll("no migrations");
        try w.print("migrations 1 to {d}", .{built.count});
    }
};

/// How many more there are than are listed; nothing when there are none.
const More = struct {
    word: []const u8,
    count: u64,

    pub fn format(more: More, comptime _: []const u8, _: anytype, w: anytype) !void {
        if (more.count > 0) try w.print("{s} {d} more", .{ more.word, more.count });
    }
};

const Changes = struct {
    objects: []const ObjectChange,

    pub fn format(changes: Changes, comptime _: []const u8, _: anytype, w: anytype) !void {
        for (changes.objects, 0..) |*object, index| {
            if (index > 0) try w.writeAll("; ");
            try w.print("{s} `{s}` {s}", .{
                object.type.slice(), object.name.slice(), switch (object.change) {
                    .added => "was added",
                    .changed => "was changed",
                    .gone => "is gone",
                },
            });
        }
    }
};

/// The file of a migration, and the line in it when it is known.
const ScriptPlace = struct {
    number: u16,
    schema: *const Schema,
    line: u32,

    pub fn format(place: ScriptPlace, comptime _: []const u8, _: anytype, w: anytype) !void {
        if (place.number == 1) try w.writeAll("schema.sql") else {
            try w.print("migrations/{s}", .{place.schema.migrations[place.number - 1].name});
        }
        if (place.line > 0) try w.print(":{d}", .{place.line});
    }
};

fn failure_write(
    w: anytype,
    failure: *const ScriptFailure,
    applying: ?u16,
    outcome: Outcome,
    schema: *const Schema,
    db: []const u8,
) !void {
    const why: []const u8, const help: []const u8 = switch (failure.reason) {
        .constraint => .{
            "a row the database holds breaks a constraint the migration adds",
            "correct the rows with the sqlite3 tool, or in the migration above that line, then " ++
                "start again",
        },
        .disk_full => .{
            "the disk is full: a table made again is there twice until the migration ends",
            "make room for about twice the size of the table, then start again. Delete no file " ++
                "whose name begins with the database's: saved rows are in them",
        },
        .statement => .{
            "SQLite could not run the statement on this database",
            "correct the migration, or the rows it meets, then build and start again",
        },
        // The build refuses the three.
        .denied, .reserved_name, .needs_empty_table => .{
            "a migration may not hold this statement",
            "take it out of the migration, then build",
        },
    };
    const number = applying orelse return start_error.write(w, .foreign_keys_unread, "the " ++
        "foreign keys of {s} cannot be checked\n" ++
        "  = saved: {}{}\n" ++
        "  = why: {s}\n" ++
        "  = help: {s}\n", .{ db, outcome, SaidLine{ .message = &failure.message }, why, help });
    try start_error.write(w, .migration_failed, "{} failed on {s}\n" ++
        "  --> {}\n" ++
        "  = saved: {}{}\n" ++
        "  = why: {s}\n" ++
        "  = help: {s}\n", .{
        MigrationName{ .number = number },
        db,
        ScriptPlace{ .number = number, .schema = schema, .line = failure.line },
        outcome,
        SaidLine{ .message = &failure.message },
        why,
        help,
    });
}

const MigrationName = struct {
    number: u16,

    pub fn format(name: MigrationName, comptime _: []const u8, _: anytype, w: anytype) !void {
        if (name.number == 1) return w.writeAll("schema.sql");
        try w.print("migration {d}", .{name.number});
    }
};

fn violations_write(
    w: anytype,
    violations: *const Violations,
    outcome: Outcome,
    db: []const u8,
) !void {
    assert(violations.groups_count > 0);
    try start_error.write(w, .foreign_keys_broken, "{s} has rows whose foreign keys name no " ++
        "row\n" ++
        "  --> {}\n" ++
        "  = saved: {}\n" ++
        "  = why: a REFERENCES is checked on every write, and a start checks the rows that are " ++
        "there\n" ++
        "  = help: delete or correct them with the sqlite3 tool, or in the migration, then " ++
        "start again. Nothing repairs a row by itself\n", .{
        db, Groups{ .of = violations }, outcome,
    });
}

/// The rows that name no row, a line for each table.
const Groups = struct {
    of: *const Violations,

    pub fn format(groups: Groups, comptime _: []const u8, _: anytype, w: anytype) !void {
        for (groups.of.groups[0..groups.of.groups_count], 0..) |*group, group_index| {
            if (group_index > 0) try w.writeAll("\n  --> ");
            try w.print("{s}: {d} row{s} name{s} no row of {s}", .{
                group.table.slice(),
                group.rows,
                if (group.rows == 1) "" else "s",
                if (group.rows == 1) "s" else "",
                group.parent.slice(),
            });
            if (group.rowids[0] == null) continue;
            const shown = @min(group.rows, rowids_max);
            try w.writeAll(". First: rowid ");
            for (group.rowids[0..@intCast(shown)], 0..) |rowid, index| {
                if (index > 0) try w.writeAll(", ");
                try w.print("{d}", .{rowid.?});
            }
        }
        if (groups.of.rows_unlisted == 0) return;
        try w.print("\n  --> and {d} rows of other tables", .{groups.of.rows_unlisted});
    }
};

/// A time as `2026-12-24T10:12:03Z`. One no server wrote (before 1970,
/// past the year 9999) is shown as its number.
const Time = struct {
    ms: i64,

    const ms_max = 253_402_300_799_999;

    pub fn format(time: Time, comptime _: []const u8, _: std.fmt.FormatOptions, w: anytype) !void {
        if (time.ms < 0 or time.ms > ms_max) return w.print("at {d} ms", .{time.ms});
        const epoch: std.time.epoch.EpochSeconds = .{
            .secs = @intCast(@divFloor(time.ms, std.time.ms_per_s)),
        };
        const year_day = epoch.getEpochDay().calculateYearDay();
        const month_day = year_day.calculateMonthDay();
        const day = epoch.getDaySeconds();
        try w.print("{d:0>4}-{d:0>2}-{d:0>2}T{d:0>2}:{d:0>2}:{d:0>2}Z", .{
            year_day.year,
            month_day.month.numeric(),
            @as(u8, month_day.day_index) + 1,
            day.getHoursIntoDay(),
            day.getMinutesIntoHour(),
            day.getSecondsIntoMinute(),
        });
    }
};

// =====================================================================
// The connection's statements
// =====================================================================

/// Set while this file runs a statement of its own, which the
/// authorizer lets through. Per thread, for the reasons `storage.zig`
/// gives for its own (`framework_statement`).
threadlocal var own_statement: bool = false;

/// The table of the last ALTER TABLE the authorizer allowed: what the
/// build looks at after it (`Purpose.build`).
threadlocal var altered_table: ObjectName = .{};

/// SQLite's authorizer while a script of the project's runs. The project
/// owns its tables and nothing else: a script may make, change and drop
/// tables, and may not
///
/// - end or nest the transaction it runs in (BEGIN, COMMIT, ROLLBACK,
///   SAVEPOINT): it commits with its record or not at all;
/// - run a PRAGMA, which would outlive it on the server's connection
///   (`foreign_keys`, `synchronous`), except `quick_check`: SQLite runs
///   that one itself for ADD COLUMN with a CHECK and on a STRICT table,
///   and it only reads;
/// - ATTACH another file, which no transaction here covers;
/// - make a temporary object, gone with the connection;
/// - name anything whose name is the framework's.
pub fn authorize(
    user_data: ?*anyopaque,
    action: c_int,
    first: [*c]const u8,
    second: [*c]const u8,
    database: [*c]const u8,
    trigger_or_view: [*c]const u8,
) callconv(.c) c_int {
    assert(user_data == null);
    _ = database;
    _ = trigger_or_view;
    if (own_statement) return c.SQLITE_OK;
    const denied = switch (action) {
        c.SQLITE_TRANSACTION,
        c.SQLITE_SAVEPOINT,
        c.SQLITE_ATTACH,
        c.SQLITE_DETACH,
        c.SQLITE_CREATE_TEMP_INDEX,
        c.SQLITE_CREATE_TEMP_TABLE,
        c.SQLITE_CREATE_TEMP_TRIGGER,
        c.SQLITE_CREATE_TEMP_VIEW,
        c.SQLITE_DROP_TEMP_INDEX,
        c.SQLITE_DROP_TEMP_TABLE,
        c.SQLITE_DROP_TEMP_TRIGGER,
        c.SQLITE_DROP_TEMP_VIEW,
        => true,
        c.SQLITE_PRAGMA => first == null or
            !std.ascii.eqlIgnoreCase(std.mem.span(first), "quick_check") or
            name_reserved(second),
        // A function's name is no table's.
        c.SQLITE_FUNCTION => false,
        else => name_reserved(first) or name_reserved(second),
    };
    if (denied) return c.SQLITE_DENY;
    if (action == c.SQLITE_ALTER_TABLE and second != null) {
        altered_table = ObjectName.init(std.mem.span(second));
    }
    return c.SQLITE_OK;
}

fn name_reserved(name: [*c]const u8) bool {
    if (name == null) return false;
    const prefix = protocol.table_name_reserved_prefix;
    return std.ascii.startsWithIgnoreCase(std.mem.span(name), prefix);
}

/// Run statements of this file's own, which return no row that matters.
fn run(db: *c.sqlite3, sql: [*:0]const u8) c_int {
    assert(!own_statement);
    own_statement = true;
    defer own_statement = false;

    return c.sqlite3_exec(db, sql, null, null, null);
}

/// A statement of this file's own, prepared, stepped and finalized.
const Statement = struct {
    db: *c.sqlite3,
    stmt: ?*c.sqlite3_stmt = null,
    /// SQLite's code of the last call that failed; `SQLITE_OK` when none.
    code: c_int = c.SQLITE_OK,

    fn init(db: *c.sqlite3, sql: []const u8) Statement {
        assert(!own_statement);
        own_statement = true;
        defer own_statement = false;

        var statement: Statement = .{ .db = db };
        statement.code = c.sqlite3_prepare_v2(
            db,
            sql.ptr,
            @intCast(sql.len),
            &statement.stmt,
            null,
        );
        return statement;
    }

    fn deinit(statement: *Statement) void {
        _ = c.sqlite3_finalize(statement.stmt);
        statement.stmt = null;
    }

    /// True for a row. False at the end, and when a call has failed
    /// (`code`).
    fn step(statement: *Statement) bool {
        if (statement.code != c.SQLITE_OK) return false;
        assert(!own_statement);
        own_statement = true;
        defer own_statement = false;

        const code = c.sqlite3_step(statement.stmt);
        if (code == c.SQLITE_ROW) return true;
        if (code != c.SQLITE_DONE) statement.code = code;
        return false;
    }

    fn bind_text(statement: *Statement, index: c_int, text: []const u8) void {
        if (statement.code != c.SQLITE_OK) return;
        statement.code =
            c.sqlite3_bind_text(statement.stmt, index, text.ptr, @intCast(text.len), null);
    }

    fn integer(statement: *Statement, column: c_int) i64 {
        return c.sqlite3_column_int64(statement.stmt, column);
    }

    fn is(statement: *Statement, column: c_int, value_type: c_int) bool {
        return c.sqlite3_column_type(statement.stmt, column) == value_type;
    }

    /// The column's bytes, until the next step.
    fn bytes(statement: *Statement, column: c_int) []const u8 {
        const pointer: ?[*]const u8 =
            @ptrCast(c.sqlite3_column_blob(statement.stmt, column));
        const len: usize = @intCast(c.sqlite3_column_bytes(statement.stmt, column));
        return (pointer orelse return "")[0..len];
    }
};

/// The rows of `sqlite_master` that are the project's: not SQLite's own
/// (`sqlite_sequence`, the index of a primary key), not the framework's.
/// LIKE takes both cases of a letter for one, as SQLite's names do.
fn project_objects(comptime name: []const u8) []const u8 {
    return name ++ " NOT LIKE 'sqlite\\_%' ESCAPE '\\' AND " ++
        name ++ " NOT LIKE 'framework\\_%' ESCAPE '\\'";
}

comptime {
    assert(std.mem.eql(u8, protocol.table_name_reserved_prefix, "framework_"));
}

const objects_unrecorded_sql = "SELECT name, count(*) OVER () FROM sqlite_master WHERE " ++
    project_objects("name") ++ " ORDER BY type = 'table' DESC, rowid LIMIT 1;";
const record_exists_sql =
    "SELECT count(*) FROM sqlite_master WHERE name = 'framework_migrations';";
const record_read_sql =
    "SELECT number, name, digest, recorded_at_ms FROM framework_migrations ORDER BY number;";
/// Each table is read once. `EXCEPT` and not a look for each object in
/// `sqlite_master`, which has no index: the look read every object for
/// every object, and a project of 1,000 actions has 600. A start reads
/// this, and so does each test of `check`, several times.
const objects_changed_sql =
    "SELECT m.type, m.name, CASE WHEN s.sql IS NULL THEN 0 ELSE 1 END " ++
    "FROM sqlite_master m LEFT JOIN framework_schema s ON s.type = m.type AND s.name = m.name " ++
    "WHERE " ++ project_objects("m.name") ++ " AND s.sql IS NOT m.sql " ++
    "UNION ALL SELECT type, name, 2 FROM (SELECT type, name FROM framework_schema " ++
    "EXCEPT SELECT type, name FROM sqlite_master) ORDER BY 1, 2;";

const record_create_sql =
    "CREATE TABLE framework_migrations (" ++
    "number INTEGER PRIMARY KEY, name TEXT NOT NULL, " ++
    "digest BLOB NOT NULL CHECK (length(digest) = 32), " ++
    "recorded_at_ms INTEGER NOT NULL) STRICT; " ++
    "CREATE TABLE framework_schema (" ++
    "type TEXT NOT NULL, name TEXT NOT NULL, sql TEXT NOT NULL, " ++
    "PRIMARY KEY (type, name)) STRICT, WITHOUT ROWID;";
const record_insert_sql = "INSERT INTO framework_migrations VALUES (?1, ?2, ?3, ?4);";
const schema_copy_sql = "DELETE FROM framework_schema; " ++
    "INSERT INTO framework_schema SELECT type, name, sql FROM sqlite_master WHERE " ++
    project_objects("name") ++ ";";

// =====================================================================
// Reading the database
// =====================================================================

/// What a database is to the server that opens it.
pub const State = union(enum) {
    /// No table but the framework's own, and no record.
    new,
    /// Migrations 1 to this one are applied, as this server has them,
    /// and the tables are as the last left them.
    applied: u16,
    refused: Refusal.Reason,
};

/// Read what the database is. Changes nothing.
pub fn state_read(db: *c.sqlite3, schema: *const Schema) State {
    var exists = Statement.init(db, record_exists_sql);
    defer exists.deinit();

    if (!exists.step()) return .{ .refused = fault_reason(db) };
    if (exists.integer(0) == 0) return state_unrecorded(db);
    const state = record_read(db, schema);
    if (state != .applied) return state;
    return .{ .refused = objects_changed(db, state.applied) orelse return state };
}

fn state_unrecorded(db: *c.sqlite3) State {
    var objects = Statement.init(db, objects_unrecorded_sql);
    defer objects.deinit();

    if (!objects.step()) {
        if (objects.code == c.SQLITE_OK) return .new;
        return .{ .refused = fault_reason(db) };
    }
    const count = objects.integer(1);
    assert(count > 0);
    return .{ .refused = .{ .unrecorded = .{
        .first = ObjectName.init(objects.bytes(0)),
        .count = @intCast(count),
    } } };
}

/// Why a statement of ours failed that has no fault in its SQL: the file
/// or its disk, in SQLite's words.
pub fn fault_reason(db: *c.sqlite3) Refusal.Reason {
    return disk_reason(db) orelse .{ .disk = .{
        .fault = .disk_error,
        .message = Message.init(sqlite.error_message(db)),
    } };
}

/// The connection's last error, when it is of the file or its disk.
/// Called before anything else is asked of the connection.
pub fn disk_reason(db: *c.sqlite3) ?Refusal.Reason {
    const fault = sqlite.fault_of(db) orelse return null;
    return .{
        .disk = .{
            .fault = fault,
            // Of a lock SQLite says "locking protocol" as well: no help to
            // anyone, beside the program that holds it.
            .message = Message.init(if (fault == .locked) "" else sqlite.error_message(db)),
            .errno = sqlite.system_errno(db),
            .holder = if (fault == .locked) holder_find(db) else null,
        },
    };
}

/// The program that holds the database: SQLite's locks are on the
/// database's file and, in WAL mode, on its -shm.
fn holder_find(db: *c.sqlite3) ?disk.Holder {
    const path = std.mem.span(c.sqlite3_db_filename(db, "main") orelse return null);
    if (path.len == 0) return null;
    var files: [2]std.posix.Stat = undefined;
    var files_count: u32 = 0;
    for ([_][]const u8{ "", "-shm" }) |suffix| {
        var buffer: [std.fs.max_path_bytes]u8 = undefined;
        const name = std.fmt.bufPrint(&buffer, "{s}{s}", .{ path, suffix }) catch continue;
        files[files_count] = std.posix.fstatat(std.posix.AT.FDCWD, name, 0) catch continue;
        files_count += 1;
    }
    return disk.holder_find(files[0..files_count], .sqlite);
}

fn record_unreadable(comptime format: []const u8, arguments: anytype) State {
    var buffer: [256]u8 = undefined;
    const text = std.fmt.bufPrint(&buffer, format, arguments) catch &buffer;
    return .{ .refused = .{ .record_unreadable = Message.init(text) } };
}

/// The record's rows against the server's migrations, in order: the
/// first that differs is the answer. Anyone who can open the file can
/// change the rows, so what they hold is checked and not asserted.
fn record_read(db: *c.sqlite3, schema: *const Schema) State {
    var rows = Statement.init(db, record_read_sql);
    defer rows.deinit();

    var applied: u16 = 0;
    while (rows.step()) {
        const row = applied_read(&rows) orelse return record_unreadable(
            "row {d} does not hold what the server writes",
            .{applied + 1},
        );
        if (row.number != applied + 1) return record_unreadable(
            "migration {d} is absent and migration {d} is there",
            .{ applied + 1, row.number },
        );
        if (row.number > schema.migrations.len) return .{ .refused = .{ .newer = row } };
        const migration = &schema.migrations[applied];
        if (migration.digest != row.digest) {
            if (std.mem.eql(u8, migration.name, row.name.slice())) {
                return .{ .refused = .{ .changed = row } };
            }
            return .{ .refused = .{ .replaced = row } };
        }
        applied = row.number;
    }
    if (rows.code != c.SQLITE_OK) {
        if (disk_reason(db)) |reason| return .{ .refused = reason };
        return record_unreadable("{s}", .{sqlite.error_message(db)});
    }
    if (applied == 0) return record_unreadable("the table is there and has no row", .{});
    return .{ .applied = applied };
}

/// The row the statement is on, or null when it is not one this server
/// writes.
fn applied_read(rows: *Statement) ?Applied {
    if (!rows.is(0, c.SQLITE_INTEGER)) return null;
    if (!rows.is(1, c.SQLITE_TEXT)) return null;
    if (!rows.is(2, c.SQLITE_BLOB)) return null;
    if (!rows.is(3, c.SQLITE_INTEGER)) return null;
    const number = std.math.cast(u16, rows.integer(0)) orelse return null;
    if (number == 0 or number > migrations_max) return null;
    const name = rows.bytes(1);
    if (!name_valid(name)) return null;
    const digest = rows.bytes(2);
    if (digest.len != digest_size) return null;
    return .{
        .number = number,
        .name = TextType(name_size_max).init(name),
        .digest = std.mem.readInt(Digest, digest[0..digest_size], .big),
        .recorded_at_ms = rows.integer(3),
    };
}

/// The number of the last migration applied, zero for none: for a tool
/// that reads a database of any server's (`replay.zig`).
pub fn number_read(db: *c.sqlite3) error{RecordUnreadable}!u16 {
    var exists = Statement.init(db, record_exists_sql);
    defer exists.deinit();

    if (!exists.step()) return error.RecordUnreadable;
    if (exists.integer(0) == 0) return 0;

    var last = Statement.init(db, "SELECT max(number) FROM framework_migrations;");
    defer last.deinit();

    if (!last.step()) return error.RecordUnreadable;
    const number = std.math.cast(u16, last.integer(0)) orelse return error.RecordUnreadable;
    if (number == 0 or number > migrations_max) return error.RecordUnreadable;
    return number;
}

/// The tables as the last migration left them against the tables as
/// they are; null when they are the same.
fn objects_changed(db: *c.sqlite3, applied: u16) ?Refusal.Reason {
    assert(applied > 0);
    var rows = Statement.init(db, objects_changed_sql);
    defer rows.deinit();

    var reason: Refusal.Reason = .{ .schema_differs = .{
        .applied = applied,
        .objects = undefined,
        .objects_count = 0,
        .unlisted = 0,
    } };
    const differs = &reason.schema_differs;
    while (rows.step()) {
        if (differs.objects_count == listed_max) {
            differs.unlisted += 1;
            continue;
        }
        differs.objects[differs.objects_count] = .{
            .type = ObjectName.init(rows.bytes(0)),
            .name = ObjectName.init(rows.bytes(1)),
            .change = switch (rows.integer(2)) {
                0 => .added,
                1 => .changed,
                2 => .gone,
                else => unreachable,
            },
        };
        differs.objects_count += 1;
    }
    if (rows.code != c.SQLITE_OK) {
        if (disk_reason(db)) |fault| return fault;
        return .{ .record_unreadable = Message.init(sqlite.error_message(db)) };
    }
    return if (differs.objects_count == 0) null else reason;
}

/// Every row whose foreign key names no row, or null when there is none.
/// Reads every row of every table with a REFERENCES.
fn foreign_keys_check(db: *c.sqlite3) ?Refusal.Reason {
    var rows = Statement.init(db, "PRAGMA foreign_key_check;");
    defer rows.deinit();

    var violations: Violations = .{};
    while (rows.step()) {
        const table = ObjectName.init(rows.bytes(0));
        const parent = ObjectName.init(rows.bytes(2));
        const rowid: ?i64 = if (rows.is(1, c.SQLITE_NULL)) null else rows.integer(1);
        const group = for (violations.groups[0..violations.groups_count]) |*group| {
            if (std.mem.eql(u8, group.table.slice(), table.slice()) and
                std.mem.eql(u8, group.parent.slice(), parent.slice())) break group;
        } else blk: {
            if (violations.groups_count == listed_max) {
                violations.rows_unlisted += 1;
                continue;
            }
            const group = &violations.groups[violations.groups_count];
            group.* = .{
                .table = table,
                .parent = parent,
                .rows = 0,
                .rowids = .{null} ** rowids_max,
            };
            violations.groups_count += 1;
            break :blk group;
        };
        if (group.rows < rowids_max) group.rowids[@intCast(group.rows)] = rowid;
        group.rows += 1;
    }
    if (rows.code != c.SQLITE_OK) {
        // A REFERENCES to columns that are not unique, which the build
        // refuses: SQLite cannot check it, here or at a write.
        if (disk_reason(db)) |reason| return reason;
        return .{ .failed = .{
            .reason = .statement,
            .line = 0,
            .offset = 0,
            .message = Message.init(sqlite.error_message(db)),
        } };
    }
    return if (violations.groups_count == 0) null else .{ .foreign_keys = violations };
}

/// What a start checks before it changes anything: the record, the
/// tables and, when no migration is missing, the rows' foreign keys (a
/// migration checks them in its own transaction, and may be the one
/// that corrects them). Null when the server may go on to `migrate`.
pub fn check(db: *c.sqlite3, schema: *const Schema) ?Refusal {
    schema.check();
    switch (state_read(db, schema)) {
        .new => return null,
        .refused => |reason| return .{ .reason = reason },
        .applied => |applied| {
            assert(applied <= schema.migrations.len);
            if (applied < schema.migrations.len) return null;
            const reason = foreign_keys_check(db) orelse return null;
            return .{ .reason = reason };
        },
    }
}

// =====================================================================
// Changing the database
// =====================================================================

/// Who a start tells what it does, and what time it is.
pub const Report = struct {
    /// Null: nothing is said (tests, tools).
    writer: ?std.io.AnyWriter = null,
    /// The database as the command line named it.
    db_path: []const u8 = "",
    /// Written in the record.
    now_ms: i64 = 0,

    /// The line is one write: the handlers' processes run by then and say
    /// things to the same terminal or log, which came in its middle.
    fn print(report: *const Report, comptime format: []const u8, arguments: anytype) void {
        const writer = report.writer orelse return;
        var buffered = std.io.bufferedWriter(writer);
        const line = "{s}: " ++ format ++ "\n";
        buffered.writer().print(line, .{report.db_path} ++ arguments) catch |err| {
            return unwritten(err);
        };
        buffered.flush() catch |err| return unwritten(err);
    }

    /// The migration's outcome does not depend on who reads it.
    fn unwritten(err: anyerror) void {
        log.warn("a line on the migrations could not be written: {}", .{err});
    }
};

test "Report: each line is one write" {
    const Writes = struct {
        count: u32 = 0,
        text: std.ArrayListUnmanaged(u8) = .empty,

        fn write(writes: *@This(), bytes: []const u8) error{OutOfMemory}!usize {
            writes.count += 1;
            try writes.text.appendSlice(std.testing.allocator, bytes);
            return bytes.len;
        }
    };
    var writes: Writes = .{};
    defer writes.text.deinit(std.testing.allocator);

    const writer = std.io.GenericWriter(*Writes, error{OutOfMemory}, Writes.write){
        .context = &writes,
    };
    const report: Report = .{ .writer = writer.any(), .db_path = "app.db" };
    report.print("applying migration {d} ({s})", .{ 2, "0002_a.sql" });
    try std.testing.expectEqualStrings(
        "app.db: applying migration 2 (0002_a.sql)\n",
        writes.text.items,
    );
    try std.testing.expectEqual(1, writes.count);
}

/// Test only: called at each step of a transaction, so that a test can
/// copy the files as a process that died there leaves them.
pub threadlocal var test_stop: if (sqlite.test_hooks) ?*const fn (Stop) void else void =
    if (sqlite.test_hooks) null else {};

pub const Stop = enum {
    begun,
    statement_run,
    script_run,
    recorded,
    committed,
    checkpointed,
};

fn stop(point: Stop) void {
    if (!sqlite.test_hooks) return;
    if (test_stop) |hook| hook(point);
}

/// Bring the database to the server's schema: made from `schema.sql`
/// when it is new, each missing migration applied when it is behind.
/// Each is one transaction with its record. Null when the database is
/// the server's now. The connection keeps foreign keys unchecked:
/// `Storage.ready` turns them on.
pub fn migrate(db: *c.sqlite3, schema: *const Schema, report: *const Report) ?Refusal {
    schema.check();
    const count: u16 = @intCast(schema.migrations.len);
    const state = state_read(db, schema);
    if (state == .refused) return .{ .reason = state.refused };
    // No migration, no table, no record: the project's first migration
    // finds a new database.
    if (count == 0) return null;
    switch (state) {
        .refused => unreachable,
        .new => {
            if (transact(db, schema, .create, report.now_ms)) |refusal| return refusal;
            report.print("new database, made from schema.sql (migrations 1 to {d})", .{count});
        },
        .applied => |applied| {
            for (schema.migrations[applied..]) |*migration| {
                if (migration_apply(db, schema, migration, report)) |refusal| return refusal;
            }
        },
    }
    // Pair: what the transactions wrote, read back as the next start
    // will read it.
    const after = state_read(db, schema);
    assert(after == .applied);
    assert(after.applied == count);
    return null;
}

fn migration_apply(
    db: *c.sqlite3,
    schema: *const Schema,
    migration: *const Migration,
    report: *const Report,
) ?Refusal {
    // Said before it begins: a table made again can take minutes, and
    // whoever waits for the server should know for what.
    report.print("applying migration {d} ({s})", .{ migration.number, migration.name });
    var timer = std.time.Timer.start() catch unreachable;
    if (transact(db, schema, .{ .apply = migration }, report.now_ms)) |refusal| return refusal;
    report.print("migration {d} applied in {d} ms", .{
        migration.number,
        timer.read() / std.time.ns_per_ms,
    });
    return null;
}

const Unit = union(enum) {
    create,
    /// A new database made by its first migration alone, and not from
    /// `schema.sql`: rows of before are put in between two migrations
    /// (`migrate_kept`).
    begin: *const Migration,
    apply: *const Migration,

    fn number(unit: Unit) u16 {
        return switch (unit) {
            .create => 1,
            .begin => |migration| migration.number,
            .apply => |migration| migration.number,
        };
    }
};

/// One transaction: the script, the checks after it, the record.
fn transact(db: *c.sqlite3, schema: *const Schema, unit: Unit, now_ms: i64) ?Refusal {
    // Before BEGIN: inside a transaction it does nothing. With foreign
    // keys on, the DROP of a table made again would delete its children
    // or be refused because of them.
    foreign_keys_set(db, false);
    // On the disk before the server goes on: the log's entries after
    // this one are the new schema's.
    synchronous_set(db, .full);
    defer synchronous_set(db, .normal);

    const begun = run(db, "BEGIN IMMEDIATE;");
    if (begun != c.SQLITE_OK) return .{
        .reason = fault_reason(db),
        .applying = unit.number(),
    };
    stop(.begun);

    if (transact_body(db, schema, unit, now_ms)) |reason| {
        rollback(db);
        return .{ .reason = reason, .applying = unit.number() };
    }
    stop(.recorded);
    if (run(db, "COMMIT;") != c.SQLITE_OK) {
        const reason = failed_reason(db);
        rollback(db);
        return .{ .reason = reason, .applying = unit.number() };
    }
    assert(c.sqlite3_get_autocommit(db) != 0);
    stop(.committed);
    // A table made again is in the -wal file whole: give the room back
    // before the next one. Another reader of the file can hold it back,
    // which costs the room and nothing else.
    _ = run(db, "PRAGMA wal_checkpoint(TRUNCATE);");
    stop(.checkpointed);
    return null;
}

/// After a failed statement the transaction may be gone already: a
/// ROLLBACK conflict clause or a full disk ends it.
fn rollback(db: *c.sqlite3) void {
    if (c.sqlite3_get_autocommit(db) != 0) return;
    const code = run(db, "ROLLBACK;");
    assert(code == c.SQLITE_OK);
    assert(c.sqlite3_get_autocommit(db) != 0);
}

fn transact_body(
    db: *c.sqlite3,
    schema: *const Schema,
    unit: Unit,
    now_ms: i64,
) ?Refusal.Reason {
    // Read again now that no one else can write.
    switch (state_read(db, schema)) {
        .refused => |reason| return reason,
        .new => if (unit == .apply) return changed_meanwhile(),
        .applied => |applied| {
            if (unit != .apply or applied + 1 != unit.number()) return changed_meanwhile();
        },
    }
    if (unit != .apply) {
        if (run(db, record_create_sql) != c.SQLITE_OK) return failed_reason(db);
    }
    const sql = switch (unit) {
        .create => schema.sql,
        .begin, .apply => |migration| migration.sql,
    };
    if (script_apply(db, sql, .start)) |reason| return reason;
    stop(.script_run);

    const recorded = switch (unit) {
        .create => schema.migrations,
        .begin, .apply => |migration| schema.migrations[migration.number - 1 ..][0..1],
    };
    for (recorded) |*migration| {
        if (!record_insert(db, migration, now_ms)) return failed_reason(db);
    }
    if (run(db, schema_copy_sql) != c.SQLITE_OK) return failed_reason(db);
    return null;
}

// =====================================================================
// Rows of before
// =====================================================================

/// Rows as the tables held them after one migration, for a test that
/// begins from them (`kissly check`, `docs/guide/testing-kept-rows.md`).
/// No server takes any: only `migrate_kept` does, on a new database.
pub const Kept = struct {
    /// The migration the rows are of: they are put in after it.
    number: u16,
    /// INSERTs of written values, and nothing else (`authorize_rows`).
    sql: []const u8,
};

/// Why a database was not made with kept rows in it, and at which of
/// the three steps.
pub const KeptRefusal = struct {
    stage: Stage,
    refusal: Refusal,

    pub const Stage = enum {
        /// A migration up to the rows' own, on a database with no row:
        /// what the build proved cannot happen.
        before,
        /// The rows: the file is not what the tables of that migration
        /// take. Its line and byte are the file's.
        rows,
        /// A later migration, on the rows: `refusal.applying` is which.
        after,
    };
};

/// Make a new database as it was after migration `kept.number`, put the
/// kept rows in, and apply every later migration to them, each as a
/// start applies it. Null when the database is the server's now, as
/// after `migrate`.
pub fn migrate_kept(
    db: *c.sqlite3,
    schema: *const Schema,
    report: *const Report,
    kept: *const Kept,
) ?KeptRefusal {
    schema.check();
    assert(kept.number >= 1);
    assert(kept.number <= schema.migrations.len);
    assert(kept.sql.len <= file_size_max);
    const state = state_read(db, schema);
    if (state == .refused) return .{ .stage = .before, .refusal = .{ .reason = state.refused } };
    // Never a database that has served: its rows are its own.
    assert(state == .new);
    for (schema.migrations[0..kept.number]) |*migration| {
        const unit: Unit = if (migration.number == 1)
            .{ .begin = migration }
        else
            .{ .apply = migration };
        if (transact(db, schema, unit, report.now_ms)) |refusal| {
            return .{ .stage = .before, .refusal = refusal };
        }
    }
    if (rows_apply(db, kept.sql)) |reason| {
        return .{ .stage = .rows, .refusal = .{ .reason = reason } };
    }
    if (migrate(db, schema, report)) |refusal| return .{ .stage = .after, .refusal = refusal };
    return null;
}

/// What the authorizer last denied a statement of kept rows for, in
/// words: SQLite's own are "not authorized".
threadlocal var rows_denied: Message = .{};

/// The statement of kept rows that is being prepared, with what follows it.
threadlocal var rows_statement: []const u8 = "";

/// SQLite's authorizer while kept rows are put in. The file is a
/// person's to edit, and holds rows as they were and nothing else: an
/// INSERT into a table of the project's, of values that are written
/// out. So that the same file gives the same database every time, no
/// function is called (the clock, `random()`) and no column or table is
/// read (`INSERT ... SELECT`, a subquery, `RETURNING`, an upsert).
/// `SQLITE_SELECT` names no table: several rows after one `VALUES` are
/// one to SQLite.
pub fn authorize_rows(
    user_data: ?*anyopaque,
    action: c_int,
    first: [*c]const u8,
    second: [*c]const u8,
    database: [*c]const u8,
    trigger_or_view: [*c]const u8,
) callconv(.c) c_int {
    assert(user_data == null);
    _ = database;
    _ = trigger_or_view;
    if (own_statement) return c.SQLITE_OK;
    const name: []const u8 = if (first == null) "" else std.mem.span(first);
    const other: []const u8 = if (second == null) "" else std.mem.span(second);
    var words: [message_size_max]u8 = undefined;
    const denied: []const u8 = switch (action) {
        c.SQLITE_SELECT => return c.SQLITE_OK,
        c.SQLITE_INSERT => if (name_reserved(first))
            "writes a table of the framework's own"
        else if (std.ascii.startsWithIgnoreCase(name, "sqlite_"))
            // SQLite's own, which every statement that makes a table writes.
            "not an INSERT"
        else
            return c.SQLITE_OK,
        // Of the statement; or, since SQLite 3.54, of the default of a
        // column it leaves out, which is watched as it runs (`rows_run`).
        c.SQLITE_FUNCTION => if (!statement_calls(rows_statement, other))
            return c.SQLITE_OK
        else
            std.fmt.bufPrint(&words, "calls `{s}`: a kept row holds its " ++
                "values written out", .{other}) catch "calls a function",
        c.SQLITE_READ => std.fmt.bufPrint(&words, "reads `{s}.{s}`: a kept row holds its " ++
            "values written out", .{ name, other }) catch "reads a column",
        else => "not an INSERT",
    };
    rows_denied = Message.init(denied);
    return c.SQLITE_DENY;
}

/// Put kept rows in, in one transaction: every statement of `sql`, or
/// none. As a migration's script the foreign keys are looked at once,
/// at the end, so the file may name a row before the row it belongs
/// to. No trigger runs: the file holds what the triggers of its day
/// wrote already. Null when the rows are in.
fn rows_apply(db: *c.sqlite3, sql: []const u8) ?Refusal.Reason {
    assert(c.sqlite3_get_autocommit(db) != 0);
    assert(!own_statement);
    foreign_keys_set(db, false);
    // The connection's own `random`, which says when it is called
    // (`rows_run`). `Storage.ready` puts it there again, to no effect.
    authorizer.functions_replace(db);
    if (run(db, "BEGIN IMMEDIATE;") != c.SQLITE_OK) return fault_reason(db);
    triggers_set(db, false);
    defer triggers_set(db, true);

    const reason = rows_apply_body(db, sql) orelse committed: {
        if (run(db, "COMMIT;") == c.SQLITE_OK) break :committed null;
        break :committed failed_reason(db);
    };
    if (reason != null) rollback(db);
    assert(c.sqlite3_get_autocommit(db) != 0);
    return reason;
}

fn rows_apply_body(db: *c.sqlite3, sql: []const u8) ?Refusal.Reason {
    var code = c.sqlite3_set_authorizer(db, authorize_rows, null);
    assert(code == c.SQLITE_OK);
    defer {
        code = c.sqlite3_set_authorizer(db, null, null);
        assert(code == c.SQLITE_OK);
    }

    if (rows_run(db, sql)) |failure| {
        if (failure.reason == .statement) {
            if (disk_reason(db)) |reason| return reason;
        }
        return .{ .failed = failure };
    }
    assert(c.sqlite3_get_autocommit(db) == 0);
    return foreign_keys_check(db);
}

fn triggers_set(db: *c.sqlite3, on: bool) void {
    var kept: c_int = -1;
    const code = c.sqlite3_db_config(
        db,
        c.SQLITE_DBCONFIG_ENABLE_TRIGGER,
        @as(c_int, @intFromBool(on)),
        &kept,
    );
    assert(code == c.SQLITE_OK);
    assert(kept == @intFromBool(on));
}

/// The statements of kept rows, one after the other; the first that is
/// refused ends it. As `script_run`, and each statement is held to be
/// one that writes, with no parameter: a `?` would be NULL in silence.
fn rows_run(db: *c.sqlite3, sql: []const u8) ?ScriptFailure {
    assert(sql.len <= file_size_max);
    var offset: usize = 0;
    // Each pass goes on by a byte or more.
    while (offset < sql.len) {
        var stmt: ?*c.sqlite3_stmt = null;
        var tail: [*c]const u8 = null;
        rows_denied = .{};
        rows_statement = sql[offset..];
        defer rows_statement = "";

        const prepared = c.sqlite3_prepare_v2(
            db,
            sql.ptr + offset,
            @intCast(sql.len - offset),
            &stmt,
            &tail,
        );
        const begin = offset + blank_size(sql[offset..]);
        if (prepared != c.SQLITE_OK) {
            const within = c.sqlite3_error_offset(db);
            const denied = rows_denied.len > 0;
            const at = if (within < 0 or denied) begin else offset + @as(usize, @intCast(within));
            var failure = failure_of(db, line_of(sql, at), at);
            if (denied) {
                // SQLite's code for a function denied is a plain error's.
                failure.reason = .denied;
                failure.message = rows_denied;
            }
            return failure;
        }
        const next = @intFromPtr(tail) - @intFromPtr(sql.ptr);
        if (next <= offset) return .{
            .reason = .statement,
            .line = line_of(sql, offset),
            .offset = @intCast(offset),
            .message = Message.init("the file holds a zero byte"),
        };
        assert(next <= sql.len);
        defer offset = next;

        const statement = stmt orelse continue; // Only a comment, or nothing.
        const refused: ?[]const u8 = if (c.sqlite3_stmt_readonly(statement) != 0)
            "not an INSERT"
        else if (c.sqlite3_bind_parameter_count(statement) != 0)
            "has a parameter: a kept row holds its values written out"
        else
            null;
        if (refused) |words| {
            _ = c.sqlite3_finalize(statement);
            return .{
                .reason = .denied,
                .line = line_of(sql, begin),
                .offset = @intCast(begin),
                .message = Message.init(words),
            };
        }
        // The clock and the random source of a column's default are
        // watched as for a handler's write.
        authorizer.statement_begin(.handler);
        while (c.sqlite3_step(statement) == c.SQLITE_ROW) {}
        authorizer.statement_end();
        const finalized = c.sqlite3_finalize(statement);
        if (authorizer.refused()) |effect| return .{
            .reason = .denied,
            .line = line_of(sql, begin),
            .offset = @intCast(begin),
            .message = Message.init(switch (effect) {
                .clock => "leaves out a column whose default is the current time: a kept " ++
                    "row holds its values written out",
                .randomness => "leaves out a column whose default is random: a kept row " ++
                    "holds its values written out",
            }),
        };
        if (finalized != c.SQLITE_OK) return failure_of(db, line_of(sql, begin), begin);
        // The authorizer denies every statement that ends it.
        assert(c.sqlite3_get_autocommit(db) == 0);
    }
    return null;
}

/// Another program applied a migration between the check and the
/// transaction: it was at work on the database, and is no server, which
/// would hold the lock.
fn changed_meanwhile() Refusal.Reason {
    return .{ .disk = .{
        .fault = .locked,
        .message = Message.init("its migrations changed while this server started"),
    } };
}

/// Why a statement of a migration, or its COMMIT, failed: the file's or
/// the disk's fault, or the statement's. A full disk is said with the
/// room a migration needs (`failure_write`).
fn failed_reason(db: *c.sqlite3) Refusal.Reason {
    const failure = failure_of(db, 0, 0);
    if (failure.reason == .statement) {
        if (disk_reason(db)) |reason| return reason;
    }
    return .{ .failed = failure };
}

fn record_insert(db: *c.sqlite3, migration: *const Migration, now_ms: i64) bool {
    var insert = Statement.init(db, record_insert_sql);
    defer insert.deinit();

    if (insert.code != c.SQLITE_OK) return false;
    var code = c.sqlite3_bind_int64(insert.stmt, 1, migration.number);
    assert(code == c.SQLITE_OK);
    insert.bind_text(2, migration.name);
    var digest: [digest_size]u8 = undefined;
    std.mem.writeInt(Digest, &digest, migration.digest, .big);
    code = c.sqlite3_bind_blob(insert.stmt, 3, &digest, digest_size, null);
    assert(code == c.SQLITE_OK);
    code = c.sqlite3_bind_int64(insert.stmt, 4, now_ms);
    assert(code == c.SQLITE_OK);
    const row = insert.step();
    assert(!row);
    return insert.code == c.SQLITE_OK;
}

// =====================================================================
// Settings
// =====================================================================

/// A setting of SQLite's the server's safety rests on.
pub const Setting = struct {
    name: [:0]const u8,
    /// As it is set.
    value: [:0]const u8,
    /// As SQLite answers when asked for it.
    answer: []const u8,
    /// For the refusal: what goes wrong without it, and what to do.
    why: []const u8,
    help: []const u8,
};

/// Every setting the adapter depends on, set at each start and read
/// back: SQLite says nothing of one it does not take (a PRAGMA it does
/// not know, `foreign_keys` inside a transaction), and answers a
/// refused `journal_mode` with the mode it kept, as a row.
///
/// The others it depends on are set by a call that says so
/// (`Storage.open`: the busy timeout, no checkpoint on close), or by
/// where they matter (`synchronous=FULL` around a migration).
///
/// `journal_mode` last: it is the one that writes to the file, so a
/// refusal of any of them leaves the database as it was.
pub const settings = [_]Setting{
    .{
        // No write to the disk at each commit: safe against a process
        // killed, not against a machine that loses power, on storage
        // that does not keep what it was given (a cloud's block
        // storage does). Measured: 30,574 to 37,099 requests a second
        // (+21%) at 128 connections.
        .name = "synchronous",
        .value = "NORMAL",
        .answer = "1",
        .why = "it says when a commit is on the disk, which a database is recovered by",
        .help = connection_help,
    },
    .{
        .name = "foreign_keys",
        .value = "ON",
        .answer = "1",
        .why = "without it a REFERENCES in schema.sql refuses nothing",
        .help = connection_help,
    },
    .{
        .name = "ignore_check_constraints",
        .value = "OFF",
        .answer = "0",
        .why = "with it a CHECK in schema.sql refuses nothing",
        .help = connection_help,
    },
    .{
        .name = "journal_mode",
        .value = "WAL",
        .answer = "wal",
        .why = "in any other mode a program that reads the database stops the server's " ++
            "writes, and a machine that loses power can leave the file damaged",
        .help = "SQLite's write-ahead log does not work on a network file system. Take the " ++
            "database to a folder on a disk of this machine: `kissly backup --data=<folder> " ++
            "shop.db`, then `kissly restore --as=<site|trial> --data=<new folder> shop.db`",
    },
};

/// Of the settings of a connection, which do not depend on the file.
const connection_help = "this server was built with an SQLite that cannot do it: build it with " ++
    "the one the framework carries, then start again";

/// Set every one of `settings` and read it back: null, or the first
/// SQLite did not take, with nothing in the file changed.
pub fn settings_set(db: *c.sqlite3) ?Refusal {
    // Inside one, SQLite takes none of them.
    assert(c.sqlite3_get_autocommit(db) != 0);
    inline for (&settings) |*setting| {
        const code = run(db, "PRAGMA " ++ setting.name ++ "=" ++ setting.value ++ ";");
        const message = Message.init(if (code == c.SQLITE_OK) "" else sqlite.error_message(db));
        if (code != c.SQLITE_OK) {
            if (disk_reason(db)) |reason| return .{ .reason = reason };
        }

        const kept = setting_read(db, setting);
        if (code != c.SQLITE_OK or !setting_holds(db, setting, kept.slice())) return .{
            .reason = .{ .setting = .{ .setting = setting, .kept = kept, .message = message } },
        };
    }
    settings_assert(db);
    return null;
}

/// Pair of `settings_set`: they still hold.
pub fn settings_assert(db: *c.sqlite3) void {
    inline for (&settings) |*setting| {
        const kept = setting_read(db, setting);
        assert(setting_holds(db, setting, kept.slice()));
    }
}

/// What SQLite answers for a setting; empty when it answers nothing.
fn setting_read(db: *c.sqlite3, comptime setting: *const Setting) Message {
    var read = Statement.init(db, "PRAGMA " ++ setting.name ++ ";");
    defer read.deinit();

    return Message.init(if (read.step()) read.bytes(0) else "");
}

fn setting_holds(db: *c.sqlite3, setting: *const Setting, kept: []const u8) bool {
    if (std.mem.eql(u8, kept, setting.answer)) return true;
    // A database in memory (the tests') has no file to log for. SQLite
    // names its file as empty.
    const file = c.sqlite3_db_filename(db, "main");
    const in_memory = file == null or file[0] == 0;
    return in_memory and std.mem.eql(u8, setting.name, "journal_mode") and
        std.mem.eql(u8, kept, "memory");
}

/// When a commit is on the disk (`settings`), and read it back.
fn synchronous_set(db: *c.sqlite3, comptime level: enum { normal, full }) void {
    assert(c.sqlite3_get_autocommit(db) != 0);
    const code = run(db, "PRAGMA synchronous=" ++ @tagName(level) ++ ";");
    assert(code == c.SQLITE_OK);

    var read = Statement.init(db, "PRAGMA synchronous;");
    defer read.deinit();

    const row = read.step();
    assert(row);
    assert(read.integer(0) == switch (level) {
        .normal => 1,
        .full => 2,
    });
}

/// Turn the check of foreign keys on or off, and read it back: the
/// statement says nothing when it does nothing, inside a transaction or
/// in an SQLite built without it.
pub fn foreign_keys_set(db: *c.sqlite3, on: bool) void {
    assert(c.sqlite3_get_autocommit(db) != 0);
    const code = run(db, if (on) "PRAGMA foreign_keys=ON;" else "PRAGMA foreign_keys=OFF;");
    assert(code == c.SQLITE_OK);
    assert(foreign_keys_read(db) == on);
}

pub fn foreign_keys_read(db: *c.sqlite3) bool {
    var read = Statement.init(db, "PRAGMA foreign_keys;");
    defer read.deinit();

    const row = read.step();
    assert(row);
    return read.integer(0) == 1;
}

// =====================================================================
// Running a script
// =====================================================================

/// `build`: on databases in memory, where a statement that works only on
/// an empty table is looked for. `start`: on the database.
pub const Purpose = enum { build, start };

/// Run a script of the project's in the transaction that is open, and
/// check what it left: the transaction, the framework's names, the
/// foreign keys. Null when all of it holds.
pub fn script_apply(db: *c.sqlite3, sql: []const u8, purpose: Purpose) ?Refusal.Reason {
    assert(c.sqlite3_get_autocommit(db) == 0);
    assert(!own_statement);
    // Installed for the script only. `Storage.ready` installs the
    // server's own after the last migration.
    var code = c.sqlite3_set_authorizer(db, authorize, null);
    assert(code == c.SQLITE_OK);
    defer {
        code = c.sqlite3_set_authorizer(db, null, null);
        assert(code == c.SQLITE_OK);
    }

    const reserved_before = reserved_count(db);
    if (script_run(db, sql, purpose)) |failure| {
        if (failure.reason == .statement) {
            if (disk_reason(db)) |reason| return reason;
        }
        return .{ .failed = failure };
    }
    assert(c.sqlite3_get_autocommit(db) == 0);
    if (reserved_count(db) != reserved_before) return .{ .failed = .{
        .reason = .reserved_name,
        .line = 0,
        .offset = 0,
        .message = Message.init("a table was renamed to a name that begins with " ++
            protocol.table_name_reserved_prefix),
    } };
    return foreign_keys_check(db);
}

/// The objects whose name is the framework's.
fn reserved_count(db: *c.sqlite3) i64 {
    var count = Statement.init(db, "SELECT count(*) FROM sqlite_master " ++
        "WHERE name LIKE 'framework\\_%' ESCAPE '\\';");
    defer count.deinit();

    const row = count.step();
    assert(row);
    return count.integer(0);
}

/// The script's statements, one after the other, so that a failure has a
/// line. The first that fails ends it.
fn script_run(db: *c.sqlite3, sql: []const u8, purpose: Purpose) ?ScriptFailure {
    assert(sql.len <= file_size_max);
    var offset: usize = 0;
    // Each pass goes on by a byte or more.
    while (offset < sql.len) {
        var stmt: ?*c.sqlite3_stmt = null;
        var tail: [*c]const u8 = null;
        altered_table = .{};
        const prepared = c.sqlite3_prepare_v2(
            db,
            sql.ptr + offset,
            @intCast(sql.len - offset),
            &stmt,
            &tail,
        );
        const begin = offset + blank_size(sql[offset..]);
        if (prepared != c.SQLITE_OK) {
            const within = c.sqlite3_error_offset(db);
            const at = if (within < 0) begin else offset + @as(usize, @intCast(within));
            return failure_of(db, line_of(sql, at), at);
        }
        const next = @intFromPtr(tail) - @intFromPtr(sql.ptr);
        if (next <= offset) return .{
            .reason = .statement,
            .line = line_of(sql, offset),
            .offset = @intCast(offset),
            .message = Message.init("the file holds a zero byte"),
        };
        assert(next <= sql.len);
        defer offset = next;

        const statement = stmt orelse continue; // Only a comment, or nothing.
        if (statement_run(db, statement, sql[offset..next], purpose)) |failure| {
            var result = failure;
            result.line = line_of(sql, begin);
            result.offset = @intCast(begin);
            return result;
        }
        stop(.statement_run);
    }
    return null;
}

/// Step one statement to its end and finalize it.
fn statement_run(
    db: *c.sqlite3,
    stmt: *c.sqlite3_stmt,
    text: []const u8,
    purpose: Purpose,
) ?ScriptFailure {
    const altered = altered_table;
    var columns_before: i64 = 0;
    if (purpose == .build and altered.len > 0) {
        if (empty_table_needed(db, text)) |message| {
            _ = c.sqlite3_finalize(stmt);
            return .{ .reason = .needs_empty_table, .line = 0, .offset = 0, .message = message };
        }
        columns_before = columns_count(db, altered.slice());
    }
    while (c.sqlite3_step(stmt) == c.SQLITE_ROW) {}
    // The step's own code and message.
    if (c.sqlite3_finalize(stmt) != c.SQLITE_OK) {
        return failure_of(db, 0, 0);
    }
    // The authorizer denies every statement that ends it.
    assert(c.sqlite3_get_autocommit(db) == 0);
    if (purpose == .build and altered.len > 0) {
        if (columns_count(db, altered.slice()) > columns_before and
            reference_defaulted(db, altered.slice()))
        {
            return .{
                .reason = .needs_empty_table,
                .line = 0,
                .offset = 0,
                .message = Message.init("Cannot add a REFERENCES column with non-NULL default " ++
                    "value"),
            };
        }
    }
    return null;
}

/// What SQLite would refuse the ALTER TABLE for if the table had a row,
/// or null. SQLite compiles that refusal into the statement's program,
/// to be raised at the first row, so the program is asked and none of
/// its rules is written here: a NOT NULL column with no default, a
/// default that is no constant (the clock, an expression), a STORED
/// generated column.
fn empty_table_needed(db: *c.sqlite3, alter: []const u8) ?Message {
    const explain = "EXPLAIN ";
    // The statement is a developer's ALTER TABLE; one longer than this
    // is not looked at here and is the database's to refuse.
    var buffer: [16 * 1024]u8 = undefined;
    if (explain.len + alter.len > buffer.len) return null;
    stdx.copy_disjoint(.exact, u8, buffer[0..explain.len], explain);
    stdx.copy_disjoint(.exact, u8, buffer[explain.len..][0..alter.len], alter);

    var program = Statement.init(db, buffer[0 .. explain.len + alter.len]);
    defer program.deinit();

    // addr, opcode, p1, p2, p3, p4, p5, comment.
    const p4 = 5;
    while (program.step()) {
        const text = program.bytes(p4);
        if (std.ascii.startsWithIgnoreCase(text, "cannot add a")) return Message.init(text);
    }
    return null;
}

fn columns_count(db: *c.sqlite3, table: []const u8) i64 {
    var count = Statement.init(db, "SELECT count(*) FROM pragma_table_xinfo(?1);");
    defer count.deinit();

    count.bind_text(1, table);
    const row = count.step();
    assert(row);
    return count.integer(0);
}

/// The table's last column has a REFERENCES and a default that is not
/// NULL: given to every row there is, it names a row that may not be.
/// SQLite refuses it only while foreign keys are checked, and a
/// migration runs with them off.
fn reference_defaulted(db: *c.sqlite3, table: []const u8) bool {
    var found = Statement.init(db, "SELECT count(*) FROM pragma_table_xinfo(?1) x " ++
        "JOIN pragma_foreign_key_list(?1) f ON f.\"from\" = x.name COLLATE NOCASE " ++
        "WHERE x.cid = (SELECT max(cid) FROM pragma_table_xinfo(?1)) " ++
        "AND upper(x.dflt_value) != 'NULL';");
    defer found.deinit();

    found.bind_text(1, table);
    const row = found.step();
    assert(row);
    return found.integer(0) > 0;
}

/// The connection's last error as a failure. Called before anything else
/// is asked of the connection.
fn failure_of(db: *c.sqlite3, line: u32, offset: usize) ScriptFailure {
    const code = c.sqlite3_errcode(db);
    assert(code != c.SQLITE_OK);
    return .{
        .reason = switch (code & 0xff) {
            c.SQLITE_CONSTRAINT => .constraint,
            c.SQLITE_AUTH => .denied,
            else => if (sqlite.fault_of(db) == .disk_full) .disk_full else .statement,
        },
        .line = line,
        .offset = @intCast(offset),
        .message = Message.init(sqlite.error_message(db)),
    };
}

/// The white space and comments the text begins with.
pub fn blank_size(sql: []const u8) usize {
    var position: usize = 0;
    while (position < sql.len) {
        const rest = sql[position..];
        if (std.ascii.isWhitespace(rest[0])) {
            position += 1;
        } else if (std.mem.startsWith(u8, rest, "--")) {
            position += std.mem.indexOfScalar(u8, rest, '\n') orelse rest.len;
        } else if (std.mem.startsWith(u8, rest, "/*")) {
            const end = std.mem.indexOfPos(u8, rest, 2, "*/") orelse return sql.len;
            position += end + 2;
        } else break;
    }
    assert(position <= sql.len);
    return position;
}

/// Whether the first statement of `sql` writes the function or operator
/// `name`, outside its strings and comments. A name in quotes counts.
fn statement_calls(sql: []const u8, name: []const u8) bool {
    assert(name.len > 0);
    const word = identifier_byte(name[0]);
    var position: usize = 0;
    while (position < sql.len) {
        position += blank_size(sql[position..]);
        const rest = sql[position..];
        if (rest.len == 0 or rest[0] == ';') return false;
        if (rest[0] == '\'') {
            // A quote written twice ends one string and begins another.
            const end = std.mem.indexOfScalarPos(u8, rest, 1, '\'') orelse return false;
            position += end + 1;
            continue;
        }
        var size: usize = 0;
        while (size < rest.len and identifier_byte(rest[size])) size += 1;
        if (word) {
            if (std.ascii.eqlIgnoreCase(rest[0..size], name)) return true;
        } else {
            if (std.mem.startsWith(u8, rest, name)) return true;
        }
        position += @max(size, 1);
    }
    return false;
}

fn identifier_byte(byte: u8) bool {
    return std.ascii.isAlphanumeric(byte) or byte == '_' or byte == '$' or byte >= 0x80;
}

fn line_of(sql: []const u8, offset: usize) u32 {
    assert(offset <= sql.len);
    return @intCast(1 + std.mem.count(u8, sql[0..offset], "\n"));
}
