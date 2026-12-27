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

/// The command a text gives, between backticks after `= help: `, as the
/// arguments of the program, with `file` for what the reader knows.
fn command_of(site: *Site, said: []const u8, file: ?[]const u8) ![]const []const u8 {
    errdefer std.debug.print("no command in:\n{s}\n", .{said});
    const begin = std.mem.lastIndexOf(u8, said, "`tiger-web restore ") orelse
        return error.TestUnexpectedResult;
    const text = said[begin + "`tiger-web ".len ..];
    const command = text[0..std.mem.indexOfScalar(u8, text, '`').?];
    const whole = try std.mem.replaceOwned(
        u8,
        site.arena(),
        command,
        "<your backup>",
        file orelse "<none>",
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

test "backup: under saves without pause it holds every one answered before it began" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    var site: Site = undefined;
    try site.init_empty(null);
    defer site.deinit();

    const root = site.folder;
    site.folder = try site.path("shop");
    _ = try site.expect_run(&.{ "create", site.folder }, 0);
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
            "restore", try data_argument(&other, other.folder), file,
        }, 0);
        try testing.expectEqualStrings(try std.fmt.allocPrint(other.arena(), "{s}/tiger_web.db: " ++
            "put in its place from {s}\n" ++
            "every worker had finished when the copy was made\n" ++
            "To run the site on it: tiger-web start --data={s}\n", .{
            other.folder, file, other.folder,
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
    try site.expect_refused(&.{ "backup", argument, file }, "error: $DATA/shop.db is there " ++
        "already, and a backup is never written over a file\n" ++
        "  = help: take another name, with the day in it. Nothing was changed\n");
    try site.expect_refused(&.{ "backup", argument, site.folder }, "error: '$DATA' is a folder, " ++
        "and a backup is one file\n" ++
        "  = help: name the file: `tiger-web backup --data=$DATA $DATA/shop.db`. Nothing was " ++
        "made\n");
    try site.expect_refused(&.{ "backup", argument, try site.path("none/shop.db") }, "error: " ++
        "the folder $DATA/none is not there\n" ++
        "  = why: a backup makes no folder: a disk that is not mounted looks like this too\n" ++
        "  = help: mount it, or make the folder. Nothing was made\n");
    const among = try site.path("tiger_web.db.old");
    try site.expect_refused(&.{ "backup", argument, among }, "error: " ++
        "$DATA/tiger_web.db.old would be among the site's own files\n" ++
        "  = why: names there that begin with tiger_web.db are the server's, and a restore " ++
        "moves them aside\n" ++
        "  = help: name a file in another folder, best on another disk. Nothing was made\n");
    const nothing = try data_argument(&site, try site.path("nothing"));
    try std.fs.cwd().makePath(try site.path("nothing"));
    const said = try site.expect_run(&.{ "backup", nothing, try site.path("a.db") }, 1);
    try testing.expect(std.mem.startsWith(u8, said, "error: there is no database in "));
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
        const result = try std.process.Child.run(.{
            .allocator = site.arena(),
            .argv = try std.mem.concat(site.arena(), []const u8, &.{
                &site.disk.?.prefix(), &limit, &.{ data.tiger_web, command, argument, named },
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
    const words = "error: the disk of $DATA has no room for a copy of the database: 65 MB are " ++
        "needed, and 62 MB are free\n" ++
        "  = why: 64 MB of it stay free, for the site to go on\n" ++
        "  = help: make room on it (`df -h` shows what is free), or take another disk. Nothing " ++
        "was made\n";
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
    _ = try site.expect_run(&.{ "create", site.folder }, 0);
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

        _ = try other.expect_run(&.{ "restore", try data_argument(&other, other.folder), file }, 0);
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
        _ = try site.expect_run(&.{ "create", site.folder }, 0);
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
        const replaced = try name_find(site, "tiger_web.db.replaced-");
        site.folder = try site.path(replaced);
        site.saved_count = 30;
        try site.start(&.{});
        try site.saved_check();
        try site.kill();
    }
};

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
            "restore", try data_argument(site, site.folder), older.backup,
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
            _ = name_find(site, "tiger_web.db.replaced-") catch {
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
        const note = try std.fmt.allocPrint(site.arena(), "tiger_web.db.replaced-1\n{s}\n", .{
            older.backup,
        });
        const note_path = try site.path("tiger_web.db.restore-from");
        const restored = try site.path("tiger_web.db.restored");
        const replaced = try site.path("tiger_web.db.replaced-1");
        // The note, cut in the middle of its writing, and whole.
        try cwd.writeFile(.{ .sub_path = note_path, .data = if (step == 0) note[0..30] else note });
        if (step == 1) {
            const restoring = try site.path("tiger_web.db.restoring");
            try cwd.writeFile(.{ .sub_path = restoring, .data = "a part" });
        }
        if (step >= 2) try cwd.copyFile(older.backup, cwd, restored, .{});
        if (step >= 3) {
            // The database is moved, and its -wal is not yet.
            try cwd.makePath(replaced);
            for ([_][]const u8{ "tiger_web.db", "tiger_web.db-wal" }, 0..) |name, index| {
                if (index > 0 and step == 3) break;
                const to = try std.fs.path.join(site.arena(), &.{ replaced, name });
                try cwd.rename(try site.path(name), to);
            }
        }
        // All of them moved, and the note gone.
        if (step == 4) {
            for ([_][]const u8{
                "tiger_web.db-shm", "tiger_web.db.wal", "tiger_web.db.failures",
            }) |name| {
                const to = try std.fs.path.join(site.arena(), &.{ replaced, name });
                try cwd.rename(try site.path(name), to);
            }
            try cwd.deleteFile(note_path);
        }
        const source = switch (step) {
            0 => "<your backup>",
            1 => older.backup,
            else => restored,
        };
        const words = try std.fmt.allocPrint(site.arena(), "error: a restore into $DATA was " ++
            "stopped before it was done\n" ++
            "  = why: a start now would run on files that are partly the old ones\n" ++
            "  = help: give it again, and it ends what it began: `tiger-web restore " ++
            "--data=$DATA {s}`. Nothing is lost: what was there is kept\n", .{source});
        try site.refused(&.{}, words);
        // A development server does not make a new database either.
        try site.refused(&.{"--development"}, words);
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
    const help = "  = help: name the file `tiger-web backup` made. Nothing was changed\n";
    const file = try std.fs.path.join(site.arena(), &.{ site.folder, "file" });
    try site.expect_refused(&.{ "restore", argument, file }, "error: $DATA/file cannot be " ++
        "restored from: it is not there\n" ++ help);
    try std.fs.cwd().writeFile(.{ .sub_path = file, .data = "" });
    try site.expect_refused(&.{ "restore", argument, file }, "error: $DATA/file is not a " ++
        "database\n  = why: it is empty\n" ++ help);
    try std.fs.cwd().writeFile(.{ .sub_path = file, .data = "\x1f\x8b packed" });
    try site.expect_refused(&.{ "restore", argument, file }, "error: $DATA/file is not a " ++
        "database\n  = why: it does not begin as an SQLite database does. One that is packed is " ++
        "unpacked first\n" ++ help);
    try site.expect_refused(&.{ "restore", argument, site.folder }, "error: $DATA is a folder, " ++
        "and a restore is from a file\n" ++
        "  = help: name the database in it: `tiger-web restore --data=$DATA " ++
        "$DATA/tiger_web.db`. Nothing was changed\n");

    // One page in its middle written over.
    const content = try std.fs.cwd().readFileAlloc(site.arena(), older.backup, 1 << 30);
    @memset(content[3 * 4096 ..][0..4096], 0xaa);
    try std.fs.cwd().writeFile(.{ .sub_path = file, .data = content });
    const before = try site.files_read();
    const said = try site.expect_run(&.{ "restore", argument, file }, 1);
    try testing.expect(std.mem.indexOf(u8, said, "/file is damaged, so it was not put in " ++
        "place\n  --> ") != null);
    try testing.expect(std.mem.endsWith(u8, said, "\n  = help: take the backup before it. " ++
        "Nothing was changed\n"));
    try testing.expectEqualStrings(before, try site.files_read());

    // Not under a server.
    try site.start(&.{});
    const said_use = try site.expect_run(&.{ "restore", argument, older.backup }, 1);
    try testing.expect(std.mem.indexOf(u8, said_use, "is in use by another server") != null);
    try testing.expectError(error.FileNotFound, name_find(site, "tiger_web.db.rest"));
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
        .sub_path = try site.path("tiger_web.db.wal"),
        .data = "another file" ** 100,
    });
    try cured(&site, null);
    try site.saved_check();
}
