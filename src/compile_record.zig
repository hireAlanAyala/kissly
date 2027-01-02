//! The record of a project's builds: each build leaves one file, and
//! another process hands it to the compiler's own application
//! (`packages/compiler`), which keeps it (`compile_record_feed.zig`).
//!
//! **A build writes that file and does nothing else.** It does not know
//! whether the application runs, and waits for nothing. What goes wrong
//! here is a line in `log_name`, and the build is the same.
//!
//! The record is on only where the application was built to keep it:
//! `zig build compiler-app -- --record` leaves a file in the cache that names
//! its folder (`compile_record_place.zig`). Nobody else has one, and then nothing is
//! written in a project.
//!
//! In a project, all of it in `framework/compiler/<id>/`, where `<id>` is of
//! the application and of the Kissly that built it:
//!
//! - `spool/`: the builds not handed on yet, the newest `spool_files_max`.
//! - `data/`: the application's database.
//! - `failed/`: the last builds it did not keep by a fault.
//! - `feed.lock` and `feed.log`: of the process that hands them on.
//!
//! And in `framework/compiler/watch/`, whether the application makes the same
//! files as the scanner (`compile_record_watch.zig`).
//!
//! **The record is never the only copy of anything a build needs**, so each of
//! these can be deleted at any time.

const std = @import("std");
const assert = std.debug.assert;
const stdx = @import("stdx");

const compile_facts_scan = @import("compile_facts_scan.zig");
const emit = @import("compile").emit;
const facts = @import("compile").facts;
const place = @import("compile_record_place.zig");
const toolchain = @import("toolchain.zig");
const watch = @import("compile_record_watch.zig");

const Id = place.Id;

pub const folder_all = "framework/compiler";
pub const spool_name = "spool";
pub const data_name = "data";
pub const failed_name = "failed";
pub const lock_name = "feed.lock";
pub const log_name = "feed.log";

/// How many builds wait to be handed on: with one process for it after each
/// build there is one, and more only while it cannot do its work. Each has
/// every source of the project: some hundred kilobytes, and some megabytes
/// for a thousand actions.
pub const spool_files_max = 32;

/// How many that were not kept by a fault stay, for who looks at the fault.
pub const failed_files_max = 4;

/// How often one build is handed on: a server that dies of it would die of it
/// again, and hold up every build after it.
pub const tries_max = 3;

/// The bytes of one build's file. A project with more in its sources is not
/// kept, which the log says.
pub const file_bytes_max = 64 * 1024 * 1024;

const Sha256 = std.crypto.hash.sha2.Sha256;

/// The id under which the application keeps a build, from its file. The same
/// at each try, so that a build handed on again is known. The file's name is
/// in it: two builds of the same sources are two builds.
pub fn build_id(name: Name, bytes: []const u8) [32]u8 {
    assert(bytes.len > 0);
    var first = name;
    first.tries = 0;
    var hasher = Sha256.init(.{});
    hasher.update(first.text().const_slice());
    hasher.update(bytes);
    return std.fmt.bytesToHex(hasher.finalResult()[0..16].*, .lower);
}

// =====================================================================
// The name of a build's file
// =====================================================================

/// `<when>-<process>.<tries>`: in the order of time when sorted by name.
pub const Name = struct {
    time_ms: u64,
    process: u32,
    tries: u8,

    const bytes_max = 13 + 1 + 10 + 1 + 1;
    pub const Text = stdx.BoundedArrayType(u8, bytes_max);

    comptime {
        assert(tries_max < 10); // One digit.
    }

    pub fn text(name: Name) Text {
        assert(name.time_ms < 10_000_000_000_000); // To the year 2286.
        assert(name.tries <= tries_max);
        var buffer: [bytes_max]u8 = undefined;
        const written = std.fmt.bufPrint(&buffer, "{d:0>13}-{d}.{d}", .{
            name.time_ms, name.process, name.tries,
        }) catch unreachable;
        return Text.from_slice(written) catch unreachable;
    }

    /// Null: no file of ours.
    pub fn parse(given: []const u8) ?Name {
        const dash = std.mem.indexOfScalar(u8, given, '-') orelse return null;
        const dot = std.mem.indexOfScalar(u8, given, '.') orelse return null;
        if (dash != 13 or dot < dash) return null;
        const name: Name = .{
            .time_ms = std.fmt.parseInt(u64, given[0..dash], 10) catch return null,
            .process = std.fmt.parseInt(u32, given[dash + 1 .. dot], 10) catch return null,
            .tries = std.fmt.parseInt(u8, given[dot + 1 ..], 10) catch return null,
        };
        if (name.tries > tries_max) return null;
        // One way of being written.
        if (!std.mem.eql(u8, name.text().const_slice(), given)) return null;
        return name;
    }

    fn before(_: void, a: Name, b: Name) bool {
        if (a.time_ms != b.time_ms) return a.time_ms < b.time_ms;
        if (a.process != b.process) return a.process < b.process;
        return a.tries < b.tries;
    }
};

/// The builds' files of a folder, the oldest first.
pub fn names_read(arena: std.mem.Allocator, folder: std.fs.Dir) ![]const Name {
    var names = std.ArrayList(Name).init(arena);
    var entries = folder.iterate();
    while (try entries.next()) |entry| {
        if (entry.kind != .file) continue;
        try names.append(Name.parse(entry.name) orelse continue);
    }
    std.mem.sort(Name, names.items, {}, Name.before);
    return names.items;
}

/// Delete all but the newest `count_max` of them, and say which. Another
/// process may take one away meanwhile.
pub fn names_trim(arena: std.mem.Allocator, folder: std.fs.Dir, count_max: u32) ![]const Name {
    const names = try names_read(arena, folder);
    if (names.len <= count_max) return &.{};
    var deleted = std.ArrayList(Name).init(arena);
    for (names[0 .. names.len - count_max]) |name| {
        folder.deleteFile(name.text().const_slice()) catch |err| switch (err) {
            error.FileNotFound => continue,
            else => return err,
        };
        try deleted.append(name);
    }
    return deleted.items;
}

// =====================================================================
// A build's file
// =====================================================================

/// What a build is made of: what the application is given of it
/// (`compile_orchestrator.Options`), and what the scanner made of it.
pub const Build = struct {
    options: facts.Options,
    /// Where its generated files are, from the project's folder.
    folder: []const u8,
    /// `operations.json`.
    operations: []const u8,
    /// In the order of their paths, and each one's text.
    files: []const facts.File,
    texts: []const []const u8,
    /// The emitters' own, before what the command adds to each file.
    made: emit.Texts,
};

const magic = "a build of a project, 2\n";

/// Of `body_max` when the project says none.
const body_max_none = std.math.maxInt(u32);

/// Each number little-endian, each text after its length, and at the end the
/// hash of all before it.
pub fn encode(bytes: *std.ArrayList(u8), build: *const Build) !void {
    try encode_given(bytes, build);
    try encode_made(bytes, &build.made);
}

/// All but `build.made`, which a build has later.
fn encode_given(bytes: *std.ArrayList(u8), build: *const Build) !void {
    assert(bytes.items.len == 0);
    assert(build.files.len == build.texts.len);
    facts.files_check(build.files);
    try bytes.appendSlice(magic);
    const writer = bytes.writer();
    try writer.writeInt(u64, facts.made_by(), .little);
    if (build.options.body_max) |body_max| assert(body_max != body_max_none);
    try writer.writeInt(u32, build.options.body_max orelse body_max_none, .little);
    try writer.writeByte(switch (build.options.zig) {
        .server => 1,
        .process => 2,
    });
    try writer.writeByte(@intFromBool(build.options.development));
    try text_write(bytes, build.folder);
    try text_write(bytes, build.operations);
    try writer.writeInt(u32, @intCast(build.files.len), .little);
    for (build.files, build.texts) |*file, text| {
        assert(file.bytes == text.len);
        try text_write(bytes, file.path);
        try writer.writeByte(@intFromEnum(file.language));
        try writer.writeInt(u128, file.text_hash, .little);
        try text_write(bytes, text);
        var list = std.ArrayList(u8).init(bytes.allocator);
        defer list.deinit();

        try facts.json_write(file, list.writer());
        try text_write(bytes, list.items);
        if (bytes.items.len > file_bytes_max) return error.BuildTooLarge;
    }
}

fn encode_made(bytes: *std.ArrayList(u8), made: *const emit.Texts) !void {
    assert(bytes.items.len > magic.len);
    try text_write(bytes, made.project);
    try text_write(bytes, made.manifest);
    if (bytes.items.len > file_bytes_max) return error.BuildTooLarge;
    var digest: [Sha256.digest_length]u8 = undefined;
    Sha256.hash(bytes.items, &digest, .{});
    try bytes.appendSlice(&digest);
}

fn text_write(bytes: *std.ArrayList(u8), text: []const u8) !void {
    try bytes.writer().writeInt(u32, @intCast(text.len), .little);
    try bytes.appendSlice(text);
}

pub const DecodeError = error{
    OutOfMemory,
    /// Not what `encode` writes.
    BuildDamaged,
    /// Of a Kissly whose facts are others.
    BuildOfOther,
};

/// What `encode` wrote. It holds parts of `bytes`.
pub fn decode(arena: std.mem.Allocator, bytes: []const u8) DecodeError!Build {
    const size = magic.len + Sha256.digest_length;
    if (bytes.len < size) return error.BuildDamaged;
    const body = bytes[0 .. bytes.len - Sha256.digest_length];
    var digest: [Sha256.digest_length]u8 = undefined;
    Sha256.hash(body, &digest, .{});
    if (!std.mem.eql(u8, &digest, bytes[body.len..])) return error.BuildDamaged;
    if (!std.mem.startsWith(u8, body, magic)) return error.BuildOfOther;

    var reader: Reader = .{ .bytes = body, .at = magic.len };
    if (try reader.number(u64) != facts.made_by()) return error.BuildOfOther;
    const body_max = try reader.number(u32);
    const options: facts.Options = .{
        .body_max = if (body_max == body_max_none) null else body_max,
        .zig = switch (try reader.number(u8)) {
            1 => .server,
            2 => .process,
            else => return error.BuildDamaged,
        },
        .development = switch (try reader.number(u8)) {
            0 => false,
            1 => true,
            else => return error.BuildDamaged,
        },
    };
    const folder = try reader.text();
    const operations = try reader.text();
    const count = try reader.number(u32);
    // Each takes more bytes than one.
    if (count > body.len) return error.BuildDamaged;
    const files = try arena.alloc(facts.File, count);
    const texts = try arena.alloc([]const u8, count);
    for (files, texts) |*file, *text| {
        const path = try reader.text();
        const language = std.meta.intToEnum(facts.Language, try reader.number(u8)) catch
            return error.BuildDamaged;
        const text_hash = try reader.number(u128);
        text.* = try reader.text();
        file.* = .{
            .path = path,
            .language = language,
            .bytes = @intCast(text.len),
            .text_hash = text_hash,
            .made_by = facts.made_by(),
            .facts = facts.json_read(arena, &.{try reader.text()}) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                error.FactsDamaged => return error.BuildDamaged,
            },
        };
    }
    const made: emit.Texts = .{ .project = try reader.text(), .manifest = try reader.text() };
    if (reader.at != body.len) return error.BuildDamaged;
    // The hash holds: these are bytes of `encode`.
    facts.files_check(files);
    return .{
        .options = options,
        .folder = folder,
        .operations = operations,
        .files = files,
        .texts = texts,
        .made = made,
    };
}

const Reader = struct {
    bytes: []const u8,
    at: usize,

    fn take(reader: *Reader, count: usize) error{BuildDamaged}![]const u8 {
        if (count > reader.bytes.len - reader.at) return error.BuildDamaged;
        defer reader.at += count;

        return reader.bytes[reader.at..][0..count];
    }

    fn number(reader: *Reader, comptime T: type) error{BuildDamaged}!T {
        const bytes = try reader.take(@sizeOf(T));
        return std.mem.readInt(T, bytes[0..@sizeOf(T)], .little);
    }

    fn text(reader: *Reader) error{BuildDamaged}![]const u8 {
        return reader.take(try reader.number(u32));
    }
};

// =====================================================================
// What a build does
// =====================================================================

/// Of one build of the project in the working directory, whose lock the
/// caller holds (`build_lock.zig`), so nobody else writes in `spool/`.
pub const Recorder = struct {
    arena: std.mem.Allocator,
    id: Id,
    /// The file, once the scan passed, and whole once both texts are made.
    bytes: std.ArrayList(u8),
    whole: bool = false,
    /// Why there is none, when it is a fault.
    fault: ?anyerror = null,

    /// Null: no application keeps the record.
    pub fn init(arena: std.mem.Allocator) ?Recorder {
        var cache = toolchain.cache_open(arena) catch return null;
        defer cache.dir.close();

        return .{
            .arena = arena,
            .id = place.pointer_read(cache.dir) orelse return null,
            .bytes = std.ArrayList(u8).init(arena),
        };
    }

    /// It is given what the scan gives who makes both texts, and makes none:
    /// the emitters do.
    pub fn maker(recorder: *Recorder) compile_facts_scan.TextsMaker {
        return .{ .context = recorder, .make = make, .made = made_take };
    }

    fn make(
        context: *anyopaque,
        arena: std.mem.Allocator,
        given: *const compile_facts_scan.TextsMaker.Given,
    ) anyerror!?emit.Texts {
        const recorder: *Recorder = @ptrCast(@alignCast(context));
        recorder.scan_take(arena, given) catch |err| {
            recorder.bytes.clearAndFree();
            recorder.fault = err;
        };
        return null;
    }

    fn scan_take(
        recorder: *Recorder,
        arena: std.mem.Allocator,
        given: *const compile_facts_scan.TextsMaker.Given,
    ) !void {
        const project = try compile_facts_scan.project_of_scan(arena, given.scan);
        const texts = try arena.alloc([]const u8, project.files.len);
        for (project.files, texts) |*file, *text| {
            text.* = for (given.files) |*source| {
                if (std.mem.eql(u8, source.path, file.path)) break source.content;
            } else unreachable; // The facts are of these files.
        }
        try encode_given(&recorder.bytes, &.{
            .options = project.options,
            .folder = given.out_dir,
            .operations = try std.fs.cwd().readFileAlloc(
                arena,
                given.operations_path,
                operations_bytes_max,
            ),
            .files = project.files,
            .texts = texts,
            .made = undefined, // `made_take`.
        });
    }

    fn made_take(context: *anyopaque, texts: *const emit.Texts) void {
        const recorder: *Recorder = @ptrCast(@alignCast(context));
        assert(!recorder.whole);
        if (recorder.bytes.items.len == 0) return; // `scan_take` failed.
        encode_made(&recorder.bytes, texts) catch |err| {
            recorder.bytes.clearAndFree();
            recorder.fault = err;
            return;
        };
        recorder.whole = true;
    }

    /// The build is made: leave its file. Whether there is one to hand on.
    pub fn finish(recorder: *Recorder) bool {
        recorder.finish_try() catch |err| {
            recorder.fault = err;
        };
        const fault = recorder.fault orelse return recorder.bytes.items.len > 0;
        recorder.fault_say(fault) catch {}; // Nowhere is left to say it.
        return false;
    }

    fn finish_try(recorder: *Recorder) !void {
        // No action, or a fault: `scan_take` was not reached or failed.
        if (recorder.bytes.items.len == 0) return;
        assert(recorder.whole);
        var folder = try folder_open(recorder.arena, recorder.id);
        defer folder.close();

        var spool = try folder.makeOpenPath(spool_name, .{ .iterate = true });
        defer spool.close();

        const name = name_now().text();
        // Under a name that nobody takes for a build's until it is whole. A
        // build killed here left it, and this one writes over it.
        try spool.writeFile(.{ .sub_path = next_name, .data = recorder.bytes.items });
        try spool.rename(next_name, name.const_slice());
        for (try names_trim(recorder.arena, spool, spool_files_max)) |dropped| {
            try watch.say(dropped, &recorder.id, .dropped, "");
        }
    }

    fn name_now() Name {
        return .{
            .time_ms = @intCast(@max(0, std.time.milliTimestamp())),
            .process = @intCast(std.c.getpid()),
            .tries = 0,
        };
    }

    fn fault_say(recorder: *const Recorder, fault: anyerror) !void {
        var folder = try folder_open(recorder.arena, recorder.id);
        defer folder.close();

        const file = try log_open(folder);
        defer file.close();

        try file.writer().print("{d} a build was not kept: {s}\n", .{
            std.time.timestamp(), @errorName(fault),
        });
        try watch.say(name_now(), &recorder.id, switch (fault) {
            error.BuildTooLarge => .refused,
            else => .failed,
        }, @errorName(fault));
    }
};

const next_name = "next";

/// `operations.json`: a thousand actions, each with a name of some tens of
/// bytes.
const operations_bytes_max = 1024 * 1024;

/// This application's folder in the project. When it is made, those of
/// others go: what another Kissly read is never used again.
pub fn folder_open(arena: std.mem.Allocator, id: Id) !std.fs.Dir {
    const cwd = std.fs.cwd();
    const path = try std.fs.path.join(arena, &.{ folder_all, &id });
    if (cwd.openDir(path, .{})) |folder| return folder else |err| switch (err) {
        error.FileNotFound => {},
        else => return err,
    }
    {
        var all = try cwd.makeOpenPath(folder_all, .{ .iterate = true });
        defer all.close();

        var others = std.ArrayList([]const u8).init(arena);
        var entries = all.iterate();
        while (try entries.next()) |entry| {
            if (!place.id_valid(entry.name)) continue;
            try others.append(try arena.dupe(u8, entry.name));
        }
        // One whose builds are being handed on writes to files that are gone,
        // and ends.
        for (others.items) |other| try all.deleteTree(other);
    }
    return cwd.makeOpenPath(path, .{});
}

/// What is said of the record, appended to. It is begun again when it is
/// longer than what anyone reads.
pub fn log_open(folder: std.fs.Dir) !std.fs.File {
    const file = try folder.createFile(log_name, .{ .truncate = false });
    errdefer file.close();

    const size = try file.getEndPos();
    if (size > log_bytes_max) try file.setEndPos(0) else try file.seekTo(size);
    return file;
}

const log_bytes_max = 1024 * 1024;

const testing = std.testing;

fn fact_of_test(line: u32) facts.Fact {
    return facts.table_fact(.{ .start = 0, .end = 2, .line = line }, .{ .name = "orders" });
}

fn file_of_test(path: []const u8, text: []const u8, list: []const facts.Fact) facts.File {
    var digest: [32]u8 = undefined;
    Sha256.hash(text, &digest, .{});
    return .{
        .path = path,
        .language = .zig,
        .bytes = @intCast(text.len),
        .text_hash = std.mem.readInt(u128, digest[0..16], .big),
        .made_by = facts.made_by(),
        .facts = list,
    };
}

test "compile record: a build comes back as it was left, and no damaged one does" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const build: Build = .{
        .options = .{ .body_max = 4096, .zig = .process, .development = true },
        .folder = "framework",
        .operations = "{}\n",
        .files = &.{
            file_of_test("src/a.zig", "one", &.{ fact_of_test(1), fact_of_test(2) }),
            file_of_test("src/b.zig", "\xff\x00", &.{}),
        },
        .texts = &.{ "one", "\xff\x00" },
        .made = .{ .project = "// project\n", .manifest = "{}" },
    };
    var bytes = std.ArrayList(u8).init(arena);
    try encode(&bytes, &build);
    try testing.expectEqualDeep(build, try decode(arena, bytes.items));

    // Every byte of it counts, and so does its end.
    for (bytes.items) |*byte| {
        byte.* ^= 1;
        defer byte.* ^= 1;

        try testing.expectError(error.BuildDamaged, decode(arena, bytes.items));
    }
    for (0..bytes.items.len) |size| {
        try testing.expectError(error.BuildDamaged, decode(arena, bytes.items[0..size]));
    }
    // Whole, and written by another.
    bytes.items[magic.len] ^= 1;
    const body = bytes.items[0 .. bytes.items.len - Sha256.digest_length];
    Sha256.hash(body, bytes.items[body.len..][0..Sha256.digest_length], .{});
    try testing.expectError(error.BuildOfOther, decode(arena, bytes.items));
}

test "compile record: the name of a build's file is one of ours, or none" {
    const name: Name = .{ .time_ms = 1_798_885_406_123, .process = 77, .tries = 2 };
    try testing.expectEqualStrings("1798885406123-77.2", name.text().const_slice());
    try testing.expectEqualDeep(name, Name.parse("1798885406123-77.2").?);
    for ([_][]const u8{
        "",
        "next",
        "1798885406123-77",
        "1798885406123.2",
        "1798885406123-77.",
        "1798885406123-77.4",
        "1798885406123-077.2",
        "179888540612-77.2",
        "+798885406123-77.2",
        "1798885406123-77.2.next",
    }) |text| try testing.expectEqual(null, Name.parse(text));
}

test "compile record: the newest builds stay, and nothing else is deleted" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();

    try tmp.dir.writeFile(.{ .sub_path = "next", .data = "" });
    for ([_]u64{ 5, 3, 9, 1 }) |time_ms| {
        const name: Name = .{ .time_ms = time_ms, .process = 10, .tries = 0 };
        try tmp.dir.writeFile(.{ .sub_path = name.text().const_slice(), .data = "" });
    }
    try testing.expectEqual(0, (try names_trim(arena, tmp.dir, 4)).len);
    try testing.expectEqual(4, (try names_read(arena, tmp.dir)).len);
    const deleted = try names_trim(arena, tmp.dir, 2);
    try testing.expectEqual(2, deleted.len);
    try testing.expectEqual(1, deleted[0].time_ms);
    try testing.expectEqual(3, deleted[1].time_ms);
    const names = try names_read(arena, tmp.dir);
    try testing.expectEqual(2, names.len);
    try testing.expectEqual(5, names[0].time_ms);
    try testing.expectEqual(9, names[1].time_ms);
    try tmp.dir.access("next", .{});
}

test "compile record: a build's id is the same at each try, and no other build's" {
    const name: Name = .{ .time_ms = 1_798_000_000_000, .process = 7, .tries = 0 };
    const id = build_id(name, "a");
    var other = name;
    other.tries = 2;
    try std.testing.expectEqualStrings(&id, &build_id(other, "a"));
    try std.testing.expect(!std.mem.eql(u8, &id, &build_id(name, "b")));
    other.process = 8;
    try std.testing.expect(!std.mem.eql(u8, &id, &build_id(other, "a")));
}
