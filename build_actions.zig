//! The program of a project's Zig actions (`packages/zig/`), as the build
//! makes it: one definition for the repository's own (`build.zig`,
//! `build_zig_adapter`) and for a user's project (`build_project.zig`),
//! where it is compiled beside the project's server.
//!
//! Paths are relative to the directory this file is in, as in
//! `build_project.zig`.

const std = @import("std");
const build_project = @import("build_project.zig");

/// The adapter's folder.
const directory = "packages/zig";

pub const Options = struct {
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
    stdx_module: *std.Build.Module,
    build_options: *std.Build.Step.Options,
};

/// The modules an adapter's program is compiled of.
pub const App = struct {
    /// What the adapter reads the server's bytes with.
    protocol: *std.Build.Module,
    /// The project file the scan wrote, as the server has it.
    project: *std.Build.Module,
    /// The adapter's own parts, which an action is not given.
    adapter: *std.Build.Module,
    /// What an action imports.
    sdk: *std.Build.Module,
    /// The project's actions, and the table of them.
    actions: *std.Build.Module,
    /// What all of it hashes to, for READY.
    fingerprint: *std.Build.Module,

    pub fn imports_add(
        app: *const App,
        module: *std.Build.Module,
        stdx_module: *std.Build.Module,
    ) void {
        module.addImport("stdx", stdx_module);
        module.addImport("protocol", app.protocol);
        module.addImport("project", app.project);
        module.addImport("adapter", app.adapter);
        module.addImport("kissly", app.sdk);
        module.addImport("actions", app.actions);
    }
};

/// The program of an app's actions.
pub fn program_add(
    b: *std.Build,
    app: *const App,
    options: Options,
) *std.Build.Step.Compile {
    const program = b.addExecutable(.{
        .name = "actions",
        .root_source_file = b.path(directory ++ "/src/main.zig"),
        .target = options.target,
        .optimize = options.optimize,
    });
    app.imports_add(program.root_module, options.stdx_module);
    build_project.core_link(b, program, .{
        .target = options.target,
        .stdx_module = options.stdx_module,
        .build_options = options.build_options,
    });
    return program;
}

/// A folder's copy in the build's cache, named by what is in it, so what
/// reads it is run again when a file of it is another, or there is one
/// more.
pub fn copied_folder(b: *std.Build, folder: std.Build.LazyPath) std.Build.LazyPath {
    const copied = b.addWriteFiles();
    _ = copied.addCopyDirectory(folder, "", .{});
    return copied.getDirectory();
}

/// The modules of an app that is scanned: the folder of its actions, a
/// copy in the build's cache, and what the scan wrote.
pub fn modules_add(
    b: *std.Build,
    scanned: struct {
        actions: std.Build.LazyPath,
        project: std.Build.LazyPath,
        table: std.Build.LazyPath,
        /// Where in `actions` the folder that was scanned is, whose files
        /// the table names: empty, it is that folder.
        folder: []const u8 = "",
    },
    options: Options,
) App {
    const table_name = "actions.generated.zig";
    const module = b.addWriteFiles();
    _ = module.addCopyDirectory(scanned.actions, "", .{});
    const actions_root = if (scanned.folder.len == 0)
        module.addCopyFile(scanned.table, table_name)
    else root: {
        const table = b.pathJoin(&.{ scanned.folder, table_name });
        _ = module.addCopyFile(scanned.table, table);
        // At the top of the project's files: a module holds no file above
        // its root's folder, and an action may import `../lib/page.zig`.
        break :root module.add(table_name, b.fmt(
            "const table = @import(\"{s}\");\n" ++
                "pub const actions = table.actions;\n" ++
                "pub const build_digest = table.build_digest;\n",
            .{table},
        ));
    };

    const fingerprint = b.addRunArtifact(b.addExecutable(.{
        .name = "actions-fingerprint",
        .root_source_file = b.path(directory ++ "/fingerprint.zig"),
        .target = b.graph.host,
    }));
    fingerprint.setCwd(b.path("."));
    fingerprint.addFileArg(scanned.project);
    fingerprint.addFileArg(scanned.table);
    fingerprint.addDirectoryArg(scanned.actions);
    fingerprint.addArg(directory ++ "/src");
    files_input_add(b, fingerprint, directory ++ "/src");
    const fingerprint_file = fingerprint.addOutputFileArg("fingerprint.generated.zig");

    const app: App = .{
        .protocol = b.createModule(.{ .root_source_file = b.path("src/adapter_protocol.zig") }),
        .project = b.createModule(.{ .root_source_file = scanned.project }),
        .adapter = b.createModule(.{ .root_source_file = b.path(directory ++ "/src/root.zig") }),
        .sdk = b.createModule(.{ .root_source_file = b.path(directory ++ "/src/sdk.zig") }),
        .actions = b.createModule(.{ .root_source_file = actions_root }),
        .fingerprint = b.createModule(.{ .root_source_file = fingerprint_file }),
    };
    app.protocol.addImport("stdx", options.stdx_module);
    app.protocol.addOptions("build_options", options.build_options);
    app.adapter.addImport("stdx", options.stdx_module);
    app.adapter.addImport("protocol", app.protocol);
    app.adapter.addImport("project", app.project);
    app.adapter.addImport("fingerprint", app.fingerprint);
    // The names of `t.worker` and `t.action` are the table's, and so is
    // which contexts run with no visitor.
    app.adapter.addImport("actions", app.actions);
    app.sdk.addImport("stdx", options.stdx_module);
    app.sdk.addImport("protocol", app.protocol);
    app.sdk.addImport("project", app.project);
    app.sdk.addImport("adapter", app.adapter);
    app.actions.addImport("kissly", app.sdk);
    // What the build writes into the compiled copy, which no developer does.
    const build_only = b.createModule(.{
        .root_source_file = b.path(directory ++ "/src/build_only.zig"),
    });
    build_only.addImport("adapter", app.adapter);
    app.actions.addImport("build_only", build_only);
    return app;
}

/// Every file under `path` as an input of `run`.
fn files_input_add(b: *std.Build, run: *std.Build.Step.Run, path: []const u8) void {
    var dir = b.build_root.handle.openDir(path, .{ .iterate = true }) catch |err|
        std.debug.panic("{s}: {s}", .{ path, @errorName(err) });
    defer dir.close();

    var walker = dir.walk(b.allocator) catch @panic("OOM");
    defer walker.deinit();

    while (walker.next() catch |err|
        std.debug.panic("{s}: {s}", .{ path, @errorName(err) })) |entry|
    {
        if (entry.kind != .file) continue;
        run.addFileInput(b.path(b.pathJoin(&.{ path, entry.path })));
    }
}
