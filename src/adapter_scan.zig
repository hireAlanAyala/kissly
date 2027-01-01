//! The scan of a project of Zig actions with the page step, as a program:
//! what `kissly build` does for a TypeScript project before it compiles,
//! for the repository's own build (`build_zig_adapter` in `build.zig`),
//! until the CLI builds a project of Zig. Working, not official.
//!
//! It is given a project's folder (`src/`, `operations.json`) and one that
//! is empty, makes the second a copy of the first, and builds there: the
//! compiled copy of the actions (`framework/run/`, `annotation_client.zig`),
//! the client file, the project file, the manifest and the table of
//! actions. A copy, as the build writes in the project it builds and the
//! first folder is a step's result, which stays as it was made.
//!
//! It builds as `kissly dev` does (`development`): the engine's address is
//! then the digest of the pages' code and not of the files' names, so two
//! languages that hold the same pages load the same engine, which is what
//! the replay compares (`adapter_replay.zig`).

const std = @import("std");

const annotation_client = @import("annotation_client.zig");
const diagnostic = @import("build_diagnostic.zig");
const scanner = @import("annotation_scanner.zig");

/// The folder of actions in a project.
const actions_folder = "src";

pub fn main() !u8 {
    var arena_state = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const args = try std.process.argsAlloc(arena);
    if (args.len != 3) {
        std.debug.print("usage: adapter-scan <the project's folder> <an empty folder>\n", .{});
        return 1;
    }
    var built = try std.fs.cwd().openDir(args[2], .{});
    defer built.close();

    try project_copy(arena, args[1], built);
    // The scan names every file from the project's folder.
    try built.setAsCwd();
    try built.makePath("framework");
    const client: annotation_client.Options = .{ .development = true, .zig = true };
    scanner.scan(arena, .{
        .scan_dir = actions_folder,
        .zig = .process,
        .registry_path = "operations.json",
        .registry_check = true,
        .project_zig_path = "framework/project.generated.zig",
        .manifest_path = "framework/manifest.json",
        .actions_zig_path = "framework/actions.generated.zig",
        .actions_rust_path = "framework/rust",
        .client = client,
    }) catch |err| switch (err) {
        // Said on stderr, each error at its file.
        error.BuildRefused => return 1,
        else => return err,
    };
    // Nothing is written between: no module imports the copy.
    try annotation_client.swap(arena, client);
    return 0;
}

fn project_copy(arena: std.mem.Allocator, from: []const u8, to: std.fs.Dir) !void {
    var project = try std.fs.cwd().openDir(from, .{ .iterate = true });
    defer project.close();

    var walker = try project.walk(arena);
    defer walker.deinit();

    // As many as a build reads: past it the scan would refuse them.
    for (0..diagnostic.files_max) |_| {
        const entry = try walker.next() orelse return;
        switch (entry.kind) {
            .directory => try to.makePath(entry.path),
            .file => try project.copyFile(entry.path, to, entry.path, .{}),
            else => return error.ProjectHoldsNoPlainFile,
        }
    }
    return error.FilesTooMany;
}
