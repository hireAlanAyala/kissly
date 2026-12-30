//! Project tests: the files of a project and what they say
//! (docs/plans/syntax-audit.md, piece 14).
//!
//! A clone of a project holds what git holds: no packages, no generated
//! file. `kissly dev` alone has to run it. And a project as they were
//! before 2026-12-27 is refused, each line and file of it with what is
//! written now, and nothing of it is changed.

const std = @import("std");
const builtin = @import("builtin");
const assert = std.debug.assert;
const project_tests = @import("project_tests.zig");
const ProjectServer = project_tests.ProjectServer;
const Shell = @import("shell.zig");

test "scaffolded project: a fresh clone needs `kissly dev` alone" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    const arena = shell.arena.allocator();
    const project = try project_tests.project_new(shell);
    defer std.fs.cwd().deleteTree(project) catch {};

    try shell.env.put("KISSLY_ZIG", project_tests.zig_exe);
    try shell.env.put("KISSLY_CACHE", try project_tests.toolchain_cache(shell));
    // The numbers of its actions are in the clone: git keeps them.
    {
        try shell.pushd(project);
        defer shell.popd();

        try locked_refused(shell);
        try shell.exec("{cli} build", .{ .cli = project_tests.cli_exe });
        // As CI asks it, of a commit that has every number. What it made is
        // all it says on stdout.
        const built = try shell.exec_stdout(
            "{cli} build --locked",
            .{ .cli = project_tests.cli_exe },
        );
        try std.testing.expectEqualStrings(
            "built framework/bin/server (2 actions)",
            std.mem.trimRight(u8, built, "\n"),
        );
        try shell.exec("git init --quiet", .{});
        try shell.exec("git add --all", .{});
    }
    const clone = try shell.fmt("{s}-clone", .{project});
    defer std.fs.cwd().deleteTree(clone) catch {};

    try std.fs.cwd().makePath(clone);
    {
        try shell.pushd(project);
        defer shell.popd();

        try shell.exec("git checkout-index --all --prefix={clone}/", .{ .clone = clone });
    }
    var dir = try std.fs.openDirAbsolute(clone, .{});
    defer dir.close();

    try dir.access("operations.json", .{});
    for ([_][]const u8{ "framework", "node_modules" }) |name| {
        try std.testing.expectError(error.FileNotFound, dir.access(name, .{}));
    }
    const lock = try dir.readFileAlloc(arena, "package-lock.json", 1 << 20);
    // Both files npm reads are given the project's name by `new`.
    const named = try shell.fmt("\"name\": \"{s}\"", .{std.fs.path.basename(project)});
    const package = try dir.readFileAlloc(arena, "package.json", 1 << 20);
    for ([_][]const u8{ package, lock }) |text| {
        try std.testing.expect(std.mem.indexOf(u8, text, named) != null);
    }
    const numbers = try dir.readFileAlloc(arena, "operations.json", 1 << 20);

    // From a folder inside it: every command finds the project's.
    var dev = try ProjectServer.start_in(shell, clone, "src");
    defer dev.stop();

    try dev.wait_until_body(.GET, "/", "No items yet");
    // npm took the framework's package from the project, installed what
    // the lockfile pins, and changed nothing in it, in a folder of another
    // name than the project's.
    const linked = try dir.readFileAlloc(arena, "node_modules/kissly/package.json", 4096);
    try std.testing.expect(std.mem.indexOf(u8, linked, "\"kissly\"") != null);
    const lock_after = try dir.readFileAlloc(arena, "package-lock.json", 1 << 20);
    try std.testing.expectEqualStrings(lock, lock_after);
    const numbers_after = try dir.readFileAlloc(arena, "operations.json", 1 << 20);
    try std.testing.expectEqualStrings(numbers, numbers_after);
    // The database is the project's, wherever `dev` was typed.
    try dir.access("site.db", .{});
    dev.stop();

    // `npm ci`, as a deployment runs it, leaves the package where it is.
    {
        try shell.pushd(clone);
        defer shell.popd();

        try shell.exec("npm ci --prefer-offline --no-audit --no-fund", .{});
        try shell.exec("test -f node_modules/kissly/src/index.ts", .{});
    }

    // Without an action there is nothing to run, though the build before
    // had some.
    try dir.deleteTree("src");
    try dir.makeDir("src");
    const none = "error[actions_missing]: there is no action in src/\n" ++
        "  = why: a test and a recorded call each run the project's actions\n" ++
        "  = help: write one: framework/guide/start.md\n";
    try refused(shell, clone, "check", none);
    try shell.pushd(clone);
    defer shell.popd();

    const replay = try shell.exec_raw("{cli} replay 3f9a0c51", .{ .cli = project_tests.cli_exe });
    try std.testing.expectEqual(std.process.Child.Term{ .Exited = 2 }, replay.term);
    // After a note, when the build took long.
    try std.testing.expectStringEndsWith(replay.stderr, none);
}

/// `build --locked`, in a project whose actions have no number yet: what to
/// commit is said, and nothing is written.
fn locked_refused(shell: *Shell) !void {
    const result = try shell.exec_raw("{cli} build --locked", .{ .cli = project_tests.cli_exe });
    errdefer std.debug.print("{s}{s}\n", .{ result.stdout, result.stderr });
    try std.testing.expectEqual(std.process.Child.Term{ .Exited = 1 }, result.term);
    try std.testing.expectStringEndsWith(result.stderr, "error[registry_locked]: " ++
        "operations.json has no number for .create_item, .list_items, and --locked gives none\n" ++
        "  = why: the number is kept in the saved data, so a new one is read before it is used\n" ++
        "  = help: run `kissly build`, and commit operations.json\n");
    try std.testing.expectError(error.FileNotFound, shell.cwd.access("operations.json", .{}));
}

const settings = ".framework";
const settings_version = "version = 0.1.0\n";

test "scaffolded project: what projects had before is refused, with what is written now" {
    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    const arena = shell.arena.allocator();
    const project = try project_tests.project_new(shell);
    defer std.fs.cwd().deleteTree(project) catch {};

    var dir = try std.fs.openDirAbsolute(project, .{});
    defer dir.close();

    const settings_new = try dir.readFileAlloc(arena, settings, 4096);
    try std.testing.expect(std.mem.indexOf(u8, settings_new, "\n" ++ settings_version) != null);

    const lines = [_]struct { text: []const u8, said: []const u8 }{
        .{
            .text = settings_version ++ "build = npx framework-codegen a b\n",
            .said = "error[setting_gone]: the `build` line is gone\n" ++
                "  --> .framework:2\n" ++
                "  = why: `kissly` runs its own code generation, and no command of the " ++
                "project's\n" ++
                "  = help: take the line out. A command of your own is run before " ++
                "`kissly build`\n",
        },
        .{
            .text = "start = exec node x\n" ++ settings_version,
            .said = "error[setting_gone]: the `start` line is gone\n" ++
                "  --> .framework:1\n" ++
                "  = why: the server starts the processes that run the handlers itself\n" ++
                "  = help: take the line out\n",
        },
        .{
            .text = "body_max = 4096\n",
            .said = "error[version_missing]: .framework does not say which version of Kissly " ++
                "the project is built with\n" ++
                "  = why: another version may read the project otherwise, so each builds only " ++
                "the projects that name it\n" ++
                "  = help: this one is 0.1.0: add the line `version = 0.1.0`\n",
        },
        .{
            .text = "version = 0.2.0\n",
            .said = "error[version_other]: the project is built with Kissly 0.2.0, and this " ++
                "is an older one, 0.1.0\n" ++
                "  --> .framework\n" ++
                "  = why: another version may read the project otherwise\n" ++
                "  = help: update this one: `curl -fsSL https://kissly.dev/install | " ++
                "KISSLY_VERSION=0.2.0 sh`\n",
        },
        .{
            .text = "version = 0.0.9\n",
            .said = "error[version_other]: the project is built with Kissly 0.0.9, and this " ++
                "is a newer one, 0.1.0\n" ++
                "  --> .framework\n" ++
                "  = why: another version may read the project otherwise\n" ++
                "  = help: to move the project to this one, read what changed since, in " ++
                "https://github.com/hireAlanAyala/kissly/blob/main/CHANGELOG.md, and write " ++
                "`version = 0.1.0`. Or go back to 0.0.9: `curl -fsSL " ++
                "https://kissly.dev/install | KISSLY_VERSION=0.0.9 sh`\n",
        },
        .{
            // Never in a command that is copied.
            .text = "version = 0.0.9 sh; rm\n",
            .said = "error[version_other]: `version = 0.0.9 sh; rm` is no version of Kissly\n" ++
                "  --> .framework\n" ++
                "  = help: this one is 0.1.0: write `version = 0.1.0`\n",
        },
    };
    for (lines) |line| {
        try dir.writeFile(.{ .sub_path = settings, .data = line.text });
        for ([_][]const u8{ "build", "dev", "check" }) |command| {
            try refused(shell, project, command, line.said);
        }
    }
    try dir.writeFile(.{ .sub_path = settings, .data = settings_new });

    // The folder of the actions, in the command and in the project.
    for ([_][]const u8{ "build", "dev", "check" }) |command| {
        const said = try shell.fmt("error[argument_gone]: `{s}` does not take `src/` any more\n" ++
            "  = help: leave the folder out: the project's actions are in src/, and the command " ++
            "is the same from any folder of the project\n", .{command});
        try refused(shell, project, try shell.fmt("{s} src/", .{command}), said);
    }
    try dir.rename("src", "handlers");
    try refused(shell, project, "build", "error[src_missing]: the project has no src/\n" ++
        "  = why: a project's actions are in src/, which every command reads\n" ++
        "  = help: it has a handlers/, as projects had before: `git mv handlers src`, and " ++
        "`src` for `handlers` in tsconfig.json\n");
    try dir.rename("handlers", "src");

    // The numbers of the actions: never given anew beside the old ones.
    try dir.makePath("framework");
    try dir.writeFile(.{ .sub_path = "framework/operations.json", .data = "{\"a\": 7}\n" });
    try refused(shell, project, "build", "error[registry_moved]: the numbers of the project's " ++
        "actions are in framework/operations.json, and are read from operations.json in the " ++
        "project's folder\n" ++
        "  = why: they are in the saved data, so they are committed, and everything in " ++
        "framework/ is generated and ignored\n" ++
        "  = help: `git mv framework/operations.json operations.json`, and `/framework/` alone " ++
        "in " ++
        ".gitignore\n");
    try dir.deleteFile("framework/operations.json");

    // The framework's package, not named.
    const package = try dir.readFileAlloc(arena, "package.json", 4096);
    const named = "file:framework/node";
    assert(std.mem.count(u8, package, named) == 1);
    try dir.writeFile(.{
        .sub_path = "package.json",
        .data = try std.mem.replaceOwned(u8, arena, package, named, "0.1.0"),
    });
    try refused(shell, project, "build", "error[package_unnamed]: package.json does not name " ++
        "the framework's package\n" ++
        "  = why: `kissly` writes it to framework/node, and npm takes out of node_modules/ " ++
        "what package.json does not name\n" ++
        "  = help: add the line `\"kissly\": \"file:framework/node\"` to " ++
        "\"dependencies\"\n");
    try dir.writeFile(.{ .sub_path = "package.json", .data = package });

    // `start`'s command. (Read before the server is looked for: there is
    // none here.)
    try refused(shell, project, "start --data=. -- sh", "error[argument_gone]: `start` does not " ++
        "take `--` any more\n" ++
        "  = help: end the command before the `--`: the server starts the processes that run " ++
        "the project's handlers itself\n");

    // Outside a project.
    const above = std.fs.path.dirname(project).?;
    for ([_][]const u8{ "build", "failures", "start --port=1" }) |command| {
        try refused(shell, above, command, "error[project_missing]: there is no .framework file " ++
            "here or in a folder above, so this is not in a project\n" ++
            "  = help: go to the project's folder, or make a project: `kissly new --ts " ++
            "my-app`\n");
    }

    // None of it wrote a thing.
    try std.testing.expectError(error.FileNotFound, dir.access("framework/node", .{}));
    try std.testing.expectError(error.FileNotFound, dir.access("operations.json", .{}));
}

/// The command ends with 1, and says `words` and nothing else.
pub fn refused(
    shell: *Shell,
    folder: []const u8,
    command: []const u8,
    words: []const u8,
) !void {
    try shell.pushd(folder);
    defer shell.popd();

    const line = try shell.fmt("exec \"$0\" {s}", .{command});
    const result = try shell.exec_raw("sh -c {line} {cli}", .{
        .line = line,
        .cli = project_tests.cli_exe,
    });
    errdefer std.debug.print("\n{s}:\n{s}{s}\n", .{ command, result.stdout, result.stderr });
    try std.testing.expectEqual(std.process.Child.Term{ .Exited = 1 }, result.term);
    try std.testing.expectEqualStrings(words, result.stderr);
    try std.testing.expectEqualStrings("", result.stdout);
}
