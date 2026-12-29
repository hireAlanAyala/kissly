//! What is saved is kept: the harm done to the files of a real server
//! while it saves, and backups and restores stopped at every step. A part
//! of the `integration_tests.zig` binary.
//!
//! What every test holds: each save that was answered is in the file that
//! the server's last words, or the refused start after it, name; and what
//! they say to do, done as it is written, has the site run again.

const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const stdx = @import("stdx");

const data = @import("integration_tests_data.zig");
const Site = data.Site;
const SmallDisk = data.SmallDisk;

/// The command a text gives, between backticks after `= help: `, as the
/// arguments of the program, with `file` for what the reader knows, and
/// `site` for the word when the text leaves it to the reader.
fn command_of(site: *Site, said: []const u8, file: ?[]const u8) ![]const []const u8 {
    errdefer std.debug.print("no command in:\n{s}\n", .{said});
    const begin = std.mem.lastIndexOf(u8, said, "`kissly restore ") orelse
        return error.TestUnexpectedResult;
    const text = said[begin + "`kissly ".len ..];
    const command = text[0..std.mem.indexOfScalar(u8, text, '`').?];
    const named = try std.mem.replaceOwned(
        u8,
        site.arena(),
        command,
        "<your backup>",
        file orelse "<none>",
    );
    // Where the text cannot know what the database is, it leaves the word
    // to the reader, and the reader here says the site.
    const whole = try std.mem.replaceOwned(
        u8,
        site.arena(),
        named,
        "--as=<site|trial>",
        "--as=site",
    );
    var arguments = std.ArrayListUnmanaged([]const u8).empty;
    var words = std.mem.tokenizeScalar(u8, whole, ' ');
    while (words.next()) |word| try arguments.append(site.arena(), word);
    return arguments.items;
}

/// Do what a refused start says, once, and serve.
fn cured(site: *Site, file: ?[]const u8) !void {
    const said = try site.start_said(&.{}) orelse return error.TestUnexpectedResult;
    _ = try site.expect_run(try command_of(site, said, file), 0);
    try site.start(&.{});
}

fn data_argument(site: *Site, folder: []const u8) ![]const u8 {
    return std.fmt.allocPrint(site.arena(), "--data={s}", .{folder});
}

/// The one name in the folder that begins so.
fn name_find(site: *Site, prefix: []const u8) ![]const u8 {
    var dir = try std.fs.cwd().openDir(try site.path("."), .{ .iterate = true });
    defer dir.close();

    var found: ?[]const u8 = null;
    var iterator = dir.iterate();
    while (try iterator.next()) |entry| {
        if (!std.mem.startsWith(u8, entry.name, prefix)) continue;
        try testing.expectEqual(null, found);
        found = try site.arena().dupe(u8, entry.name);
    }
    return found orelse error.FileNotFound;
}

/// Save until the server answers no more. Every one it answered counts.
fn save_until_refused(site: *Site) !void {
    // It looks a hundred times in a second.
    var timer = try std.time.Timer.start();
    while (timer.read() < 10 * std.time.ns_per_s) {
        const saved = site.save() catch return;
        try testing.expect(saved);
    }
    std.debug.print("the server saved on\n", .{});
    return error.TestUnexpectedResult;
}

const Harm = enum {
    delete_database,
    delete_wal,
    delete_shm,
    delete_folder,
    rename_database,
    rename_folder,
    replace_database,
    replace_folder,

    fn do(harm: Harm, site: *Site) !void {
        const cwd = std.fs.cwd();
        const db = try site.path("site.db");
        const aside = try std.mem.concat(site.arena(), u8, &.{ site.folder, "-aside" });
        switch (harm) {
            .delete_database => try cwd.deleteFile(db),
            .delete_wal => try cwd.deleteFile(try site.path("site.db-wal")),
            .delete_shm => try cwd.deleteFile(try site.path("site.db-shm")),
            .delete_folder => try cwd.deleteTree(site.folder),
            .rename_database => try cwd.rename(db, try site.path("moved.db")),
            .rename_folder => try cwd.rename(site.folder, aside),
            .replace_database => {
                const other = try site.path("other");
                try cwd.copyFile(db, cwd, other, .{});
                try cwd.rename(other, db);
            },
            .replace_folder => {
                try cwd.rename(site.folder, aside);
                try cwd.makePath(site.folder);
                try cwd.copyFile(try std.fs.path.join(
                    site.arena(),
                    &.{ aside, "site.db" },
                ), cwd, db, .{});
            },
        }
    }

    /// The file it names, and what of it. Null for a folder: whichever of
    /// the three it looks at first.
    fn words(harm: Harm) ?[]const u8 {
        return switch (harm) {
            .delete_database, .rename_database => "site.db was deleted or moved",
            .delete_wal => "site.db-wal was deleted or moved",
            .delete_shm => "site.db-shm was deleted or moved",
            .replace_database => "site.db was replaced by another file",
            .delete_folder, .rename_folder, .replace_folder => null,
        };
    }
};

test "keep: a server that loses its files writes every save to one it names, and a start says it" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    for (std.enums.values(Harm)) |harm| {
        errdefer std.debug.print("{s}\n", .{@tagName(harm)});
        var site: Site = undefined;
        try site.init_empty(null);
        defer site.deinit();

        site.folder = try site.path("shop");
        _ = try site.expect_run(&.{ "create", try site.data_flag() }, 0);
        try site.start(&.{});
        try site.save_many(20);
        try harm.do(&site);
        try save_until_refused(&site);
        const said = try site.ended();

        const rescued = try site.path(try name_find(&site, "site.db.rescued-"));
        const file = harm.words() orelse "site.db-shm was deleted or moved";
        try testing.expectEqualStrings(try replace(&site, "warning: $DATA/$FILE while the " ++
            "server ran on it. The server answers nothing more, and writes every save to a new " ++
            "file in $DATA. Do not kill it: it has the only copy\n" ++
            "error[database_lost]: $DATA/$FILE while the server ran on it, so the server " ++
            "stopped\n" ++
            "  --> $RESCUED\n" ++
            "  = saved: every save it answered is in the file above (every worker had " ++
            "finished)\n" ++
            "  = why: what it saved from then on would have been in no file\n" ++
            "  = help: put it in its place, then start again: `kissly restore " ++
            "--as=<site|trial> " ++
            "--data=$DATA " ++
            "$RESCUED` (`site` when this database is the site from now on, `trial` for a copy " ++
            "to look at)\n", file, rescued), said);
        try testing.expectEqual(
            @as(u32, 0o600),
            (try std.fs.cwd().statFile(rescued)).mode & 0o777,
        );
        const refusal = try replace(&site, "error[saves_elsewhere]: what was saved in $DATA is " ++
            "in another file\n" ++
            "  --> $RESCUED\n" ++
            "  = saved: nothing was changed\n" ++
            "  = why: the database was deleted, moved or replaced while a server ran on it, and " ++
            "before it stopped the server wrote every save it had answered to that file\n" ++
            "  = help: put it in its place, then start again: `kissly restore " ++
            "--as=<site|trial> " ++
            "--data=$DATA " ++
            "$RESCUED` (`site` when this database is the site from now on, `trial` for a copy " ++
            "to look at)\n", file, rescued);
        try site.refused(&.{}, refusal);
        // A new, empty database is not made beside it either.
        try site.expect_refused(&.{ "create", try site.data_flag() }, refusal);
        try cured(&site, null);
        try site.saved_check();
        try site.save_many(1);
    }
}

fn replace(site: *Site, words: []const u8, file: []const u8, rescued: []const u8) ![]const u8 {
    const a = try std.mem.replaceOwned(u8, site.arena(), words, "$FILE", file);
    const b = try std.mem.replaceOwned(u8, site.arena(), a, "$DATA", site.folder);
    return std.mem.replaceOwned(u8, site.arena(), b, "$RESCUED", rescued);
}

test "keep: a database written over ends the server, and only a backup is named" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const harms = [_]struct { file: []const u8, copied_over: bool }{
        .{ .file = "site.db", .copied_over = false },
        .{ .file = "site.db", .copied_over = true },
        .{ .file = "site.db-wal", .copied_over = false },
    };
    for (harms) |harm| {
        errdefer std.debug.print("{s} {}\n", .{ harm.file, harm.copied_over });
        var site: Site = undefined;
        try site.init_empty(null);
        defer site.deinit();

        const backup = try site.path("shop-backup.db");
        site.folder = try site.path("shop");
        _ = try site.expect_run(&.{ "create", try site.data_flag() }, 0);
        try site.start(&.{});
        try site.save_many(20);
        const argument = try data_argument(&site, site.folder);
        _ = try site.expect_run(&.{ "backup", argument, backup }, 0);
        // More, and all in the database's own file: larger than the backup.
        try site.save_many(600);
        try site.kill();
        try site.start(&.{});
        const path = try site.path(harm.file);
        const over = try std.fs.cwd().openFile(path, .{ .mode = .read_write });
        const content = if (harm.copied_over)
            try std.fs.cwd().readFileAlloc(site.arena(), backup, 1 << 30)
        else
            "";
        try testing.expect(harm.file.len > "site.db".len or
            content.len < (try over.stat()).size);
        try testing.expect(try site.save());
        // As `cp` does it: cut, and then written.
        try over.setEndPos(0);
        try over.writeAll(content);
        over.close();
        const said = try site.ended();
        const words = "error[database_lost]: $DATA/$FILE was written over or cut while the " ++
            "server ran on it, so the server stopped\n" ++
            "  = saved: nobody has what was in it, so no copy was made\n" ++
            "  = why: another program put its bytes into the file, or cut it\n" ++
            "  = help: " ++ data.backup_words ++ "\n";
        try testing.expectEqualStrings(try replace(&site, words, harm.file, ""), said);
        try site.refused(&.{}, "error[database_overwritten]: the database of $DATA was " ++
            "written over while a server " ++
            "ran on it\n" ++
            "  = saved: nothing was changed\n" ++
            "  = why: another program put its bytes into site.db, or cut it or its -wal. " ++
            "What it holds now is not what was saved, and nobody has the rest\n" ++
            "  = help: " ++ data.backup_words ++ "\n");
        try cured(&site, backup);
        site.saved_count = 20;
        try site.saved_check();
        try site.save_many(1);
    }
}

test "keep: SQLite's index of the -wal cut away loses no save" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    var site: Site = undefined;
    try site.init(null);
    defer site.deinit();

    try site.start(&.{});
    try site.save_many(20);
    const shm = try std.fs.cwd().openFile(try site.path("site.db-shm"), .{
        .mode = .read_write,
    });
    defer shm.close();

    try shm.setEndPos(0);
    // SQLite has it mapped: a server that reads it before it looks ends by
    // the fault. Either way the next start has every save.
    var server = site.server.?;
    site.server = null;
    const said = try site.said_until_end(&server);
    if (try server.wait() == .Exited) {
        try testing.expect(std.mem.endsWith(u8, said, try replace(&site, "\nerror" ++
            "[database_lost]: $DATA/site.db-shm was written over or cut while the server " ++
            "ran on it, so the server stopped\n" ++
            "  = saved: every save is in the other files\n" ++
            "  = help: start it again\n", "", "")));
    }
    try site.start(&.{});
    try site.saved_check();
}

test "keep: a server asked to end as its files go writes them out first" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    var site: Site = undefined;
    try site.init(null);
    defer site.deinit();

    for (0..10) |_| {
        try site.start(&.{});
        try site.save_many(3);
        for ([_][]const u8{ "site.db", "site.db-wal", "site.db-shm" }) |name| {
            try std.fs.cwd().deleteFile(try site.path(name));
        }
        try std.posix.kill(site.server.?.id, std.posix.SIG.TERM);
        _ = try site.ended();
        try cured(&site, null);
        try site.saved_check();
        try site.kill();
        // Once more on a folder that holds the ones put aside before.
    }
}

test "keep: a development server that loses its files ends, and copies nothing" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    var site: Site = undefined;
    try site.init_empty(null);
    defer site.deinit();

    site.development = true;
    try site.start(&.{});
    try site.save_many(3);
    try std.fs.cwd().deleteFile(try site.path("site.db"));
    try testing.expectEqualStrings(try replace(&site, "error[database_lost]: $DATA/site.db " ++
        "was deleted or moved while the server ran on it, so the server stopped\n" ++
        "  = saved: nothing is kept of development data\n" ++
        "  = help: start it again\n", "", ""), try site.ended());
    try testing.expectError(error.FileNotFound, name_find(&site, "site.db.rescu"));
    // A new one, as `dev` does.
    try site.start(&.{});
    site.saved_count = 0;
    try site.save_many(1);
}

/// A disk of `size_kb` put over the site's folder while its server runs in
/// the same namespace: the database is gone, and there is little room.
const Covered = struct {
    site: Site,

    fn init(covered: *Covered, size_kb: u32) !void {
        const site = &covered.site;
        try site.init_empty(null);
        errdefer site.deinit();

        const scrap = try site.path("scrap");
        site.folder = try site.path("shop");
        try std.fs.cwd().makePath(scrap);
        try std.fs.cwd().makePath(site.folder);
        // The namespace, by a disk nobody uses.
        site.disk = try SmallDisk.init(site.arena(), scrap, 1);
        _ = try site.expect_run(&.{ "create", try site.data_flag() }, 0);
        try site.start(&.{});
        try site.save_many(300);
        const size = try std.fmt.allocPrint(site.arena(), "size={d}k", .{size_kb});
        try covered.run(&.{ "mount", "-t", "tmpfs", "-o", size, "none", site.folder });
        try save_until_refused(site);
    }

    fn run(covered: *Covered, arguments: []const []const u8) !void {
        const site = &covered.site;
        const result = try std.process.Child.run(.{
            .allocator = site.arena(),
            .argv = try std.mem.concat(site.arena(), []const u8, &.{
                &site.disk.?.prefix(), arguments,
            }),
        });
        errdefer std.debug.print("{s}\n", .{result.stderr});
        try testing.expectEqual(std.process.Child.Term{ .Exited = 0 }, result.term);
    }

    /// What the server says, until it has said `words`.
    fn expect_said(covered: *Covered, words: []const u8) !void {
        const site = &covered.site;
        const expected = try replace(site, words, "", "");
        var said: [64 * 1024]u8 = undefined;
        var size: usize = 0;
        errdefer std.debug.print("expected:\n{s}\nsaid:\n{s}\n", .{ expected, said[0..size] });
        while (std.mem.indexOf(u8, said[0..size], expected) == null) {
            const more = try Site.said_read(&site.server.?, said[size..]);
            if (more == 0) return error.TestUnexpectedResult;
            size += more;
        }
    }
};

const covered_words = "error[rescue_failed]: what was saved could not be written to a new " ++
    "file\n" ++
    "  = saved: this server has the only copy of it, and the database is gone\n" ++
    "  = cause: $DATA has no room: 1 MB are needed, and 0 MB are free\n" ++
    "  = why: ";
const covered_help = "\n  = help: make $DATA a folder it can write in, with room. It tries " ++
    "every 2 seconds, and ends when the copy is made\n";

test "keep: a server with no room for the copy stays, says so, and writes it when there is" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    var covered: Covered = undefined;
    try covered.init(64);
    defer covered.site.deinit();

    const site = &covered.site;
    try covered.expect_said(covered_words ++ "killing it (kill -9) loses the " ++
        "saves" ++ covered_help);
    // Asked to end, it does not, and says what would be lost.
    try std.posix.kill(site.server.?.id, std.posix.SIG.TERM);
    try covered.expect_said(covered_words ++ "it does not end now, as it was asked to: " ++
        "killing it (kill -9) loses the saves" ++ covered_help);
    // It has the folder: no other server, and no restore, takes it now.
    const busy = "error[rescue_running]: a server is still writing what was saved in $DATA to " ++
        "another file\n" ++
        "  = saved: nothing was changed\n" ++
        "  = why: the database was deleted, moved or replaced while it ran\n" ++
        "  = help: wait for it to end, and do not kill it: it has the only copy. What it says " ++
        "then names the file\n";
    const said_busy = try site.expect_run(&.{
        "start", "--development", "--port=0", try data_argument(site, site.folder),
    }, 1);
    try testing.expectEqualStrings(try replace(site, busy, "", ""), said_busy);

    // The small disk goes, and the folder is the one it was.
    try covered.run(&.{ "umount", "-l", site.folder });
    _ = try site.ended();
    try cured(site, null);
    try site.saved_check();
}

test "keep: a server killed while it waits for room is said by the next start" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    var covered: Covered = undefined;
    try covered.init(64);
    defer covered.site.deinit();

    const site = &covered.site;
    try covered.expect_said(covered_words);
    try site.kill();
    site.development = true;
    const words = "error[rescue_stopped]: a server lost the database of $DATA, and was killed " ++
        "while it wrote what was saved to another file\n" ++
        "  = saved: nothing was changed\n" ++
        "  = why: the database was deleted, moved or replaced under it. The copy is not whole, " ++
        "so saves of the time since your last backup may be lost\n" ++
        "  = help: " ++ data.backup_words ++ ". If the database was only moved, that file, " ++
        "given " ++
        "to the same command, has the saves\n";
    try site.refused(&.{}, words);
}

test "keep: a server killed at any moment after it lost its files is never followed by another" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    var site: Site = undefined;
    try site.init_empty(null);
    defer site.deinit();

    var prng = stdx.PRNG.from_seed_testing();
    const root = site.folder;
    var whole: u32 = 0;
    for (0..20) |round| {
        site.folder = try std.fmt.allocPrint(site.arena(), "{s}/{d}", .{ root, round });
        site.saved_count = 0;
        _ = try site.expect_run(&.{ "create", try site.data_flag() }, 0);
        try site.start(&.{});
        try site.save_many(20);
        const moved = try site.path("moved.db");
        try std.fs.cwd().rename(try site.path("site.db"), moved);
        std.time.sleep(prng.int_inclusive(u64, 30 * std.time.ns_per_ms));
        // It may have ended.
        var server = site.server.?;
        site.server = null;
        std.posix.kill(server.id, std.posix.SIG.KILL) catch {};
        _ = try server.wait();

        const said = try site.start_said(&.{}) orelse return error.TestUnexpectedResult;
        if (std.mem.indexOf(u8, said, "is in another file") == null) continue;
        whole += 1;
        _ = try site.expect_run(try command_of(&site, said, null), 0);
        try site.start(&.{});
        try site.saved_check();
        try site.kill();
    }
    errdefer std.debug.print("{d} of 20 were written out\n", .{whole});
    try testing.expect(whole < 20);
}

test "backup: under saves without pause it holds every one answered before it began" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    var site: Site = undefined;
    try site.init_empty(null);
    defer site.deinit();

    const root = site.folder;
    site.folder = try site.path("shop");
    _ = try site.expect_run(&.{ "create", try site.data_flag() }, 0);
    try site.start(&.{});
    try site.save_many(200);
    for (0..5) |round| {
        const saved_before = site.saved_count;
        const file = try std.fmt.allocPrint(site.arena(), "{s}/{d}.db", .{ root, round });
        const argument = try data_argument(&site, site.folder);
        var backup = std.process.Child.init(
            try site.command(&.{ "backup", argument, file }),
            site.arena(),
        );
        backup.stdout_behavior = .Ignore;
        try backup.spawn();
        // Its name is there when it is whole: no wait of the test's own.
        while (std.fs.cwd().access(file, .{})) |_| break else |_| {
            try testing.expect(try site.save());
            try testing.expect(site.saved_count < 100_000);
        }
        try testing.expectEqual(std.process.Child.Term{ .Exited = 0 }, try backup.wait());
        const mode = (try std.fs.cwd().statFile(file)).mode & 0o777;
        try testing.expectEqual(@as(u32, 0o600), mode);

        // Put back into a folder that is not there yet, beside the site.
        var other: Site = undefined;
        try other.init_empty(null);
        defer other.deinit();

        other.folder = try other.path("shop");
        const said = try other.expect_run(&.{
            "restore", "--as=site", try data_argument(&other, other.folder), file,
        }, 0);
        try testing.expectEqualStrings(try std.fmt.allocPrint(other.arena(), "{s}/site.db: " ++
            "put in its place from {s}\n" ++
            "every worker had finished when the copy was made\n" ++
            "This database is the site from now on (--as=site).\n" ++
            "To run the site on it, in the project's folder, with the site's key in SECRET_KEY " ++
            "(with another, everyone is signed out):\n" ++
            "  {s} start --address=127.0.0.1 --port=3000 --data={s}\n", .{
            other.folder, file, data.server_exe, other.folder,
        }), said);
        try other.start(&.{});
        other.saved_count = saved_before;
        try other.saved_check();
    }
    try site.saved_check();
}

test "backup: what it does not write over, and where it makes none" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    var site: Site = undefined;
    try site.init(null);
    defer site.deinit();

    const argument = try data_argument(&site, site.folder);
    const file = try site.path("shop.db");
    try std.fs.cwd().writeFile(.{ .sub_path = file, .data = "kept" });
    try site.expect_refused(&.{ "backup", argument, file }, "error[backup_exists]: " ++
        "$DATA/shop.db is there already, and a backup is never written over a file\n" ++
        "  = saved: nothing was changed\n" ++
        "  = help: take another name, with the day in it\n");
    try site.expect_refused(&.{ "backup", argument, site.folder }, "error[backup_is_folder]: " ++
        "'$DATA' is a folder, and a backup is one file\n" ++
        "  = saved: nothing was made\n" ++
        "  = help: name the file: `kissly backup --data=$DATA $DATA/shop.db`\n");
    const absent = try site.path("none/shop.db");
    try site.expect_refused(&.{ "backup", argument, absent }, "error[folder_missing]: the " ++
        "folder " ++
        "$DATA/none is not there\n" ++
        "  = saved: nothing was made\n" ++
        "  = why: a backup makes no folder: a disk that is not mounted looks like this too\n" ++
        "  = help: mount it, or make the folder\n");
    const among = try site.path("site.db.old");
    try site.expect_refused(&.{ "backup", argument, among }, "error[backup_among_data]: " ++
        "$DATA/site.db.old would be among the site's own files\n" ++
        "  = saved: nothing was made\n" ++
        "  = why: names there that begin with site.db are the server's, and a restore " ++
        "moves them aside\n" ++
        "  = help: name a file in another folder, best on another disk\n");
    const nothing = try data_argument(&site, try site.path("nothing"));
    try std.fs.cwd().makePath(try site.path("nothing"));
    const said = try site.expect_run(&.{ "backup", nothing, try site.path("a.db") }, 1);
    try testing.expect(std.mem.startsWith(u8, said, "error[database_missing]: there is no " ++
        "database in "));
    try std.fs.cwd().deleteDir(try site.path("nothing"));
}

test "backup and restore: a disk without room is refused, and one that fills leaves nothing" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    var site: Site = undefined;
    try site.init(200);
    defer site.deinit();

    try site.start(&.{});
    try site.save_many(500);
    try site.kill();
    const argument = try data_argument(&site, site.folder);
    const file = try std.fs.path.join(site.arena(), &.{ site.folder, "shop.db" });
    // With room on the disk, and none for a file: what a disk that fills
    // in the middle answers SQLite is this too, a write cut short.
    const limit = [_][]const u8{ "sh", "-c", "trap '' XFSZ; ulimit -f 200; exec \"$0\" \"$@\"" };
    const before = try site.files_read();
    for ([_][]const u8{ "backup", "restore" }) |command| {
        const source = try std.fs.path.join(site.arena(), &.{ site.folder, "whole.db" });
        if (std.mem.eql(u8, command, "restore")) {
            _ = try site.expect_run(&.{ "backup", argument, source }, 0);
        }
        const named = if (std.mem.eql(u8, command, "backup")) file else source;
        const as: []const []const u8 = if (std.mem.eql(u8, command, "restore"))
            &.{"--as=site"}
        else
            &.{};
        const result = try std.process.Child.run(.{
            .allocator = site.arena(),
            .argv = try std.mem.concat(site.arena(), []const u8, &.{
                &site.disk.?.prefix(),          &limit,
                &.{ data.server_exe, command }, as,
                &.{ argument, named },
            }),
        });
        errdefer std.debug.print("{s}\n", .{result.stderr});
        try testing.expectEqual(std.process.Child.Term{ .Exited = 1 }, result.term);
        std.fs.cwd().deleteFile(try site.path("whole.db")) catch |err| switch (err) {
            error.FileNotFound => {},
            else => return err,
        };
        try testing.expectEqualStrings(before, try site.files_read());
    }
    try site.fill("fill-", 62);
    const words = "error[disk_full]: the disk of $DATA has no room for a copy of the " ++
        "database: 65 MB are " ++
        "needed, and 62 MB are free\n" ++
        "  = saved: nothing was made\n" ++
        "  = why: 64 MB of it stay free, for the site to go on\n" ++
        "  = help: make room on it (`df -h` shows what is free), or take another disk\n";
    try site.expect_refused(&.{ "backup", argument, file }, words);
    try std.fs.cwd().deleteFile(try site.path("fill-"));
    try site.start(&.{});
    try site.saved_check();
}

test "backup: killed at any moment it leaves no file with a backup's name, or a whole one" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    var site: Site = undefined;
    try site.init_empty(null);
    defer site.deinit();

    var prng = stdx.PRNG.from_seed_testing();
    const file = try site.path("shop.db");
    site.folder = try site.path("shop");
    _ = try site.expect_run(&.{ "create", try site.data_flag() }, 0);
    try site.start(&.{});
    try site.save_many(500);
    const argument = try data_argument(&site, site.folder);
    var whole: u32 = 0;
    for (0..30) |_| {
        const killed = try run_killed(&site, &.{ "backup", argument, file }, &prng);
        if (std.fs.cwd().access(file, .{})) |_| whole += 1 else |_| {
            try testing.expect(killed);
            _ = try site.expect_run(&.{ "backup", argument, file }, 0);
        }
        var other: Site = undefined;
        try other.init_empty(null);
        defer other.deinit();

        const folder = try data_argument(&other, other.folder);
        _ = try other.expect_run(&.{ "restore", "--as=site", folder, file }, 0);
        try std.fs.cwd().deleteFile(file);
    }
    errdefer std.debug.print("{d} of 30 were made before the kill\n", .{whole});
    try testing.expect(whole < 30);
    try site.saved_check();
}

/// Run a command and kill it at a random moment. False when it ended.
fn run_killed(site: *Site, arguments: []const []const u8, prng: *stdx.PRNG) !bool {
    var child = std.process.Child.init(try site.command(arguments), site.arena());
    child.stdout_behavior = .Ignore;
    child.stderr_behavior = .Ignore;
    try child.spawn();
    std.time.sleep(prng.int_inclusive(u64, 40 * std.time.ns_per_ms));
    std.posix.kill(child.id, std.posix.SIG.KILL) catch {};
    return (try child.wait()) == .Signal;
}

/// A site with 30 saves, and a backup of it with 10.
const Older = struct {
    site: Site,
    backup: []const u8,

    fn init(older: *Older) !void {
        const site = &older.site;
        try site.init_empty(null);
        errdefer site.deinit();

        older.backup = try site.path("backup.db");
        site.folder = try site.path("shop");
        _ = try site.expect_run(&.{ "create", try site.data_flag() }, 0);
        try site.start(&.{});
        try site.save_many(10);
        const argument = try data_argument(site, site.folder);
        _ = try site.expect_run(&.{ "backup", argument, older.backup }, 0);
        try site.save_many(20);
        try site.kill();
    }

    /// The site runs on the backup, and the folder with what was there is
    /// one that runs too, with every save.
    fn check(older: *Older) !void {
        const site = &older.site;
        site.saved_count = 10;
        try site.saved_check();
        const absent = try site.request("GET /products/0000000000000000000000000000000b " ++
            "HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n");
        try testing.expect(std.mem.indexOf(u8, absent, "saved-11<") == null);
        try site.kill();
        const replaced = try name_find(site, "site.db.replaced-");
        site.folder = try site.path(replaced);
        site.saved_count = 30;
        try site.start(&.{});
        try site.saved_check();
        try site.kill();
    }
};

test "restore: every start of a trial warns that it is one, and a site's says nothing of it" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    for ([_][]const u8{ "--as=trial", "--as=site" }) |as| {
        var older: Older = undefined;
        try older.init();
        const site = &older.site;
        defer site.deinit();

        const flag = try data_argument(site, site.folder);
        _ = try site.expect_run(&.{ "restore", as, flag, older.backup }, 0);
        // The word is the database's: the second start says it as the
        // first did. This application keeps no files, and is told too.
        for (0..2) |_| {
            try site.start(&.{});
            const said = try site.kill_said();
            const warned = std.mem.indexOf(u8, said, "warning(main): this database is a trial " ++
                "(restore --as=trial): a copy to look at. Its crons run and its actions " ++
                "start their workers, as a site's do\n") != null;
            errdefer std.debug.print("{s}: {s}\n", .{ as, said });
            try testing.expectEqual(std.mem.eql(u8, as, "--as=trial"), warned);
        }
    }
}

test "restore: killed at any moment, a start serves one of the two or names the command" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    var prng = stdx.PRNG.from_seed_testing();
    var stopped: u32 = 0;
    for (0..25) |_| {
        var older: Older = undefined;
        try older.init();
        const site = &older.site;
        defer site.deinit();

        const restore = [_][]const u8{
            "restore", "--as=site", try data_argument(site, site.folder), older.backup,
        };
        _ = try run_killed(site, &restore, &prng);
        const said = try site.start_said(&.{});
        if (said) |words| {
            stopped += 1;
            // Killed once more, and then let end.
            const command = try command_of(site, words, older.backup);
            _ = try run_killed(site, command, &prng);
            if (try site.start_said(&.{})) |again| {
                _ = try site.expect_run(try command_of(site, again, older.backup), 0);
            } else try site.kill();
        } else {
            try site.kill();
            // It had not begun, or was done.
            _ = name_find(site, "site.db.replaced-") catch {
                _ = try site.expect_run(&restore, 0);
            };
        }
        try site.start(&.{});
        try older.check();
    }
    errdefer std.debug.print("{d} of 25 were stopped half way\n", .{stopped});
    try testing.expect(stopped > 0);
}

test "restore: every step it can be stopped after is refused by a start, and given again ends" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const cwd = std.fs.cwd();
    for (0..5) |step| {
        errdefer std.debug.print("step {d}\n", .{step});
        var older: Older = undefined;
        try older.init();
        const site = &older.site;
        defer site.deinit();

        // Each step as a kill leaves it, made by hand.
        // The note says the site, and the copy that it is a trial: a
        // restore that was begun again with another word, and stopped
        // before its own copy took the place of the one that waits. What
        // the copy says counts, for that is what the command ends.
        const note = try std.fmt.allocPrint(site.arena(), "site\nsite.db.replaced-1\n{s}\n", .{
            older.backup,
        });
        const note_path = try site.path("site.db.restore-from");
        const restored = try site.path("site.db.restored");
        const replaced = try site.path("site.db.replaced-1");
        // The note, cut in the middle of its writing, and whole.
        try cwd.writeFile(.{ .sub_path = note_path, .data = if (step == 0) note[0..30] else note });
        if (step == 1) {
            const restoring = try site.path("site.db.restoring");
            try cwd.writeFile(.{ .sub_path = restoring, .data = "a part" });
        }
        if (step >= 2) {
            // The copy as a restore leaves it, which says what it is.
            const made = try site.path("made");
            const made_flag = try data_argument(site, made);
            _ = try site.expect_run(&.{ "restore", "--as=trial", made_flag, older.backup }, 0);
            const made_db = try std.fs.path.join(site.arena(), &.{ made, "site.db" });
            try cwd.rename(made_db, restored);
            try cwd.deleteDir(made);
        }
        if (step >= 3) {
            // The database is moved, and its -wal is not yet.
            try cwd.makePath(replaced);
            for ([_][]const u8{ "site.db", "site.db-wal" }, 0..) |name, index| {
                if (index > 0 and step == 3) break;
                const to = try std.fs.path.join(site.arena(), &.{ replaced, name });
                try cwd.rename(try site.path(name), to);
            }
        }
        // All of them moved, and the note gone.
        if (step == 4) {
            for ([_][]const u8{
                "site.db-shm", "site.db.wal", "site.db.failures",
            }) |name| {
                const to = try std.fs.path.join(site.arena(), &.{ replaced, name });
                try cwd.rename(try site.path(name), to);
            }
            try cwd.deleteFile(note_path);
        }
        const word = switch (step) {
            0 => "<site|trial>",
            // What the note says, while no copy waits.
            1 => "site",
            else => "trial",
        };
        const source = switch (step) {
            0 => "<your backup>",
            1 => older.backup,
            else => restored,
        };
        const words = try std.fmt.allocPrint(site.arena(), "error[restore_stopped]: a restore " ++
            "into $DATA was stopped before it was done\n" ++
            "  = saved: nothing is lost: what was there is kept\n" ++
            "  = why: a start now would run on files that are partly the old ones\n" ++
            "  = help: give it again, and it ends what it began: `kissly restore " ++
            "--as={s} --data=$DATA {s}`{s}\n", .{
            word,
            source,
            if (step > 0) "" else " (`site` when this database is the site from now on, " ++
                "`trial` for a copy to look at)",
        });
        try site.refused(&.{}, words);
        // A development server does not make a new database either.
        try site.refused(&.{"--development"}, words);
        // The command as the text has it works, at every step.
        try cured(site, older.backup);
        try older.check();
    }
}

test "restore: a file that is no backup is refused, and nothing is changed" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    var older: Older = undefined;
    try older.init();
    const site = &older.site;
    defer site.deinit();

    const argument = try data_argument(site, site.folder);
    const help = "  = help: name the file `kissly backup` made\n";
    const file = try std.fs.path.join(site.arena(), &.{ site.folder, "file" });
    try site.expect_refused(&.{ "restore", "--as=site", argument, file }, "error" ++
        "[backup_unread]: $DATA/file cannot be restored from\n" ++
        "  = saved: nothing was changed\n" ++
        "  = cause: it is not there\n" ++ help);
    try std.fs.cwd().writeFile(.{ .sub_path = file, .data = "" });
    try site.expect_refused(&.{ "restore", "--as=site", argument, file }, "error" ++
        "[not_a_database]: $DATA/file is not a database\n" ++
        "  = saved: nothing was changed\n" ++
        "  = why: it is empty\n" ++ help);
    try std.fs.cwd().writeFile(.{ .sub_path = file, .data = "\x1f\x8b packed" });
    try site.expect_refused(&.{ "restore", "--as=site", argument, file }, "error" ++
        "[not_a_database]: $DATA/file is not a database\n" ++
        "  = saved: nothing was changed\n" ++
        "  = why: it does not begin as an SQLite database does. One that is packed is unpacked " ++
        "first\n" ++ help);
    try site.expect_refused(&.{ "restore", "--as=site", argument, site.folder }, "error" ++
        "[backup_is_folder]: " ++
        "$DATA is a folder, and a restore is from a file\n" ++
        "  = saved: nothing was changed\n" ++
        "  = help: name the database in it: `kissly restore --as=site --data=$DATA " ++
        "$DATA/site.db`\n");

    // One page in its middle written over.
    const content = try std.fs.cwd().readFileAlloc(site.arena(), older.backup, 1 << 30);
    @memset(content[3 * 4096 ..][0..4096], 0xaa);
    try std.fs.cwd().writeFile(.{ .sub_path = file, .data = content });
    const before = try site.files_read();
    const said = try site.expect_run(&.{ "restore", "--as=site", argument, file }, 1);
    try testing.expect(std.mem.indexOf(u8, said, "/file is damaged, so it was not put in " ++
        "place\n  --> ") != null);
    try testing.expect(std.mem.endsWith(u8, said, "\n  = saved: nothing was changed\n  = " ++
        "help: take the backup before it\n"));
    try testing.expectEqualStrings(before, try site.files_read());

    // Not under a server.
    try site.start(&.{});
    const said_use = try site.expect_run(&.{ "restore", "--as=site", argument, older.backup }, 1);
    try testing.expect(std.mem.indexOf(u8, said_use, "is in use by another server") != null);
    try testing.expectError(error.FileNotFound, name_find(site, "site.db.rest"));
    try site.saved_check();
}

test "restore: of the folder's own database, for a log that is not its own" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    var site: Site = undefined;
    try site.init(null);
    defer site.deinit();

    try site.start(&.{});
    try site.save_many(20);
    try site.kill();
    try std.fs.cwd().writeFile(.{
        .sub_path = try site.path("site.db.wal"),
        .data = "another file" ** 100,
    });
    try cured(&site, null);
    try site.saved_check();
}
