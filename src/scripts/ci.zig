//! CI checks for sidecar example projects.
//!
//! Two levels of testing (see docs/plans/post-cfo-port.md):
//! - Level 1: Adapter tests — binary protocol round-trip (zig build test-adapter)
//! - Level 2: Integration tests — full handler logic against real server (npm test)
//!
//! Both run on every commit. Framework changes are the primary risk — a change to
//! storage.zig, protocol.zig, or state_machine.zig can break handler behavior
//! without touching any TypeScript code.
//!
//! Ported from TigerBeetle's src/scripts/ci.zig. TB tests client libraries
//! (dotnet, go, rust, java, node, python). We test example projects because our
//! sidecar runs user-space business logic, not just protocol wrapping.

const std = @import("std");
const paths = @import("../dte/testing/paths.zig");

const Shell = @import("../shell.zig");

// Example projects — our equivalent of TB's LanguageCI.
// Each must provide: a committed lockfile (npm ci), npm run build.
// When adding a new example, add it here and CI picks it up automatically.
//
// When we have 2+ examples, add an `--example=X` filter to CLIArgs
// (matching TB's `--language=X` pattern). TB's flags.zig requires enums
// to have >= 2 variants, so we defer the filter until then.
const examples = [_][]const u8{
    "ecommerce-ts",
};

pub const CLIArgs = struct {};

pub fn main(shell: *Shell, gpa: std.mem.Allocator, cli_args: CLIArgs) !void {
    _ = cli_args;
    // Allocations live inside Shell's arena; this script shells out to npm/zig
    // and never holds heap state of its own. Uniform signature preserved for
    // the dispatcher in `scripts.zig` (matches TB's per-language ci.zig shape).
    _ = gpa;
    try run_tests(shell);
}

fn run_tests(shell: *Shell) !void {
    // The CLI compiles a server for each project it builds. Give it
    // the repository's compiler, so that it downloads nothing, and a
    // cache of its own under .zig-cache/, so that it shares nothing
    // with the machine's.
    const root_path = try shell.project_root.realpathAlloc(shell.arena.allocator(), ".");
    try shell.env.put("KISSLY_ZIG", try shell.fmt("{s}/zig/zig", .{root_path}));
    try shell.project_root.makePath(".zig-cache/tmp/framework-cache");
    try shell.env.put(
        "KISSLY_CACHE",
        try shell.fmt("{s}/.zig-cache/tmp/framework-cache", .{root_path}),
    );

    // Build the CLI — examples call ../../kissly from their directory.
    // Symlink zig-out/dist/kissly to repo root so the path resolves.
    {
        var section = try shell.open_section("build cli");
        defer section.close();

        try shell.exec("./zig/zig build", .{});
        shell.exec("ln -sf zig-out/dist/kissly kissly", .{}) catch {};
    }

    for (examples) |example| {
        const example_dir = try shell.fmt("./examples/{s}", .{example});

        // Level 1: Protocol tests (package vectors — no server needed).
        // Runs once above (packages/ts tests section), not per example.

        // Level 2: Integration test (full handler logic).
        {
            var section = try shell.open_section(try shell.fmt("{s} integration", .{example}));
            defer section.close();

            try shell.pushd(example_dir);
            defer shell.popd();

            // `ci`, not `install`: the committed lockfile, exactly, and
            // a failure when package.json and the lockfile disagree.
            try shell.exec("npm ci", .{});
            // Scan, generate, and compile the example's own server.
            try shell.exec("npm run build", .{});
            try shell.exec("test -x framework/bin/server", .{});

            // Freshness: the build above rewrote the example's
            // generated files; the committed ones must be what it
            // wrote. They went stale unnoticed once (found 2026-12-04).
            const changed = try shell.exec_stdout(
                "git status --porcelain -- framework operations.json",
                .{},
            );
            if (changed.len > 0) {
                // The diff too: a build digest that differs says only
                // that something did, not what.
                const diff = try shell.exec_stdout("git diff -- framework operations.json", .{});
                std.log.err("{s}: generated files are stale:\n{s}\n{s}", .{
                    example,
                    changed,
                    diff,
                });
                return error.GeneratedFilesStale;
            }
        }
    }

    // Native addon cross-compile — builds shm.node for all platforms.
    // Uses zig build native-addon (cross-compilation via build.zig).
    // Catches stale binaries: the core (sidecar_core.zig) is linked into
    // each, so a prebuilt that drifts from the source hands slots over by
    // another rule than the server's. One of another protocol or frame
    // size is refused at the open (`open_region`, shm.c); any other drift
    // shows only as CALLs unanswered until their time limits.
    {
        var section = try shell.open_section("native addon rebuild");
        defer section.close();

        try shell.exec("./zig/zig build native-addon", .{});
        try shell.exec("test -f packages/ts/native/dist/x86_64-linux/shm.node", .{});
    }

    // New-project smoke test: scaffold + build without Docker.
    // Catches: OperationValues missing, route table shadowing,
    // schema init issues, scanner .zig filter bugs.
    {
        var section = try shell.open_section("new-project scaffold+build");
        defer section.close();

        // Use absolute path — after the pushd below relative paths won't resolve.
        const root = try shell.project_root.realpathAlloc(shell.arena.allocator(), ".");
        const cli = try shell.fmt("{s}/zig-out/dist/kissly", .{root});

        // A directory of this run's own: a fixed one was shared by
        // every checkout on the machine, and one run's `rm -rf` took
        // the project from under another's build.
        var project_buf: [paths.path_max]u8 = undefined;
        const project = paths.temporary(&project_buf, "ci_new_project", "");
        defer shell.exec("rm -rf {project}", .{ .project = project }) catch {};

        shell.exec("rm -rf {project}", .{ .project = project }) catch {};
        try shell.exec("{cli} new --ts {project}", .{ .cli = cli, .project = project });

        try shell.pushd(project);
        defer shell.popd();

        // The template's lockfile, exactly (see project_scaffold in
        // src/project_tests.zig).
        try shell.exec("npm ci", .{});
        // Build: scanner + codegen (tests OperationValues generation,
        // route table for TS-only projects, operations.ts output),
        // then the project's server.
        try shell.exec("{cli} build", .{ .cli = cli });

        // Verify expected outputs exist.
        try shell.exec("test -f framework/manifest.json", .{});
        try shell.exec("test -f operations.json", .{});
        try shell.exec("test -f framework/handlers.generated.ts", .{});
        try shell.exec("test -f framework/operations.ts", .{});
        try shell.exec("test -f framework/project.generated.zig", .{});
        try shell.exec("test -x framework/bin/server", .{});

        // Dev loop: server + sidecar + watch, exits after 3s timeout.
        // Exercises: the project's server built and started as a child,
        // SHM region creation, sidecar spawn, graceful shutdown.
        try shell.exec("{cli} dev --timeout=3", .{ .cli = cli });

        // Cleanup.
        shell.exec("rm -rf {project}", .{ .project = project }) catch {};
    }
}
