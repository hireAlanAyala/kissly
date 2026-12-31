//! Project tests: files too large for a request, end to end.
//!
//! `examples/files`, the app the code of `docs/guide/files.md` is from
//! (`docs_check.zig` holds the two together), in a scaffolded project
//! under `dev`, used in a real browser (`packages/client/test/files_page.js`):
//! a page packs what a person chose, an action saves its name, a worker
//! unpacks it and packs another, and the page shows both, a public file by
//! its name and a private one by `page.pack`. `dev` keeps the files in a
//! folder beside its database, which `reset` deletes with it.
//!
//! A bucket is tried apart: `pack_start.zig`, and against a provider's
//! real one `zig build scripts -- pack-bucket`, and `files_page.js` with
//! `bucket` as its last word, on a site that was started with one.

const std = @import("std");
const builtin = @import("builtin");
const project_tests = @import("project_tests.zig");
const project_tests_check = @import("project_tests_check.zig");
const project_tests_types = @import("project_tests_types.zig");
const Shell = @import("shell.zig");

const example = "examples/files";
const files_folder = "site.db.packs";

test "scaffolded project: a file is packed by a page and a worker, and shown, in a browser" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();
    // The repository's compiler: one that is downloaded says so, and what
    // `check` says is compared whole.
    try shell.env.put("KISSLY_ZIG", project_tests.zig_exe);
    try shell.env.put("KISSLY_CACHE", try project_tests.toolchain_cache(shell));

    const project = try project_tests.project_new(shell);
    defer std.fs.cwd().deleteTree(project) catch {};

    var dir = try std.fs.openDirAbsolute(project, .{});
    defer dir.close();

    // The app's actions and tables in place of the scaffold's.
    try dir.deleteTree("src");
    try shell.exec("cp -R {example}/. {project}", .{ .example = example, .project = project });
    try dir.makeDir("chosen");
    {
        var dev = try project_tests.ProjectServer.start(shell, project);
        defer dev.stop();

        try shell.exec("node packages/client/test/files_page.js {base} {folder} folder", .{
            .base = try shell.fmt("http://localhost:{d}", .{dev.port}),
            .folder = try shell.fmt("{s}/chosen", .{project}),
        });
        try project_tests_types.check(shell, project);
    }
    // The photo, the worker's, the contract, and the one the action refused:
    // nobody saved it, and it ends in two hours.
    try std.testing.expectEqual(@as(u32, 4), try files_count(dir));

    // Its own tests, each file added by a `packs`, and requests of `check`'s,
    // which add theirs.
    try project_tests_check.check_expect(shell, project, 0, .{
        .stdout = "5 tests passed, 29 steps\n" ++
            "6400 random requests in 32 runs: nothing went wrong\n",
    });
    try audit_deletes(shell, dir);
    try deletes_wrong(shell, project, dir);

    // A real site keeps files in a bucket, and says so before it starts.
    const cli = project_tests.cli_exe;
    try shell.env.put("SECRET_KEY", "0123456789abcdef0123456789abcdef");
    try shell.pushd(project);
    defer shell.popd();

    try shell.exec("{cli} build", .{ .cli = cli });
    const start = "{cli} start --data=. --port=0 --address=127.0.0.1";
    const refused = try shell.exec_raw(start, .{ .cli = cli });
    errdefer std.debug.print("{s}\n{s}\n", .{ refused.stdout, refused.stderr });
    try std.testing.expect(refused.term.Exited != 0);
    const why = "error[pack_missing]: this application keeps files that people add, and no " ++
        "bucket is set";
    try std.testing.expect(std.mem.indexOf(u8, refused.stderr, why) != null);

    try shell.exec("{cli} reset", .{ .cli = cli });
    try std.testing.expectError(error.FileNotFound, dir.statFile(files_folder));
}

/// The list says which action deletes files, and what reached that.
fn audit_deletes(shell: *Shell, dir: std.fs.Dir) !void {
    const audit = try dir.readFileAlloc(shell.arena.allocator(), "audit.txt", 1 << 20);
    errdefer std.debug.print("{s}\n", .{audit});
    var lines = std.mem.splitScalar(u8, audit, '\n');
    while (lines.next()) |line| {
        if (std.mem.indexOf(u8, line, "remove_contract deletes a packed file") == null) continue;
        try std.testing.expect(std.mem.startsWith(u8, line, "rule "));
        try std.testing.expect(std.mem.indexOf(u8, line, "src/remove_contract.ts") != null);
        return std.testing.expect(
            std.mem.indexOf(u8, line, "reached by contract_is_removed.test") != null,
        );
    }
    return error.TestExpectedEqual;
}

const removed_test =
    \\test: a contract is removed
    \\
    \\ann packs $contract_file pdf 48213 private
    \\ann POST /contracts/$contract {"file": "$contract_file"}
    \\    -> add_contract ok
    \\ann DELETE /contracts/$contract
    \\    -> remove_contract ok
    \\
;

/// An action that deletes the file and leaves the row, and one that
/// deletes the row and leaves the file: `check` says each, of a written
/// test and of requests of its own.
fn deletes_wrong(shell: *Shell, project: []const u8, dir: std.fs.Dir) !void {
    const arena = shell.arena.allocator();
    const path = "src/remove_contract.ts";
    const source = try dir.readFileAlloc(arena, path, 1 << 20);
    const row_goes = "DELETE FROM contracts WHERE id = ?1";
    const row_stays = "UPDATE contracts SET visitor = visitor WHERE id = ?1";
    const file_goes = "  pack.delete(contract.file, {});\n";
    const written = "tests/removed.test";
    const tests = [_][]const u8{written};
    try dir.writeFile(.{ .sub_path = written, .data = removed_test });

    const named = try project_tests_check.replaced(arena, source, row_goes, row_stays);
    try dir.writeFile(.{ .sub_path = path, .data = named });
    try project_tests_check.check_tests_expect(shell, project, &tests, 1, .{
        .stdout = "failed: a contract is removed\n" ++
            " --> tests/removed.test:7:8\n" ++
            "  |\n" ++
            "6 | ann DELETE /contracts/$contract\n" ++
            "7 |     -> remove_contract ok\n" ++
            "  |        ^^^^^^^^^^^^^^^ `contracts.file` of `$contract` still names " ++
            "`$contract_file` at the end of the test, and `remove_contract` deleted it\n" ++
            "  |\n" ++
            "  = note: delete the row, or change its column, " ++
            "in the handle that deletes the file\n" ++
            "  = this step wrote:\n" ++
            "      UPDATE contracts SET visitor = visitor WHERE id = $contract\n" ++
            "\n" ++
            "1 of 1 test failed\n",
    });

    const unnamed = try project_tests_check.replaced(arena, source, file_goes, "");
    try dir.writeFile(.{ .sub_path = path, .data = unnamed });
    try project_tests_check.check_tests_expect(shell, project, &tests, 1, .{
        .stdout = "failed: a contract is removed\n" ++
            " --> tests/removed.test:5:8\n" ++
            "  |\n" ++
            "4 | ann POST /contracts/$contract {\"file\": \"$contract_file\"}\n" ++
            "5 |     -> add_contract ok\n" ++
            "  |        ^^^^^^^^^^^^ `add_contract` saved `$contract_file`, and no row names " ++
            "it at the end of the test: it is kept for good\n" ++
            "  |\n" ++
            "  = note:\n" ++
            "      name it in a row to keep it (a row of its own for an old photo), " ++
            "or delete it:\n" ++
            "      `pack.delete(name, {})`, in the handle that removes the row\n" ++
            "  = this step wrote:\n" ++
            "      INSERT INTO contracts (id, visitor, file) VALUES ($contract, " ++
            "'7eca04ebaf4a5eea02eebf8c3bbe5e1a', $contract_file)\n" ++
            "\n" ++
            "1 of 1 test failed\n",
    });

    // No written test removes a contract now: the random requests do.
    try dir.deleteFile(written);
    try dir.deleteFile("tests/contract_is_removed.test");
    try shell.pushd(project);
    defer shell.popd();

    const found = try shell.exec_raw("{cli} check", .{ .cli = project_tests.cli_exe });
    errdefer std.debug.print("{s}\n{s}\n", .{ found.stdout, found.stderr });
    try std.testing.expectEqual(std.process.Child.Term{ .Exited = 1 }, found.term);
    const said = "failed: add_contract: it saved a file that no row names any more\n";
    try std.testing.expect(std.mem.indexOf(u8, found.stdout, said) != null);
}

fn files_count(dir: std.fs.Dir) !u32 {
    var folder = try dir.openDir(files_folder, .{ .iterate = true });
    defer folder.close();

    var count: u32 = 0;
    var entries = folder.iterate();
    while (try entries.next()) |_| count += 1;
    return count;
}
