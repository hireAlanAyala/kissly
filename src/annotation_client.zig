//! The build's side of the client (`client_build.zig`) in the scan:
//! what the scan knows that the client's checks need (the operations a
//! page may call, the renders of reads, which handler files hold a
//! render), and what the build writes for every project whose handlers
//! are in a sidecar's language: the copy of the handlers that runs, and
//! the client file the engine is joined with.
//!
//! The copy that runs. The developer's files are never written: the
//! build writes `framework/run/`, and the generated module imports the
//! handlers from it (the manifest's `run`). It holds, each under its
//! path from the project's directory:
//!
//! - every file the build read (`client_closure.zig`: the handler files
//!   and the closure of their relative imports, in or out of the
//!   scanned directory), from the bytes it read; a file a render
//!   reaches with its literals rewritten on their own lines;
//! - every file of the scanned directory, and of a Zig project's
//!   plugins but for their tests, that is not code (a `.sql`, a
//!   `.json` a handler reads at run time), as it is now;
//! - the `package.json` of each directory a copied file is in, which
//!   tells the loader what kind of module a `.js` is;
//! - the list of where each write is written, which the server reads
//!   after one failed (`dte/write_places.zig`);
//! - in development, the list of where each piece of the pages' code is
//!   written, which a page asks for when it has one to say
//!   (`dte/server_dev_files.zig`).
//!
//! And nothing else: no file of code the build did not read, and no
//! link back into the project. So an import that the loader resolves
//! otherwise than the build did finds a file the build read or finds
//! none, and the server does not start; it never loads code the build
//! did not check. What that costs: a file that is not code and is
//! outside the scanned directory (a template beside a helper in
//! `lib/`) is not in the copy, and a helper that reads one by a path
//! relative to itself does not find it. Such a file belongs in the
//! handlers' directory. A package is found as from the project
//! (`node_modules/` is above `framework/run/`).
//!
//! The sidecar, `replay` and the handlers' fingerprint all start from
//! the generated module, so all three run and hash the copies, the
//! code that answers. Every project is built this way, whether or not
//! it writes the client's syntax: the build does not judge that, so
//! no refusal depends on it.
//!
//! Zig (working, not official). Zig that runs in a process of its own
//! (`Options.zig`) has its pages compiled the same way and its copy in the
//! same place: every `.zig` file the build read, on its own lines. No
//! module is generated for it: its program is compiled, and its
//! fingerprint taken, from `framework/run/`, so the compiler's messages and
//! a panic's stack name a file there. The developer's own has the path
//! without `framework/run/`, and the same line.
//!
//! Rust (working, not official) always runs in a process of its own, and
//! has its pages compiled the same way. Its program is compiled from a
//! package the scan writes (`annotation_rust_glue.zig`), whose files are made
//! from this copy's text (`copy_of`).
//!
//! The copy is written in two steps, around the SDK's
//! codegen (`cli.zig`, which writes the module that imports the copies):
//! `write` makes it whole beside the one that runs (`framework/run.next`),
//! from the bytes the scan read, never from the directory read a second
//! time; `swap`, after the codegen succeeded, puts it in the place of the
//! old one in one step. A build that stops anywhere before leaves the
//! copy and the module that ran before, which agree.
//!
//! Its own file because `annotation_scanner.zig` is near the blob limit.

const std = @import("std");
const builtin = @import("builtin");
const stdx = @import("stdx");
const command_error = @import("command_error.zig");
const assert = std.debug.assert;

const annotation_code = @import("annotation_code.zig");
const annotation_imports = @import("annotation_imports.zig");
const annotation_rust = @import("annotation_rust.zig");
const annotation_write_places = @import("annotation_write_places.zig");
const scanner = @import("annotation_scanner.zig");
const client_build = @import("client_build.zig");
const check_folders = @import("check_folders.zig");
const closure_reader = @import("client_closure.zig");
const client_assets = @import("client_assets.zig");
const diagnostic = @import("build_diagnostic.zig");
const write_places = @import("dte/write_places.zig");
const Build = @import("dte/server_dev_files.zig").Build;

const Annotation = scanner.Annotation;
const FileRecord = scanner.FileRecord;

pub const Options = struct {
    /// Where the copy is written, from the project's directory.
    run_dir: []const u8 = run_dir_default,
    /// The client file: the table of the compiled pieces and routes.
    table_path: []const u8 = table_path_default,
    /// `dev`: the engine says more when a page breaks a rule.
    development: bool,
    /// `dev` itself: the project file is written as its server is compiled,
    /// without what a save changes and no server is compiled for
    /// (`annotation_files.project_text_learned`).
    build_learned: bool = false,
    /// The project's own files, which the scan reads before the client's
    /// checks (`annotation_files.zig`): the paths that name them are
    /// rewritten in the copy.
    assets: ?*const client_assets.Table = null,
    /// The project's Zig runs in a process of its own
    /// (`annotation_placement.zig`), and its pages are compiled. Zig in
    /// the server is no copy's: its pages are sent as they are written.
    zig: bool = false,
};

pub const run_dir_default = "framework/run";
pub const table_path_default = "framework/project.generated.js";

/// What the client's checks found and what the build writes of it.
pub const Result = struct {
    output: client_build.Output,
    /// The files a render reaches, by index into the files:
    /// `output.copies` is in this order.
    sources: []const u16,
    /// Every file the build read: what the copy holds of code.
    members: []const closure_reader.Member,
    /// The scanned directory from the project's. Null: the scan read
    /// no file in a sidecar's language, and there is no copy.
    scan_path: ?[]const u8,
};

/// The client's checks on the scan's files and on what they import,
/// which is read here and added to `files`: each refusal is added to
/// `diagnostics`, which the scan reports with its own.
pub fn check(
    arena: std.mem.Allocator,
    diagnostics: *diagnostic.List,
    annotations: []const Annotation,
    /// The handler files' code, at the files' indexes.
    codes: []const scanner.CodeRecord,
    files: *std.ArrayList(FileRecord),
    scan_dir: []const u8,
    options: Options,
) !Result {
    var roots = std.ArrayList(closure_reader.Root).init(arena);
    for (files.items, 0..) |file, index| {
        if (!source_is(file.path, options)) continue;
        const page = for (annotations) |ann| {
            if (ann.phase == .render and ann.file_index == index) break true;
        } else false;
        try roots.append(.{ .file = @intCast(index), .page = page });
    }
    const operations = try operations_of(arena, annotations, codes);
    const renders = try renders_of(arena, annotations, codes);
    // Where the copy is laid out: known only for a directory that
    // exists, and one that holds no source is refused by the scan.
    const scan_path: ?[]const u8 = if (roots.items.len > 0)
        try scan_path_of(arena, scan_dir)
    else
        null;
    const stderr = std.io.getStdErr().writer();
    var disk: DiskTree = .{};
    const closed = client_build.build_closed(arena, diagnostics, files, roots.items, disk.tree(), .{
        .operations = operations,
        .renders = renders,
        .development = options.development,
        .closure = .{
            .given = if (scan_path != null) scan_dir_trimmed(scan_dir) else null,
            .project = scan_path orelse "",
        },
        .assets = options.assets,
    }, stderr) catch |err| switch (err) {
        error.ClosureRefused => return error.ClientFileNotChecked,
        else => return err,
    };
    assert(closed.output.copies.len == closed.sources.len);
    assert(closed.members.len >= roots.items.len);
    // The client file, parsed as a browser parses it: on every build.
    try client_build.module_check(arena, diagnostics, files, &closed.output, stderr);
    return .{
        .output = closed.output,
        .sources = closed.sources,
        .members = closed.members,
        .scan_path = scan_path,
    };
}

/// The project's directory, which the build runs in.
const DiskTree = struct {
    fn tree(disk: *DiskTree) closure_reader.Tree {
        return .{ .context = disk, .kind_fn = kind_of, .read_fn = read_of };
    }

    fn kind_of(context: *anyopaque, path: []const u8) closure_reader.EntryKind {
        _ = context;
        // What cannot be looked at is not there for the build: the
        // import is then refused as one that finds no file.
        const stat = std.fs.cwd().statFile(if (path.len == 0) "." else path) catch return .none;
        return switch (stat.kind) {
            .file => .file,
            .directory => .directory,
            else => .none,
        };
    }

    fn read_of(
        context: *anyopaque,
        arena: std.mem.Allocator,
        path: []const u8,
    ) closure_reader.Tree.ReadError![]const u8 {
        _ = context;
        return std.fs.cwd().readFileAlloc(
            arena,
            path,
            closure_reader.file_size_max,
        ) catch |err| switch (err) {
            error.OutOfMemory => error.OutOfMemory,
            error.FileTooBig => error.FileTooBig,
            else => error.Unreadable,
        };
    }
};

/// A file whose literals the client reads: the sidecar's languages, Rust,
/// and Zig that runs beside the server too.
fn source_is(path: []const u8, options: Options) bool {
    const adapter = scanner.find_adapter(path) orelse return false;
    if (std.mem.endsWith(u8, path, ".zig")) return options.zig;
    if (annotation_rust.rust_file(path)) return true;
    return adapter.runtime == .sidecar;
}

/// Every operation with a route, as the engine calls it: its method,
/// its path, the query parameters its route declares, whether it is
/// live and whether it is a read.
fn operations_of(
    arena: std.mem.Allocator,
    annotations: []const Annotation,
    codes: []const scanner.CodeRecord,
) ![]const client_build.Operation {
    var operations = std.ArrayList(client_build.Operation).init(arena);
    // `params` is the annotation's own list of names, in the scan's
    // arena: it outlives any copy of the annotation.
    for (annotations) |ann| {
        if (ann.phase != .translate) continue;
        // A route whose `// match` was refused is an action all the same,
        // and a page that calls it is not refused too: the build stops on
        // the one error, and these are written nowhere.
        const match = ann.route_match orelse {
            try operations.append(.{
                .name = ann.operation,
                .method = "GET",
                .path = "/",
                .params = &.{},
                .live = false,
                .read = false,
            });
            continue;
        };
        const method = try std.ascii.allocUpperString(arena, @tagName(match.method));
        try operations.append(.{
            .name = ann.operation,
            .method = method,
            .path = match.pattern,
            .params = match.query_params,
            .live = ann.live,
            .read = !scanner.operation_may_write(annotations, codes, ann.operation),
        });
    }
    return operations.items;
}

/// Every `[render]` with a body, and whether its operation is a read.
fn renders_of(
    arena: std.mem.Allocator,
    annotations: []const Annotation,
    codes: []const scanner.CodeRecord,
) ![]const client_build.Render {
    var renders = std.ArrayList(client_build.Render).init(arena);
    for (annotations) |ann| {
        if (ann.phase != .render) continue;
        const function = switch (ann.binding) {
            .function => |function| function,
            .none, .skipped, .refused => continue,
        };
        try renders.append(.{
            .file = ann.file_index,
            .body = function.body,
            .read = !scanner.operation_may_write(annotations, codes, ann.operation),
        });
    }
    return renders.items;
}

/// The manifest's text with the copy's directory as its first field,
/// which the codegen imports the handlers from. Unchanged when the
/// project has no copy.
pub fn manifest_run_add(
    arena: std.mem.Allocator,
    manifest: []const u8,
    run_dir: ?[]const u8,
) ![]const u8 {
    assert(std.mem.startsWith(u8, manifest, "{\n"));
    const dir = run_dir orelse return manifest;
    assert(dir.len > 0);
    var text = std.ArrayList(u8).init(arena);
    try text.appendSlice("{\n  \"run\": ");
    try std.json.stringify(dir, .{}, text.writer());
    try text.appendSlice(",\n");
    try text.appendSlice(manifest[2..]);
    return text.items;
}

// =====================================================================
// Writing the copy
// =====================================================================

pub fn next_path_of(arena: std.mem.Allocator, path: []const u8) ![]const u8 {
    return std.fmt.allocPrint(arena, "{s}.next", .{path});
}

/// The folders that were scanned, as the scan was given them: the
/// project's actions, and its plugins when it has any.
pub const Folders = struct { actions: []const u8, plugins: ?[]const u8 = null };

/// Writes the copy, with the list of where each write is written
/// (`dte/write_places.zig`), and the client file beside the ones that run
/// (`<run_dir>.next`, `<table_path>.next`); leaves neither when the
/// scan read no file in a sidecar's language. `swap` puts them in
/// place.
pub fn write(
    arena: std.mem.Allocator,
    folders: Folders,
    annotations: []const Annotation,
    /// The handler files' code, at the files' indexes.
    codes: []const scanner.CodeRecord,
    files: []const FileRecord,
    result: Result,
    options: Options,
) !void {
    const cwd = std.fs.cwd();
    const next_path = try next_path_of(arena, options.run_dir);
    const table_next_path = try next_path_of(arena, options.table_path);
    try cwd.deleteTree(next_path);
    try cwd.deleteTree(table_next_path);
    try cwd.deleteTree(try build_path_of(arena, options, ".next"));
    const scan_path = result.scan_path orelse return;
    try cwd.makePath(next_path);
    var next = try cwd.openDir(next_path, .{});
    defer next.close();

    try copy_write(arena, next, folders, scan_path, files, result);
    try next.writeFile(.{
        .sub_path = write_places.file_name,
        .data = try annotation_write_places.text(arena, annotations, codes, files, result.members),
    });
    if (result.output.places) |places| {
        try next.writeFile(.{ .sub_path = client_build.places_file_name, .data = places });
    }
    try cwd.writeFile(.{ .sub_path = table_next_path, .data = result.output.table });
}

/// Puts the copy and the client file `write` made in the place of the
/// ones that ran, or removes those when `write` made none (no handler
/// is in a sidecar's language). Called once everything that
/// names the copy is written (the SDK's codegen has run): the
/// copy and the module that imports it change together, or not at all.
/// The copy changes places with the old one in one step where the
/// system has it (Linux's `renameat2` with `RENAME_EXCHANGE`), so that
/// `framework/run/` is at no moment absent or half of each; elsewhere
/// the old one is moved aside first.
///
/// And last, in development, which build that is, for the server of `dev`
/// (`dte/server_dev_files.zig`, `Build`): whoever reads it finds the files it
/// names. Handlers that start before it does are of a build the server does
/// not take yet, and are refused.
pub fn swap(arena: std.mem.Allocator, options: Options) !void {
    try copy_swap(arena, options);
    const cwd = std.fs.cwd();
    const path = try build_path_of(arena, options, "");
    cwd.rename(try build_path_of(arena, options, ".next"), path) catch |err| switch (err) {
        // No build in development: no server of `dev` is to take it.
        error.FileNotFound => try cwd.deleteTree(path),
        else => return err,
    };
}

/// Write what `swap` puts in place last.
pub fn build_write(arena: std.mem.Allocator, options: Options, build: Build) !void {
    assert(options.development);
    const path = try build_path_of(arena, options, ".next");
    try std.fs.cwd().writeFile(.{ .sub_path = path, .data = &build.text() });
}

/// Beside the copy's directory, as `assets/` and the engine's file are.
fn build_path_of(arena: std.mem.Allocator, options: Options, ending: []const u8) ![]const u8 {
    const folder = std.fs.path.dirname(options.run_dir) orelse ".";
    return std.fmt.allocPrint(arena, "{s}/{s}{s}", .{ folder, Build.file_name, ending });
}

fn copy_swap(arena: std.mem.Allocator, options: Options) !void {
    const cwd = std.fs.cwd();
    const next_path = try next_path_of(arena, options.run_dir);
    const table_next_path = try next_path_of(arena, options.table_path);
    const old_path = try std.fmt.allocPrint(arena, "{s}.old", .{options.run_dir});
    try cwd.deleteTree(old_path);
    const made = if (cwd.access(next_path, .{})) |_| true else |err| switch (err) {
        error.FileNotFound => false,
        else => return err,
    };
    if (!made) {
        try cwd.deleteTree(options.run_dir);
        cwd.deleteFile(options.table_path) catch |err| switch (err) {
            error.FileNotFound => {},
            else => return err,
        };
        return;
    }
    cwd.rename(table_next_path, options.table_path) catch |err| switch (err) {
        // No handler: in the folder is only what the SDK made of none.
        error.FileNotFound => try cwd.deleteTree(options.table_path),
        else => return err,
    };
    if (try exchange(arena, next_path, options.run_dir)) {
        // The old copy is where the new one was made.
        try cwd.deleteTree(next_path);
        return;
    }
    cwd.rename(options.run_dir, old_path) catch |err| switch (err) {
        error.FileNotFound => {},
        else => return err,
    };
    try cwd.rename(next_path, options.run_dir);
    try cwd.deleteTree(old_path);
}

/// The two paths change places in one step: true when done; false when
/// `b` does not exist yet or the system cannot (not Linux, a file system
/// without it), and nothing was changed.
fn exchange(arena: std.mem.Allocator, a: []const u8, b: []const u8) !bool {
    if (builtin.os.tag != .linux) return false;
    const linux = std.os.linux;
    const a_z = try arena.dupeZ(u8, a);
    const b_z = try arena.dupeZ(u8, b);
    // RENAME_EXCHANGE of <linux/fs.h>, which Zig's library does not name.
    const rename_exchange: u32 = 1 << 1;
    const result = linux.renameat2(linux.AT.FDCWD, a_z, linux.AT.FDCWD, b_z, rename_exchange);
    return switch (linux.E.init(result)) {
        .SUCCESS => true,
        .NOENT, .INVAL, .NOSYS => false,
        else => |errno| return stdx.unexpected_errno("renameat2", errno),
    };
}

/// The scanned directory as a path from the project's directory, `/`
/// between its parts, without `.` parts: `src`, `app/handlers`. Refused
/// when it is the project's directory itself (the copy would hold
/// `framework/`), outside it, or under `framework/`.
fn scan_path_of(arena: std.mem.Allocator, scan_dir: []const u8) ![]const u8 {
    const cwd_real = try std.fs.cwd().realpathAlloc(arena, ".");
    const scan_real = try std.fs.cwd().realpathAlloc(arena, scan_dir);
    const relative = try std.fs.path.relative(arena, cwd_real, scan_real);
    const refused = relative.len == 0 or
        std.mem.eql(u8, relative, "..") or
        std.mem.startsWith(u8, relative, "../") or
        std.mem.eql(u8, relative, "framework") or
        std.mem.startsWith(u8, relative, "framework/");
    if (refused) {
        const stderr = std.io.getStdErr().writer();
        try command_error.write(stderr, .src_outside, "the folder of actions, {s}, is not one " ++
            "of the project's\n" ++
            "  = why: the build copies it to {s}/ to rewrite its pages, and runs the copy\n" ++
            "  = help: give the folder that holds the actions, such as `src/`: inside the " ++
            "project, and not in framework/\n", .{ scan_dir, run_dir_default });
        return error.ScanDirectoryRefused;
    }
    assert(!std.fs.path.isAbsolute(relative));
    return relative;
}

/// The copy: what the header says it holds. A file the build read is
/// written from the bytes it read: as the build rewrote it when a
/// render reaches it, as it was otherwise. The scanned directory is
/// then read for what is not code (a `.json`, a `.sql`), copied as it
/// is now. Between the scan and this an editor may have saved (by a
/// rename), a branch may have changed: a file of code that came is
/// left for the next build, which reads it; one that is not code and
/// went is not copied; a link is followed to a file that is not code
/// and is otherwise left out (one that leads nowhere, an editor's lock
/// file; one to a directory or to code, which the build did not read
/// under that name unless it is in the files above).
fn copy_write(
    arena: std.mem.Allocator,
    next: std.fs.Dir,
    folders: Folders,
    scan_path: []const u8,
    files: []const FileRecord,
    result: Result,
) !void {
    var written: std.StringHashMapUnmanaged(void) = .{};
    var imports: annotation_imports.Writer = .{ .arena = arena };
    for (result.members) |member| {
        const destination = member.project_path;
        assert(destination.len > 0);
        assert(!std.fs.path.isAbsolute(destination));
        assert(!std.mem.startsWith(u8, destination, "../"));
        if (std.fs.path.dirname(destination)) |directory| try next.makePath(directory);
        const content = files[member.file].content;
        const data = copy_of(result, member.file) orelse content;
        try next.writeFile(.{ .sub_path = destination, .data = data });
        try imports.add(&member, content, data, changes_of(result, member.file));
        // Each file once: the closure gave a path one member.
        try written.putNoClobber(arena, destination, {});
    }

    if (try imports.written()) |text| {
        try next.writeFile(.{ .sub_path = annotation_imports.file_name, .data = text });
    }

    var source_dir = try std.fs.cwd().openDir(folders.actions, .{ .iterate = true });
    defer source_dir.close();

    try rest_copy(arena, next, source_dir, .actions, scan_path, &written);
    if (folders.plugins) |path| {
        if (std.fs.cwd().openDir(path, .{ .iterate = true })) |opened| {
            var plugins = opened;
            defer plugins.close();

            try rest_copy(arena, next, plugins, .plugins, scan_dir_trimmed(path), &written);
        } else |err| switch (err) {
            // A project with no plugin.
            error.FileNotFound, error.NotDir => {},
            else => return err,
        }
    }

    // The `package.json` of each directory a copied file is in, below
    // the project's own (which the loader finds above the copy).
    const cwd = std.fs.cwd();
    for (result.members) |member| {
        var directory = std.fs.path.dirname(member.project_path);
        while (directory) |path| : (directory = std.fs.path.dirname(path)) {
            const package = try path_join(arena, path, "package.json");
            if (written.contains(package)) break;
            try written.put(arena, package, {});
            cwd.copyFile(package, next, package, .{}) catch |err| switch (err) {
                error.FileNotFound, error.IsDir => {},
                else => return err,
            };
        }
    }
}

/// What is not code of one folder, under `project_path` in the copy. A
/// plugin's `tests/` is left out: nothing the actions run is in it, and
/// a test that changed would change what the actions are compiled from.
fn rest_copy(
    arena: std.mem.Allocator,
    next: std.fs.Dir,
    source_dir: std.fs.Dir,
    folder: std.meta.FieldEnum(Folders),
    project_path: []const u8,
    written: *const std.StringHashMapUnmanaged(void),
) !void {
    var walker = try source_dir.walk(arena);
    defer walker.deinit();

    while (try walker.next()) |entry| {
        if (folder == .plugins and check_folders.in_tests(entry.path)) continue;
        const destination = try path_join(arena, project_path, entry.path);
        switch (entry.kind) {
            .directory => try next.makePath(destination),
            .file, .sym_link => {
                // Code: written already if the build read it, and
                // otherwise not in the copy.
                if (closure_reader.code_name(entry.basename)) continue;
                if (scanner.find_adapter(entry.basename) != null) continue;
                if (entry.kind == .sym_link) {
                    const stat = source_dir.statFile(entry.path) catch continue;
                    if (stat.kind != .file) continue;
                }
                assert(!written.contains(destination));
                if (std.fs.path.dirname(destination)) |directory| try next.makePath(directory);
                source_dir.copyFile(entry.path, next, destination, .{}) catch |err| switch (err) {
                    error.FileNotFound => {},
                    else => return err,
                };
            },
            else => {},
        }
    }
}

fn scan_dir_trimmed(scan_dir: []const u8) []const u8 {
    if (scan_dir.len > 1 and scan_dir[scan_dir.len - 1] == '/') {
        return scan_dir[0 .. scan_dir.len - 1];
    }
    return scan_dir;
}

/// The copy of the scan's file `file`, if a page's: else it is as it was.
pub fn copy_of(result: Result, file: u16) ?[]const u8 {
    for (result.sources, result.output.copies) |index, copy| {
        if (index == file) return copy;
    }
    return null;
}

/// What that copy has otherwise than the file.
fn changes_of(result: Result, file: u16) []const client_build.Change {
    for (result.sources, result.output.changes) |index, changes| {
        if (index == file) return changes;
    }
    return &.{};
}

fn path_join(arena: std.mem.Allocator, a: []const u8, b: []const u8) ![]const u8 {
    if (a.len == 0) return b;
    return std.fmt.allocPrint(arena, "{s}/{s}", .{ a, b });
}

// =====================================================================
// Tests
// =====================================================================

const testing = std.testing;

test "annotation_client: the manifest's run is its first field, and only with a copy" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();

    const manifest = "{\n  \"annotations\": []\n}\n";
    try testing.expectEqualStrings(
        manifest,
        try manifest_run_add(arena.allocator(), manifest, null),
    );
    try testing.expectEqualStrings(
        "{\n  \"run\": \"framework/run\",\n  \"annotations\": []\n}\n",
        try manifest_run_add(arena.allocator(), manifest, "framework/run"),
    );
}

/// The files a scan of `handlers/` read, for `check` and `write`.
fn test_files(
    arena: std.mem.Allocator,
    paths: []const []const u8,
) !std.ArrayList(FileRecord) {
    var files = std.ArrayList(FileRecord).init(arena);
    for (paths) |path| {
        const content = try std.fs.cwd().readFileAlloc(arena, path, 1 << 20);
        try files.append(.{ .path = path, .content = content });
    }
    return files;
}

fn test_codes(
    arena: std.mem.Allocator,
    files: []const FileRecord,
) ![]const scanner.CodeRecord {
    const codes = try arena.alloc(scanner.CodeRecord, files.len);
    for (codes, files) |*code, file| {
        code.* = try annotation_code.code_read(arena, file.path, file.content);
    }
    return codes;
}

test "annotation_client: the copy is what the scan read, and changes places after the hook" {
    const handlers: Folders = .{ .actions = "handlers" };
    var arena_instance = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_instance.deinit();

    const arena = arena_instance.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    // The functions name paths from the project's directory, as the
    // build does: the test's directory is the project's while it runs.
    var before = try std.fs.cwd().openDir(".", .{});
    defer before.close();

    try tmp.dir.setAsCwd();
    defer before.setAsCwd() catch unreachable;

    const cwd = std.fs.cwd();
    const options: Options = .{ .development = false };
    // A render's file imports a helper outside the handlers' directory,
    // which imports another; `more.mts` is code beside the handlers
    // that nothing imports.
    const page_v1 = "import { layout } from \"../lib/layout.mjs\";\nexport const page = " ++
        "`<script type=\"kissly\">sig n = 1;</script><p>{{n}}</p>`;\n";
    const layout = "import \"./deep/base.js\";\n" ++
        "export const layout = `<button onclick=\"n++\">x</button>`;\n";
    const more = "export const more = (name) => `<p class=${name} onclick=\"n++\">{{n}}</p>`;\n";
    const page_v2 = "export const page = " ++
        "`<script type=\"kissly\">sig n = 2;</script><p>{{n}}</p>`;\n";
    try cwd.makePath("handlers/deep");
    try cwd.writeFile(.{ .sub_path = "handlers/page.ts", .data = page_v1 });
    try cwd.writeFile(.{ .sub_path = "handlers/deep/gone.ts", .data = "export const gone = 1;\n" });
    try cwd.writeFile(.{ .sub_path = "handlers/data.json", .data = "{}\n" });
    try cwd.writeFile(.{ .sub_path = "package.json", .data = "{}\n" });
    try cwd.writeFile(.{ .sub_path = "handlers/more.mts", .data = more });
    try cwd.makePath("lib/deep");
    try cwd.writeFile(.{ .sub_path = "lib/layout.mts", .data = layout });
    try cwd.writeFile(.{ .sub_path = "lib/package.json", .data = "{\"type\":\"module\"}\n" });
    try cwd.writeFile(.{ .sub_path = "lib/unread.ts", .data = more });
    try cwd.writeFile(.{ .sub_path = "lib/notes.txt", .data = "not in the copy\n" });
    try cwd.writeFile(.{ .sub_path = "lib/deep/base.ts", .data = "export {};\n" });
    try cwd.symLink("../lib", "handlers/linked", .{ .is_directory = true });

    // The first build. The scan gives the handler files; the render's
    // (here: every file of a sidecar's language with a `[render]`) is
    // named by an annotation.
    var list: diagnostic.List = .{};
    const paths = [_][]const u8{ "handlers/page.ts", "handlers/deep/gone.ts" };
    var files_first = try test_files(arena, &paths);
    const codes_first = try test_codes(arena, files_first.items);
    const render = [_]Annotation{test_render(0)};
    const first = try check(arena, &list, &render, codes_first, &files_first, "handlers/", options);
    const files = files_first.items;
    try testing.expectEqual(@as(u32, 0), list.errors_total);
    // The two helpers were read, and added to the scan's files.
    try testing.expectEqual(@as(usize, 4), files.len);
    try testing.expectEqualStrings("lib/layout.mts", files[2].path);
    try testing.expectEqualStrings("lib/deep/base.ts", files[3].path);

    // Between the scan and the copy: a file the scan read is saved
    // again and another goes, a source file comes, an editor leaves a
    // link that leads nowhere, and a data file goes.
    try cwd.writeFile(.{ .sub_path = "handlers/page.ts", .data = "not what was checked" });
    try cwd.deleteFile("handlers/deep/gone.ts");
    try cwd.writeFile(.{ .sub_path = "handlers/new.ts", .data = "export const late = 1;\n" });
    try cwd.symLink("walker@host.1234", "handlers/.#page.ts", .{});
    try write(arena, handlers, &render, codes_first, files, first, options);

    // Nothing runs from it yet.
    try testing.expectError(error.FileNotFound, cwd.access("framework/run", .{}));
    try testing.expectError(error.FileNotFound, cwd.access(table_path_default, .{}));
    try swap(arena, options);
    try testing.expectError(error.FileNotFound, cwd.access("framework/run.next", .{}));
    try testing.expectError(error.FileNotFound, cwd.access("framework/run.old", .{}));

    const copied = try cwd.readFileAlloc(arena, "framework/run/handlers/page.ts", 1 << 20);
    try testing.expectEqualStrings(first.output.copies[0], copied);
    try testing.expect(std.mem.indexOf(u8, copied, "<!--k:0-->") != null);
    const gone = try cwd.readFileAlloc(arena, "framework/run/handlers/deep/gone.ts", 1 << 20);
    try testing.expectEqualStrings("export const gone = 1;\n", gone);
    try testing.expectError(error.FileNotFound, cwd.access("framework/run/handlers/new.ts", .{}));
    // What the page's file imports is in the copy, rewritten as a
    // page's file; its directory's `package.json` with it.
    const helper = try cwd.readFileAlloc(arena, "framework/run/lib/layout.mts", 1 << 20);
    try testing.expect(std.mem.indexOf(u8, helper, "data-k-h-click=\"0\"") != null);
    try testing.expectEqualStrings(
        "export {};\n",
        try cwd.readFileAlloc(arena, "framework/run/lib/deep/base.ts", 1 << 20),
    );
    try testing.expectEqualStrings(
        "{\"type\":\"module\"}\n",
        try cwd.readFileAlloc(arena, "framework/run/lib/package.json", 1 << 20),
    );
    // Code the build did not read is not in the copy, in the handlers'
    // directory or outside it, nor is a way back into the project.
    const absent = [_][]const u8{
        "framework/run/handlers/more.mts", "framework/run/lib/unread.ts",
        "framework/run/lib/notes.txt",     "framework/run/handlers/linked",
        "framework/run/package.json",      "framework/run/framework",
    };
    for (absent) |path| try testing.expectError(error.FileNotFound, cwd.access(path, .{}));
    var link_buffer: [64]u8 = undefined;
    try testing.expectError(
        error.FileNotFound,
        cwd.readLink("framework/run/handlers/.#page.ts", &link_buffer),
    );
    const data = try cwd.readFileAlloc(arena, "framework/run/handlers/data.json", 1 << 20);
    try testing.expectEqualStrings("{}\n", data);
    const table_v1 = try cwd.readFileAlloc(arena, table_path_default, 1 << 20);
    try testing.expectEqualStrings(first.output.table, table_v1);

    // A second build that stops before the hook is done (no `swap`)
    // leaves the copy and the client file that ran.
    try cwd.writeFile(.{ .sub_path = "handlers/page.ts", .data = page_v2 });
    var files_second = try test_files(arena, &.{"handlers/page.ts"});
    const codes_second = try test_codes(arena, files_second.items);
    const second =
        try check(arena, &list, &render, codes_second, &files_second, "handlers", options);
    try testing.expectEqual(@as(u32, 0), list.errors_total);
    try write(arena, handlers, &render, codes_second, files_second.items, second, options);
    const still = try cwd.readFileAlloc(arena, "framework/run/handlers/page.ts", 1 << 20);
    try testing.expectEqualStrings(copied, still);
    try testing.expectEqualStrings(
        table_v1,
        try cwd.readFileAlloc(arena, table_path_default, 1 << 20),
    );

    // With `swap` the new ones are in place, whole.
    try swap(arena, options);
    try testing.expectEqualStrings(
        second.output.copies[0],
        try cwd.readFileAlloc(arena, "framework/run/handlers/page.ts", 1 << 20),
    );
    try testing.expectError(
        error.FileNotFound,
        cwd.access("framework/run/handlers/deep/gone.ts", .{}),
    );
    try testing.expectEqualStrings(
        second.output.table,
        try cwd.readFileAlloc(arena, table_path_default, 1 << 20),
    );
    try testing.expectError(error.FileNotFound, cwd.access("framework/run.next", .{}));

    // A project that writes none of the client's syntax is built the
    // same way: its copy is its files as they are, and its client file
    // holds no piece.
    const page_plain = "export const page = `<p>x</p>`;\n";
    try cwd.writeFile(.{ .sub_path = "handlers/page.ts", .data = page_plain });
    var files_third = try test_files(arena, &.{"handlers/page.ts"});
    const codes_third = try test_codes(arena, files_third.items);
    const third = try check(arena, &list, &render, codes_third, &files_third, "handlers", options);
    try testing.expectEqual(@as(u32, 0), list.errors_total);
    try testing.expectEqual(@as(usize, 0), third.output.pieces.len);
    try write(arena, handlers, &render, codes_third, files_third.items, third, options);
    try swap(arena, options);
    try testing.expectEqualStrings(
        page_plain,
        try cwd.readFileAlloc(arena, "framework/run/handlers/page.ts", 1 << 20),
    );
    try testing.expectEqualStrings(
        third.output.table,
        try cwd.readFileAlloc(arena, table_path_default, 1 << 20),
    );

    // A scan that read no file in a sidecar's language has neither.
    var files_none = std.ArrayList(FileRecord).init(arena);
    const none = try check(arena, &list, &.{}, &.{}, &files_none, "handlers", options);
    try testing.expect(none.scan_path == null);
    try write(arena, handlers, &.{}, &.{}, files_none.items, none, options);
    try swap(arena, options);
    try testing.expectError(error.FileNotFound, cwd.access("framework/run", .{}));
    try testing.expectError(error.FileNotFound, cwd.access(table_path_default, .{}));
}

test "annotation_client: a Zig project's copy is whole, each file on its lines" {
    var arena_instance = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_instance.deinit();

    const arena = arena_instance.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    var before = try std.fs.cwd().openDir(".", .{});
    defer before.close();

    try tmp.dir.setAsCwd();
    defer before.setAsCwd() catch unreachable;

    const cwd = std.fs.cwd();
    const list_page = "const parts = @import(\"parts.zig\");\n" ++
        "const count = @import(\"../lib/count.zig\");\n" ++
        "const page = \"<html><head></head><body>\" ++ parts.button;\n";
    const about_page = "const page = \"<html><head></head><body>about\";\n";
    const parts = "pub const button =\n" ++
        "    \\\\<script type=\"kissly\">\n" ++
        "    \\\\sig n = 1;\n" ++
        "    \\\\</script><button onclick=\"n++\">{{n}}</button>\n" ++
        ";\n" ++
        "const line = @src().line;\n";
    const count = "pub const count = 1;\n";
    try cwd.makePath("src");
    try cwd.makePath("lib");
    const written = [_]struct { path: []const u8, data: []const u8, changed: bool }{
        .{ .path = "src/list.zig", .data = list_page, .changed = true },
        .{ .path = "src/about.zig", .data = about_page, .changed = true },
        .{ .path = "src/parts.zig", .data = parts, .changed = true },
        .{ .path = "src/schema.sql", .data = "SELECT 1;\n", .changed = false },
        .{ .path = "lib/count.zig", .data = count, .changed = false },
    };
    for (written) |file| try cwd.writeFile(.{ .sub_path = file.path, .data = file.data });

    // The scan reads the folder of actions, and the imports reach the rest.
    const paths = [_][]const u8{ "src/list.zig", "src/about.zig", "src/parts.zig" };
    var files = try test_files(arena, &paths);
    const codes = try test_codes(arena, files.items);
    var list: diagnostic.List = .{};
    const renders = [_]Annotation{ test_render(0), test_render(1) };
    const options: Options = .{ .development = true, .zig = true };
    const result = try check(arena, &list, &renders, codes, &files, "src", options);
    try testing.expectEqual(0, list.errors_total);
    // A plugin's words come too, and its tests do not.
    try cwd.makePath("plugins/hello/tests");
    try cwd.writeFile(.{ .sub_path = "plugins/hello/words.txt", .data = "hello" });
    try cwd.writeFile(.{ .sub_path = "plugins/hello/tests/card.test", .data = "test: a" });
    const folders: Folders = .{ .actions = "src", .plugins = "plugins" };
    try write(arena, folders, &renders, codes, files.items, result, options);
    try swap(arena, options);
    try cwd.access("framework/run/plugins/hello/words.txt", .{});
    try testing.expectError(
        error.FileNotFound,
        cwd.access("framework/run/plugins/hello/tests", .{}),
    );

    const tag = try client_build.engine_tag(arena, result.output.digest);
    for (written) |file| {
        const path = try path_join(arena, "framework/run", file.path);
        const copy = try cwd.readFileAlloc(arena, path, 1 << 20);
        errdefer std.debug.print("{s}:\n{s}\n", .{ path, copy });
        try testing.expectEqual(!file.changed, std.mem.eql(u8, file.data, copy));
        try testing.expectEqualStrings(
            file.data,
            try cwd.readFileAlloc(arena, file.path, 1 << 20),
        );
        const heads = std.mem.count(u8, file.data, "<head>");
        try testing.expectEqual(heads, std.mem.count(u8, copy, tag));
        try testing.expectEqual(
            std.mem.count(u8, file.data, "\n"),
            std.mem.count(u8, copy, "\n"),
        );
        // What stands after a compiled string is on the line it was on.
        const line = std.mem.indexOf(u8, file.data, "const line") orelse continue;
        const copied = std.mem.indexOf(u8, copy, "const line").?;
        try testing.expectEqual(
            diagnostic.location(file.data, @intCast(line)).line,
            diagnostic.location(copy, @intCast(copied)).line,
        );
    }

    // Zig that runs in the server has no copy.
    var files_server = try test_files(arena, &paths);
    const server: Options = .{ .development = true };
    const none = try check(arena, &list, &renders, codes, &files_server, "src", server);
    try testing.expectEqual(null, none.scan_path);
}

/// A `[render]` in the scan's file `file`, as far as `check` reads one.
fn test_render(file: u16) Annotation {
    return .{
        .phase = .render,
        .operation = "page",
        .file = "",
        .line = 1,
        .file_index = file,
        .span = .{ .start = 0, .end = 0 },
        .binding = .none,
    };
}
