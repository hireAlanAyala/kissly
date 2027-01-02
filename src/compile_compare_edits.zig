//! Small changes to a project, drawn from a seed, for the series of builds
//! in `compile_compare.zig`: what a developer does between two saves, and
//! what a checkout of another branch does.
//!
//! Each change is a function of the random number and of the files as they
//! are, and its words are kept, so a series is made again from its seed.
//! Some leave a project that the build refuses, on purpose. It is put right
//! again after a few builds, or the rest of the series would compare one
//! error with itself.

const std = @import("std");
const assert = std.debug.assert;
const stdx = @import("stdx");

const tree = @import("compile_compare_tree.zig");

/// The most changes before one build: a save is one, a checkout some.
const changes_max = 8;

/// How many files a series may add to a project: an action more is a
/// longer build, and a series is about what is left over, not about size.
const files_added_max = 6;
const migrations_added_max = 6;

/// How many builds in a row may be refused before the project is put back
/// as it was last built: an error a developer leaves for a few saves.
const refused_max = 2;

/// How many texts each series remembers: some for each file.
const texts_max = 64;

const actions_folder = "src";
const assets_folder = "assets";
const note_path = assets_folder ++ "/note.txt";

const Change = enum {
    comment_add,
    lines_add,
    sql_change,
    sql_break,
    action_copy,
    file_delete,
    file_rename,
    mistake_make,
    text_back,
    migration_add,
    schema_change,
    file_touch,
    texts_exchange,
    asset_change,
};

const Text = struct { path: []const u8, text: []const u8 };

/// A project in a series.
pub const Edits = struct {
    /// Lives as long as the series: the texts and the words are in it.
    arena: std.mem.Allocator,
    random: stdx.PRNG,
    /// Each change made, a line each, and each build.
    said: std.ArrayList(u8),
    texts: std.ArrayList(Text),
    /// The source as it was when it was last built, and how many builds
    /// have been refused since.
    built: []const Text = &.{},
    refused: u32 = 0,
    files_added: u32 = 0,
    migrations_added: u32 = 0,
    /// Counts every new name: none is given twice.
    name_next: u32 = 1,
    mistakes: []const Mistake,

    pub const Mistake = struct { path: []const u8, from: []const u8, to: []const u8 };

    pub fn init(
        arena: std.mem.Allocator,
        seed: u64,
        mistakes: []const Mistake,
    ) Edits {
        return .{
            .arena = arena,
            .random = stdx.PRNG.from_seed(seed),
            .said = std.ArrayList(u8).init(arena),
            .texts = std.ArrayList(Text).init(arena),
            .mistakes = mistakes,
        };
    }

    pub fn say(edits: *Edits, comptime format: []const u8, arguments: anytype) !void {
        try edits.said.writer().print(format ++ "\n", arguments);
    }

    /// What the build of the project as it is now said.
    pub fn build_ended(edits: *Edits, project: std.fs.Dir, refused: bool) !void {
        if (refused) {
            edits.refused += 1;
        } else {
            edits.refused = 0;
            edits.built = try edits.source_read(project);
        }
    }

    /// Change the project: 1 to `changes_max` times, most often once.
    pub fn change(edits: *Edits, project: std.fs.Dir) !void {
        if (edits.refused > refused_max and edits.built.len > 0) {
            try edits.source_back(project);
            return;
        }
        const few = edits.random.chance(stdx.PRNG.ratio(3, 4));
        const count = if (few) 1 else edits.random.range_inclusive(u32, 2, changes_max);
        for (0..count) |_| {
            const made = edits.random.enum_weighted(Change, .{
                .comment_add = 6,
                .lines_add = 3,
                .sql_change = 5,
                .sql_break = 2,
                .action_copy = 5,
                .file_delete = 3,
                .file_rename = 3,
                .mistake_make = 3,
                .text_back = 6,
                .migration_add = 2,
                .schema_change = 1,
                .file_touch = 2,
                .texts_exchange = 1,
                .asset_change = 3,
            });
            try edits.change_make(project, made);
        }
    }

    fn change_make(edits: *Edits, project: std.fs.Dir, made: Change) !void {
        const sources = try edits.sources_list(project);
        // All were deleted: nothing but an earlier text can be changed.
        if (sources.len == 0) return edits.text_back(project);
        const path = sources[edits.random.index(sources)];
        switch (made) {
            .comment_add => {
                const text = try edits.text_read(project, path);
                try edits.text_write(project, path, try std.fmt.allocPrint(
                    edits.arena,
                    "{s}// note {d}\n",
                    .{ text, edits.name_take() },
                ));
                try edits.say("{s}: a comment added", .{path});
            },
            .lines_add => {
                const text = try edits.text_read(project, path);
                const after = try std.fmt.allocPrint(edits.arena, "\n{s}", .{text});
                try edits.text_write(project, path, after);
                try edits.say("{s}: an empty line at its start", .{path});
            },
            .sql_change => try edits.sql_change(project, path, "SELECT  "),
            .sql_break => try edits.sql_change(project, path, "SELECT no_such_column, "),
            .action_copy => try edits.action_copy(project, path),
            .file_delete => {
                // The last stays: a project of no action is one error.
                if (sources.len == 1) return;
                _ = try edits.text_read(project, path);
                try project.deleteFile(path);
                try edits.say("{s}: deleted", .{path});
            },
            .file_rename => {
                const ending = std.fs.path.extension(path);
                const renamed = try std.fmt.allocPrint(edits.arena, "{s}_{d}{s}", .{
                    path[0 .. path.len - ending.len], edits.name_take(), ending,
                });
                try project.rename(path, renamed);
                try edits.say("{s}: renamed to {s}", .{ path, renamed });
            },
            .mistake_make => try edits.mistake_make(project),
            .text_back => try edits.text_back(project),
            .migration_add => try edits.migration_add(project),
            .schema_change => {
                const text = try edits.text_read(project, "schema.sql");
                const name = edits.name_take();
                try edits.text_write(project, "schema.sql", try std.fmt.allocPrint(
                    edits.arena,
                    "{s}\nCREATE TABLE unmigrated_{d} (id TEXT PRIMARY KEY) STRICT;\n",
                    .{ text, name },
                ));
                try edits.say("schema.sql: a table that no migration makes", .{});
            },
            .file_touch => {
                const file = try project.openFile(path, .{ .mode = .read_write });
                defer file.close();

                const now = std.time.nanoTimestamp();
                try file.updateTimes(now, now);
                try edits.say("{s}: touched", .{path});
            },
            .texts_exchange => {
                const other = sources[edits.random.index(sources)];
                const text = try edits.text_read(project, path);
                const text_other = try edits.text_read(project, other);
                try edits.text_write(project, path, text_other);
                try edits.text_write(project, other, text);
                try edits.say("{s} and {s}: their texts exchanged", .{ path, other });
            },
            .asset_change => {
                if (edits.random.chance(stdx.PRNG.ratio(1, 3))) {
                    project.deleteTree(assets_folder) catch |err| return err;
                    return edits.say("{s}/: deleted", .{assets_folder});
                }
                try project.makePath(assets_folder);
                const text = try std.fmt.allocPrint(edits.arena, "{d}\n", .{edits.name_take()});
                try project.writeFile(.{ .sub_path = note_path, .data = text });
                try edits.say("{s}: written", .{note_path});
            },
        }
    }

    /// The first SQL of the file, where it has one.
    fn sql_change(edits: *Edits, project: std.fs.Dir, path: []const u8, to: []const u8) !void {
        const text = try edits.text_read(project, path);
        const from = "SELECT ";
        const at = std.mem.indexOf(u8, text, from) orelse return;
        const after = try std.mem.concat(edits.arena, u8, &.{
            text[0..at], to, text[at + from.len ..],
        });
        try edits.text_write(project, path, after);
        try edits.say("{s}: its first SQL begins `{s}`", .{ path, to });
    }

    /// A file of actions again under another name, each of its actions with
    /// another name and another address: `operations.json` grows.
    fn action_copy(edits: *Edits, project: std.fs.Dir, path: []const u8) !void {
        if (edits.files_added == files_added_max) return;
        var text = try edits.text_read(project, path);
        const number = edits.name_take();
        var names = std.StringArrayHashMap(void).init(edits.arena);
        var lines = std.mem.splitScalar(u8, text, '\n');
        while (lines.next()) |line| {
            if (!std.mem.startsWith(u8, line, "// [")) continue;
            const at = std.mem.indexOf(u8, line, "] .") orelse continue;
            try names.put(std.mem.trimRight(u8, line[at + "] .".len ..], "\r "), {});
        }
        if (names.count() == 0) return;
        for (names.keys()) |name| {
            const renamed = try std.fmt.allocPrint(edits.arena, "{s}_{d}", .{ name, number });
            text = try words_replace(edits.arena, text, name, renamed);
        }
        for ([_][]const u8{ "GET", "POST" }) |method| {
            const from = try std.fmt.allocPrint(edits.arena, "// match {s} /", .{method});
            const to = try std.fmt.allocPrint(edits.arena, "// match {s} /copy{d}/", .{
                method, number,
            });
            text = try std.mem.replaceOwned(u8, edits.arena, text, from, to);
            // The address `/` had nothing after it.
            const bare = try std.fmt.allocPrint(edits.arena, "{s}\n", .{to});
            const ended = try std.fmt.allocPrint(edits.arena, "{s}\n", .{to[0 .. to.len - 1]});
            text = try std.mem.replaceOwned(u8, edits.arena, text, bare, ended);
        }
        const ending = std.fs.path.extension(path);
        const copied = try std.fmt.allocPrint(edits.arena, "{s}/copy_{d}{s}", .{
            actions_folder, number, ending,
        });
        try edits.text_write(project, copied, text);
        edits.files_added += 1;
        try edits.say("{s}: copied to {s}, its actions renamed", .{ path, copied });
    }

    /// One of the mistakes the project tests make, in a file that has its
    /// text. None has: nothing is changed.
    fn mistake_make(edits: *Edits, project: std.fs.Dir) !void {
        if (edits.mistakes.len == 0) return;
        const first = edits.random.index(edits.mistakes);
        for (0..edits.mistakes.len) |offset| {
            const mistake = edits.mistakes[(first + offset) % edits.mistakes.len];
            if (mistake.from.len == 0) continue;
            const text = edits.text_read(project, mistake.path) catch |err| switch (err) {
                error.FileNotFound => continue,
                else => return err,
            };
            const at = std.mem.indexOf(u8, text, mistake.from) orelse continue;
            const after = try std.mem.concat(edits.arena, u8, &.{
                text[0..at], mistake.to, text[at + mistake.from.len ..],
            });
            try edits.text_write(project, mistake.path, after);
            return edits.say("{s}: mistake {d} of its language made", .{
                mistake.path, (first + offset) % edits.mistakes.len,
            });
        }
    }

    /// A file given a text it had before: deleted since, or changed.
    fn text_back(edits: *Edits, project: std.fs.Dir) !void {
        if (edits.texts.items.len == 0) return;
        const index = edits.random.index(edits.texts.items);
        const text = edits.texts.items[index];
        try project.writeFile(.{ .sub_path = text.path, .data = text.text });
        try edits.say("{s}: given a text it had before", .{text.path});
    }

    /// The next migration and the same in `schema.sql`.
    fn migration_add(edits: *Edits, project: std.fs.Dir) !void {
        if (edits.migrations_added == migrations_added_max) return;
        var migrations = try project.openDir("migrations", .{ .iterate = true });
        defer migrations.close();

        const number = (try tree.entries_read(edits.arena, migrations)).len + 1;
        const sql = try std.fmt.allocPrint(
            edits.arena,
            "CREATE TABLE added_{d} (id TEXT PRIMARY KEY) STRICT;\n",
            .{edits.name_take()},
        );
        const path = try std.fmt.allocPrint(edits.arena, "{d:0>4}_added.sql", .{number});
        try migrations.writeFile(.{ .sub_path = path, .data = sql });
        const schema = try edits.text_read(project, "schema.sql");
        const after = try std.mem.concat(edits.arena, u8, &.{ schema, "\n", sql });
        try edits.text_write(project, "schema.sql", after);
        edits.migrations_added += 1;
        try edits.say("migrations/{s}: added, and its table in schema.sql", .{path});
    }

    fn name_take(edits: *Edits) u32 {
        defer edits.name_next += 1;

        return edits.name_next;
    }

    /// The files of actions, sorted: an order of the disk's would make a
    /// seed mean another series on another machine.
    fn sources_list(edits: *Edits, project: std.fs.Dir) ![]const []const u8 {
        var folder = try project.openDir(actions_folder, .{ .iterate = true });
        defer folder.close();

        var paths = std.ArrayList([]const u8).init(edits.arena);
        for (try tree.entries_read(edits.arena, folder)) |entry| {
            if (entry.kind != .file) continue;
            try paths.append(try std.fs.path.join(edits.arena, &.{ actions_folder, entry.path }));
        }
        return paths.items;
    }

    /// A file's text, which is remembered.
    fn text_read(edits: *Edits, project: std.fs.Dir, path: []const u8) ![]const u8 {
        const text = try project.readFileAlloc(edits.arena, path, tree.file_size_max);
        const remembered: Text = .{ .path = path, .text = text };
        if (edits.texts.items.len < texts_max) {
            try edits.texts.append(remembered);
        } else {
            edits.texts.items[edits.random.index(edits.texts.items)] = remembered;
        }
        return text;
    }

    fn text_write(edits: *Edits, project: std.fs.Dir, path: []const u8, text: []const u8) !void {
        assert(text.len <= tree.file_size_max);
        _ = edits;
        try project.writeFile(.{ .sub_path = path, .data = text });
    }

    const source_parts = [_][]const u8{ actions_folder, assets_folder, "migrations" };

    fn source_read(edits: *Edits, project: std.fs.Dir) ![]const Text {
        var texts = std.ArrayList(Text).init(edits.arena);
        try texts.append(.{
            .path = "schema.sql",
            .text = try project.readFileAlloc(edits.arena, "schema.sql", tree.file_size_max),
        });
        for (source_parts) |part| {
            var folder = project.openDir(part, .{ .iterate = true }) catch |err| switch (err) {
                error.FileNotFound => continue,
                else => return err,
            };
            defer folder.close();

            for (try tree.entries_read(edits.arena, folder)) |entry| {
                if (entry.kind != .file) continue;
                try texts.append(.{
                    .path = try std.fs.path.join(edits.arena, &.{ part, entry.path }),
                    .text = try folder.readFileAlloc(edits.arena, entry.path, tree.file_size_max),
                });
            }
        }
        return texts.items;
    }

    /// The source as it was last built, whole. What the build numbered
    /// (`operations.json`) stays, as it does for a developer.
    fn source_back(edits: *Edits, project: std.fs.Dir) !void {
        for (source_parts) |part| try project.deleteTree(part);
        for (edits.built) |text| {
            if (std.fs.path.dirname(text.path)) |folder| try project.makePath(folder);
            try project.writeFile(.{ .sub_path = text.path, .data = text.text });
        }
        edits.refused = 0;
        try edits.say("the source: put back as it was last built", .{});
    }
};

/// Every `from` that is a word by itself.
fn words_replace(
    arena: std.mem.Allocator,
    text: []const u8,
    from: []const u8,
    to: []const u8,
) ![]const u8 {
    assert(from.len > 0);
    var replaced = std.ArrayList(u8).init(arena);
    var rest: usize = 0;
    while (std.mem.indexOfPos(u8, text, rest, from)) |at| {
        const end = at + from.len;
        const begins = at == 0 or !word_byte(text[at - 1]);
        const ends = end == text.len or !word_byte(text[end]);
        try replaced.appendSlice(text[rest..at]);
        try replaced.appendSlice(if (begins and ends) to else from);
        rest = end;
    }
    try replaced.appendSlice(text[rest..]);
    return replaced.items;
}

fn word_byte(byte: u8) bool {
    return std.ascii.isAlphanumeric(byte) or byte == '_';
}

test "compile compare: a word is replaced where it is one" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();

    const replaced = try words_replace(
        arena_state.allocator(),
        "item .item item_row my_item (item)",
        "item",
        "item_2",
    );
    try std.testing.expectEqualStrings("item_2 .item_2 item_row my_item (item_2)", replaced);
}
