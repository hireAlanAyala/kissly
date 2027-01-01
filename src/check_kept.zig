//! Rows kept from before a rule changed, which a test begins from
//! (`docs/internal/decision-test-format.md`):
//!
//!     test: a booking made in January keeps January's terms
//!
//!     from kept/0001_january.sql
//!     at 2026-02-28 12:00
//!
//! `tests/kept/0001_january.sql` holds INSERTs of written values, as the
//! tables were after migration 1. `check` makes the test's database by
//! the migrations up to that one, puts the rows in, and applies every
//! later migration to them, as a server's start does on a real database
//! (`dte/migrations.zig`, `migrate_kept`): once for a file, and each test
//! that begins from it is given a copy (`check_made.zig`). So a migration that
//! gives an old row the wrong value, or does not run on it, is found by
//! the test, and not by the first start after a deploy.
//!
//! Here: what is refused of a `from` and of its file before any test
//! runs (`Files`), what is said of a later migration that fails on the
//! rows (`failed_write`), and the writer of such a file, from the
//! database a test left (`rows_write`, `kissly check --keep=<file>`).
//!
//! The file is a person's to edit: any bytes. It is bounded, checked as
//! text, and run under an authorizer that lets through INSERTs of
//! written values into the project's tables and nothing else. A file
//! with a mistake is refused whole, with the line, and no test that
//! begins from it runs.
//!
//! Knows no project: it is given the project's migrations.

const std = @import("std");
const command_error = @import("command_error.zig");
const assert = std.debug.assert;

const build_diagnostic = @import("build_diagnostic.zig");
const check_made = @import("check_made.zig");
const check_refusal = @import("check_refusal.zig");
const check_steps = @import("check_steps.zig");
const migrations = @import("dte/migrations.zig");
const sqlite = @import("dte/sqlite.zig");
const stdx = @import("stdx");
const c = sqlite.c;

/// A database of no project: its tables are the schema's that is given.
const MemoryStorage = @import("dte/storage.zig").SqliteStorageType(null);

const Refusals = check_refusal.Refusals;
const Schema = migrations.Schema;
const Word = check_steps.Word;

/// The most bytes of a file of kept rows. What it bounds: what is read
/// into memory for the tests that begin from it, and the text SQLite is
/// given in one transaction. Why this number:
/// a migration's own limit (`migrations.file_size_max`), since the file
/// is run where one is; the rows of a test are those its steps made, at
/// most 1,000 steps, and the booking application's file is under 1 KiB.
/// A larger one is refused with its name: it is a table's whole content,
/// which a backup under `dev` is for. Who checks: `rows_check`;
/// `rows_write` refuses to write one.
pub const file_size_max = migrations.file_size_max;

/// The most kept files of one run of `check`. What it bounds: the
/// databases made in memory before any test runs, one for each file.
/// Why this number: a file for each test there may be
/// (`check_steps.tests_max`). More cannot be named.
pub const files_max = check_steps.tests_max;

/// The most characters of what SQLite says that a label shows.
const message_shown_max = 200;

comptime {
    assert(check_steps.kept_label_size_max == migrations.label_size_max);
    assert(file_size_max <= check_steps.file_size_max);
}

/// A later migration that did not run on the kept rows.
pub const Failed = struct {
    /// Its number, from 1, and its file's name.
    number: u16,
    name: []const u8,
    /// The line of its file, or 0 when it is about no line.
    line: u32,
    /// What SQLite said, or which rows name no row.
    message: []const u8,
};

/// A file of kept rows, read and held to the project once, for every
/// test that begins from it.
pub const File = struct {
    /// From the project's folder: `tests/kept/0001_january.sql`.
    path: []const u8,
    content: []const u8,
    /// The migration its rows are of.
    number: u16,
    /// What is wrong in the file itself. Any, and no test begins from it.
    refusals: Refusals = .{},
    /// The rows are right, and a later migration fails on them: each
    /// test that begins from them fails, with this said.
    failed: ?Failed = null,
    /// The database of each test that begins from it, when nothing of the
    /// two is: open to the end of the program, as `check_kept.Files` is.
    made: ?check_made.Made = null,
};

/// The kept files the tests of one run begin from, each read once.
pub const Files = struct {
    arena: std.mem.Allocator,
    schema: *const Schema,
    items: std.ArrayListUnmanaged(*File) = .empty,

    /// The file the test at `test_path` begins from, by its `from`. Null
    /// when the test names none there is, which is then among the test's
    /// own `refusals`.
    pub fn take(
        files: *Files,
        test_path: []const u8,
        from: Word,
        refusals: *Refusals,
    ) !?*const File {
        assert(check_steps.kept_valid(from.text));
        const folder = std.fs.path.dirname(test_path) orelse ".";
        const path = try std.fs.path.join(files.arena, &.{ folder, from.text });
        for (files.items.items) |file| {
            if (std.mem.eql(u8, file.path, path)) return file;
        }
        const content = file_read(files.arena, path) catch |err| switch (err) {
            error.FileNotFound, error.IsDir, error.NotDir => null,
            else => return err,
        };
        if (!try from_check(files.arena, files.schema, path, from, content != null, refusals)) {
            return null;
        }
        // Each is a `from` of a test, of which there are as many at most.
        assert(files.items.items.len < files_max);
        const file = try files.arena.create(File);
        file.* = .{
            .path = path,
            .content = content.?,
            .number = check_steps.kept_number(from.text),
        };
        file.failed = try rows_make(
            files.arena,
            files.schema,
            file.number,
            file.path,
            file.content,
            &file.refusals,
            &file.made,
        );
        const right = file.refusals.total == 0 and file.failed == null;
        assert(right == (file.made != null));
        try files.items.append(files.arena, file);
        return file;
    }
};

/// The file, or as much of a longer one as shows that it is one.
fn file_read(arena: std.mem.Allocator, path: []const u8) ![]const u8 {
    const file = try std.fs.cwd().openFile(path, .{});
    defer file.close();

    const stat = try file.stat();
    if (stat.kind == .directory) return error.IsDir;
    const content = try arena.alloc(u8, @min(stat.size, file_size_max + 1));
    return content[0..try file.readAll(content)];
}

/// Whether a test's `from` names rows that can be put in: a file that is
/// there, of a migration the project has. What does not is added to the
/// test's `refusals`, at the `from`.
pub fn from_check(
    arena: std.mem.Allocator,
    schema: *const Schema,
    path: []const u8,
    from: Word,
    found: bool,
    refusals: *Refusals,
) !bool {
    assert(check_steps.kept_valid(from.text));
    const number = check_steps.kept_number(from.text);
    const count = schema.migrations.len;
    // The digits of its name, after `kept/`.
    const digits = from.part(check_steps.kept_folder.len, check_steps.kept_folder.len + 4);
    if (count == 0) {
        refusals.add(.from_migration, digits, "the project has no migration", "kept rows are " ++
            "rows of the project's tables: write `schema.sql` and `migrations/0001_initial.sql` " ++
            "first");
        return false;
    }
    if (number > count) {
        const newest = schema.migrations[count - 1].name;
        refusals.add(.from_migration, digits, try std.fmt.allocPrint(
            arena,
            "the newest migration is {s}",
            .{newest},
        ), try std.fmt.allocPrint(arena, "number the file by the migration its rows were " ++
            "made under, {s} at most: `from {s}{s}_...sql`", .{
            newest[0..4], check_steps.kept_folder, newest[0..4],
        }));
        return false;
    }
    if (!found) {
        refusals.add(.from_unknown, from, try std.fmt.allocPrint(
            arena,
            "there is no {s}",
            .{path},
        ), try std.fmt.allocPrint(arena, "write it from a test that makes the rows, on the " ++
            "code of that day: `kissly check --keep={s} tests/<a test>.test`. With that " ++
            "code gone, write its INSERTs by hand, as the tables were after migration {s}", .{
            path, schema.migrations[number - 1].name,
        }));
        return false;
    }
    return true;
}

/// Hold a kept file to the project: its text, then its rows put into a
/// database in memory as migration `number` left the tables, then every
/// later migration on them. What is wrong in the file is added to
/// `refusals`, whose places are the file's. A later migration that
/// failed is returned: the file is right then, and the migration is not.
pub fn rows_check(
    arena: std.mem.Allocator,
    schema: *const Schema,
    number: u16,
    path: []const u8,
    content: []const u8,
    refusals: *Refusals,
) !?Failed {
    var made: ?check_made.Made = null;
    defer if (made) |*found| found.deinit();

    return rows_make(arena, schema, number, path, content, refusals, &made);
}

/// `rows_check`, and the database it made, in `made`, when nothing was
/// wrong: what the tests that begin from the file are each given a copy
/// of. So the migrations run on the rows once, and not for each test.
fn rows_make(
    arena: std.mem.Allocator,
    schema: *const Schema,
    number: u16,
    path: []const u8,
    content: []const u8,
    refusals: *Refusals,
    made: *?check_made.Made,
) !?Failed {
    assert(made.* == null);
    assert(refusals.total == 0);
    assert(number >= 1);
    assert(number <= schema.migrations.len);
    if (content.len > file_size_max) {
        refusals.add(.limit, .{ .text = "", .at = 0 }, "a file over the limit", try std.fmt
            .allocPrint(arena, "a file of kept rows is at most {d} bytes: keep the rows a " ++
            "test makes, not a table's all", .{file_size_max}));
        return null;
    }
    if (check_steps.character_refused(content)) |at| {
        refusals.add(.character, .{ .text = content[at..][0..1], .at = @intCast(at) }, "this " ++
            "byte", "a file of kept rows is UTF-8 text. Write other bytes as a blob, " ++
            "`X'07'`, and a text that holds them as `CAST(X'07' AS TEXT)`");
        return null;
    }
    var storage = try MemoryStorage.open(":memory:");
    defer if (made.* == null) storage.deinit();

    if (migrations.settings_set(storage.db) != null) return error.DatabaseRefused;
    const kept: migrations.Kept = .{ .number = number, .sql = content };
    const refusal = migrations.migrate_kept(storage.db, schema, &.{}, &kept) orelse {
        made.* = try check_made.Made.take(storage.db, true);
        return null;
    };
    switch (refusal.stage) {
        // The build ran the migrations on a database with no row.
        .before => return error.DatabaseRefused,
        .rows => {
            const reason = &refusal.refusal.reason;
            try rows_refuse(arena, schema, number, path, content, reason, refusals);
            assert(refusals.total == 1);
            return null;
        },
        .after => {
            const applying = refusal.refusal.applying orelse return error.DatabaseRefused;
            assert(applying > number);
            assert(applying <= schema.migrations.len);
            var failed: Failed = .{
                .number = applying,
                .name = schema.migrations[applying - 1].name,
                .line = 0,
                .message = "",
            };
            switch (refusal.refusal.reason) {
                .failed => |*failure| {
                    failed.line = failure.line;
                    failed.message = try arena.dupe(u8, failure.message.slice());
                },
                .foreign_keys => |*violations| {
                    failed.message = try violations_words(arena, violations, "after it");
                },
                else => return error.DatabaseRefused,
            }
            return failed;
        },
    }
}

/// What SQLite says of a statement that it cannot read as one.
const not_sql = [_][]const u8{ "syntax error", "unrecognized token", "incomplete input" };

fn rows_refuse(
    arena: std.mem.Allocator,
    schema: *const Schema,
    number: u16,
    path: []const u8,
    content: []const u8,
    reason: *const migrations.Refusal.Reason,
    refusals: *Refusals,
) !void {
    const migration = schema.migrations[number - 1].name;
    const help_row = try std.fmt.allocPrint(arena, "write the row as the tables took it after " ++
        "migrations/{s}, or number the file by the migration its rows are of", .{migration});
    switch (reason.*) {
        .failed => |*failure| {
            const message = failure.message.slice();
            const statement = statement_at(content, failure.offset);
            const no_row = failure.reason == .denied or for (not_sql) |words| {
                if (std.mem.indexOf(u8, message, words) != null) break true;
            } else false;
            const label = try arena.dupe(u8, message[0..@min(message.len, message_shown_max)]);
            if (no_row) {
                refusals.add(.kept_statement, statement, label, try std.fmt.allocPrint(
                    arena,
                    "write each row as one statement, every value written out: `INSERT INTO " ++
                        "bookings (id, paid_cents) VALUES ('5f0c', 8000);`. Or have it " ++
                        "written from a test: `kissly check --keep={s} tests/<a test>.test`",
                    .{path},
                ));
            } else {
                refusals.add(.kept_row, statement, label, help_row);
            }
        },
        .foreign_keys => |*violations| refusals.add(
            .kept_row,
            statement_at(content, 0),
            try violations_words(arena, violations, "in this file"),
            "add the row it names to the file, or take this one out",
        ),
        // The disk, of a database in memory.
        else => return error.DatabaseRefused,
    }
}

/// The statement that begins at `offset`, to the end of its first line:
/// what a refusal's caret is under.
fn statement_at(content: []const u8, offset: u32) Word {
    assert(offset <= content.len);
    const begin = offset + migrations.blank_size(content[offset..]);
    const start = if (begin < content.len) begin else offset;
    const line_end = std.mem.indexOfScalarPos(u8, content, start, '\n') orelse content.len;
    const text = std.mem.trimRight(u8, content[start..line_end], " \t\r");
    return .{ .text = text, .at = @intCast(start) };
}

/// `a row of bookings names no row of people (rowid 2) in this file`.
fn violations_words(
    arena: std.mem.Allocator,
    violations: *const migrations.Violations,
    where: []const u8,
) ![]const u8 {
    assert(violations.groups_count > 0);
    var words: std.ArrayListUnmanaged(u8) = .empty;
    const writer = words.writer(arena);
    for (violations.groups[0..violations.groups_count], 0..) |*group, index| {
        if (index > 0) try writer.writeAll("; ");
        try writer.print("{d} {s} of {s} {s} no row of {s}", .{
            group.rows,
            build_diagnostic.plural(@intCast(@min(group.rows, 2)), "row", "rows"),
            group.table.slice(),
            build_diagnostic.plural(@intCast(@min(group.rows, 2)), "names", "name"),
            group.parent.slice(),
        });
        if (group.rowids[0]) |rowid| try writer.print(" (rowid {d})", .{rowid});
    }
    try writer.print(" {s}", .{where});
    return words.items;
}

/// Say that a test failed because a migration does not run on the rows
/// it begins from: in the shape of every failed test (`check_failure.zig`),
/// at its `from`.
pub fn failed_write(
    writer: anytype,
    file: build_diagnostic.File,
    written: *const check_steps.Test,
    kept: *const File,
) !void {
    const from = written.from.?;
    const failed = &kept.failed.?;
    assert(from.end() <= file.content.len);
    const line = build_diagnostic.location(file.content, from.at).line;
    const gutter = build_diagnostic.line_number_width(line);
    try writer.writeAll("failed: ");
    try build_diagnostic.printable_write(writer, written.name.text, message_shown_max);
    try writer.writeAll("\n");
    // From its own line: the name above it was just said.
    const before = file.content[0..from.at];
    const line_start: u32 = if (std.mem.lastIndexOfScalar(u8, before, '\n')) |end|
        @intCast(end + 1)
    else
        0;
    try build_diagnostic.place_caret_from_write(writer, gutter, file, line_start, .{
        .start = from.at,
        .end = from.end(),
    });
    try writer.print("migration {s} does not run on these rows\n", .{failed.name});
    try build_diagnostic.gutter_write(writer, gutter);
    try writer.writeAll("\n");
    try build_diagnostic.gutter_note(writer, gutter, "said");
    try writer.print("migrations/{s}", .{failed.name});
    if (failed.line > 0) try writer.print(":{d}", .{failed.line});
    try writer.writeAll(": ");
    try build_diagnostic.printable_write(writer, failed.message, message_shown_max);
    try writer.writeAll("\n");
    try build_diagnostic.gutter_note(writer, gutter, "why");
    try writer.print("the rows of {s} are as migration {d} left the tables, and each later " ++
        "migration runs on them as on your real database: a server with such rows would not " ++
        "start\n", .{ kept.path, kept.number });
    try build_diagnostic.gutter_note(writer, gutter, "help");
    try writer.writeAll("correct the migration, so that it takes the rows there are. The " ++
        "rows were really made: changing the file would hide it\n\n");
}

// =====================================================================
// `check --keep`: the writer
// =====================================================================

/// Why `--keep` names no file that can be written, or null. `path` is as
/// the command gave it, from the project's folder.
pub fn keep_refused(
    arena: std.mem.Allocator,
    schema: *const Schema,
    path: []const u8,
) !?[]const u8 {
    const folder = "tests/";
    const count = schema.migrations.len;
    const example = if (count == 0) "0001" else schema.migrations[count - 1].name[0..4];
    const named = std.mem.startsWith(u8, path, folder) and
        check_steps.kept_valid(path[folder.len..]);
    if (!named) return try keep_said(arena, .keep_name, "`--keep` does not take `{s}`\n" ++
        "  = why: a test finds kept rows in tests/kept/, and their file's number says which " ++
        "migration they are of\n" ++
        "  = help: name it by the newest migration and what the rows are: " ++
        "`--keep=tests/kept/{s}_january.sql`\n", .{ path, example });
    if (count == 0) return try keep_said(arena, .keep_unmigrated, "the project has no " ++
        "migration\n" ++
        "  = why: kept rows are rows of the project's tables, as a migration left them\n" ++
        "  = help: write `schema.sql` and `migrations/0001_initial.sql` first\n", .{});
    const number = check_steps.kept_number(path[folder.len..]);
    if (number != count) return try keep_said(arena, .keep_number, "`--keep` writes rows of " ++
        "the newest migration, {s}, and `{s}` is numbered {d}\n" ++
        "  = why: the test runs on today's tables, so its rows are theirs. Numbered " ++
        "otherwise they would be put into tables they were never in\n" ++
        "  = help: `--keep=tests/kept/{s}{s}`. For rows of an earlier day, run this in a " ++
        "checkout of that day's commit\n", .{
        schema.migrations[count - 1].name,
        path,
        number,
        example,
        path[folder.len + check_steps.kept_folder.len + 4 ..],
    });
    return null;
}

fn keep_said(
    arena: std.mem.Allocator,
    comptime name: command_error.Name,
    comptime format: []const u8,
    args: anytype,
) ![]const u8 {
    var text = std.ArrayList(u8).init(arena);
    try command_error.write(text.writer(), name, format, args);
    return text.items;
}

/// What was written of a database.
pub const Written = struct {
    text: []const u8,
    rows: u32,
    tables: u32,
};

pub const WriteError = error{
    OutOfMemory,
    /// The tables could not be read: no test's fault.
    TableNotRead,
    /// The rows are more than a kept file holds (`file_size_max`).
    RowsTooMany,
};

/// The rows of every table of the project's in `db`, as a file of kept
/// rows: an INSERT for each row, in the order of the tables' names and
/// of each table's rowids, with its rowid, so that the same database
/// gives the same bytes and the file gives the same rows back. Not the
/// framework's own tables: a cookie, a worker that runs and a file that
/// was added are no rows of the project's.
pub fn rows_write(arena: std.mem.Allocator, db: *c.sqlite3, head: []const u8) WriteError!Written {
    var text: std.ArrayListUnmanaged(u8) = .empty;
    try text.appendSlice(arena, head);
    var written: Written = .{ .text = "", .rows = 0, .tables = 0 };
    // `wr`: WITHOUT ROWID. Views, virtual tables and their own tables
    // are other types.
    const tables = try prepare(db, "SELECT name, wr FROM pragma_table_list " ++
        "WHERE schema = 'main' AND type = 'table' AND name NOT LIKE 'sqlite\\_%' ESCAPE '\\' " ++
        "AND name NOT LIKE 'framework\\_%' ESCAPE '\\' ORDER BY name;");
    defer _ = c.sqlite3_finalize(tables);

    while (true) {
        const code = c.sqlite3_step(tables);
        if (code == c.SQLITE_DONE) break;
        if (code != c.SQLITE_ROW) return error.TableNotRead;
        const name = try arena.dupe(u8, column_bytes(tables, 0));
        const rows_before = written.rows;
        try table_write(arena, db, &text, name, c.sqlite3_column_int(tables, 1) != 0, &written);
        if (written.rows > rows_before) written.tables += 1;
        if (text.items.len > file_size_max) return error.RowsTooMany;
    }
    written.text = text.items;
    return written;
}

fn table_write(
    arena: std.mem.Allocator,
    db: *c.sqlite3,
    text: *std.ArrayListUnmanaged(u8),
    table: []const u8,
    without_rowid: bool,
    written: *Written,
) WriteError!void {
    // Not a generated column, which is the table's to compute (hidden 2
    // and 3), nor a virtual table's hidden one.
    const info = try prepare(db, "SELECT name FROM pragma_table_xinfo(?1) WHERE hidden = 0 " ++
        "ORDER BY cid;");
    defer _ = c.sqlite3_finalize(info);

    if (c.sqlite3_bind_text(info, 1, table.ptr, @intCast(table.len), null) != c.SQLITE_OK) {
        return error.TableNotRead;
    }
    var columns: std.ArrayListUnmanaged([]const u8) = .empty;
    // SQLite's three names for a row's rowid: a column of the table's
    // own may take one, and the next is the rowid's still.
    const rowid_names = [_][]const u8{ "rowid", "_rowid_", "oid" };
    var rowid_taken = [_]bool{without_rowid} ** rowid_names.len;
    while (true) {
        const code = c.sqlite3_step(info);
        if (code == c.SQLITE_DONE) break;
        if (code != c.SQLITE_ROW) return error.TableNotRead;
        const column = try arena.dupe(u8, column_bytes(info, 0));
        for (rowid_names, &rowid_taken) |name, *taken| {
            if (std.ascii.eqlIgnoreCase(column, name)) taken.* = true;
        }
        try columns.append(arena, column);
    }
    if (columns.items.len == 0) return error.TableNotRead;
    const rowid: ?[]const u8 = for (rowid_names, rowid_taken) |name, taken| {
        if (!taken) break name;
    } else null;

    var select: std.ArrayListUnmanaged(u8) = .empty;
    var insert: std.ArrayListUnmanaged(u8) = .empty;
    try select.appendSlice(arena, "SELECT ");
    try insert.appendSlice(arena, "INSERT INTO ");
    try name_write(arena, &insert, table);
    try insert.appendSlice(arena, " (");
    if (rowid) |name| {
        try select.writer(arena).print("{s}, quote({s}), ", .{ name, name });
        try insert.writer(arena).print("{s}, ", .{name});
    }
    for (columns.items, 0..) |column, index| {
        if (index > 0) try select.appendSlice(arena, ", ");
        if (index > 0) try insert.appendSlice(arena, ", ");
        try name_write(arena, &select, column);
        try select.appendSlice(arena, ", quote(");
        try name_write(arena, &select, column);
        try select.appendSlice(arena, ")");
        try name_write(arena, &insert, column);
    }
    try select.appendSlice(arena, " FROM ");
    try name_write(arena, &select, table);
    // By its rowids; a table that has none to name, by all it holds.
    try select.appendSlice(arena, " ORDER BY ");
    if (rowid) |name| {
        try select.appendSlice(arena, name);
    } else for (0..columns.items.len) |index| {
        try select.writer(arena).print("{s}{d}", .{ if (index > 0) ", " else "", index * 2 + 1 });
    }
    try select.appendSlice(arena, ";\x00");
    try insert.appendSlice(arena, ") VALUES (");

    const rows = try prepare(db, select.items[0 .. select.items.len - 1 :0]);
    defer _ = c.sqlite3_finalize(rows);

    const values: usize = columns.items.len + @intFromBool(rowid != null);
    assert(c.sqlite3_column_count(rows) == values * 2);
    while (true) {
        const code = c.sqlite3_step(rows);
        if (code == c.SQLITE_DONE) break;
        if (code != c.SQLITE_ROW) return error.TableNotRead;
        try text.appendSlice(arena, insert.items);
        for (0..values) |index| {
            if (index > 0) try text.appendSlice(arena, ", ");
            try value_write(arena, text, rows, @intCast(index * 2));
        }
        try text.appendSlice(arena, ");\n");
        written.rows += 1;
        if (text.items.len > file_size_max) return error.RowsTooMany;
    }
}

/// A value as SQLite writes it (`quote`), which is read back as the
/// same value: a number, a text in quotes, a blob as `X'...'`, NULL. A
/// text that a file of text cannot hold as it is (a control character,
/// a byte that is not UTF-8) is written by its bytes.
fn value_write(
    arena: std.mem.Allocator,
    text: *std.ArrayListUnmanaged(u8),
    rows: *c.sqlite3_stmt,
    column: c_int,
) error{OutOfMemory}!void {
    const kind = c.sqlite3_column_type(rows, column);
    // Read before `quote`'s text: SQLite may move the first for the second.
    const plain = kind != c.SQLITE_TEXT or text: {
        const bytes = column_bytes(rows, column);
        break :text check_steps.character_refused(bytes) == null and
            std.mem.indexOfAny(u8, bytes, "\r\x7f") == null;
    };
    if (plain) return text.appendSlice(arena, column_bytes(rows, column + 1));
    const bytes = column_bytes(rows, column);
    try text.writer(arena).print("CAST(X'{}' AS TEXT)", .{std.fmt.fmtSliceHexLower(bytes)});
}

/// A table's or a column's name as SQL reads it: as it is when it is a
/// plain word and no word of SQL's own, in quotes otherwise.
fn name_write(
    arena: std.mem.Allocator,
    text: *std.ArrayListUnmanaged(u8),
    name: []const u8,
) error{OutOfMemory}!void {
    const plain = name.len > 0 and !std.ascii.isDigit(name[0]) and for (name) |byte| {
        if (!std.ascii.isLower(byte) and !std.ascii.isDigit(byte) and byte != '_') break false;
    } else true;
    if (plain and c.sqlite3_keyword_check(name.ptr, @intCast(name.len)) == 0) {
        return text.appendSlice(arena, name);
    }
    try text.append(arena, '"');
    for (name) |byte| {
        if (byte == '"') try text.append(arena, '"');
        try text.append(arena, byte);
    }
    try text.append(arena, '"');
}

fn prepare(db: *c.sqlite3, sql: [:0]const u8) error{TableNotRead}!*c.sqlite3_stmt {
    var stmt: ?*c.sqlite3_stmt = null;
    if (c.sqlite3_prepare_v2(db, sql.ptr, -1, &stmt, null) != c.SQLITE_OK) {
        _ = c.sqlite3_finalize(stmt);
        return error.TableNotRead;
    }
    return stmt.?;
}

/// The column's bytes, until the next step or the next read of it.
fn column_bytes(stmt: *c.sqlite3_stmt, column: c_int) []const u8 {
    const pointer: ?[*]const u8 = @ptrCast(c.sqlite3_column_blob(stmt, column));
    const len: usize = @intCast(c.sqlite3_column_bytes(stmt, column));
    return (pointer orelse return "")[0..len];
}

// =====================================================================
// Tests
// =====================================================================

const testing = std.testing;

const test_tables_1 =
    \\CREATE TABLE people (id INTEGER PRIMARY KEY, email TEXT NOT NULL UNIQUE);
    \\CREATE TABLE bookings (
    \\  id TEXT PRIMARY KEY,
    \\  person INTEGER NOT NULL REFERENCES people(id),
    \\  paid_cents INTEGER NOT NULL CHECK (paid_cents >= 0),
    \\  note,
    \\  half_cents INTEGER GENERATED ALWAYS AS (paid_cents / 2) VIRTUAL
    \\);
    \\CREATE TABLE "order" ("group" TEXT, "a ""b" BLOB, rowid TEXT) STRICT;
    \\CREATE TABLE seats (room TEXT, seat INTEGER, PRIMARY KEY (room, seat)) WITHOUT ROWID;
    \\CREATE TABLE empty (id INTEGER PRIMARY KEY);
    \\CREATE VIEW paid AS SELECT id FROM bookings WHERE paid_cents > 0;
    \\
;
const test_tables_2 = "ALTER TABLE bookings ADD COLUMN terms INTEGER NOT NULL DEFAULT 1;\n";
const test_tables_3 = "CREATE UNIQUE INDEX bookings_paid ON bookings (paid_cents);\n";

const test_schema: Schema = schema: {
    @setEvalBranchQuota(1_000_000);
    const files = [_]migrations.Migration{
        .{ .number = 1, .name = "0001_initial.sql", .sql = test_tables_1, .digest = 0 },
        .{ .number = 2, .name = "0002_terms.sql", .sql = test_tables_2, .digest = 0 },
        .{ .number = 3, .name = "0003_one_price.sql", .sql = test_tables_3, .digest = 0 },
    };
    var list = files;
    for (&list) |*migration| migration.digest = migrations.digest_of(migration.sql);
    const final = list;
    const sql = test_tables_1 ++ test_tables_2 ++ test_tables_3;
    break :schema .{ .sql = sql, .digest = migrations.digest_of(sql), .migrations = &final };
};

fn test_execute(db: *c.sqlite3, sql: [:0]const u8) !void {
    if (c.sqlite3_exec(db, sql.ptr, null, null, null) == c.SQLITE_OK) return;
    std.debug.print("{s}\n", .{sqlite.error_message(db)});
    return error.TestUnexpectedResult;
}

/// What `check` says of a file of these rows, of migration `number`.
fn test_refusal(arena: std.mem.Allocator, number: u16, content: []const u8) ![]const u8 {
    var refusals: Refusals = .{};
    const path = "tests/kept/0001_january.sql";
    const failed = try rows_check(arena, &test_schema, number, path, content, &refusals);
    try testing.expect(failed == null);
    var said: std.ArrayListUnmanaged(u8) = .empty;
    try refusals.write(said.writer(arena), .{ .path = path, .content = content });
    return said.items;
}

test "kept rows: a file's mistake is said at its line, with what to write" {
    var arena_instance = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_instance.deinit();

    const arena = arena_instance.allocator();
    const ann = "INSERT INTO people VALUES (1, 'ann@example.com');\n";
    try testing.expectEqualStrings("", try test_refusal(arena, 1, ann));
    try testing.expectEqualStrings("error[kept_statement]: a file of kept rows holds what is " ++
        "no row\n" ++
        " --> tests/kept/0001_january.sql:2:1\n" ++
        "  |\n" ++
        "1 | INSERT INTO people VALUES (1, 'ann@example.com');\n" ++
        "2 | UPDATE people SET email = 'bob@example.com';\n" ++
        "  | ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ not an INSERT\n" ++
        "  |\n" ++
        "  = why: it holds rows as they were, each an INSERT of values written out, so that t" ++
        "he same file gives the same rows on every run\n" ++
        "  = help: write each row as one statement, every value written out: `INSERT INTO boo" ++
        "kings (id, paid_cents) VALUES ('5f0c', 8000);`. Or have it written from a test: `" ++
        "kissly check --keep=tests/kept/0001_january.sql tests/<a test>.test`\n" ++
        "\n", try test_refusal(arena, 1, ann ++ "UPDATE people SET email = 'bob@example.com';\n"));
    try testing.expectEqualStrings("error[kept_row]: a kept row is not one the tables of its " ++
        "day take\n" ++
        " --> tests/kept/0001_january.sql:3:1\n" ++
        "  |\n" ++
        "2 | -- Hers.\n" ++
        "3 | INSERT INTO bookings (id, person, paid_cents, terms)\n" ++
        "  | ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ table bookings has no colum" ++
        "n named terms\n" ++
        "  |\n" ++
        "  = why: the rows are put into the tables as the file's migration left them, under t" ++
        "he rules of that day: a row those refuse was never there\n" ++
        "  = help: write the row as the tables took it after migrations/0001_initial.sql, or " ++
        "number the file by the migration its rows are of\n" ++
        "\n", try test_refusal(arena, 1, ann ++ "-- Hers.\nINSERT INTO bookings (id, person, " ++
        "paid_cents, terms)\n  VALUES ('b1', 1, 8000, 2);\n"));
    // The same row, in a file of the migration that made the column.
    try testing.expectEqualStrings("", try test_refusal(arena, 2, ann ++
        "INSERT INTO bookings (id, person, paid_cents, terms) VALUES ('b1', 1, 8000, 2);\n"));

    const cases = [_]struct { []const u8, []const u8, []const u8 }{
        .{ "INSERT INTO bookings VALUES ('b1', 1, -1, NULL);", "error[kept_row]", "^ CHECK " ++
            "constraint failed: paid_cents >= 0\n" },
        .{ "INSERT INTO bookings VALUES ('b1', 2, 1, NULL);", "error[kept_row]", "^ 1 row of " ++
            "bookings names no row of people (rowid 1) in this file\n" },
        .{ "INSERT INTO people VALUES (2, random());", "error[kept_statement]", "^ calls " ++
            "`random`: a kept row holds its values written out\n" },
        .{ "INSERT INTO people VALUES (2 'bob');", "error[kept_statement]", ":2:30\n" },
        .{ "INSERT INTO people VALUES (2, 'bob", "error[kept_statement]", "unrecognized token" },
        .{ "INSERT INTO people VALUES (2, 'b\x07b');", "error[character]", ":2:33\n" },
        .{ "INSERT INTO people VALUES (2, '\xff');", "error[character]", "`CAST(X'07' AS TEXT)`" },
    };
    for (cases) |case| {
        const rows = try std.mem.concat(arena, u8, &.{ ann, case[0], "\n" });
        const said = try test_refusal(arena, 1, rows);
        errdefer std.debug.print("{s}\n", .{said});
        try testing.expect(std.mem.startsWith(u8, said, case[1]));
        try testing.expect(std.mem.indexOf(u8, said, case[2]) != null);
    }
    const large = try arena.alloc(u8, file_size_max + 1);
    @memset(large, ' ');
    try testing.expect(std.mem.indexOf(u8, try test_refusal(arena, 1, large), "a file of kept " ++
        "rows is at most 1048576 bytes") != null);
    stdx.copy_disjoint(.inexact, u8, large, ann);
    try testing.expectEqualStrings("", try test_refusal(arena, 1, large[0..file_size_max]));
}

test "kept rows: a `from` is held to the files there are and to the project's migrations" {
    var arena_instance = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_instance.deinit();

    const arena = arena_instance.allocator();
    const cases = [_]struct { []const u8, bool, ?check_refusal.Kind, []const u8 }{
        .{ "kept/0001_january.sql", true, null, "" },
        .{ "kept/0003_january.sql", true, null, "" },
        .{ "kept/0004_january.sql", true, .from_migration, "the newest migration is " ++
            "0003_one_price.sql" },
        .{ "kept/0004_january.sql", false, .from_migration, "`from kept/0003_...sql`" },
        .{ "kept/0002_january.sql", false, .from_unknown, "there is no tests/kept/" ++
            "0002_january.sql" },
        .{ "kept/0002_january.sql", false, .from_unknown, "`kissly check --keep=tests/kept/" ++
            "0002_january.sql tests/<a test>.test`" },
        .{ "kept/0002_january.sql", false, .from_unknown, "after migration 0002_terms.sql" },
    };
    for (cases) |case| {
        const text = try std.fmt.allocPrint(arena, "test: a\n\nfrom {s}\nat 2026-02-01 10:00\n", .{
            case[0],
        });
        var refusals: Refusals = .{};
        const written = (try check_steps.parse(arena, text, &refusals)).?;
        const path = try std.fs.path.join(arena, &.{ "tests", case[0] });
        const taken = try from_check(arena, &test_schema, path, written.from.?, case[1], &refusals);
        try testing.expectEqual(case[2] == null, taken);
        const kind = case[2] orelse {
            try testing.expectEqual(@as(u32, 0), refusals.total);
            continue;
        };
        try testing.expectEqual(kind, refusals.items.get(0).kind);
        var said: std.ArrayListUnmanaged(u8) = .empty;
        try refusals.write(said.writer(arena), .{ .path = "tests/a.test", .content = text });
        errdefer std.debug.print("{s}\n", .{said.items});
        try testing.expect(std.mem.indexOf(u8, said.items, case[3]) != null);
        try testing.expect(std.mem.indexOf(u8, said.items, "tests/a.test:3:") != null);
    }
    // A project with no table has no day to keep rows of.
    var refusals: Refusals = .{};
    const from: Word = .{ .text = "kept/0001_a.sql" };
    const empty = &Schema.empty;
    const path = "tests/kept/0001_a.sql";
    try testing.expect(!try from_check(arena, empty, path, from, true, &refusals));
    try testing.expectEqual(.from_migration, refusals.items.get(0).kind);
}

test "kept rows: a later migration that fails on the rows fails the test, at its `from`" {
    var arena_instance = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_instance.deinit();

    const arena = arena_instance.allocator();
    const content = "INSERT INTO people VALUES (1, 'ann@example.com');\n" ++
        "INSERT INTO bookings VALUES ('b1', 1, 8000, NULL), ('b2', 1, 8000, NULL);\n";
    var kept: File = .{ .path = "tests/kept/0001_january.sql", .content = content, .number = 1 };
    kept.failed = try rows_check(arena, &test_schema, 1, kept.path, content, &kept.refusals);
    try testing.expectEqual(@as(u32, 0), kept.refusals.total);
    const text = "test: a booking made in January keeps January's terms\n\n" ++
        "from kept/0001_january.sql\nat 2026-02-28 12:00\nann GET /\n    -> home ok\n";
    var refusals: Refusals = .{};
    const written = (try check_steps.parse(arena, text, &refusals)).?;
    var said: std.ArrayListUnmanaged(u8) = .empty;
    const file: build_diagnostic.File = .{ .path = "tests/old_terms.test", .content = text };
    try failed_write(said.writer(arena), file, &written, &kept);
    try testing.expectEqualStrings("failed: a booking made in January keeps January's terms\n" ++
        " --> tests/old_terms.test:3:6\n" ++
        "  |\n" ++
        "3 | from kept/0001_january.sql\n" ++
        "  |      ^^^^^^^^^^^^^^^^^^^^^ migration 0003_one_price.sql does not run on these ro" ++
        "ws\n" ++
        "  |\n" ++
        "  = said: migrations/0003_one_price.sql:1: UNIQUE constraint failed: bookings.paid_c" ++
        "ents\n" ++
        "  = why: the rows of tests/kept/0001_january.sql are as migration 1 left the tables," ++
        " and each later migration runs on them as on your real database: a server with such " ++
        "rows would not start\n" ++
        "  = help: correct the migration, so that it takes the rows there are. The rows were " ++
        "really made: changing the file would hide it\n" ++
        "\n", said.items);
    // Rows of the day the index came are held to it as rows: the file's.
    try testing.expect(std.mem.startsWith(
        u8,
        try test_refusal(arena, 3, "INSERT INTO people VALUES (1, 'a');\nINSERT INTO bookings " ++
            "VALUES ('b1', 1, 8000, NULL, 1), ('b2', 1, 8000, NULL, 1);\n"),
        "error[kept_row]",
    ));
}

test "kept rows: what is written of a database is read back as the same rows" {
    var arena_instance = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_instance.deinit();

    const arena = arena_instance.allocator();
    var refusals: Refusals = .{};
    const empty_path = "tests/kept/0001_empty.sql";
    var made_empty: ?check_made.Made = null;
    defer if (made_empty) |*made| made.deinit();

    const empty_failed =
        try rows_make(arena, &test_schema, 1, empty_path, "", &refusals, &made_empty);
    try testing.expect(empty_failed == null);
    var storage = try made_empty.?.storage(MemoryStorage);
    defer storage.deinit();

    // As the sqlite3 tool: the storage's own authorizer is a handler's.
    try testing.expectEqual(c.SQLITE_OK, c.sqlite3_set_authorizer(storage.db, null, null));
    try test_execute(storage.db,
        \\INSERT INTO people VALUES (7, 'ann@example.com'), (3, 'it''s "bob"');
        \\INSERT INTO bookings (rowid, id, person, paid_cents, note, terms) VALUES
        \\  (5, 'b1', 7, 8000, NULL, 1),
        \\  (2, 'b2', 3, 0, 1.5, 2),
        \\  (9, 'b3', 3, 1, X'00ff', 1),
        \\  (4, 'b4', 3, 2, 'two
        \\lines and more', 1),
        \\  (6, 'b5', 3, 3, CAST(X'61006207' AS TEXT), 1),
        \\  (8, 'b6', 3, 4, CAST(X'ff' AS TEXT), 1),
        \\  (1, 'b7', 3, 5, -9223372036854775808, 1),
        \\  (3, 'b8', 3, 6, 0.1, 1);
        \\INSERT INTO "order" VALUES ('g', X'', 'not a rowid');
        \\INSERT INTO seats VALUES ('b', 2), ('a', 9), ('b', 1);
    );
    const written = try rows_write(arena, storage.db, "-- Kept.\n");
    try testing.expectEqualStrings("-- Kept.\n" ++
        "INSERT INTO bookings (rowid, id, person, paid_cents, note, terms) VALUES (1, 'b7', 3" ++
        ", 5, -9223372036854775808, 1);\n" ++
        "INSERT INTO bookings (rowid, id, person, paid_cents, note, terms) VALUES (2, 'b2', 3" ++
        ", 0, 1.5, 2);\n" ++
        "INSERT INTO bookings (rowid, id, person, paid_cents, note, terms) VALUES (3, 'b8', 3" ++
        ", 6, 0.1, 1);\n" ++
        "INSERT INTO bookings (rowid, id, person, paid_cents, note, terms) VALUES (4, 'b4', 3" ++
        ", 2, 'two\n" ++
        "lines and more', 1);\n" ++
        "INSERT INTO bookings (rowid, id, person, paid_cents, note, terms) VALUES (5, 'b1', 7" ++
        ", 8000, NULL, 1);\n" ++
        "INSERT INTO bookings (rowid, id, person, paid_cents, note, terms) VALUES (6, 'b5', 3" ++
        ", 3, CAST(X'61006207' AS TEXT), 1);\n" ++
        "INSERT INTO bookings (rowid, id, person, paid_cents, note, terms) VALUES (8, 'b6', 3" ++
        ", 4, CAST(X'ff' AS TEXT), 1);\n" ++
        "INSERT INTO bookings (rowid, id, person, paid_cents, note, terms) VALUES (9, 'b3', 3" ++
        ", 1, X'00FF', 1);\n" ++
        "INSERT INTO \"order\" (_rowid_, \"group\", \"a \"\"b\", rowid) VALUES (1, 'g', X'', " ++
        "'not a rowid');\n" ++
        "INSERT INTO people (rowid, id, email) VALUES (3, 3, 'it''s \"bob\"');\n" ++
        "INSERT INTO people (rowid, id, email) VALUES (7, 7, 'ann@example.com');\n" ++
        "INSERT INTO seats (room, seat) VALUES ('a', 9);\n" ++
        "INSERT INTO seats (room, seat) VALUES ('b', 1);\n" ++
        "INSERT INTO seats (room, seat) VALUES ('b', 2);\n", written.text);
    try testing.expectEqual(@as(u32, 14), written.rows);
    try testing.expectEqual(@as(u32, 4), written.tables);

    // Read back as rows of the newest migration, and written again.
    const path = "tests/kept/0003_all.sql";
    var made_again: ?check_made.Made = null;
    defer if (made_again) |*made| made.deinit();

    const failed =
        try rows_make(arena, &test_schema, 3, path, written.text, &refusals, &made_again);
    try testing.expect(failed == null);
    try testing.expectEqual(@as(u32, 0), refusals.total);
    try testing.expect(made_again.?.kept);
    var again = try made_again.?.storage(MemoryStorage);
    defer again.deinit();

    try testing.expectEqual(c.SQLITE_OK, c.sqlite3_set_authorizer(again.db, null, null));
    try testing.expectEqualStrings(
        written.text,
        (try rows_write(arena, again.db, "-- Kept.\n")).text,
    );
    // More than a file holds is not written.
    try test_execute(again.db, "UPDATE bookings SET note = zeroblob(600000) WHERE id = 'b1';");
    try testing.expectError(error.RowsTooMany, rows_write(arena, again.db, ""));
}

test "kept rows: `--keep` takes a file of tests/kept/, numbered by the newest migration" {
    var arena_instance = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_instance.deinit();

    const arena = arena_instance.allocator();
    try testing.expect(try keep_refused(arena, &test_schema, "tests/kept/0003_march.sql") == null);
    const cases = [_]struct { []const u8, []const u8 }{
        .{ "tests/kept/0001_january.sql", "error[keep_number]: `--keep` writes rows of the " ++
            "newest migration, " ++
            "0003_one_price.sql, and `tests/kept/0001_january.sql` is numbered 1\n" },
        .{ "tests/kept/0001_january.sql", "`--keep=tests/kept/0003_january.sql`. For rows of " ++
            "an earlier day, run this in a checkout of that day's commit\n" },
        .{ "tests/kept/0004_may.sql", "is numbered 4\n" },
        .{ "kept/0003_march.sql", "error[keep_name]: `--keep` does not take " ++
            "`kept/0003_march.sql`\n" },
        .{ "tests/kept/march.sql", "`--keep=tests/kept/0003_january.sql`\n" },
        .{ "tests/kept/0003_March.sql", "error[keep_name]: `--keep` does not take" },
        .{ "tests/kept/more/0003_march.sql", "error[keep_name]: `--keep` does not take" },
        .{ "tests/kept/0003_march.txt", "error[keep_name]: `--keep` does not take" },
        .{ "", "error[keep_name]: `--keep` does not take ``\n" },
    };
    for (cases) |case| {
        const said = (try keep_refused(arena, &test_schema, case[0])).?;
        errdefer std.debug.print("{s}\n", .{said});
        try testing.expect(std.mem.indexOf(u8, said, case[1]) != null);
        try testing.expect(std.mem.indexOf(u8, said, "\n  = why: ") != null);
        try testing.expect(std.mem.endsWith(u8, said, "\n"));
    }
    try testing.expect(std.mem.startsWith(
        u8,
        (try keep_refused(arena, &Schema.empty, "tests/kept/0001_a.sql")).?,
        "error[keep_unmigrated]: the project has no migration\n",
    ));
}

test "kept rows: a kept file is named as a migration is numbered" {
    const names = [_][]const u8{
        "0001_a.sql",   "0000_a.sql",   "9999_january_2026.sql",        "001_a.sql",
        "0001_.sql",    "0001_A.sql",   "0001_a.SQL",                   "0001-a.sql",
        "0001_a",       "",             "0001_" ++ "a" ** 64 ++ ".sql",
        "0001_" ++ "a" ** 65 ++
            ".sql",
        "0001_a b.sql", "0001_a/b.sql",
        "../0001_a.sql",
    };
    for (names) |name| {
        var buffer: [128]u8 = undefined;
        const text = try std.fmt.bufPrint(&buffer, "kept/{s}", .{name});
        // But for 0000, which is no migration and is named as one.
        const numbered = migrations.name_valid(name) and migrations.name_number(name) > 0;
        try testing.expectEqual(numbered, check_steps.kept_valid(text));
        if (numbered) {
            try testing.expectEqual(migrations.name_number(name), check_steps.kept_number(text));
        }
        try testing.expect(!check_steps.kept_valid(name));
    }
}
