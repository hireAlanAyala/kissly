//! The folders the scan reads, file by file: the project's actions
//! (`src/`), and then its plugins (`plugins/<name>/`), into the same lists.
//! After this nothing of the scan asks which of the two a file is from, but
//! the one rule of a plugin's own (`annotation_plugins.zig`).
//!
//! A file under either is read when it is in a language the build reads
//! (`scanner.comment_prefix`). Of one that is not, and of a plugin's that is
//! not Zig, only this is asked: does it hold an annotation, which would be an
//! action nobody hears of again.

const std = @import("std");
const assert = std.debug.assert;

const annotation_code = @import("annotation_code.zig");
const command_error = @import("command_error.zig");
const diagnostic = @import("build_diagnostic.zig");
const mistakes = @import("annotation_mistakes.zig");
const scanner = @import("annotation_scanner.zig");

const Error = error{ BuildRefused, OutOfMemory } || std.fs.File.WriteError;

const Folder = enum { actions, plugins };

/// Where what is read goes. The lists are the scan's, and outlive this.
pub const Reader = struct {
    /// The scan's arena: nothing is freed here.
    allocator: std.mem.Allocator,
    stderr: std.fs.File.Writer,
    diagnostics: *diagnostic.List,
    annotations: *std.ArrayList(scanner.Annotation),
    files: *std.ArrayList(diagnostic.File),
    codes: *std.ArrayList(scanner.CodeRecord),
    /// How many errors were said on `stderr` already, each about a file.
    errors: *u32,

    /// Every file of the project's actions, which have to be there.
    pub fn actions_read(reader: *const Reader, path: []const u8) Error!void {
        var dir = std.fs.cwd().openDir(path, .{ .iterate = true }) catch |err| {
            switch (err) {
                error.NotDir => try command_error.write(reader.stderr, .src_is_file, "{s} is " ++
                    "a file, and the folder of actions is asked for\n" ++
                    "  = help: give the folder it is in\n", .{path}),
                else => try reader.folder_unread_say(path, err),
            }
            return error.BuildRefused;
        };
        defer dir.close();

        try reader.folder_read(dir, std.mem.trimRight(u8, path, "/"), .actions);
    }

    /// Every file of the project's plugins. A project without the folder has
    /// none. `application_zig`: the project's own actions are in Zig; in
    /// another language's project a plugin is refused, and a folder of this
    /// name that holds no action is the developer's own affair.
    pub fn plugins_read(
        reader: *const Reader,
        path: []const u8,
        application_zig: bool,
    ) Error!void {
        var dir = std.fs.cwd().openDir(path, .{ .iterate = true }) catch |err| switch (err) {
            error.FileNotFound, error.NotDir => return,
            else => {
                try reader.folder_unread_say(path, err);
                return error.BuildRefused;
            },
        };
        defer dir.close();

        const name = std.mem.trimRight(u8, path, "/");
        if (application_zig) return reader.folder_read(dir, name, .plugins);

        var walker = try dir.walk(reader.allocator);
        defer walker.deinit();

        while (try reader.entry_next(&walker, name)) |entry| {
            if (entry.kind != .file) continue;
            const line = reader.annotation_line(dir, entry) orelse continue;
            try command_error.write(reader.stderr, .plugins_application, "{s}/{s}:{d}: a plugin " ++
                "in an application that is not written in Zig\n" ++
                "  = why: a plugin's actions run in the program of the application's own, which " ++
                "is one language's: only an application in Zig can hold one so far\n" ++
                "  = help: take {s}/ out, and write what it does in src/, in your " ++
                "application's language\n", .{ name, entry.path, line, name });
            return error.BuildRefused;
        }
    }

    /// The files in order of their paths, not in the order the file system
    /// lists them (which differs from one machine to another): what the
    /// build says, and where, is the same everywhere. A check that names
    /// "the first" of several (the first worker, an operation's first
    /// annotation) names the same one.
    fn folder_read(
        reader: *const Reader,
        dir: std.fs.Dir,
        name: []const u8,
        folder: Folder,
    ) Error!void {
        var walker = try dir.walk(reader.allocator);
        defer walker.deinit();

        var entries = std.ArrayList([]const u8).init(reader.allocator);
        defer entries.deinit();

        while (try reader.entry_next(&walker, name)) |entry| {
            if (entry.kind != .file) continue;
            if (!try reader.entry_wanted(dir, name, entry, folder)) continue;
            if (mistakes.path_character(entry.path)) |char| {
                try command_error.write(reader.stderr, .file_name, "{s}/{}: a file's name has " ++
                    "the character `{}` in it\n" ++
                    "  = help: letters, digits, `.`, `_` and `-`\n", .{
                    name,                         std.zig.fmtEscapes(entry.path),
                    std.zig.fmtEscapes(&.{char}),
                });
                return error.BuildRefused;
            }
            // The walker reuses its buffer: the path is copied.
            try entries.append(try reader.allocator.dupe(u8, entry.path));
        }
        std.mem.sort([]const u8, entries.items, {}, string_less);

        for (entries.items) |entry_path| try reader.file_read(dir, name, entry_path);
    }

    /// The walk's next entry; a folder in it that cannot be read is refused.
    fn entry_next(
        reader: *const Reader,
        walker: *std.fs.Dir.Walker,
        name: []const u8,
    ) Error!?std.fs.Dir.Walker.Entry {
        return walker.next() catch |err| {
            const at = walker.name_buffer.items;
            try command_error.write(reader.stderr, .folder_unread, "the folder {s}/{s} cannot " ++
                "be read\n" ++
                "  = cause: {s}\n" ++
                "  = help: `ls -ld` says whose it is: let your user read it\n", .{
                name, at, mistakes.error_words(err),
            });
            return error.BuildRefused;
        };
    }

    /// Whether the scan reads this file. One that it does not and that holds
    /// an annotation is an error, said here.
    fn entry_wanted(
        reader: *const Reader,
        dir: std.fs.Dir,
        name: []const u8,
        entry: std.fs.Dir.Walker.Entry,
        folder: Folder,
    ) Error!bool {
        switch (folder) {
            .actions => {
                if (scanner.comment_prefix(entry.basename) != null) return true;
                const line = reader.annotation_line(dir, entry) orelse return false;
                try command_error.write(reader.stderr, .annotation_unread, "{s}/{s}:{d}: an " ++
                    "annotation in a file the build does not read\n" ++
                    "  = help: name the file `{s}.ts`; a page is text in backticks, not " ++
                    "JSX\n", .{ name, entry.path, line, std.fs.path.stem(entry.basename) });
            },
            .plugins => {
                if (std.mem.endsWith(u8, entry.basename, ".zig")) return true;
                const line = reader.annotation_line(dir, entry) orelse return false;
                try command_error.write(reader.stderr, .plugin_language, "{s}/{s}:{d}: an " ++
                    "action of a plugin that is not written in Zig\n" ++
                    "  = why: plugins are written in one language, so that people can pass them " ++
                    "on\n" ++
                    "  = help: write it in Zig\n", .{ name, entry.path, line });
            },
        }
        reader.errors.* += 1;
        return false;
    }

    /// The line of the first annotation in a file of code; null when it has
    /// none, is no code, or cannot be read.
    fn annotation_line(
        reader: *const Reader,
        dir: std.fs.Dir,
        entry: std.fs.Dir.Walker.Entry,
    ) ?u32 {
        const code = scanner.comment_prefix(entry.basename) != null or
            mistakes.file_kind_near(entry.basename);
        if (!code) return null;
        const text = dir.readFileAlloc(
            reader.allocator,
            entry.path,
            diagnostic.file_size_max,
        ) catch return null;
        return mistakes.annotation_first_line(text);
    }

    fn file_read(
        reader: *const Reader,
        dir: std.fs.Dir,
        name: []const u8,
        entry_path: []const u8,
    ) Error!void {
        const prefix = scanner.comment_prefix(std.fs.path.basename(entry_path)).?;
        const path = try std.fmt.allocPrint(reader.allocator, "{s}/{s}", .{ name, entry_path });
        const content = dir.readFileAlloc(
            reader.allocator,
            entry_path,
            diagnostic.file_size_max,
        ) catch |err| {
            switch (err) {
                error.FileTooBig => try command_error.write(reader.stderr, .file_large, "{s} " ++
                    "is larger than {d} KiB, the most a file under {s} may be\n" ++
                    "  = help: move some of its actions to a file of their own, and data to " ++
                    "the database, or read it in a [worker]\n", .{
                    path, diagnostic.file_size_max / 1024, name,
                }),
                else => try command_error.write(reader.stderr, .file_unread, "{s} cannot be " ++
                    "read\n" ++
                    "  = cause: {s}\n" ++
                    "  = help: `ls -l` says whose it is: let your user read it\n", .{
                    path, mistakes.error_words(err),
                }),
            }
            reader.errors.* += 1;
            return;
        };

        if (reader.files.items.len == diagnostic.files_max) {
            try command_error.write(reader.stderr, .files_many, "there are more than {d} files " ++
                "of actions, up to those in {s}\n" ++
                "  = why: the build reads each of them, and no more than that\n" ++
                "  = help: put several actions of one subject into a file\n", .{
                diagnostic.files_max, name,
            });
            return error.BuildRefused;
        }
        try reader.files.append(.{ .path = path, .content = content });
        const record = try annotation_code.code_read(reader.allocator, path, content);
        try reader.codes.append(record);
        assert(reader.codes.items.len == reader.files.items.len);
        const file_index: u16 = @intCast(reader.files.items.len - 1);
        if (mistakes.utf8_ends(content)) |at| {
            reader.diagnostics.add(diagnostic.make(.file_not_utf8, file_index, at, .{
                .annotation = null,
            }));
            return;
        }

        _ = try scanner.scan_file_content(
            reader.allocator,
            reader.diagnostics,
            file_index,
            record.code,
            prefix,
            path,
            reader.annotations,
        );
    }

    fn folder_unread_say(reader: *const Reader, path: []const u8, err: anyerror) Error!void {
        try command_error.write(reader.stderr, .folder_unread, "the folder {s} cannot be " ++
            "opened\n" ++
            "  = cause: {s}\n" ++
            "  = help: `ls -ld` says whose it is: let your user read it\n", .{
            path, mistakes.error_words(err),
        });
    }
};

fn string_less(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.order(u8, a, b) == .lt;
}

// =====================================================================
// Tests
// =====================================================================

const testing = std.testing;

const TestFile = struct { path: []const u8, data: []const u8 = "// [cron] .a\n" };

const TestRead = struct {
    refused: bool,
    /// What was written on standard error.
    said: []const u8,
    errors: u32,
    /// The files read, in their order, from the project's folder.
    paths: []const []const u8,
};

/// Both folders of a project of these files, read as the scan reads them.
fn test_read(
    arena: std.mem.Allocator,
    application_zig: bool,
    project: []const TestFile,
) !TestRead {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.makePath("src");
    for (project) |file| {
        if (std.fs.path.dirname(file.path)) |folder| try tmp.dir.makePath(folder);
        try tmp.dir.writeFile(.{ .sub_path = file.path, .data = file.data });
    }
    const root = try std.fmt.allocPrint(arena, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    const said = try tmp.dir.createFile("said", .{ .read = true });
    defer said.close();

    var diagnostics: diagnostic.List = .{};
    var annotations = std.ArrayList(scanner.Annotation).init(arena);
    var files = std.ArrayList(diagnostic.File).init(arena);
    var codes = std.ArrayList(scanner.CodeRecord).init(arena);
    var errors: u32 = 0;
    const reader: Reader = .{
        .allocator = arena,
        .stderr = said.writer(),
        .diagnostics = &diagnostics,
        .annotations = &annotations,
        .files = &files,
        .codes = &codes,
        .errors = &errors,
    };
    try reader.actions_read(try std.fs.path.join(arena, &.{ root, "src/" }));
    const plugins = try std.fs.path.join(arena, &.{ root, "plugins" });
    const refused = if (reader.plugins_read(plugins, application_zig)) |_|
        false
    else |err| switch (err) {
        error.BuildRefused => true,
        else => return err,
    };
    var paths = std.ArrayList([]const u8).init(arena);
    for (files.items) |file| try paths.append(file.path[root.len + 1 ..]);
    return .{
        .refused = refused,
        .said = try tmp.dir.readFileAlloc(arena, "said", 64 * 1024),
        .errors = errors,
        .paths = paths.items,
    };
}

test "folders: the plugins' files are read after the project's, each folder in order" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const read = try test_read(arena_state.allocator(), true, &.{
        .{ .path = "plugins/notes/add.zig" },
        .{ .path = "plugins/login/parts/mail.zig", .data = "// no action\n" },
        .{ .path = "plugins/login/ask.zig" },
        .{ .path = "plugins/login/PLUGIN.md", .data = "// [cron] .a\n" },
        .{ .path = "plugins/login/build.ts", .data = "// no action\n" },
        .{ .path = "src/z.zig" },
    });
    try testing.expectEqualStrings("", read.said);
    try testing.expect(!read.refused);
    const expected = [_][]const u8{
        "src/z.zig",                    "plugins/login/ask.zig",
        "plugins/login/parts/mail.zig", "plugins/notes/add.zig",
    };
    try testing.expectEqual(expected.len, read.paths.len);
    for (expected, read.paths) |path, found| try testing.expectEqualStrings(path, found);
}

test "folders: an action of a plugin that is not in Zig is an error, and the rest is read" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    for ([_][]const u8{ "ask.ts", "ask.js", "ask.rs" }) |name| {
        const path = try std.fmt.allocPrint(arena, "plugins/login/{s}", .{name});
        const read = try test_read(arena, true, &.{
            .{ .path = path, .data = "//\n// [route] .login_ask\n" },
            .{ .path = "plugins/login/send.zig" },
        });
        try testing.expect(!read.refused);
        try testing.expectEqual(@as(u32, 1), read.errors);
        try testing.expectEqual(@as(usize, 1), read.paths.len);
        try testing.expect(std.mem.startsWith(u8, read.said, "error[plugin_language]: "));
        const place = try std.fmt.allocPrint(arena, "{s}:2: ", .{path});
        try testing.expect(std.mem.indexOf(u8, read.said, place) != null);
    }
}

test "folders: a plugin in an application that is not in Zig is refused, another file is not" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    for ([_][]const u8{
        "plugins/login/ask.zig", "plugins/login/ask.ts", "plugins/login/ask.rs",
    }) |path| {
        const read = try test_read(arena, false, &.{.{ .path = path }});
        try testing.expect(read.refused);
        try testing.expect(std.mem.startsWith(u8, read.said, "error[plugins_application]: "));
        const place = try std.fmt.allocPrint(arena, "{s}:1: ", .{path});
        try testing.expect(std.mem.indexOf(u8, read.said, place) != null);
    }
    // A folder that only has the name, in TypeScript's project, and none.
    const own = try test_read(arena, false, &.{
        .{ .path = "plugins/markdown.ts", .data = "export const a = 1;\n" },
    });
    try testing.expect(!own.refused);
    try testing.expectEqualStrings("", own.said);
    try testing.expectEqual(@as(usize, 0), own.paths.len);
}
