//! A project whose actions are Rust, as a person meets it: `new --rust`
//! makes it, the files of `src/testdata/rust_workers` are added (a request
//! that asks a worker for a price, the worker, the action it names, the
//! one of a run that failed, and a cron), and it is run under `dev`, its
//! recorded calls are run again, and `check` plays its test.
//!
//! A second project (`src/testdata/rust_forms`) is Rust written in the
//! forms its compiler takes and a build that reads by tokens could miss: it
//! holds what the build reads of a file to what the SDK finds when it runs.
//!
//! It needs `cargo` on the machine (CI: `src/scripts/rust_toolchain.sh`).

const std = @import("std");
const builtin = @import("builtin");
const project_tests = @import("project_tests.zig");
const project_tests_first_app = @import("project_tests_first_app.zig");
const Shell = @import("shell.zig");

const ProjectServer = project_tests.ProjectServer;
const exited = std.process.Child.Term{ .Exited = 0 };

fn run(shell: *Shell, folder: []const u8, argv: []const []const u8) !std.process.Child.RunResult {
    const arena = shell.arena.allocator();
    return std.process.Child.run(.{
        .allocator = arena,
        .argv = try std.mem.concat(arena, []const u8, &.{ &.{project_tests.cli_exe}, argv }),
        .cwd = folder,
        .env_map = &shell.env,
        .max_output_bytes = 4 * 1024 * 1024,
    });
}

/// A `#[test]` beside the function it is of, run by the line that `new`
/// wrote of it in `.framework`, as a person sets it: without its `#`.
fn unit_test_write(shell: *Shell, project: []const u8) !void {
    const arena = shell.arena.allocator();
    const settings_path = try shell.fmt("{s}/.framework", .{project});
    const settings = try std.fs.cwd().readFileAlloc(arena, settings_path, 1 << 16);
    try std.testing.expectEqual(1, std.mem.count(u8, settings, "\n# unit_tests = "));
    try std.fs.cwd().writeFile(.{
        .sub_path = settings_path,
        .data = try std.mem.replaceOwned(
            u8,
            arena,
            settings,
            "\n# unit_tests = ",
            "\nunit_tests = ",
        ),
    });
    const source_path = try shell.fmt("{s}/src/list_items.rs", .{project});
    const source = try std.fs.cwd().readFileAlloc(arena, source_path, 1 << 20);
    try std.fs.cwd().writeFile(.{ .sub_path = source_path, .data = try std.mem.concat(
        arena,
        u8,
        &.{
            source,
            \\
            \\#[cfg(test)]
            \\mod tests {
            \\    use super::*;
            \\
            \\    #[test]
            \\    fn a_list_without_an_item_says_so() {
            \\        assert!(format!("{:?}", item_list(&[])).contains("No items yet."));
            \\    }
            \\}
            \\
        },
    ) });
}

/// What a mistake in a file is answered with: the build's own words, then
/// the Rust compiler's, each at the file's own line, and nothing of what was
/// compiled in its place.
fn mistakes_expect(shell: *Shell, project: []const u8) !void {
    const arena = shell.arena.allocator();
    const one_error = "error: the build stopped: 1 error, in the words of Rust's compiler\n";
    for ([_]struct {
        file: []const u8 = "priced.rs",
        from: []const u8,
        to: []const u8,
        place: []const u8,
        says: []const u8,
    }{
        .{
            .from = "ctx: &HandleCtx<Priced, Prefetched>",
            .to = "ctx: &HandleCtx<Priced, ExistingRow>",
            .place = "HandleCtx<Priced, ExistingRow>",
            .says = "error[rust_prefetched_other]: ",
        },
        .{
            .from = "if ctx.data.name.is_empty()",
            .to = "if ctx.data.nme.is_empty()",
            .place = "ctx.data.nme",
            .says = one_error,
        },
        // Refused in the glue, which reads the column into the field.
        .{
            .from = "struct ExistingRow {\n    cents: i64,",
            .to = "struct ExistingRow {\n    #[allow(dead_code)]\n    cents_all: char,\n" ++
                "    cents: i64,",
            .place = "cents_all: char",
            .says = one_error,
        },
        // The same of a row that `create_item.rs` reads too: said once, in
        // the file that declares it.
        .{
            .file = "list_items.rs",
            .from = "pub struct ItemRow {\n",
            .to = "pub struct ItemRow {\n    pub more: char,\n",
            .place = "more: char",
            .says = one_error,
        },
        // And what the build says of the `use` that brings one in.
        .{
            .file = "price_failed.rs",
            .from = "use crate::priced::Priced;",
            .to = "use crate::priced::Prices as Priced;",
            .place = "crate::priced::Prices as Priced",
            .says = "error[rust_struct_use_form]: ",
        },
    }) |mistake| {
        const path = try shell.fmt("{s}/src/{s}", .{ project, mistake.file });
        const source = try std.fs.cwd().readFileAlloc(arena, path, 1 << 20);
        const at = std.mem.indexOf(u8, source, mistake.from).?;
        const wrong = try std.mem.concat(arena, u8, &.{
            source[0..at], mistake.to, source[at + mistake.from.len ..],
        });
        try std.fs.cwd().writeFile(.{ .sub_path = path, .data = wrong });
        const built = try run(shell, project, &.{"build"});
        errdefer std.debug.print("{s}\n{s}\n", .{ built.stdout, built.stderr });
        try std.testing.expectEqual(std.process.Child.Term{ .Exited = 1 }, built.term);
        const before = wrong[0..std.mem.indexOf(u8, wrong, mistake.place).?];
        const place = try shell.fmt("--> src/{s}:{d}", .{
            mistake.file, std.mem.count(u8, before, "\n") + 1,
        });
        for ([_][]const u8{ mistake.says, place }) |said| {
            try std.testing.expect(std.mem.indexOf(u8, built.stderr, said) != null);
        }
        for ([_][]const u8{ ".glue.rs", "__sdk", "cargo", "framework/rust", "sh -c" }) |ours| {
            try std.testing.expect(std.mem.indexOf(u8, built.stderr, ours) == null);
        }
        try std.fs.cwd().writeFile(.{ .sub_path = path, .data = source });
    }
}

/// A save of the page's own code alone, which is in the program of the
/// actions and in the engine's file, and not in the server: the same server
/// takes the new program, and the page runs the new code. Then a save that
/// Rust's compiler refuses: the program before it is served, also by
/// processes that start after it.
fn page_code_save(shell: *Shell, dev: *const ProjectServer) !void {
    const arena = shell.arena.allocator();
    const path = try shell.fmt("{s}/src/list_items.rs", .{dev.project});
    const source = try std.fs.cwd().readFileAlloc(arena, path, 1 << 20);
    const server = (try dev.dev_server_pid()).?;

    const typed = "oninput=\"name = this.value\"";
    const upper = "oninput=\"name = this.value.toUpperCase()\"";
    const saved = try std.mem.replaceOwned(u8, arena, source, typed, upper);
    try std.testing.expect(!std.mem.eql(u8, source, saved));
    try std.testing.expect(!try engine_holds(dev, "toUpperCase"));
    try std.fs.cwd().writeFile(.{ .sub_path = path, .data = saved });
    try dev.wait_until_log_count("rebuilt\n", 1);
    try dev.wait_until_serving();
    try std.testing.expect(try engine_holds(dev, "toUpperCase"));
    try std.testing.expectEqual(server, (try dev.dev_server_pid()).?);

    const wrong = try std.mem.concat(arena, u8, &.{
        try std.mem.replaceOwned(u8, arena, saved, "toUpperCase", "toLocaleUpperCase"),
        "const WRONG: i64 = \"\";\n",
    });
    try std.fs.cwd().writeFile(.{ .sub_path = path, .data = wrong });
    try dev.wait_until_log_count("build failed — still running the previous build", 1);
    try shell.exec("pkill -KILL -P {server} -f dev/bin/actions", .{ .server = server });
    try dev.wait_until_serving();
    try std.testing.expect(!try engine_holds(dev, "toLocaleUpperCase"));

    try std.fs.cwd().writeFile(.{ .sub_path = path, .data = source });
    try dev.wait_until_log_count("rebuilt\n", 2);
    try dev.wait_until_serving();
    try std.testing.expect(!try engine_holds(dev, "toUpperCase"));
    try std.testing.expectEqual(server, (try dev.dev_server_pid()).?);
}

/// Whether the engine's file, as the page names it now, has `code`.
fn engine_holds(dev: *const ProjectServer, code: []const u8) !bool {
    const page = try dev.request(.GET, "/", null);
    try page.expect_ok();
    const before = "<script src=";
    const at = std.mem.indexOf(u8, page.body, before ++ "/engine-") orelse
        return error.EngineNotNamed;
    const address = std.mem.sliceTo(page.body[at + before.len ..], '>');
    const file = try dev.request(.GET, address, null);
    try std.testing.expectEqual(.ok, file.status);
    try std.testing.expect(std.mem.indexOf(u8, file.body, "\"use strict\"") != null);
    return std.mem.indexOf(u8, file.body, code) != null;
}

test "rust project: new, dev with a page, a worker, a failed run and a cron, replay, check" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const arena = shell.arena.allocator();
    const folder = try tmp.dir.realpathAlloc(arena, ".");
    try shell.env.put("KISSLY_ZIG", project_tests.zig_exe);
    try shell.env.put("KISSLY_CACHE", try project_tests.toolchain_cache(shell));

    const made = try run(shell, folder, &.{ "new", "--rust", "app" });
    try project_tests.replay_expect(made, 0, &.{"  Created app/\n"}, &.{});
    const project = try shell.fmt("{s}/app", .{folder});
    try shell.exec("cp -r src/testdata/rust_workers/. {project}", .{ .project = project });
    {
        var dev = try ProjectServer.start(shell, project);
        defer dev.stop();

        // What `new` wrote, in a browser: the page's own script is compiled.
        try project_tests_first_app.browse(shell, dev.port, "starter");

        // The worker reads the item and names the action that keeps its price.
        const priced = "/prices/000000000000000000000000000000a1";
        const asked = try dev.request(.POST, priced, "{\"name\":\"Lamp\"}");
        try asked.expect_ok();
        const said = "<p id=\"price\">asked</p>";
        try std.testing.expect(std.mem.indexOf(u8, asked.body, said) != null);
        try dev.wait_until_body(.GET, priced, "<p id=\"price\">cents=12 ");
        // The cron's next run, within a second or two.
        const swept = "<p id=\"price\">cents=12 swept=yes words=Lamp</p>";
        try dev.wait_until_body(.GET, priced, swept);

        // The worker panics: its run failed, and the failed action is given why.
        const broken = "/prices/000000000000000000000000000000a2";
        try (try dev.request(.POST, broken, "{\"name\":\"broken\"}")).expect_ok();
        try dev.wait_until_body(.GET, broken, "<p id=\"price\">cents=0 swept=yes words=threw: ");
        const failed = try dev.request(.GET, broken, null);
        const why = "no price for broken (at src/price_item.rs:";
        try std.testing.expect(std.mem.indexOf(u8, failed.body, why) != null);

        // The process of workers went on: the next run has one.
        const next = "/prices/000000000000000000000000000000a3";
        try (try dev.request(.POST, next, "{\"name\":\"Desk\"}")).expect_ok();
        try dev.wait_until_body(.GET, next, "<p id=\"price\">cents=12 ");
    }
    // Every recorded CALL, given to the program again, is answered the same.
    const again = try run(shell, project, &.{ "replay", "--all" });
    try project_tests.replay_expect(again, 0, &.{" 0 different; skipped "}, &.{});

    // After it: a page drawn now names another engine's file than one recorded.
    {
        var dev = try ProjectServer.start(shell, project);
        defer dev.stop();

        try dev.wait_until_serving();
        try page_code_save(shell, &dev);
    }

    try mistakes_expect(shell, project);

    try unit_test_write(shell, project);
    const checked = try run(shell, project, &.{"check"});
    errdefer std.debug.print("{s}\n{s}\n", .{ checked.stdout, checked.stderr });
    try std.testing.expectEqual(exited, checked.term);
    try std.testing.expect(std.mem.indexOf(u8, checked.stdout, "1 test passed") != null);
    try std.testing.expect(std.mem.endsWith(u8, checked.stdout, "\n1 unit test passed\n"));
    // A machine that lets no program make a network of its own runs no
    // worker's own code, and says so. CI's lets one (`ci.yml`, `sysctl`).
    const refused = "note: no worker's own code was run, and workers.txt is as it was: ";
    if (std.mem.indexOf(u8, checked.stderr, refused) != null) {
        return if (shell.ci) error.WorkersNotRunInCi else error.SkipZigTest;
    }
    const list = try tmp.dir.readFileAlloc(arena, "app/workers.txt", 1 << 20);
    errdefer std.debug.print("{s}\n", .{list});
    for ([_][]const u8{
        "\nprice_item  ran  as tests/price.test gave it  {\"per_letter\": 3, \"length\": 4}\n",
        "\nprice_item  read  SELECT name FROM items WHERE id = ?1\n",
        "-> priced {\"cents\": 12, \"name\": \"Lamp\"}\n",
    }) |line| try std.testing.expect(std.mem.indexOf(u8, list, line) != null);
}

test "rust project: the forms Rust may be written in are read as they run" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const arena = shell.arena.allocator();
    const project = try tmp.dir.realpathAlloc(arena, ".");
    try shell.env.put("KISSLY_ZIG", project_tests.zig_exe);
    try shell.env.put("KISSLY_CACHE", try project_tests.toolchain_cache(shell));
    try shell.exec("cp -r src/testdata/rust_forms/. {project}", .{ .project = project });
    try tmp.dir.writeFile(.{ .sub_path = ".framework", .data = "version = 0.1.0\n" });
    // As an editor on Windows keeps it: each line ends with `\r\n`.
    const list = try tmp.dir.readFileAlloc(arena, "src/list_items.rs", 1 << 20);
    try tmp.dir.writeFile(.{
        .sub_path = "src/list_items.rs",
        .data = try std.mem.replaceOwned(u8, arena, list, "\n", "\r\n"),
    });
    {
        var dev = try ProjectServer.start(shell, project);
        defer dev.stop();

        const lamp = "/items/000000000000000000000000000000a1";
        const desk = "/items/000000000000000000000000000000a2";
        const lamp_body = "{\"type\":\"lamp\",\"cents\":50}";
        const desk_body = "{\"type\":\"desk\",\"cents\":900}";
        for ([_]struct { path: []const u8, body: ?[]const u8 = null, said: []const u8 }{
            .{ .path = lamp, .said = "<p id=\"item\">none</p>" },
            .{ .path = lamp, .body = lamp_body, .said = ">added alike=0<" },
            .{ .path = desk, .body = desk_body, .said = ">added alike=0<" },
            .{ .path = desk, .body = desk_body, .said = ">taken alike=1<" },
            .{ .path = lamp, .said = "<p id=\"item\">lamp dear: desk</p>" },
            .{ .path = lamp ++ "/status", .said = "<p id=\"status\">found</p>" },
            .{ .path = "/items", .said = "<p id=\"items\">50 900 total=950</p>" },
        }) |asked| {
            const method: std.http.Method = if (asked.body == null) .GET else .POST;
            const answer = try dev.request(method, asked.path, asked.body);
            errdefer std.debug.print("{s}\n", .{answer.body});
            try std.testing.expect(std.mem.indexOf(u8, answer.body, asked.said) != null);
        }
    }
    const again = try run(shell, project, &.{ "replay", "--all" });
    try project_tests.replay_expect(again, 0, &.{" 0 different; skipped "}, &.{});
}
