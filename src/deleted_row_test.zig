//! A row that an application deletes, or a text that an update replaces,
//! is written over in the database's file, and so is not copied into a
//! backup: the bytes of the files are searched for the text of one row.
//! A site is made, started on and backed up by the code the commands run.
//!
//! What is still left, each held here where it can be: SQLite's own log
//! keeps old pages until it writes over them or the server stops; and
//! the server's log of saves, a backup made before, and a stray copy of
//! a few rows, which SQLite can leave where it moved them from
//! (`docs/internal/decision-database.md`, "A deleted row").

const std = @import("std");
const testing = std.testing;
const stdx = @import("stdx");

const App = @import("app.zig");
const backup_command = @import("backup_command.zig");
const create_command = @import("create_command.zig");
const data_folder = @import("data_folder.zig");

/// Of a person, and nowhere else in any file of a site.
const person = "ann.example.7f3a@mail.test";

/// A text that fits on a page with other rows, and one that SQLite puts
/// on pages of its own: the two it treats apart when it deletes.
const Length = enum { short, long };

const Site = struct {
    arena_state: std.heap.ArenaAllocator,
    tmp: testing.TmpDir,
    data: []const u8,
    db: [:0]const u8,
    storage: App.Storage,

    fn init(site: *Site) !void {
        site.arena_state = std.heap.ArenaAllocator.init(testing.allocator);
        errdefer site.arena_state.deinit();
        site.tmp = testing.tmpDir(.{});
        errdefer site.tmp.cleanup();
        const root = try site.tmp.dir.realpathAlloc(site.arena(), ".");
        site.data = try std.fs.path.join(site.arena(), &.{ root, "shop" });
        const nowhere = std.io.null_writer.any();
        try create_command.create(site.arena(), nowhere, nowhere, site.data);
        site.db = try data_folder.database_path(site.arena(), site.data);
        // As a start does.
        site.storage = try App.Storage.open_existing(site.db, App.schema());
        errdefer site.storage.deinit();
        try testing.expectEqual(null, site.storage.check());
        try testing.expectEqual(null, site.storage.settings_begin());
        try testing.expectEqual(null, site.storage.migrate(&.{}));
        site.storage.ready();
    }

    /// The storage is the test's to close: what a stop does is looked at.
    fn deinit(site: *Site) void {
        site.tmp.cleanup();
        site.arena_state.deinit();
    }

    fn arena(site: *Site) std.mem.Allocator {
        return site.arena_state.allocator();
    }

    fn run(site: *Site, comptime sql: []const u8, args: anytype) !void {
        site.storage.script_execute(try std.fmt.allocPrintZ(site.arena(), sql, args));
    }

    /// Every save so far is in the database's own file.
    fn checkpoint(site: *Site) void {
        site.storage.script_execute_framework("PRAGMA wal_checkpoint(FULL);");
    }

    /// The person's row, among others.
    fn save(site: *Site, length: Length) !void {
        const repeated = switch (length) {
            .short => 1,
            .long => 20_000 / person.len,
        };
        for (0..20) |id| try site.run(
            "INSERT INTO products (id, name, description) VALUES " ++
                "(CAST(printf('%016d', {d}) AS BLOB), 'a lamp', '{s}');",
            .{ id, if (id == 10) try site.text(person, repeated) else "sold by the metre" },
        );
    }

    fn text(site: *Site, one: []const u8, count: usize) ![]const u8 {
        const bytes = try site.arena().alloc(u8, one.len * count);
        for (0..count) |index| {
            stdx.copy_disjoint(.exact, u8, bytes[index * one.len ..][0..one.len], one);
        }
        return bytes;
    }

    fn holds(site: *Site, path: []const u8) !bool {
        const bytes = try std.fs.cwd().readFileAlloc(site.arena(), path, 1 << 26);
        try testing.expect(bytes.len > 0);
        return std.mem.indexOf(u8, bytes, person) != null;
    }

    fn beside(site: *Site, suffix: []const u8) ![]const u8 {
        return std.mem.concat(site.arena(), u8, &.{ site.db, suffix });
    }

    fn backup(site: *Site, name: []const u8) ![]const u8 {
        const root = std.fs.path.dirname(site.data).?;
        const file = try std.fs.path.join(site.arena(), &.{ root, name });
        const nowhere = std.io.null_writer.any();
        try backup_command.backup(site.arena(), nowhere, nowhere, site.data, file);
        return file;
    }
};

/// What is done to the person's row.
const Change = enum {
    delete,
    update,

    fn do(change: Change, site: *Site) !void {
        const where = "WHERE id = CAST(printf('%016d', 10) AS BLOB);";
        switch (change) {
            .delete => try site.run("DELETE FROM products " ++ where, .{}),
            .update => try site.run("UPDATE products SET description = '' " ++ where, .{}),
        }
    }
};

test "a deleted row: written over in the file, so not in a backup, as is a replaced text" {
    for (std.enums.values(Length)) |length| for (std.enums.values(Change)) |change| {
        errdefer std.debug.print("{s}, {s}\n", .{ @tagName(length), @tagName(change) });
        var site: Site = undefined;
        try site.init();
        defer site.deinit();

        try site.save(length);
        site.checkpoint();
        try testing.expect(try site.holds(site.db));
        const before = try site.backup("before.db");
        try testing.expect(try site.holds(before));

        try change.do(&site);
        // With the delete in SQLite's own log still.
        try testing.expect(!try site.holds(try site.backup("log.db")));
        site.checkpoint();
        try testing.expect(!try site.holds(site.db));
        try testing.expect(!try site.holds(try site.backup("after.db")));

        // What is left, and where: the older backup, and SQLite's own log
        // until the server stops, which ends the file.
        try testing.expect(try site.holds(before));
        try testing.expect(try site.holds(try site.beside("-wal")));
        site.storage.deinit();
        try testing.expectError(error.FileNotFound, site.holds(try site.beside("-wal")));
        try testing.expect(!try site.holds(site.db));
    };
}

// Why `secure_delete=ON`, and that the search finds what is there.
test "a deleted row: without the setting it stays, and with FAST a long text does" {
    const Kept = struct { setting: [:0]const u8, short: bool, long: bool };
    for ([_]Kept{
        .{ .setting = "PRAGMA secure_delete=OFF;", .short = true, .long = true },
        .{ .setting = "PRAGMA secure_delete=FAST;", .short = false, .long = true },
        .{ .setting = "PRAGMA secure_delete=ON;", .short = false, .long = false },
    }) |kept| for (std.enums.values(Length)) |length| {
        errdefer std.debug.print("{s} {s}\n", .{ kept.setting, @tagName(length) });
        var site: Site = undefined;
        try site.init();
        defer site.deinit();
        defer site.storage.deinit();

        site.storage.script_execute_framework(kept.setting);
        try site.save(length);
        site.checkpoint();
        try Change.delete.do(&site);
        site.checkpoint();
        const stays = switch (length) {
            .short => kept.short,
            .long => kept.long,
        };
        try testing.expectEqual(stays, try site.holds(site.db));
        try testing.expectEqual(stays, try site.holds(try site.backup("after.db")));
    };
}
