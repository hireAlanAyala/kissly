//! What a start does about packed files (`docs/plans/pack.md`, ruling 7):
//! which store keeps them, and what a start refuses for.
//!
//!   --pack=https://<endpoint>/<bucket>   a bucket, with PACK_KEY_ID and
//!                                        PACK_SECRET in the environment
//!   --development, and no --pack         a folder beside the database
//!   neither                              refused: a site that keeps what
//!                                        people add keeps it in a bucket
//!
//! A bucket is asked three things before the site opens: a list of the
//! files of this hour, to take a small file, and to delete it. The answers
//! say that the address, the bucket and the key are right, that the key may
//! do what the site will ask, and what time the provider has. A clock too far from its is
//! refused, for every upload would be: a signed address says when it
//! begins and ends. A provider that cannot be reached is no reason not to
//! start: the pages work, and it may be back in a minute.
//!
//! The secret can write to the bucket, so a server that holds it leaves no
//! core dump (`core_dumps_off`).

const std = @import("std");
const start_error = @import("framework/start_error.zig");
const assert = std.debug.assert;

const auth = @import("framework/auth.zig");
const connection_upload = @import("framework/connection_upload.zig");
const pack_name = @import("framework/pack_name.zig");
const pack_sign = @import("framework/pack_sign.zig");
const pack_store = @import("framework/pack_store.zig");
const server_packs = @import("framework/server_packs.zig");
const pack_admission = @import("framework/pack_admission.zig");
pub const Limits = pack_admission.Limits;
const Account = pack_sign.Account;
const Cloud = @import("framework/pack_cloud.zig").Cloud;
const CloudOptions = @import("framework/pack_cloud.zig").Options;
const Folder = @import("framework/pack_folder.zig").Folder;

const log = std.log.scoped(.main);

pub const env_key_id = "PACK_KEY_ID";
pub const env_secret = "PACK_SECRET";

/// Beside the database, as `tiger_web.db.packs`.
pub const folder_suffix = ".packs";

/// How far the clock may be from the store's. What it bounds: the time
/// that an upload has to begin. The address is good for ten minutes from
/// this server's time (`pack_store.pass_ms`): with a clock 10 minutes slow
/// it has ended when it is given, and the provider refuses one that is 15
/// minutes fast (tried: `docs/plans/pack-r2.md`). Why 5 minutes: half of
/// the first, and a machine whose clock is set by the network is within a
/// second. An excess: the start is refused.
const clock_off_s_max = 5 * std.time.s_per_min;

comptime {
    assert(2 * clock_off_s_max * std.time.ms_per_s <= pack_store.pass_ms);
}

pub const Settings = union(enum) { folder, bucket: Account };

pub const Given = struct {
    /// Whether the application packs files (`App.uses_pack`).
    used: bool,
    /// `--pack`, `PACK_KEY_ID` and `PACK_SECRET`.
    address: ?[]const u8,
    key_id: ?[]const u8,
    secret: ?[]const u8,
    development: bool,
};

pub const DeleteDays = struct {
    /// Whether the application deletes packed files
    /// (`App.uses_pack_delete`).
    used: bool,
    /// `--pack-delete-days`.
    days: ?u32,
    development: bool,
};

/// How many days the bytes of a deleted file are kept; null when the
/// application deletes none. There is no number a start takes when none
/// is given: only the site's owner knows how old a backup they would put
/// back, and a silent one would erase the files of its rows.
pub fn delete_days_read(writer: anytype, given: *const DeleteDays) !?u32 {
    if (!given.used) {
        if (given.days == null) return null;
        try start_error.write(writer, .pack_unused, "--pack-delete-days is given, and this " ++
            "application deletes no files\n" ++
            "  = saved: nothing was changed\n" ++
            "  = help: leave --pack-delete-days out, or build the application that does\n", .{});
        return error.StartRefused;
    }
    const days = given.days orelse {
        if (given.development) return 0;
        try start_error.write(writer, .pack_delete_days_missing, "this application deletes " ++
            "files (pack.delete), and nothing says how long their bytes are kept\n" ++
            "  = saved: nothing was changed\n" ++
            "  = why: a deleted file is shown no more at once. Its bytes stay in the bucket " ++
            "for the days said here, so that a database put back from a backup still finds " ++
            "the files its rows name\n" ++
            "  = help: --pack-delete-days=<days>, at least the age of the oldest backup you " ++
            "would put back. 0 erases them within ten minutes\n" ++
            "  = help: `tiger-web dev` needs none: its data is there to be thrown away\n", .{});
        return error.StartRefused;
    };
    if (days > delete_days_max) {
        try start_error.write(writer, .argument_value, "--pack-delete-days is {d}, and may " ++
            "be at most {d}\n" ++
            "  = saved: nothing was changed\n" ++
            "  = help: give the age of the oldest backup you would put back, in days\n" ++
            "  = help: to keep every file for good, take pack.delete out of your handles\n", .{
            days,
            delete_days_max,
        });
        return error.StartRefused;
    }
    return days;
}

const delete_days_max = @import("framework/server_packs_erase.zig").days_max;

pub const HourLimits = struct {
    /// Whether the application packs files (`App.uses_pack`).
    used: bool,
    /// `--pack-hour-site`, `--pack-hour-person`, `--pack-hour-strangers`,
    /// in bytes.
    site: ?u64,
    person: ?u64,
    strangers: ?u64,
    development: bool,
};

const hour_recommended = "--pack-hour-site=1GiB --pack-hour-person=256MiB " ++
    "--pack-hour-strangers=512MiB";

comptime {
    const recommended = Limits.recommended;
    assert(recommended.site_bytes == 1024 * 1024 * 1024);
    assert(recommended.person_bytes == 256 * 1024 * 1024);
    assert(recommended.strangers_bytes == 512 * 1024 * 1024);
    assert(pack_admission.person_bytes_min == 16 * 1024 * 1024);
    assert(pack_admission.site_bytes_max == 64 * 1024 * 1024 * 1024);
}

/// How much may be added in an hour; null when the application packs no
/// files. There is no number a start takes when none is given: they bound
/// the bill and the disk of the site's owner, who alone knows them.
pub fn hour_limits_read(writer: anytype, given: *const HourLimits) !?Limits {
    const count = @as(u32, @intFromBool(given.site != null)) +
        @intFromBool(given.person != null) + @intFromBool(given.strangers != null);
    if (!given.used) {
        if (count == 0) return null;
        const name = if (given.site != null)
            "--pack-hour-site"
        else if (given.person != null) "--pack-hour-person" else "--pack-hour-strangers";
        try start_error.write(writer, .pack_unused, "{s} is given, and this application " ++
            "packs no files\n" ++
            "  = saved: nothing was changed\n" ++
            "  = help: leave every --pack-hour-... out, or build the application that does\n", .{
            name,
        });
        return error.StartRefused;
    }
    if (count == 0 and given.development) return Limits.recommended;
    if (count < 3) {
        try start_error.write(writer, .pack_hour_missing, "this application keeps files, and " ++
            "nothing says how much may be added in an hour\n" ++
            "  = saved: nothing was changed\n" ++
            "  = help: --pack-hour-site=<size>       everyone together\n" ++
            "  = help: --pack-hour-person=<size>     one visitor, or one signed-in person\n" ++
            "  = help: --pack-hour-strangers=<size>  everyone who is not signed in, together\n" ++
            "  = help: recommended: " ++ hour_recommended ++ "\n" ++
            "  = help: where nobody signs in, --pack-hour-strangers is the same as " ++
            "--pack-hour-site\n", .{});
        return error.StartRefused;
    }
    const limits: Limits = .{
        .site_bytes = given.site.?,
        .person_bytes = given.person.?,
        .strangers_bytes = given.strangers.?,
    };
    const problem = limits.problem() orelse return limits;
    const saved = "  = saved: nothing was changed\n";
    try switch (problem) {
        .person_small => start_error.write(writer, .argument_value, "--pack-hour-person is " ++
            "under 16MiB\n" ++ saved ++
            "  = why: one file may have 16 MiB, and a person could never add it\n" ++
            "  = help: give 16MiB or more. 256MiB is recommended\n", .{}),
        .strangers_small => start_error.write(writer, .argument_value, "--pack-hour-strangers " ++
            "is under --pack-hour-person\n" ++ saved ++
            "  = why: a visitor who is not signed in could never add what one person may\n" ++
            "  = help: give it at least as much as --pack-hour-person\n", .{}),
        .strangers_large => start_error.write(writer, .argument_value, "--pack-hour-strangers " ++
            "is over --pack-hour-site\n" ++ saved ++
            "  = why: it is a part of what everyone may add together\n" ++
            "  = help: give it at most as much as --pack-hour-site: the same, where nobody " ++
            "signs in\n", .{}),
        .site_large => start_error.write(writer, .argument_value, "--pack-hour-site is over " ++
            "64GiB\n" ++ saved ++
            "  = why: a site takes 4,096 files an hour, of 16 MiB at most: more could never " ++
            "be added\n" ++
            "  = help: give 64GiB or less. 1GiB is recommended\n", .{}),
    };
    return error.StartRefused;
}

/// Where the files are to be kept; null when there are none. Neither the
/// key's name nor the secret is ever written: they may have been given the
/// wrong way round.
pub fn settings_read(writer: anytype, given: *const Given) !?Settings {
    if (!given.used) {
        if (given.address == null) return null;
        try start_error.write(writer, .pack_unused, "--pack is given, and this application " ++
            "packs no files\n" ++
            "  = saved: nothing was changed\n" ++
            "  = help: leave --pack out, or build the application that does\n", .{});
        return error.StartRefused;
    }
    const address = given.address orelse {
        if (given.development) return .folder;
        try start_error.write(writer, .pack_missing, "this application keeps files that " ++
            "people add, and no bucket is set to keep them in\n" ++
            "  = why: a site's files are kept in a bucket of a cloud provider, not on this " ++
            "machine\n" ++
            "  = help: " ++ settings_help ++ "\n" ++
            "  = help: `tiger-web dev` needs none: it keeps them in a folder beside the " ++
            "database\n", .{});
        return error.StartRefused;
    };
    const missing: ?[]const u8 = if (given.key_id == null)
        env_key_id
    else if (given.secret == null) env_secret else null;
    if (missing) |name| {
        try start_error.write(writer, .pack_key_missing, "--pack names a bucket, and {s} is " ++
            "not in the environment\n" ++
            "  = help: " ++ settings_help ++ "\n", .{name});
        return error.StartRefused;
    }
    const account = Account.parse(address, given.key_id.?, given.secret.?) catch |err| {
        const saved = "  = saved: nothing was changed\n";
        try switch (err) {
            error.AddressInvalid => start_error.write(writer, .bucket_address, "--pack is not " ++
                "the address of a bucket\n" ++ saved ++
                "  = help: it is https://<endpoint>/<bucket>, in small letters, as " ++
                "https://s3.eu-west-1.amazonaws.com/shop-files\n", .{}),
            error.BucketInvalid => start_error.write(writer, .bucket_name, "--pack does not " ++
                "end with the name of a bucket\n" ++ saved ++
                "  = why: such a name has 3 to 63 small letters, digits, dots and hyphens\n" ++
                "  = help: it is https://<endpoint>/<bucket>\n", .{}),
            error.KeyIdInvalid => start_error.write(writer, .bucket_key_id, env_key_id ++
                " is not a key's id\n" ++ saved ++
                "  = why: one has letters and digits alone\n" ++
                "  = help: the provider shows two texts with a key: the id is the shorter\n", .{}),
            error.SecretInvalid => start_error.write(writer, .bucket_secret, env_secret ++
                " is not a key's secret\n" ++ saved ++
                "  = why: it is empty, too long, or has a space or a line's end in it\n" ++
                "  = help: copy it again: the provider shows two texts with a key, and the " ++
                "secret is the longer\n", .{}),
        };
        return error.StartRefused;
    };
    return .{ .bucket = account };
}

const settings_help = "--pack=https://<endpoint>/<bucket>, with " ++ env_key_id ++ " and " ++
    env_secret ++ " in the environment";

/// No core dump from here on: one would write the bucket's secret, and
/// SECRET_KEY, to the disk. The limit is 1 and not 0, because a system
/// that gives the dump to a program (`|` in `core_pattern`, as systemd
/// has it) heeds no 0, and takes 1 as "none" (Linux, `core(5)`). The soft
/// limit alone: the project's own processes hold no secret, and may raise
/// theirs.
pub fn core_dumps_off() void {
    var limit = std.posix.getrlimit(.CORE) catch return core_dumps_on();
    limit.cur = @min(1, limit.max);
    std.posix.setrlimit(.CORE, limit) catch return core_dumps_on();
}

fn core_dumps_on() void {
    log.warn("core dumps could not be switched off: a crash may write the bucket's secret and " ++
        "SECRET_KEY to the disk", .{});
}

/// The files of a running server. Its address is kept: it stays where it
/// was made.
pub const PackFiles = struct {
    gpa: std.mem.Allocator,
    cloud: Cloud,
    /// The start's own questions, one after another. The store reads each
    /// until it has answered.
    question: pack_store.Call,
    question_into: [1]pack_name.Object,
    folder: Folder,
    uploads: connection_upload.Uploads,
    packs: server_packs.Packs,

    /// Asks the bucket whether it can be used: half a second, and 10 s when
    /// it is silent. Before anything of the database is
    /// changed.
    pub fn bucket_open(
        gpa: std.mem.Allocator,
        writer: anytype,
        options: CloudOptions,
    ) !*PackFiles {
        const files = try gpa.create(PackFiles);
        errdefer gpa.destroy(files);

        files.gpa = gpa;
        files.cloud.start(gpa, std.time.milliTimestamp(), options) catch |err| {
            const title = "the calls to the bucket could not be begun\n" ++
                "  = saved: nothing was changed\n" ++
                "  = cause: {s}\n";
            try switch (err) {
                error.NoCertificates => start_error.write(writer, .bucket_calls, title ++
                    "  = why: this system has no list of trusted certificates\n" ++
                    "  = help: install its package `ca-certificates`\n", .{@errorName(err)}),
                else => start_error.write(writer, .bucket_calls, title ++
                    "  = help: start again; if it comes again, report it with these lines\n", .{
                    @errorName(err),
                }),
            };
            return error.StartRefused;
        };
        errdefer files.cloud.stop();

        const now_ms = std.time.milliTimestamp();
        const object: pack_name.Object = .{
            .kind = .private,
            .time_ms = now_ms,
            .random = std.crypto.random.int(u128) | 1,
            .size = question_bytes.len,
            .extension = .txt,
        };
        // All that the site will ask of it, in the order that leaves
        // nothing there. The first that cannot be told ends them.
        for ([_]pack_store.Request{
            .{ .list = .{
                .kind = .public,
                .hour = object.hour(),
                .after = null,
                .into = &files.question_into,
            } },
            .{ .put = .{ .object = object, .bytes = question_bytes } },
            .{ .delete = object },
        }) |request| {
            const said = files.ask(request);
            try verdict_write(writer, &said, request, options.account.host, options.account.bucket);
            switch (said) {
                .good => {},
                .unsure => break,
                .clock, .refused => return error.StartRefused,
            }
        }
        return files;
    }

    fn ask(files: *PackFiles, request: pack_store.Request) Verdict {
        files.question = .{ .request = request };
        files.cloud.submit(&files.question);
        while (files.question.answer == null) { // Bounded by `pack_call.Limits`.
            std.time.sleep(std.time.ns_per_ms);
            files.cloud.tick(std.time.milliTimestamp());
        }
        return verdict(&files.question.answer.?, files.cloud.clock_ahead());
    }

    /// `folder_path` is beside the database, and is made. `key`, the names'
    /// (`Storage.packs_begin`), signs the folder's addresses too.
    pub fn folder_open(
        gpa: std.mem.Allocator,
        writer: anytype,
        folder_path: []const u8,
        key: *const [32]u8,
        limits: Limits,
    ) !*PackFiles {
        const files = try gpa.create(PackFiles);
        errdefer gpa.destroy(files);

        files.gpa = gpa;
        files.folder = folder_make(folder_path, key) catch |err| {
            try start_error.write(writer, .pack_folder, "the folder for packed files cannot be " ++
                "used\n" ++
                "  --> {s}\n" ++
                "  = saved: nothing was changed\n" ++
                "  = cause: {s}\n" ++
                "  = help: `ls -ld {s}` says whose it is: let the server's user write in it\n", .{
                folder_path, @errorName(err), folder_path,
            });
            return error.StartRefused;
        };
        files.uploads = .{ .folder = &files.folder, .key = auth.Key.init(key) };
        files.packs = try server_packs.Packs.init(gpa, key, .{ .folder = &files.folder }, limits);
        return files;
    }

    fn folder_make(path: []const u8, key: *const [32]u8) !Folder {
        const cwd = std.fs.cwd();
        // Its owner's alone, as the database is.
        std.posix.mkdirat(cwd.fd, path, 0o700) catch |err| switch (err) {
            error.PathAlreadyExists => {},
            else => return err,
        };
        const directory = try cwd.openDir(path, .{ .iterate = true });
        return Folder.init(directory, std.time.milliTimestamp(), auth.Key.init(key));
    }

    /// The database is open, and has its key.
    pub fn bucket_key(files: *PackFiles, key: *const [32]u8, limits: Limits) !void {
        const store: server_packs.Store = .{ .cloud = &files.cloud };
        files.packs = try server_packs.Packs.init(files.gpa, key, store, limits);
    }
};

/// The file that a start puts into the bucket and takes out again.
const question_bytes = "A server that starts asks whether it may write.\n";

const Verdict = union(enum) {
    good,
    /// This machine's clock is so many seconds ahead of the store's.
    clock: i64,
    /// The provider said no, and will say it again.
    refused: pack_store.Doubt,
    /// It could not be asked.
    unsure: pack_store.Doubt,
};

fn verdict(answer: *const pack_store.Answer, clock_ahead_s: ?i64) Verdict {
    // First: a clock far off is itself refused, under another name.
    if (clock_ahead_s) |ahead_s| {
        if (@abs(ahead_s) > clock_off_s_max) return .{ .clock = ahead_s };
    }
    return switch (answer.*) {
        .listed, .saved, .exists, .deleted => .good,
        .cannot_tell => |doubt| switch (doubt.cause) {
            .refused => switch (doubt.status) {
                // It could not, now.
                408, 409, 429 => .{ .unsure = doubt },
                300...407, 410...428, 430...499 => .{ .refused = doubt },
                else => .{ .unsure = doubt },
            },
            else => .{ .unsure = doubt },
        },
        .there, .not_there => unreachable, // Not asked.
    };
}

fn verdict_write(
    writer: anytype,
    said: *const Verdict,
    request: pack_store.Request,
    host: []const u8,
    bucket: []const u8,
) !void {
    switch (said.*) {
        .good => {},
        .clock => |ahead_s| try start_error.write(writer, .clock_wrong, "this machine's " ++
            "clock is {d} minutes {s} the bucket's\n" ++
            "  = why: every upload is signed with the time, and the provider would refuse " ++
            "it\n" ++
            "  = help: set the clock from the network, as `timedatectl set-ntp true` does\n", .{
            @divFloor(@abs(ahead_s), std.time.s_per_min),
            if (ahead_s > 0) "ahead of" else "behind",
        }),
        .refused => |*doubt| try start_error.write(writer, .bucket_refused, "the bucket " ++
            "cannot be used: {}\n" ++
            "  --> https://{s}/{s}\n" ++
            "  = why: {s}\n" ++
            "  = help: {s}\n", .{
            doubt.*,
            host,
            bucket,
            switch (request) {
                .list => "it was asked for a list of its files",
                .put => "a small file was sent to it, as people's files will be",
                .delete => "it was asked to delete a small file that this start had put " ++
                    "there: files that nobody saves have to be deleted",
                .stat, .get => unreachable, // Not asked.
            },
            refused_help(doubt.code.const_slice()),
        }),
        .unsure => |*doubt| try writer.print(
            "warning: the bucket could not be reached: {}\n" ++
                "  --> https://{s}/{s}\n" ++
                "  = the site starts all the same, and nobody can add a file until it can be " ++
                "reached\n",
            .{ doubt.*, host, bucket },
        ),
    }
}

/// By the provider's word for it.
fn refused_help(code: []const u8) []const u8 {
    const helps = [_]struct { []const u8, []const u8 }{
        .{ "NoSuchBucket", "no bucket has this name there: look at --pack" },
        .{ "InvalidAccessKeyId", "the provider does not know this key: look at " ++ env_key_id },
        .{ "Unauthorized", "the provider does not know this key: look at " ++ env_key_id },
        .{ "SignatureDoesNotMatch", "the secret is not this key's: look at " ++ env_secret },
        .{ "PermanentRedirect", "the bucket is in another region: name that one's endpoint" },
    };
    for (helps) |help| {
        if (std.mem.eql(u8, help[0], code)) return help[1];
    }
    return "the key has to be allowed to read, write, list and delete in this bucket";
}

// =====================================================================
// Tests
// =====================================================================

const testing = std.testing;
const bucket_server = @import("framework/testing/bucket_server.zig");
const pack_call = @import("framework/pack_call.zig");

test "pack start: the days a deleted file's bytes are kept, and what is refused" {
    var text = std.ArrayList(u8).init(testing.allocator);
    defer text.deinit();

    const Case = struct {
        used: bool,
        given: ?u32,
        development: bool,
        days: ?u32,
        says: ?[]const u8,
    };
    const missing = "nothing says how long their bytes are kept";
    const over = "--pack-delete-days is 3651, and may be at most 3650";
    const unused = "this application deletes no files";
    for ([_]Case{
        .{ .used = false, .given = null, .development = false, .days = null, .says = null },
        .{ .used = true, .given = 30, .development = false, .days = 30, .says = null },
        .{ .used = true, .given = 0, .development = false, .days = 0, .says = null },
        .{ .used = true, .given = 3650, .development = false, .days = 3650, .says = null },
        .{ .used = true, .given = null, .development = true, .days = 0, .says = null },
        .{ .used = true, .given = 7, .development = true, .days = 7, .says = null },
        .{ .used = true, .given = null, .development = false, .days = null, .says = missing },
        .{ .used = true, .given = 3651, .development = false, .days = null, .says = over },
        .{ .used = false, .given = 1, .development = false, .days = null, .says = unused },
    }) |each| {
        const case: struct { given: DeleteDays, days: ?u32, says: ?[]const u8 } = .{
            .given = .{ .used = each.used, .days = each.given, .development = each.development },
            .days = each.days,
            .says = each.says,
        };
        text.clearRetainingCapacity();
        const says = case.says orelse {
            try testing.expectEqual(case.days, try delete_days_read(text.writer(), &case.given));
            try testing.expectEqual(0, text.items.len);
            continue;
        };
        try testing.expectError(error.StartRefused, delete_days_read(text.writer(), &case.given));
        try testing.expect(std.mem.indexOf(u8, text.items, says) != null);
        try testing.expect(std.mem.startsWith(u8, text.items, "error["));
    }
}

test "pack start: how much may be added in an hour, and what is refused" {
    var text = std.ArrayList(u8).init(testing.allocator);
    defer text.deinit();

    const mib = 1024 * 1024;
    const Case = struct { HourLimits, ?Limits, ?[]const u8 };
    const missing = "nothing says how much may be added in an hour";
    const given: HourLimits = .{
        .used = true,
        .site = 2048 * mib,
        .person = 16 * mib,
        .strangers = 2048 * mib,
        .development = false,
    };
    const taken: Limits = .{
        .site_bytes = 2048 * mib,
        .person_bytes = 16 * mib,
        .strangers_bytes = 2048 * mib,
    };
    const none: HourLimits = .{
        .used = true,
        .site = null,
        .person = null,
        .strangers = null,
        .development = false,
    };
    var unused = none;
    unused.used = false;
    var unused_given = unused;
    unused_given.person = 16 * mib;
    var development = none;
    development.development = true;
    var development_given = given;
    development_given.development = true;
    // Two of three are none: no number is made up for the third, in
    // development either.
    var two = given;
    two.strangers = null;
    var two_development = two;
    two_development.development = true;
    var person_small = given;
    person_small.person = 16 * mib - 1;
    var strangers_small = given;
    strangers_small.strangers = 16 * mib - 1;
    var strangers_large = given;
    strangers_large.strangers = 2048 * mib + 1;
    var site_large = given;
    site_large.site = 65536 * mib + 1;
    for ([_]Case{
        .{ unused, null, null },
        .{ given, taken, null },
        .{ development, Limits.recommended, null },
        .{ development_given, taken, null },
        .{ none, null, missing },
        .{ two, null, missing },
        .{ two_development, null, missing },
        .{ unused_given, null, "this application packs no files" },
        .{ person_small, null, "--pack-hour-person is under 16MiB" },
        .{ strangers_small, null, "--pack-hour-strangers is under --pack-hour-person" },
        .{ strangers_large, null, "--pack-hour-strangers is over --pack-hour-site" },
        .{ site_large, null, "--pack-hour-site is over 64GiB" },
    }) |case| {
        text.clearRetainingCapacity();
        const says = case[2] orelse {
            try testing.expectEqual(case[1], try hour_limits_read(text.writer(), &case[0]));
            try testing.expectEqual(0, text.items.len);
            continue;
        };
        try testing.expectError(error.StartRefused, hour_limits_read(text.writer(), &case[0]));
        try testing.expect(std.mem.indexOf(u8, text.items, says) != null);
        try testing.expect(std.mem.startsWith(u8, text.items, "error["));
    }
    // What is recommended is said as a start takes it.
    text.clearRetainingCapacity();
    try testing.expectError(error.StartRefused, hour_limits_read(text.writer(), &none));
    try testing.expect(std.mem.indexOf(u8, text.items, hour_recommended) != null);
}

test "pack start: which store, and what is refused" {
    const good: Given = .{
        .used = true,
        .address = "https://files.example.com/shop-files",
        .key_id = "KEYID0123",
        .secret = "s3cr3t/value",
        .development = false,
    };
    var text = std.ArrayList(u8).init(testing.allocator);
    defer text.deinit();

    const account = (try settings_read(text.writer(), &good)).?.bucket;
    try testing.expectEqualStrings("shop-files", account.bucket);
    var given = good;
    given.development = true;
    try testing.expect((try settings_read(text.writer(), &given)).? == .bucket);
    given.address = null;
    try testing.expect((try settings_read(text.writer(), &given)).? == .folder);
    given.used = false;
    try testing.expectEqual(null, try settings_read(text.writer(), &given));
    try testing.expectEqual(0, text.items.len);

    const Field = enum { used, address, key_id, secret };
    const Row = struct { Field, ?[]const u8, []const u8 };
    for ([_]Row{
        .{ .used, null, "packs no files" },
        .{ .address, null, "no bucket is set" },
        .{ .address, "http://files.example.com/shop", "is not the address" },
        .{ .address, "https://files.example.com/", "the name of a bucket" },
        .{ .key_id, null, "PACK_KEY_ID is not in the environment" },
        .{ .key_id, "not/an/id", "PACK_KEY_ID is not a key's id" },
        .{ .secret, null, "PACK_SECRET is not in the environment" },
        .{ .secret, "with a space", "PACK_SECRET is not a key's secret" },
    }) |row| {
        given = good;
        switch (row[0]) {
            .used => given.used = false,
            inline else => |field| @field(given, @tagName(field)) = row[1],
        }
        text.clearRetainingCapacity();
        try testing.expectError(error.StartRefused, settings_read(text.writer(), &given));
        try testing.expect(std.mem.startsWith(u8, text.items, "error["));
        try testing.expect(std.mem.indexOf(u8, text.items, row[2]) != null);
        try testing.expect(std.mem.indexOf(u8, text.items, "  = help: ") != null);
        // Whatever was given as the key is not said.
        for ([_][]const u8{ "s3cr3t", "KEYID0123", "not/an/id", "with a space" }) |secret| {
            try testing.expect(std.mem.indexOf(u8, text.items, secret) == null);
        }
    }
}

fn test_resolve(_: []const u8, port: u16, found: *pack_call.Addresses) anyerror!void {
    found.push(std.net.Address.initIp4(.{ 127, 0, 0, 1 }, port));
}

test "pack start: the bucket is asked before the site opens" {
    const server = try testing.allocator.create(bucket_server.BucketServer);
    defer testing.allocator.destroy(server);

    try server.start(testing.allocator, testing.random_seed);
    defer server.stop();

    var trusted = try server.identity.bundle(testing.allocator);
    defer trusted.deinit(testing.allocator);

    const minute_s = std.time.s_per_min;
    const Row = struct {
        /// The provider's clock ahead of this machine's.
        clock_s: i64 = 0,
        oddity: bucket_server.Oddity = .none,
        manner: bucket_server.Manner = .good,
        secret: ?[]const u8 = null,
        starts: bool = true,
        /// What is said, or nothing.
        says: []const u8 = "",
    };
    for ([_]Row{
        .{},
        .{ .clock_s = 4 * minute_s },
        .{ .clock_s = -4 * minute_s },
        .{ .clock_s = 6 * minute_s, .starts = false, .says = "minutes behind the bucket's" },
        .{ .clock_s = -7 * minute_s, .starts = false, .says = "minutes ahead of the bucket's" },
        // So far that the provider itself refuses: still said as a clock.
        .{ .clock_s = 90 * minute_s, .starts = false, .says = "minutes behind the bucket's" },
        .{ .oddity = .bucket_gone, .starts = false, .says = "no bucket has this name" },
        .{ .secret = "another", .starts = false, .says = "look at PACK_SECRET" },
        .{ .oddity = .put_denied, .starts = false, .says = "a small file was sent" },
        .{ .oddity = .failing, .says = "warning: the bucket could not be reached" },
        .{ .manner = .no_answer, .says = "warning: the bucket could not be reached" },
        // Last: what it put there stays.
        .{ .oddity = .delete_denied, .starts = false, .says = "allowed to read, write, list" },
    }) |row| {
        errdefer std.debug.print("pack start: {any}\n", .{row});
        server.clock_set(row.clock_s);
        server.answer_oddly(row.oddity);
        server.misbehave(row.manner, std.math.maxInt(u32));
        var account = server.account();
        if (row.secret) |secret| account.secret = secret;

        var text = std.ArrayList(u8).init(testing.allocator);
        defer text.deinit();

        const opened = PackFiles.bucket_open(testing.allocator, text.writer(), .{
            .account = account,
            .small = .{ .attempt_ms = 3_000, .wait_ms = 1_000 },
            .trusted = trusted,
            .resolve = test_resolve,
        });
        if (opened) |files| {
            files.cloud.stop();
            testing.allocator.destroy(files);
            try testing.expect(row.starts);
        } else |err| {
            try testing.expectEqual(error.StartRefused, err);
            try testing.expect(!row.starts);
        }
        if (row.says.len == 0) try testing.expectEqualStrings("", text.items);
        // What the start put there is gone, unless it may not delete.
        const left: usize = @intFromBool(row.oddity == .delete_denied);
        try testing.expectEqual(left, server.objects_count());
        try testing.expect(std.mem.indexOf(u8, text.items, row.says) != null);
    }
}

test "pack start: no core dump is left" {
    const before = try std.posix.getrlimit(.CORE);
    core_dumps_off();
    const after = try std.posix.getrlimit(.CORE);
    try testing.expectEqual(@min(1, before.max), after.cur);
    try testing.expectEqual(before.max, after.max);
    try std.posix.setrlimit(.CORE, before);
}
