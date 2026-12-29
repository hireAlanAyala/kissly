//! Project tests: a trial runs nothing, end to end, with the real sidecar.
//!
//! A site whose cron runs each second and asks for a worker is backed up
//! and put back with `restore --as=trial`. A start of that database runs
//! no cron and no worker, but the ones its `--run` names, for that start
//! only (`dte/runs.zig`): a worker an action asks for is not run, and its
//! failure action is told so. Then every refusal of `--run`, whole, and
//! the trial put back as the site, which runs everything again.
//!
//! What a worker did is read from outside the database: the fixture's
//! worker leaves a line in `worker-runs.log` each time it runs, as one that
//! sends a mail leaves the mail. The rows say the rest: `item_stamped`
//! writes `done:`, and the failure action writes what it was told.
//!
//! What the server decides, and when, is in `sim_sidecar_trial.zig`. Here
//! is what it cannot show: the processes, the words, and the flag's way
//! from the command line.
//!
//! Called by a test of `project_tests.zig` that has run `dev` on a project
//! with a cron: the server it built is the one started here, as a build of
//! its own would cost the gate a compile.

const std = @import("std");
const assert = std.debug.assert;
const paths = @import("dte/testing/paths.zig");
const project_tests = @import("project_tests.zig");
const ProjectServer = project_tests.ProjectServer;
const Shell = @import("shell.zig");

/// The server that `dev` built.
const program = "framework/dev/bin/server";

/// How long nothing is seen before "it did not run" is said. Nothing marks
/// the moment at which a cron does not run, so there is nothing to poll
/// for: three of its intervals, of which the first is due at the start.
const quiet_ms = 3_000;

const poll_interval_ms = 100;
/// Two minutes, as `project_tests.zig` waits for a thing that will come.
const poll_count_max = 1200;

/// More than one, so that it is no default, and few, as the gates share the
/// machine.
const workers = 2;

const trial_said = "this database is a trial (restore --as=trial)";
const none_run_said = "warning(main): " ++ trial_said ++ ": it runs no cron (1) and no " ++
    "worker (3), and an action that asks for a worker has its failure action told " ++
    "\"no_answer\" at once. To run one, name it at the start: --run=<names>";
const worker_run_said = "warning(main): " ++ trial_said ++ ". This start runs the worker " ++
    "stamp_item, with the keys in its environment: what a worker sends is real, a charge or " ++
    "a mail. Not run: crons tick_items; workers stamp_late, stamp_stuck";
const cron_run_said = "warning(main): " ++ trial_said ++ ". This start runs the cron " ++
    "tick_items. Not run: crons none; workers stamp_item, stamp_late, stamp_stuck";
const cron_now_said = "warning(main): this start runs the cron tick_items: now, and every 1 " ++
    "s. It reads rows as old as the backup: what was due then is due now, though the site " ++
    "may have done it since";

const names_all = "its crons: tick_items. Its workers: stamp_item, stamp_late, stamp_stuck\n";
const nothing_changed = "  = saved: nothing was changed, and nothing ran\n";

pub fn check(shell: *Shell, project: []const u8) !void {
    assert(std.fs.path.isAbsolute(project));
    try shell.env.put("SECRET_KEY", "0123456789abcdef0123456789abcdef");
    defer shell.env.remove("SECRET_KEY");

    const base = try shell.fmt("{s}-trial", .{project});
    try std.fs.cwd().makePath(base);
    defer std.fs.cwd().deleteTree(base) catch {};

    const data: Data = .{
        .shell = shell,
        .project = project,
        .site = try shell.fmt("{s}/site", .{base}),
        .trial = try shell.fmt("{s}/trial", .{base}),
        .backup = try shell.fmt("{s}/backup.db", .{base}),
        .development = try shell.fmt("{s}/development", .{base}),
    };

    try site_backed_up(&data);
    try trial_restored(&data);
    var rows = try data.rows_of_stopped(data.trial);
    rows = try none_run(&data, rows);
    rows = try worker_named(&data, rows);
    rows = try cron_named(&data, rows);
    try none_run_again(&data, rows);
    try trial_refuses(&data);
    try site_refuses(&data);
    try development_refuses(&data);
    try trial_made_the_site(&data);
}

const Data = struct {
    shell: *Shell,
    project: []const u8,
    site: []const u8,
    trial: []const u8,
    backup: []const u8,
    /// Which a start with `--development` makes.
    development: []const u8,

    /// The server's command of that name, from the project's folder: what
    /// it writes on standard output.
    fn command(data: *const Data, line: []const u8) ![]const u8 {
        try data.shell.pushd(data.project);
        defer data.shell.popd();

        const result = try data.shell.exec_raw("sh -c {line}", .{
            .line = try data.shell.fmt("exec {s} {s}", .{ program, line }),
        });
        errdefer std.debug.print("\n{s}: {s}{s}\n", .{ line, result.stdout, result.stderr });
        try std.testing.expectEqual(std.process.Child.Term{ .Exited = 0 }, result.term);
        return result.stdout;
    }

    /// The server on the data of `folder`, serving. Its log is the
    /// project's `dev.log`, which each start begins again.
    fn start(data: *const Data, folder: []const u8, run: []const u8) !ProjectServer {
        const shell = data.shell;
        const port_path = try shell.fmt("{s}/port.txt", .{data.project});
        std.fs.cwd().deleteFile(port_path) catch {};
        const line = try shell.fmt("exec {s} start --address=127.0.0.1 --port=0 " ++
            "--workers={d} --data={s} {s} >port.txt 2>dev.log", .{ program, workers, folder, run });
        var child = std.process.Child.init(&.{ "sh", "-c", line }, shell.arena.allocator());
        child.cwd = data.project;
        child.env_map = &shell.env;
        child.stdin_behavior = .Ignore;
        try child.spawn();

        var server: ProjectServer = .{
            .shell = shell,
            .project = data.project,
            .child = child,
            .port = 0,
        };
        errdefer stop(&server);
        errdefer log_print(&server);

        for (0..poll_count_max) |_| {
            const text = std.fs.cwd().readFileAlloc(shell.arena.allocator(), port_path, 64) catch
                "";
            if (std.mem.indexOfScalar(u8, text, '\n')) |end| {
                server.port = try std.fmt.parseInt(u16, text[0..end], 10);
                break;
            }
            std.time.sleep(poll_interval_ms * std.time.ns_per_ms);
        } else return error.ThePortWasNeverSaid;
        try server.wait_until_serving();
        return server;
    }

    /// How many times a worker of the fixture ran, on any database.
    fn worker_runs(data: *const Data) !usize {
        const path = try data.shell.fmt("{s}/worker-runs.log", .{data.project});
        const arena = data.shell.arena.allocator();
        const text = std.fs.cwd().readFileAlloc(arena, path, 1 << 20) catch |err| switch (err) {
            error.FileNotFound => return 0,
            else => return err,
        };
        return std.mem.count(u8, text, "\n");
    }

    /// How many items the database of `folder` has, which no server runs
    /// on: what a start has before a cron of it could have run.
    fn rows_of_stopped(data: *const Data, folder: []const u8) !u32 {
        const answer = try data.shell.exec_stdout("node -e {script} {database}", .{
            .script = "const { DatabaseSync } = require('node:sqlite');" ++
                "const database = new DatabaseSync(process.argv[1], { readOnly: true });" ++
                "console.log(database.prepare('SELECT COUNT(*) AS n FROM items').get().n);",
            .database = try data.shell.fmt("{s}/site.db", .{folder}),
        });
        return std.fmt.parseInt(u32, std.mem.trim(u8, answer, "\n"), 10);
    }
};

fn stop(server: *ProjectServer) void {
    // One that never said its port has no shared memory of its own yet. It is
    // told to stop, and stops what it started itself.
    if (server.port == 0) {
        _ = server.child.?.kill() catch {};
        server.child = null;
        return;
    }
    server.stop();
    paths.shared_memory_remove(server.port);
}

fn log_print(server: *const ProjectServer) void {
    std.debug.print("\n--- log ---\n{s}\n", .{server.log_read() catch ""});
}

/// How many items have `part` in their name.
fn items_count(server: *const ProjectServer, part: []const u8) !u32 {
    const path = try server.shell.fmt("/count/named?by={s}", .{part});
    const page = try server.request(.GET, path, null);
    try page.expect_ok();
    const label = " n=";
    const at = (std.mem.lastIndexOf(u8, page.body, label) orelse return error.NoCount) + label.len;
    const end = std.mem.indexOfScalarPos(u8, page.body, at, '<') orelse return error.NoCount;
    return std.fmt.parseInt(u32, page.body[at..end], 10);
}

/// How many items there are: `%`, which every name matches.
fn rows_count(server: *const ProjectServer) !u32 {
    return items_count(server, "%25");
}

fn items_wait(server: *const ProjectServer, part: []const u8, count: u32) !void {
    for (0..poll_count_max) |_| {
        if (try items_count(server, part) >= count) return;
        std.time.sleep(poll_interval_ms * std.time.ns_per_ms);
    }
    std.debug.print("\nthere were never {d} items with \"{s}\"\n", .{ count, part });
    return error.TheItemsNeverCame;
}

/// For three of the cron's intervals no row comes, and none came since the
/// database had `rows`.
fn cron_quiet(server: *const ProjectServer, rows: u32) !void {
    std.time.sleep(quiet_ms * std.time.ns_per_ms);
    try std.testing.expectEqual(rows, try rows_count(server));
}

/// A new item, and the action that asks for the worker for it. Both are
/// answered as on a site: the request saved.
fn stamp_ask(
    server: *const ProjectServer,
    id: []const u8,
    name: []const u8,
    mode: []const u8,
) !void {
    const shell = server.shell;
    const item = try shell.fmt("{{\"id\":\"{s}\",\"name\":\"{s}\"}}", .{ id, name });
    const created = try server.request(.POST, "/", item);
    try created.expect_ok();
    const wanted = try shell.fmt("{{\"id\":\"{s}\",\"mode\":\"{s}\"}}", .{ id, mode });
    const asked = try server.request(.POST, "/stamp", wanted);
    try asked.expect_ok();
    try std.testing.expect(std.mem.indexOf(u8, asked.body, "<p>Requested.</p>") != null);
}

/// The lines of the log that say of the database that it is a trial, and
/// of a cron that it runs, are these and no other.
fn said_expect(server: *const ProjectServer, expected: []const []const u8) !void {
    var lines = std.mem.splitScalar(u8, try server.log_read(), '\n');
    var count: usize = 0;
    while (lines.next()) |line| {
        const said = std.mem.indexOf(u8, line, trial_said) != null or
            std.mem.indexOf(u8, line, "this start runs") != null;
        if (!said) continue;
        try std.testing.expect(count < expected.len);
        try std.testing.expectEqualStrings(expected[count], line);
        count += 1;
    }
    try std.testing.expectEqual(expected.len, count);
}

/// How many times the log says that the worker, asked for by `action`, was
/// not run: the whole line, but for the reference it begins with.
fn not_run_said(server: *const ProjectServer, action: []const u8) !u32 {
    const head = "warning(server): ref=";
    const reference_len = 32;
    const rest = try server.shell.fmt(": worker .stamp_item (asked for by .{s}): not run, this " ++
        "database is a trial. Its failure action .stamp_failed is told \"no_answer\"", .{action});
    var lines = std.mem.splitScalar(u8, try server.log_read(), '\n');
    var count: u32 = 0;
    while (lines.next()) |line| {
        if (!std.mem.startsWith(u8, line, head)) continue;
        if (line.len < head.len + reference_len) continue;
        if (std.mem.eql(u8, line[head.len + reference_len ..], rest)) count += 1;
    }
    return count;
}

/// The server has one process that answers requests, and `count` that run
/// workers. Some are waited for, as each starts when it does; none is asked
/// once the server has done all it was asked.
fn processes_expect(server: *const ProjectServer, count: usize) !void {
    try std.testing.expectEqual(1, (try server.children_of_role("requests")).len);
    var found: usize = 0;
    for (0..poll_count_max) |_| {
        found = (try server.children_of_role("worker")).len;
        if (found == count or count == 0) break;
        std.time.sleep(poll_interval_ms * std.time.ns_per_ms);
    }
    try std.testing.expectEqual(count, found);
}

fn site_backed_up(data: *const Data) !void {
    _ = try data.command(try data.shell.fmt("create --data={s}", .{data.site}));
    {
        var server = try data.start(data.site, "");
        defer stop(&server);
        errdefer log_print(&server);

        // The cron ran, and the worker it asked for.
        try items_wait(&server, "-cron", 1);
        try processes_expect(&server, workers);
        try said_expect(&server, &.{});
    }
    _ = try data.command(try data.shell.fmt("backup --data={s} {s}", .{ data.site, data.backup }));
}

fn trial_restored(data: *const Data) !void {
    const said = try data.command(try data.shell.fmt("restore --as=trial --data={s} {s}", .{
        data.trial, data.backup,
    }));
    errdefer std.debug.print("\n`restore` said: {s}\n", .{said});
    const start = std.mem.indexOf(u8, said, "This database is a trial") orelse
        return error.NotSaid;
    const end = std.mem.indexOf(u8, said, "To look at the trial") orelse return error.NotSaid;
    try std.testing.expectEqualStrings("This database is a trial (--as=trial): a copy to look " ++
        "at.\n" ++
        "It runs no cron and no worker, so nothing it does reaches your payment or mail " ++
        "service:\n" ++
        "  crons (1): tick_items\n" ++
        "  workers (3): stamp_item, stamp_late, stamp_stuck\n" ++
        "An action that asks for a worker is saved. The worker is not run, and its failure " ++
        "action is told so at once (\"no_answer\").\n" ++
        "To run one, name it at the start, for that start only: --run=stamp_item. A worker " ++
        "that is named runs with the keys the start is given: name none that has your " ++
        "payment or mail service's real key.\n", said[start..end]);
}

/// A trial whose start names nothing. As the next ones, it is given how
/// many rows the database has, and returns how many it has at the end.
fn none_run(data: *const Data, rows: u32) !u32 {
    const runs = try data.worker_runs();
    var server = try data.start(data.trial, "");
    defer stop(&server);
    errdefer log_print(&server);

    try said_expect(&server, &.{none_run_said});
    try cron_quiet(&server, rows);

    // Two requests that ask for the worker. One failure action writes how
    // the worker ended, the other the reason it was given.
    try stamp_ask(&server, "f" ** 31 ++ "1", "first", "plain");
    try stamp_ask(&server, "f" ** 31 ++ "2", "second", "query");
    try items_wait(&server, "failed:no_answer:plain", 1);
    try items_wait(&server, "reason:not%20run:%20this%20database%20is%20a%20trial,%20and%20" ++
        "its%20start%20did%20not%20name%20this%20worker", 1);
    try std.testing.expectEqual(2, try not_run_said(&server, "request_stamp"));

    try cron_quiet(&server, rows + 2);
    try std.testing.expectEqual(0, try items_count(&server, "-stamped"));
    try std.testing.expectEqual(runs, try data.worker_runs());
    try processes_expect(&server, 0);
    return rows + 2;
}

/// The worker is named: it runs for what is asked now, and for nothing that
/// was asked before.
fn worker_named(data: *const Data, rows: u32) !u32 {
    const runs = try data.worker_runs();
    var server = try data.start(data.trial, "--run=stamp_item");
    defer stop(&server);
    errdefer log_print(&server);

    try said_expect(&server, &.{worker_run_said});
    try stamp_ask(&server, "f" ** 31 ++ "3", "third", "named");
    try items_wait(&server, "third-stamped", 1);
    try processes_expect(&server, workers);

    try cron_quiet(&server, rows + 1);
    try std.testing.expectEqual(1, try items_count(&server, "-stamped"));
    try std.testing.expectEqual(1, try items_count(&server, "failed:no_answer:plain"));
    try std.testing.expectEqual(runs + 1, try data.worker_runs());
    try std.testing.expectEqual(0, try not_run_said(&server, "request_stamp"));
    return rows + 1;
}

/// The cron is named, and the worker that it asks for is not.
fn cron_named(data: *const Data, rows: u32) !u32 {
    const runs = try data.worker_runs();
    {
        var server = try data.start(data.trial, "--run=tick_items");
        defer stop(&server);
        errdefer log_print(&server);

        try said_expect(&server, &.{ cron_run_said, cron_now_said });
        // Of a run the site had not finished there may be one such item.
        const failed = "failed:no_answer:stamp";
        try items_wait(&server, failed, 3);
        try std.testing.expect(try rows_count(&server) >= rows + 2);
        try std.testing.expect(try not_run_said(&server, "tick_items") >= 2);
        try std.testing.expectEqual(runs, try data.worker_runs());
        try processes_expect(&server, 0);
    }
    return data.rows_of_stopped(data.trial);
}

/// What a start named is not kept for the next one.
fn none_run_again(data: *const Data, rows: u32) !void {
    const runs = try data.worker_runs();
    var server = try data.start(data.trial, "");
    defer stop(&server);
    errdefer log_print(&server);

    try said_expect(&server, &.{none_run_said});
    try cron_quiet(&server, rows);
    try std.testing.expectEqual(runs, try data.worker_runs());
    try processes_expect(&server, 0);
}

fn trial_refuses(data: *const Data) !void {
    const start = "start --address=127.0.0.1 --port=0";
    const cases = [_][2][]const u8{
        .{ "nope", "error[run_unknown]: --run names `nope`, which is no cron and no worker of " ++
            "this project\n" ++ nothing_changed ++ "  = help: " ++ names_all },
        .{ "all", "error[run_unknown]: --run names `all`, which is no cron and no worker of " ++
            "this project\n" ++ nothing_changed ++ "  = help: there is no word for all of " ++
            "them: name each one that you have given a test key. Of this project, " ++ names_all },
        .{ "stamp_item,stamp_item", "error[run_twice]: --run names `stamp_item` twice\n" ++
            nothing_changed ++ "  = help: name each cron and worker once, with one comma " ++
            "between two\n" },
        .{ "stamp_item,", "error[run_empty]: --run has a comma with no name before or after " ++
            "it\n" ++ nothing_changed ++ "  = help: write the names with one comma between " ++
            "two, and nothing else: --run=stamp_item. Of this project, " ++ names_all },
        .{ "", "error[argument_empty]: `--run=` has no value\n" ++
            "  = help: write `--run=<names>`; a variable that is not set gives nothing\n" },
    };
    for (cases) |case| {
        const line = try data.shell.fmt("{s} --data={s} --run={s}", .{
            start, data.trial, case[0],
        });
        try refused(data, data.trial, line, case[1]);
    }
}

/// `--run` on a database that is not a trial, which has the command that
/// would make it one.
fn run_on_site_expect(data: *const Data, folder: []const u8) !void {
    const line = try data.shell.fmt("start --address=127.0.0.1 --port=0 --data={s} " ++
        "--run=stamp_item", .{folder});
    try refused(data, folder, line, try data.shell.fmt("error[run_on_site]: --run was given, " ++
        "and this database is not a trial: it runs every cron and worker\n" ++
        "  --> {s}\n" ++ nothing_changed ++
        "  = help: take --run away. If this is a copy to look at, say so: `kissly restore " ++
        "--as=trial --data={s} {s}/site.db`\n", .{ folder, folder, folder }));
}

fn site_refuses(data: *const Data) !void {
    try run_on_site_expect(data, data.site);
}

fn development_words(shell: *Shell, folder: []const u8) ![]const u8 {
    return shell.fmt("error[run_on_site]: --run was given, and this database is not a trial: " ++
        "it runs every cron and worker\n" ++
        "  --> {s}\n" ++ nothing_changed ++
        "  = help: take --run away. Development data runs every cron and worker; only a " ++
        "database that `kissly restore --as=trial` put back runs none but the ones --run " ++
        "names\n", .{folder});
}

fn development_refuses(data: *const Data) !void {
    const shell = data.shell;
    // Before there is any: refused, and no database is made to say so.
    for ([_][2][]const u8{
        .{ "stamp_item", try development_words(shell, data.development) },
        .{ "nope", "error[run_unknown]: --run names `nope`, which is no cron and no worker " ++
            "of this project\n" ++ nothing_changed ++ "  = help: " ++ names_all },
    }) |case| {
        try shell.pushd(data.project);
        defer shell.popd();

        const result = try shell.exec_raw("timeout --signal=KILL 30 sh -c {line}", .{
            .line = try shell.fmt("exec {s} start --development --port=0 --data={s} " ++
                "--run={s}", .{ program, data.development, case[0] }),
        });
        errdefer std.debug.print("\n{s}{s}\n", .{ result.stdout, result.stderr });
        try std.testing.expectEqual(std.process.Child.Term{ .Exited = 1 }, result.term);
        try std.testing.expectEqualStrings(case[1], result.stderr);
        try std.testing.expectEqualStrings("", result.stdout);
        try std.testing.expectError(error.FileNotFound, std.fs.cwd().access(
            data.development,
            .{},
        ));
    }
    // Its database made, by a start that names nothing.
    {
        var server = try data.start(data.development, "--development");
        defer stop(&server);
        errdefer log_print(&server);

        try items_wait(&server, "-cron", 1);
        try said_expect(&server, &.{});
    }
    const line = try shell.fmt("start --development --port=0 --data={s} --run=stamp_item", .{
        data.development,
    });
    try refused(data, data.development, line, try development_words(shell, data.development));

    // And by `dev`, which gives the names on to the server it starts. It
    // does not end when that server is refused: it waits for a file to be
    // saved, so it is stopped here once the refusal is said.
    const log_path = try shell.fmt("{s}/dev.log", .{data.project});
    std.fs.cwd().deleteFile(log_path) catch {};
    var child = std.process.Child.init(&.{
        "sh",
        "-c",
        "exec \"$0\" dev --port=0 --run=stamp_item >port.txt 2>dev.log",
        project_tests.cli_exe,
    }, shell.arena.allocator());
    child.cwd = data.project;
    child.env_map = &shell.env;
    child.stdin_behavior = .Ignore;
    try child.spawn();
    var dev: ProjectServer = .{
        .shell = shell,
        .project = data.project,
        .child = child,
        .port = 0,
    };
    defer stop(&dev);
    errdefer log_print(&dev);

    const words = try development_words(shell, ".");
    for (0..poll_count_max) |_| {
        const log = dev.log_read() catch "";
        if (std.mem.indexOf(u8, log, words) != null) break;
        std.time.sleep(poll_interval_ms * std.time.ns_per_ms);
    } else return error.DevNeverSaidTheRefusal;
}

/// The trial's own database, put back into its own folder as the site.
fn trial_made_the_site(data: *const Data) !void {
    _ = try data.command(try data.shell.fmt("restore --as=site --data={s} {s}/site.db", .{
        data.trial, data.trial,
    }));
    const rows = try data.rows_of_stopped(data.trial);
    {
        const runs = try data.worker_runs();
        var server = try data.start(data.trial, "");
        defer stop(&server);
        errdefer log_print(&server);

        const cron_ran = try items_count(&server, "-cron");
        try items_wait(&server, "-cron", cron_ran + 1);
        try std.testing.expect(try rows_count(&server) > rows);
        try std.testing.expect(try data.worker_runs() > runs);
        try processes_expect(&server, workers);
        try said_expect(&server, &.{});
    }
    try run_on_site_expect(data, data.trial);
}

/// The server's command ends with 1, says `words` and nothing else, and
/// leaves each file of `folder` as it was.
fn refused(data: *const Data, folder: []const u8, line: []const u8, words: []const u8) !void {
    const shell = data.shell;
    const before = try files_read(shell, folder);
    try shell.pushd(data.project);
    defer shell.popd();

    const result = try shell.exec_raw("timeout --signal=KILL 30 sh -c {line}", .{
        .line = try shell.fmt("exec {s} {s}", .{ program, line }),
    });
    errdefer std.debug.print("\n{s}\n{s}{s}\n", .{ line, result.stdout, result.stderr });
    try std.testing.expectEqual(std.process.Child.Term{ .Exited = 1 }, result.term);
    try std.testing.expectEqualStrings(words, result.stderr);
    try std.testing.expectEqualStrings("", result.stdout);
    try std.testing.expectEqualStrings(before, try files_read(shell, folder));
}

/// Each file of the folder, a line each, in the order of their names: its
/// inode, its size and when it was last written, which a write changes
/// whatever it writes. Not its bytes: the failure record alone has 130 MB.
///
/// But for `site.db-shm`: SQLite's index of the log beside it, which holds
/// no data. It is made again whenever a database is opened that a killed
/// server left.
fn files_read(shell: *Shell, folder: []const u8) ![]const u8 {
    const arena = shell.arena.allocator();
    var dir = try std.fs.openDirAbsolute(folder, .{ .iterate = true });
    defer dir.close();

    var lines = std.ArrayList([]const u8).init(arena);
    var entries = dir.iterate();
    while (try entries.next()) |entry| {
        if (std.mem.eql(u8, entry.name, "site.db-shm")) continue;
        const stat = try dir.statFile(entry.name);
        try lines.append(try shell.fmt("{s} {d} {d} {d}", .{
            entry.name, stat.inode, stat.size, stat.mtime,
        }));
    }
    assert(lines.items.len > 0);
    std.mem.sort([]const u8, lines.items, {}, struct {
        fn less(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.lessThan(u8, a, b);
        }
    }.less);
    return std.mem.join(arena, "\n", lines.items);
}
