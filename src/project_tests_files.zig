//! Project tests: files too large for a request, end to end.
//!
//! `examples/files`, the app the code of `docs/guide/files.md` is from
//! (`docs_check.zig` holds the two together), in a scaffolded project
//! under `dev`, used in a real browser (`packages/client/test/files_page.js`):
//! a page packs what a person chose, an action saves its name, a worker
//! unpacks it and packs another, and the page shows both, a public file by
//! its name and a private one by `page.pack`. `dev` keeps the files in a
//! folder beside its database, which `schema reset` deletes with it.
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
const files_folder = "tiger_web.db.packs";

test "scaffolded project: a file is packed by a page and a worker, and shown, in a browser" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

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

    // Its own test, and requests of `check`'s.
    try project_tests_check.check_expect(shell, project, 0, .{
        .stdout = "1 test passed, 4 steps\n" ++
            "never sent     add_contract: a test that sends it says what its data is\n" ++
            "never reached  get_contract ok\n" ++
            "never reached  photo_failed ok\n" ++
            "6400 random requests in 32 runs: nothing went wrong\n",
    });

    // A real site keeps files in a bucket, and says so before it starts.
    const cli = project_tests.cli_exe;
    try shell.pushd(project);
    defer shell.popd();

    try shell.exec("{cli} build src/", .{ .cli = cli });
    const refused = try shell.exec_raw("{cli} start --data=. --port=0", .{ .cli = cli });
    errdefer std.debug.print("{s}\n{s}\n", .{ refused.stdout, refused.stderr });
    try std.testing.expect(refused.term.Exited != 0);
    const why = "error: this application keeps files that people add, and no bucket is set";
    try std.testing.expect(std.mem.indexOf(u8, refused.stderr, why) != null);

    try shell.exec("{cli} schema --data=. reset", .{ .cli = cli });
    try std.testing.expectError(error.FileNotFound, dir.statFile(files_folder));
}

fn files_count(dir: std.fs.Dir) !u32 {
    var folder = try dir.openDir(files_folder, .{ .iterate = true });
    defer folder.close();

    var count: u32 = 0;
    var entries = folder.iterate();
    while (try entries.next()) |_| count += 1;
    return count;
}
