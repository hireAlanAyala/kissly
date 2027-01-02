//! Builds one project's server, and nothing else.
//!
//! Two users, one definition:
//!
//! - The repository's `build.zig` imports this file for the pieces every
//!   server build shares (`server_add`, `project_add`, `options_add`,
//!   `sqlite_link`), so the server a user's machine builds is put
//!   together by the same code as the one CI tests.
//! - The CLI carries this file with the framework source and runs it as
//!   the build file (`zig build --build-file`) when a user builds their
//!   project (docs/internal/decision-project-compile.md). On that path
//!   `build` below is the entry point; in the repository it is not
//!   called.
//!
//! Paths are relative to the directory this file is in: the repository
//! root, or the root of the source the CLI unpacked.

const std = @import("std");
const assert = std.debug.assert;
const builtin = @import("builtin");
const build_actions = @import("build_actions.zig");
const neutral_paths = @import("src/neutral_paths.zig");

/// Pinned zig version. Verbatim from TB `build.zig:44-61` — a system zig that
/// drifts from `zig/download.sh`'s vendored 0.14.1 produces non-deterministic
/// builds. Hard-fail at compile so the divergence is loud.
pub const zig_version = std.SemanticVersion{
    .major = 0,
    .minor = 14,
    .patch = 1,
};

comptime {
    const zig_version_eq = zig_version.major == builtin.zig_version.major and
        zig_version.minor == builtin.zig_version.minor and
        (zig_version.patch == builtin.zig_version.patch);
    if (!zig_version_eq) {
        @compileError(std.fmt.comptimePrint(
            "unsupported zig version: expected {}, found {}",
            .{ zig_version, builtin.zig_version },
        ));
    }
}

/// What a user's build leaves undecided takes these. The same numbers
/// as the repository build's defaults for `-Dsidecar-count`,
/// `-Dpipeline-slots` and `-Dresponse-large-buffers`.
pub const sidecar_count_default: u8 = 1;
/// 8 requests in flight. Why 8: measured 2026-12-31 with answers leaving
/// together, pages +7% and nine pages to a save +8% over 4, saves and
/// their slowest 1% the same; with 16 a save among pages waits 15 ms,
/// not 2 (`docs/internal/decision-runtime-topology.md`). What it costs:
/// about 1.2 MB a slot (`src/memory_snapshot_test.zig`).
pub const pipeline_slots_default: u8 = 8;
/// Provisional: see `response_large_buffers_max` in
/// `src/dte/constants.zig`, which says what is to be measured.
pub const response_large_buffers_default: u8 = 8;
pub const release_default = "65535.0.0";
pub const release_client_min_default = "0.0.0";

/// The largest root file of a project the build reads, for its digest
/// (`project_name`): far over what the scanner writes, 16 KiB for a
/// small project and some MiB for one at every limit of its size at once.
const project_size_max = 64 * 1024 * 1024;

/// Link SQLite from the vendored amalgamation. Zero system dependencies.
pub fn sqlite_link(step: *std.Build.Step.Compile) void {
    const sqlite_flags: []const []const u8 = &.{
        "-DSQLITE_THREADSAFE=1",
        "-DSQLITE_DQS=0",
        "-DSQLITE_DEFAULT_WAL_SYNCHRONOUS=1",
    };
    step.addCSourceFile(.{
        .file = step.step.owner.path("src/vendor/sqlite3/sqlite3.c"),
        .flags = sqlite_flags,
    });
    // Zig shim: compiled wrappers for SQLITE_TRANSIENT (see sqlite3_zig.h).
    step.addCSourceFile(.{
        .file = step.step.owner.path("src/vendor/sqlite3/sqlite3_zig.c"),
        .flags = sqlite_flags,
    });
    step.addIncludePath(step.step.owner.path("src/vendor/sqlite3"));
    step.linkLibC();
}

pub fn stdx_module_add(b: *std.Build) *std.Build.Module {
    return b.addModule("stdx", .{
        .root_source_file = b.path("src/dte/stdx/stdx.zig"),
    });
}

pub const Options = struct {
    sidecar_count: u8,
    pipeline_slots: u8,
    response_large_buffers: u8,
    config_verify: bool,
    git_commit: [40]u8,
    release: []const u8,
    release_client_min: []const u8,
    /// The project's actions are Zig, in a program of their own that is
    /// built beside the server (`build_actions.zig`), which starts it.
    actions_program: bool = false,
    /// That program is written in Rust: the words that name a language's
    /// own tools say Rust's.
    actions_rust: bool = false,
};

/// Construct a build_options bundle: one constructor, so every binary's
/// options have the same names. Matches TB's `build_vsr_module()`
/// pattern (`tigerbeetle/build.zig:388-414`).
pub fn options_add(b: *std.Build, options: Options) *std.Build.Step.Options {
    assert(options.sidecar_count > 0);
    assert(options.pipeline_slots > 0);
    assert(options.response_large_buffers > 0);
    const o = b.addOptions();
    o.addOption(u8, "sidecar_count", options.sidecar_count);
    o.addOption(u8, "pipeline_slots", options.pipeline_slots);
    o.addOption(u8, "response_large_buffers", options.response_large_buffers);
    o.addOption(bool, "config_verify", options.config_verify);
    o.addOption(?[40]u8, "git_commit", options.git_commit);
    o.addOption([]const u8, "release", options.release);
    o.addOption([]const u8, "release_client_min", options.release_client_min);
    o.addOption(bool, "actions_program", options.actions_program);
    o.addOption(bool, "actions_rust", options.actions_rust);
    return o;
}

/// Give a binary its project: the module the framework's files import
/// as `project`. The project's Zig files find the framework through
/// `host`, the root file of the binary they are compiled into
/// (docs/internal/decision-project-compile.md).
pub fn project_add(
    b: *std.Build,
    compile: *std.Build.Step.Compile,
    stdx_module: *std.Build.Module,
    project_root: std.Build.LazyPath,
) void {
    const project = b.createModule(.{ .root_source_file = project_root });
    project.addImport("stdx", stdx_module);
    project.addImport("host", compile.root_module);
    compile.root_module.addImport("project", project);
}

/// The programs a project is compiled into.
pub const Program = enum {
    /// Its server.
    server,
    /// Its server simulated, for `kissly check`
    /// (`src/check_main.zig`): a program of its own, so that nothing of
    /// the simulation is in the server.
    check,

    pub fn root(program: Program) []const u8 {
        return switch (program) {
            .server => "src/main.zig",
            .check => "src/check_main.zig",
        };
    }
};

/// An executable of one project. Not installed: the caller decides what
/// becomes of it.
pub fn server_add(b: *std.Build, options: struct {
    name: []const u8,
    program: Program = .server,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
    stdx_module: *std.Build.Module,
    build_options: *std.Build.Step.Options,
    project_root: std.Build.LazyPath,
}) *std.Build.Step.Compile {
    const exe = b.addExecutable(.{
        .name = options.name,
        .root_source_file = b.path(options.program.root()),
        .target = options.target,
        .optimize = options.optimize,
    });
    exe.root_module.addImport("stdx", options.stdx_module);
    project_add(b, exe, options.stdx_module, options.project_root);
    exe.root_module.addOptions("build_options", options.build_options);
    sqlite_link(exe);
    return exe;
}

/// How the core is always built: with its checks, and never Debug. It stops
/// a process whose server broke the protocol, which a build without safety
/// would compile away.
pub const core_optimize: std.builtin.OptimizeMode = .ReleaseSafe;

const CoreOptions = struct {
    target: std.Build.ResolvedTarget,
    stdx_module: *std.Build.Module,
    build_options: *std.Build.Step.Options,
};

/// The core under every sidecar (`src/sidecar_core.zig`), or the one with
/// faults planted in it, as a library.
pub fn core_add(
    b: *std.Build,
    name: []const u8,
    options: CoreOptions,
) *std.Build.Step.Compile {
    const library = b.addStaticLibrary(.{
        .name = name,
        .root_source_file = b.path(b.fmt("src/{s}.zig", .{name})),
        .target = options.target,
        .optimize = core_optimize,
        // It is linked into whatever a language's runtime is: a
        // shared object as often as a program.
        .pic = true,
    });
    library.root_module.addImport("stdx", options.stdx_module);
    library.root_module.addOptions("build_options", options.build_options);
    // The archive shows the program it is linked into the
    // `sidecar_*` functions and no other name
    // (`src/archive_names.zig` counts them). The compiler's support
    // code is therefore not in it: bundled, it gave every host
    // program a `memcpy`, a `sin` and a stack guard of the
    // archive's in place of its C library's. The core needs none of
    // it but the stack probe, and makes no frame a probe is for (it
    // holds no buffer on the stack), so that is off.
    library.bundle_compiler_rt = false;
    library.root_module.stack_check = false;
    return library;
}

/// Give a program the core and its header, and the C library the core
/// takes four names from.
pub fn core_link(b: *std.Build, program: *std.Build.Step.Compile, options: CoreOptions) void {
    program.linkLibrary(core_add(b, "sidecar_core", options));
    program.addIncludePath(b.path("packages/core"));
    program.linkLibC();
}

/// Installs a program that is handed out, without the folders of whoever
/// built it (`src/neutral_paths.zig`): the framework's source, the
/// compiler, the caches, and what else is in their home. Not for a Debug
/// program, which stays where it is built: its paths lead to the source.
pub const HandedOut = struct {
    step: std.Build.Step,
    program: std.Build.LazyPath,
    /// Absolute.
    path: []const u8,

    pub fn add(
        b: *std.Build,
        compile: *std.Build.Step.Compile,
        dir: std.Build.InstallDir,
    ) *HandedOut {
        const handed_out = b.allocator.create(HandedOut) catch @panic("OOM");
        handed_out.* = .{
            .step = std.Build.Step.init(.{
                .id = .custom,
                .name = b.fmt("install {s}, without the builder's folders", .{compile.name}),
                .owner = b,
                .makeFn = make,
            }),
            .program = compile.getEmittedBin(),
            .path = b.getInstallPath(dir, compile.out_filename),
        };
        handed_out.program.addStepDependencies(&handed_out.step);
        return handed_out;
    }

    fn make(step: *std.Build.Step, options: std.Build.Step.MakeOptions) !void {
        _ = options;
        const b = step.owner;
        const handed_out: *HandedOut = @fieldParentPtr("step", step);
        const program_path = handed_out.program.getPath2(b, step);
        const read = std.fs.cwd().readFileAlloc(b.allocator, program_path, program_size_max);
        const program = read catch |err|
            return step.fail("could not read {s}: {s}", .{ program_path, @errorName(err) });
        defer b.allocator.free(program);

        var folders: std.ArrayListUnmanaged(neutral_paths.Folder) = .empty;
        defer folders.deinit(b.allocator);

        // The compiler and the caches may be in the source's folder.
        folders.appendSlice(b.allocator, &.{
            .{ .path = b.graph.zig_lib_directory.path orelse "", .name = "/zig" },
            .{ .path = b.cache_root.path orelse "", .name = "/cache" },
            .{ .path = b.graph.global_cache_root.path orelse "", .name = "/cache" },
            .{ .path = b.build_root.path orelse "", .name = "/kissly" },
        }) catch @panic("OOM");
        // The project's own, where the compiler was started, and those it is
        // in: C's debugging data has what that path and a file's begin with
        // alike.
        const cwd = try std.process.getCwdAlloc(b.allocator);
        var folder: ?[]const u8 = cwd;
        while (folder) |path| : (folder = std.fs.path.dirname(path)) {
            folders.append(b.allocator, .{
                .path = path,
                .name = "/project",
                .debugging_only = true,
            }) catch @panic("OOM");
        }
        folders.append(b.allocator, .{
            .path = b.graph.env_map.get("HOME") orelse "",
            .name = "/home",
        }) catch @panic("OOM");
        neutral_paths.neutralize(program, folders.items) catch |err| switch (err) {
            // A Mac's (`neutral_paths.zig`).
            error.NotElf => {},
        };
        // In the place of one that may be running, whole or not at all.
        std.fs.cwd().makePath(std.fs.path.dirname(handed_out.path).?) catch |err| {
            return step.fail("could not make the folder of {s}: {s}", .{
                handed_out.path, @errorName(err),
            });
        };
        write(handed_out.path, program) catch |err| {
            return step.fail("could not write {s}: {s}", .{ handed_out.path, @errorName(err) });
        };
    }

    fn write(path: []const u8, program: []const u8) !void {
        var file = try std.fs.cwd().atomicFile(path, .{ .mode = 0o755 });
        defer file.deinit();

        try file.file.writeAll(program);
        try file.finish();
    }

    /// The largest program there is one of: `kissly`, with its
    /// debugging data, has 40 MB, and a server grows with the files a
    /// project puts in it.
    const program_size_max = 1024 * 1024 * 1024;
};

/// Which CPU a server is compiled for.
pub const Cpu = enum {
    /// The baseline every supported machine has (TigerBeetle's): a
    /// server built on one machine runs on another of its
    /// architecture.
    baseline,
    /// The CPU of the machine that builds it, with everything it has.
    /// Faster where the baseline leaves an instruction set out (SHA
    /// for the session cookie's HMAC), and it may stop with an illegal
    /// instruction on any other machine. For a server built where it
    /// runs.
    native,
};

// Copied from TigerBeetle's build.zig (`resolve_target`), with its
// comment:
//
// TigerBeetle binary requires certain CPU feature and supports a closed set of CPUs. Here, we
// specify exactly which features the binary needs.
//
// Changed from the original:
// - No Windows (principled: the IO layer has no Windows port).
// - `cpu` (ours): `.native` asks for the building machine's CPU in
//   place of the baseline. TigerBeetle ships binaries and has no use
//   for it; here every project compiles its own server, often on the
//   machine that runs it (owner, 2026-12-05).
// - `pub`: the repository's build.zig resolves its target here too.
pub fn resolve_target(
    b: *std.Build,
    target_requested: ?[]const u8,
    cpu_requested: Cpu,
) !std.Build.ResolvedTarget {
    const target_host = @tagName(builtin.target.cpu.arch) ++ "-" ++ @tagName(builtin.target.os.tag);
    const target = target_requested orelse target_host;
    const triples = .{
        "aarch64-linux",
        "aarch64-macos",
        "x86_64-linux",
        "x86_64-macos",
    };
    const cpus = .{
        "baseline+aes+neon",
        "baseline+aes+neon",
        "x86_64_v3+aes",
        "x86_64_v3+aes",
    };

    // Ours: the C library. The server links one (SQLite), which
    // TigerBeetle's does not. Left unsaid, Linux gets a static musl,
    // whose allocator makes a write most of the way to twice as slow
    // (update_product: 3.3 µs to 5.8 µs, `zig build bench
    // --release=safe`). glibc at the version of 2018 keeps the speed
    // and runs on that glibc and every newer one.
    const abis = .{
        "aarch64-linux-gnu.2.28",
        "aarch64-macos",
        "x86_64-linux-gnu.2.28",
        "x86_64-macos",
    };

    const arch_os, const cpu = inline for (triples, abis, cpus) |triple, abi, cpu| {
        if (std.mem.eql(u8, target, triple)) break .{ abi, cpu };
    } else {
        std.log.err("unsupported target: '{s}'", .{target});
        return error.UnsupportedTarget;
    };
    if (cpu_requested == .native and !std.mem.eql(u8, target, target_host)) {
        std.log.err("-Dcpu=native builds for this machine, not for '{s}'", .{target});
        return error.UnsupportedTarget;
    }
    const query = try std.Target.Query.parse(.{
        .arch_os_abi = arch_os,
        .cpu_features = switch (cpu_requested) {
            .baseline => cpu,
            .native => "native",
        },
    });
    return b.resolveTargetQuery(query);
}

/// The two options that say what a server is compiled for, the same in
/// the repository's build and a project's.
pub fn target_option(b: *std.Build) std.Build.ResolvedTarget {
    const target_requested = b.option([]const u8, "target", "The CPU architecture and OS " ++
        "to build for (aarch64-linux, aarch64-macos, x86_64-linux, x86_64-macos)");
    const cpu_requested = b.option(Cpu, "cpu", "baseline (default): runs on every " ++
        "supported machine of the architecture. native: for the CPU of this machine only") orelse
        .baseline;
    return resolve_target(b, target_requested, cpu_requested) catch
        @panic("unsupported target: see the error above");
}

/// The build a user's machine runs. `-Dproject` is the absolute path of
/// the project's root file: the file the scanner wrote, or the
/// project's own root if it has Zig code. Installs `bin/server`
/// under the prefix, or with `-Dprogram=check`, `bin/server-check`.
pub fn build(b: *std.Build) void {
    const target = target_option(b);
    // No preferred mode: the CLI always says which (`-Doptimize=`), and
    // a hand-run build with nothing said gets Debug, the one with every
    // check on.
    const optimize = b.standardOptimizeOption(.{});

    const project_path = b.option(
        []const u8,
        "project",
        "Absolute path of the root file of the project to compile in",
    ) orelse @panic("-Dproject=<absolute path of the project's root file> is required");
    if (!std.fs.path.isAbsolute(project_path)) {
        @panic("-Dproject must be an absolute path");
    }

    const program = b.option(Program, "program", "server (default): the project's server. " ++
        "check: its server simulated, for `kissly check`") orelse .server;

    const git_commit_str = b.option(
        []const u8,
        "git-commit",
        "The git commit revision of the framework source.",
    ) orelse @panic("-Dgit-commit=<40 hex digits> is required");
    if (git_commit_str.len != 40) @panic("-Dgit-commit must be 40 hex digits");

    // The folder a scan of a project of Zig actions wrote in: the compiled
    // copy of the actions, their table and the project file.
    const actions_folder = b.option(
        []const u8,
        "actions",
        "Absolute path of the folder of generated files, for a project whose actions are Zig: " ++
            "their program is built beside the server",
    );
    // The package a scan of a project of Rust actions wrote
    // (`src/annotation_rust_glue.zig`).
    const actions_rust = b.option(
        []const u8,
        "actions-rust",
        "Absolute path of the package the scan wrote, for a project whose actions are Rust: " ++
            "their program is built beside the server",
    );
    const stdx_module = stdx_module_add(b);
    const build_options = options_add(b, .{
        .sidecar_count = sidecar_count_default,
        .pipeline_slots = pipeline_slots_default,
        .response_large_buffers = response_large_buffers_default,
        .config_verify = optimize == .Debug,
        .git_commit = git_commit_str[0..40].*,
        .release = b.option(
            []const u8,
            "release",
            "The version of the `kissly` that builds",
        ) orelse release_default,
        .release_client_min = release_client_min_default,
        .actions_program = actions_folder != null or actions_rust != null,
        .actions_rust = actions_rust != null,
    });
    const exe = server_add(b, .{
        .name = switch (program) {
            .server => "server",
            .check => "server-check",
        },
        .program = program,
        .target = target,
        .optimize = optimize,
        .stdx_module = stdx_module,
        .build_options = build_options,
        .project_root = .{ .cwd_relative = project_path },
    });
    // The project once more, under a name made of what is in its file,
    // which nothing imports. The compiler keeps one record, and one
    // lock, for each set of arguments, and the arguments of every
    // project's build are the same: it runs in the project's directory
    // and names the file relative to it. So of two projects on one
    // machine each build threw away the record of the other's and
    // compiled its server whole again, and two builds at once ran one
    // after the other, the second waiting on the lock (found
    // 2026-12-27, in the tests that build a project). The name is one
    // of the arguments: each project, as it is now, has its own.
    exe.root_module.addImport(
        project_name(b, project_path),
        exe.root_module.import_table.get("project").?,
    );
    program_install(b, exe, optimize);

    if (actions_rust) |package| rust_program_install(b, package, .{
        .target = target,
        .stdx_module = stdx_module,
        .build_options = build_options,
    }, optimize);

    const folder = actions_folder orelse return;
    if (!std.fs.path.isAbsolute(folder)) @panic("-Dactions must be an absolute path");
    const options: build_actions.Options = .{
        .target = target,
        .optimize = optimize,
        .stdx_module = stdx_module,
        .build_options = build_options,
    };
    const app = build_actions.modules_add(b, .{
        .actions = build_actions.copied_folder(b, .{
            .cwd_relative = b.pathJoin(&.{ folder, "run" }),
        }),
        .project = .{ .cwd_relative = project_path },
        .table = .{ .cwd_relative = b.pathJoin(&.{ folder, "actions.generated.zig" }) },
        .folder = "src",
    }, options);
    program_install(b, build_actions.program_add(b, &app, options), optimize);
}

/// The program of a project's Rust actions, beside the server: the Rust
/// compiler on this machine (`cargo`) is given the package the scan wrote,
/// the SDK of this source beside it as `sdk`, and the core to link.
/// Nothing is fetched: the SDK depends on no other package.
fn rust_program_install(
    b: *std.Build,
    package: []const u8,
    core_options: CoreOptions,
    optimize: std.builtin.OptimizeMode,
) void {
    if (!std.fs.path.isAbsolute(package)) @panic("-Dactions-rust must be an absolute path");
    const core = core_add(b, "sidecar_core", core_options);
    const release = optimize != .Debug;
    const run = b.addSystemCommand(&.{
        "sh",
        "-c",
        "set -eu; ln -sfn \"$2\" \"$3/sdk\"; cd \"$3\"; " ++
            "SIDECAR_CORE_LIB=\"$1\" exec cargo build --offline --quiet $4",
        "sh",
    });
    run.addDirectoryArg(core.getEmittedBinDirectory());
    run.addDirectoryArg(b.path("packages/rust/sdk"));
    run.addArgs(&.{ package, if (release) "--release" else "--" });
    run.setName("cargo build");
    // The compiler keeps its own record of what changed.
    run.has_side_effects = true;
    const profile = if (release) "release" else "debug";
    const built = b.pathJoin(&.{ package, "target", profile, "actions" });
    const install = b.addInstallBinFile(.{ .cwd_relative = built }, "actions");
    install.step.dependOn(&run.step);
    b.getInstallStep().dependOn(&install.step);
}

fn program_install(
    b: *std.Build,
    program: *std.Build.Step.Compile,
    optimize: std.builtin.OptimizeMode,
) void {
    b.getInstallStep().dependOn(if (optimize == .Debug)
        &b.addInstallArtifact(program, .{}).step
    else
        &HandedOut.add(b, program, .bin).step);
}

/// "project_" and the digest of the file at `path`: the first 16 bytes
/// of its SHA-256, in hex.
fn project_name(b: *std.Build, path: []const u8) []const u8 {
    assert(std.fs.path.isAbsolute(path));
    const text = std.fs.cwd().readFileAlloc(b.allocator, path, project_size_max) catch |err| {
        std.debug.panic("-Dproject: {s}: {s}", .{ path, @errorName(err) });
    };
    var digest: [std.crypto.hash.sha2.Sha256.digest_length]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(text, &digest, .{});
    return b.fmt("project_{s}", .{std.fmt.fmtSliceHexLower(digest[0..16])});
}
