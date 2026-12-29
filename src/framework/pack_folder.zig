//! A store of packed files in a folder: for `dev` and for tests, so that
//! `pack` can be tried with no cloud account. A real site keeps its files
//! in a bucket (`pack_cloud.zig`; why: `docs/plans/pack.md`, change 7).
//!
//! The contract is the same (`pack_store.zig`); what a bucket promises
//! beyond it is not here. **No speed**: a call does its whole work in
//! `submit`, in the server's own loop, up to 16 MiB of it. **No
//! durability**: nothing is synced, so a power cut may take a file whose
//! row stayed. Nothing watches how full the disk is.
//!
//! A file is written beside its place under a name of its own and linked
//! to its place when it is whole. A link never replaces, so of two puts
//! one wins, and a server that dies leaves an unfinished file, never half
//! a one. Those are removed at the next start.
//!
//! A browser sends a file here in parts, through the server's own
//! connection (`connection_upload.zig`): `upload_begin`, `upload_write`
//! for each part, `upload_end`. The store's own puts go the same way.

const std = @import("std");
const assert = std.debug.assert;
const stdx = @import("stdx");

const auth = @import("auth.zig");
const pack_link = @import("pack_link.zig");
const pack_memory = @import("pack_memory.zig");
const pack_name = @import("pack_name.zig");
const pack_store = @import("pack_store.zig");
const Object = pack_name.Object;
const Call = pack_store.Call;
const Answer = pack_store.Answer;

/// What an unfinished file's name begins with. No key does.
const unfinished_prefix = "unfinished-";

/// Whether a file of this name is one a store made here: a packed file, or
/// one that was not finished. What a reset deletes, and nothing beside it.
pub fn name_ours(name: []const u8) bool {
    if (std.mem.startsWith(u8, name, unfinished_prefix)) return true;
    var key_buffer: [pack_name.key_size_max]u8 = undefined;
    const key = std.fmt.bufPrint(&key_buffer, pack_name.key_prefix ++ "{s}", .{name}) catch
        return false;
    return Object.key_read(key) != null;
}

/// The most entries of the folder that one pass over it reads. What it
/// bounds: a `list`, and the start. Why a million: years of a developer's
/// uploads; reading them takes about a second. An excess: a `list` cannot
/// tell, and a start leaves the unfinished files past it.
const entries_max = 1_000_000;

pub const page_size = std.heap.page_size_min;

pub const Folder = struct {
    directory: std.fs.Dir,
    now_ms: i64,
    link_key: auth.Key,
    /// Numbers the unfinished files of this run.
    puts: u64 = 0,
    calls: stdx.BoundedArrayType(*Call, pack_store.calls_max) = .{},
    answers: [pack_store.calls_max]Answer = undefined,

    /// `directory` is the store's own, opened with `iterate`; the caller
    /// closes it. One server at a time: a second would remove the first's
    /// unfinished files.
    pub fn init(directory: std.fs.Dir, now_ms: i64, link_key: auth.Key) !Folder {
        assert(now_ms > 0);
        var entries = directory.iterate();
        for (0..entries_max) |_| {
            const entry = try entries.next() orelse break;
            if (std.mem.startsWith(u8, entry.name, unfinished_prefix)) {
                try directory.deleteFile(entry.name);
            }
        }
        return .{ .directory = directory, .now_ms = now_ms, .link_key = link_key };
    }

    // The contract.

    pub fn room(store: *const Folder) bool {
        return store.calls.count() < pack_store.calls_max;
    }

    pub fn submit(store: *Folder, call: *Call) void {
        call.check();
        assert(store.room());
        const answer = switch (call.request) {
            .put => |*put| store.do_put(&put.object, put.bytes),
            .stat => |*object| store.do_stat(object),
            .get => |*get| store.do_get(&get.object, get.into),
            .list => |*list| store.do_list(list.kind, list.hour, list.after, list.into),
            .delete => |*object| store.do_delete(object),
        } catch |err| Answer{
            .cannot_tell = pack_store.Doubt.init(.disk, 0, @errorName(err)),
        };
        // Given at the tick, as every store does.
        store.answers[store.calls.count()] = answer;
        store.calls.push(call);
    }

    pub fn tick(store: *Folder, now_ms: i64) void {
        store.now_ms = now_ms;
        for (store.calls.const_slice(), store.answers[0..store.calls.count()]) |call, answer| {
            call.answered(answer);
        }
        store.calls.clear();
    }

    pub fn link(
        store: *const Folder,
        object: *const Object,
        download: []const u8,
        buffer: *[pack_store.link_size_max]u8,
    ) []const u8 {
        return pack_link.write(buffer, object, download, store.now_ms, &store.link_key);
    }

    /// The file that whoever asks for `address` now may be sent: the
    /// server asks, since here the server is who the address leads to.
    pub fn link_open(store: *const Folder, address: []const u8) ?pack_link.Opened {
        return pack_link.open(address, store.now_ms, &store.link_key);
    }

    // The files. An object's file is its key without the prefix.

    fn file_name(object: *const Object, buffer: *[pack_name.key_size_max]u8) []const u8 {
        return object.key_write(buffer)[pack_name.key_prefix.len..];
    }

    /// A file on its way in, whose name nobody can see yet.
    pub const Upload = struct {
        object: Object,
        file: std.fs.File,
        number: u64,
        /// The bytes that are still to come.
        left: u32,

        const Name = [unfinished_prefix.len + 20]u8;

        fn unfinished(upload: *const Upload, buffer: *Name) []const u8 {
            return std.fmt.bufPrint(buffer, unfinished_prefix ++ "{d}", .{upload.number}) catch
                unreachable;
        }
    };

    /// Null: the time to begin it is over.
    pub fn upload_begin(store: *Folder, object: *const Object) !?Upload {
        assert(object.size <= pack_store.size_max);
        if (!pack_store.pass_holds(object, store.now_ms)) return null;
        store.puts += 1;
        var upload: Upload = .{
            .object = object.*,
            .file = undefined,
            .number = store.puts,
            .left = object.size,
        };
        var buffer: Upload.Name = undefined;
        const name = upload.unfinished(&buffer);
        upload.file = try store.directory.createFile(name, .{ .exclusive = true });
        return upload;
    }

    pub fn upload_write(_: *Folder, upload: *Upload, bytes: []const u8) !void {
        assert(bytes.len <= upload.left);
        try upload.file.writeAll(bytes);
        upload.left -= @intCast(bytes.len);
    }

    /// It will not be finished: nothing of it stays. A file that could not
    /// be removed is removed at the next start.
    pub fn upload_drop(store: *Folder, upload: *Upload) void {
        upload.file.close();
        var buffer: Upload.Name = undefined;
        store.directory.deleteFile(upload.unfinished(&buffer)) catch {};
        upload.* = undefined;
    }

    /// It is whole: given its place, if that is free.
    pub fn upload_end(store: *Folder, upload: *Upload) !enum { saved, exists } {
        assert(upload.left == 0);
        defer store.upload_drop(upload);

        var buffer: Upload.Name = undefined;
        const unfinished = upload.unfinished(&buffer);
        var name_buffer: [pack_name.key_size_max]u8 = undefined;
        const name = file_name(&upload.object, &name_buffer);
        const fd = store.directory.fd;
        std.posix.linkat(fd, unfinished, fd, name, 0) catch |err| {
            switch (err) {
                error.PathAlreadyExists => return .exists,
                else => return err,
            }
        };
        return .saved;
    }

    fn do_put(store: *Folder, object: *const Object, bytes: []const u8) !Answer {
        var upload = try store.upload_begin(object) orelse
            return .{ .cannot_tell = pack_store.Doubt.init(.pass_ended, 0, "") };
        store.upload_write(&upload, bytes) catch |err| {
            store.upload_drop(&upload);
            return err;
        };
        return switch (try store.upload_end(&upload)) {
            .saved => .saved,
            .exists => .exists,
        };
    }

    fn do_stat(store: *Folder, object: *const Object) !Answer {
        var name_buffer: [pack_name.key_size_max]u8 = undefined;
        const stat = store.directory.statFile(file_name(object, &name_buffer)) catch |err| {
            switch (err) {
                error.FileNotFound => return .not_there,
                else => return err,
            }
        };
        return .{ .there = stat.size };
    }

    fn do_get(store: *Folder, object: *const Object, into: []u8) !Answer {
        var name_buffer: [pack_name.key_size_max]u8 = undefined;
        const name = file_name(object, &name_buffer);
        const file = store.directory.openFile(name, .{}) catch |err| switch (err) {
            error.FileNotFound => return .not_there,
            else => return err,
        };
        defer file.close();

        const size = (try file.stat()).size;
        if (size != object.size) return error.SizeIsNotTheNames;
        const read = try file.readAll(into[0..object.size]);
        if (read != object.size) return error.SizeIsNotTheNames;
        return .{ .there = object.size };
    }

    /// The file as it is on the disk, for a connection to send from; the
    /// caller unmaps it unless it is empty. A file cut short while it is
    /// sent ends the send with an error: the kernel reads it, not this
    /// program.
    pub fn file_map(store: *const Folder, object: *const Object) ![]align(page_size) const u8 {
        var name_buffer: [pack_name.key_size_max]u8 = undefined;
        const file = try store.directory.openFile(file_name(object, &name_buffer), .{});
        defer file.close();

        const size = (try file.stat()).size;
        if (size != object.size) return error.SizeIsNotTheNames;
        // Nothing maps no bytes.
        if (size == 0) return &.{};
        const flags: std.posix.MAP = .{ .TYPE = .SHARED };
        return try std.posix.mmap(null, object.size, std.posix.PROT.READ, flags, file.handle, 0);
    }

    fn do_list(
        store: *Folder,
        kind: pack_name.Kind,
        hour: u32,
        after: ?Object,
        into: []Object,
    ) !Answer {
        var count: u32 = 0;
        var more = false;
        var entries = store.directory.iterate();
        for (0..entries_max) |_| {
            const entry = try entries.next() orelse break;
            var key_buffer: [pack_name.key_size_max]u8 = undefined;
            const key = std.fmt.bufPrint(&key_buffer, pack_name.key_prefix ++ "{s}", .{
                entry.name,
            }) catch continue;
            const object = Object.key_read(key) orelse continue;
            if (object.kind != kind) continue;
            if (object.hour() != hour) continue;
            if (after) |previous| {
                if (!pack_store.less_than({}, previous, object)) continue;
            }
            if (!pack_memory.list_insert(into, &count, object)) more = true;
        } else return error.TooManyFiles;
        return .{ .listed = .{ .count = count, .more = more } };
    }

    fn do_delete(store: *Folder, object: *const Object) !Answer {
        var name_buffer: [pack_name.key_size_max]u8 = undefined;
        store.directory.deleteFile(file_name(object, &name_buffer)) catch |err| switch (err) {
            error.FileNotFound => {},
            else => return err,
        };
        return .deleted;
    }
};

// =====================================================================
// Tests
// =====================================================================

const testing = std.testing;
const pack_contract = @import("pack_contract.zig");

const test_key = auth.Key.init("kissly-pack-test-key-0123456789!");
const test_now_ms: i64 = 1_798_300_800_123;

const TestHarness = struct {
    store: *Folder,
    prng: stdx.PRNG,
    bytes_large: []u8,

    pub fn now_ms(harness: *TestHarness) i64 {
        return harness.store.now_ms;
    }

    pub fn turn(harness: *TestHarness) void {
        harness.store.tick(harness.store.now_ms + 1);
    }

    pub fn random(harness: *TestHarness) u128 {
        return harness.prng.int(u128) | 1;
    }

    pub fn follow(
        harness: *TestHarness,
        address: []const u8,
        into: []u8,
    ) pack_contract.Followed {
        const opened = harness.store.link_open(address) orelse return .refused;
        const get: pack_store.Request = .{ .get = .{ .object = opened.object, .into = into } };
        var call: Call = .{ .request = get };
        harness.store.submit(&call);
        harness.turn();
        return switch (call.answer.?) {
            .there => |size| .{ .bytes = into[0..@intCast(size)] },
            else => .refused,
        };
    }

    pub fn told(_: *TestHarness, _: *const Call) void {}

    pub const runs_max = 1;
};

test "pack folder: the contract, up to the largest file" {
    var directory = testing.tmpDir(.{ .iterate = true });
    defer directory.cleanup();

    const bytes_large = try testing.allocator.alloc(u8, 2 * pack_store.size_max);
    defer testing.allocator.free(bytes_large);

    var store = try Folder.init(directory.dir, test_now_ms, test_key);
    var harness: TestHarness = .{
        .store = &store,
        .prng = stdx.PRNG.from_seed_testing(),
        .bytes_large = bytes_large,
    };
    try pack_contract.ContractType(TestHarness).run(&harness);

    // Not a file is left, unfinished ones neither.
    var entries = directory.dir.iterate();
    try testing.expectEqual(null, try entries.next());
}

fn test_ask(store: *Folder, request: pack_store.Request) Answer {
    var call: Call = .{ .request = request };
    store.submit(&call);
    assert(call.answer == null);
    store.tick(store.now_ms + 1);
    return call.answer.?;
}

test "pack folder: what a server that died left, and what is not ours" {
    var directory = testing.tmpDir(.{ .iterate = true });
    defer directory.cleanup();

    const object: Object = .{
        .kind = .public,
        .time_ms = test_now_ms,
        .random = 5,
        .size = 3,
        .extension = .png,
    };
    var name_buffer: [pack_name.key_size_max]u8 = undefined;
    const name = Folder.file_name(&object, &name_buffer);

    try testing.expect(name_ours(name));
    try testing.expect(name_ours("unfinished-1"));
    for ([_][]const u8{ "notes.txt", "a" ** 200, "", name[1..], name[0 .. name.len - 1] }) |other| {
        try testing.expect(!name_ours(other));
    }
    try directory.dir.writeFile(.{ .sub_path = "unfinished-1", .data = "hal" });
    try directory.dir.writeFile(.{ .sub_path = "notes.txt", .data = "mine" });
    try directory.dir.writeFile(.{ .sub_path = "a" ** 200, .data = "" });
    var store = try Folder.init(directory.dir, test_now_ms, test_key);
    try testing.expectError(error.FileNotFound, directory.dir.access("unfinished-1", .{}));
    try directory.dir.access("notes.txt", .{});

    var page: [2]Object = undefined;
    const list: pack_store.Request = .{ .list = .{
        .kind = .public,
        .hour = object.hour(),
        .after = null,
        .into = &page,
    } };
    try testing.expectEqual(0, test_ask(&store, list).listed.count);
    const put: pack_store.Request = .{ .put = .{ .object = object, .bytes = "abc" } };
    try testing.expectEqual(.saved, test_ask(&store, put));
    try testing.expectEqual(1, test_ask(&store, list).listed.count);

    // A file somebody shortened is not read as if it were whole, and
    // `stat` says the size that it has.
    try directory.dir.writeFile(.{ .sub_path = name, .data = "ab" });
    var into: [3]u8 = undefined;
    const get: pack_store.Request = .{ .get = .{ .object = object, .into = &into } };
    const doubt = test_ask(&store, get).cannot_tell;
    try testing.expectEqual(.disk, doubt.cause);
    try testing.expectEqualStrings("SizeIsNotTheNames", doubt.code.const_slice());
    try testing.expectEqual(2, test_ask(&store, .{ .stat = object }).there);
}
