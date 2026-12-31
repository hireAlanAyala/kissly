//! The coverage report: the unit tests and every fuzzer under kcov, one
//! HTML report of all of them in ./coverage (CI's `coverage` job).
//!
//! `--kcov=none`: the same fuzzers, with the same events and the same
//! seed, and nothing measured (a gate: src/scripts/gates.sh). The seed is
//! fixed, so what fails here fails in CI's job, and a fuzzer whose model
//! went wrong for it is found before a push: `packs` was not on
//! 2026-12-28 (PR #179). The unit tests are left out then: they are a
//! gate of their own.
//!
//! `--kcov=tests`: those fuzzers, and the unit tests under kcov, no
//! report made (CI's `dry-run`, before a change is on main). A test that
//! starts programs can pass alone and fail under kcov, whose library is
//! put into them: one failed main's job for a day (2026-12-31).
//!
//! **Port source:** `devhub_coverage` in TigerBeetle's
//! `src/scripts/devhub.zig` (lines 58-95): the kcov command, the seed 92,
//! the probe of kcov's version and the removal of its symlinks are
//! theirs. Ours, each for a difference between the repositories:
//!
//!   - The commands run side by side, each with a report of its own, and
//!     `kcov --merge` makes the one report of them. One after another
//!     they were most of a job of 18 to 31 minutes. (Not one report for
//!     all while they run: kcov reads and writes the whole directory at
//!     the end of each, and two at once lose each other's lines.)
//!   - A job of its own, not the end of the benchmarks': those need a
//!     machine to themselves.
//!   - Every fuzzer of `src/fuzzers.zig`, for their VOPR and LSM fuzzers.
//!   - `--include-path=./`, not `./src`: a list of directories would
//!     leave a new one out without a word.
//!   - The report is in ./coverage: CI uploads it beside `devhub/`.
//!
//! Usage:
//!   zig build scripts -- coverage
//!   zig build scripts -- coverage --kcov=none --concurrency=2

const std = @import("std");
const assert = std.debug.assert;

const stdx = @import("stdx");
const Shell = @import("../shell.zig");
const fuzzers = @import("../fuzzers.zig");

const log = std.log;

pub const CLIArgs = struct {
    /// What runs under kcov. `tests`: the unit tests, and the fuzzers as
    /// they are. `none`: the fuzzers as they are, no unit tests. Only
    /// `all` makes the report.
    kcov: enum { all, tests, none } = .all,
    /// Commands at once: null, one for each processor.
    concurrency: ?u32 = null,
};

const concurrency_max = 64;

/// Where the programs are installed: not `zig-out/` itself, whose fuzz
/// binaries another build may put there, for Debug, while these run (the
/// gates run side by side).
const install_path = "zig-out/coverage";

/// The report, and the reports it is merged from.
const report_path = "coverage";
const parts_path = install_path ++ "/reports";

const Command = struct {
    /// Names its report: no two are the same.
    name: []const u8,
    program: []const u8,
    /// Null: a test program.
    events_max: ?u32 = null,
    /// Of a test program's tests.
    part: stdx.Part = .whole,
};

/// The unit tests in parts, side by side: most of their time under kcov is
/// spent starting programs, one after the other. As one command they took
/// 4 to 12 minutes on CI's machines, of 4 processors, and the fuzzers 2.
const commands_tests = commands: {
    const count = 4;
    var commands: [count + 1]Command = undefined;
    for (commands[0..count], 1..) |*command, number| command.* = .{
        .name = std.fmt.comptimePrint("unit-test-{d}", .{number}),
        .program = "unit-test",
        .part = .{ .number = number, .count = count },
    };
    commands[count] = .{ .name = "stdx-test", .program = "stdx-test" };
    break :commands commands;
};

/// Every fuzzer of the registry, which `fuzz_tests.zig` and `cfo.zig` are
/// held to. One added there does not compile here until it has a count in
/// `events_max`.
const commands_fuzz = commands: {
    assert(std.meta.fields(@TypeOf(events_max)).len ==
        fuzzers.names.len + fuzzers.names_sidecar.len);
    var commands: []const Command = &.{};
    for ([_]struct { []const u8, []const []const u8 }{
        .{ "fuzz", &fuzzers.names },
        .{ "fuzz-sidecar", &fuzzers.names_sidecar },
    }) |binary| {
        const program, const names = binary;
        for (names) |name| commands = commands ++ [_]Command{
            .{ .name = name, .program = program, .events_max = @field(events_max, name) },
        };
    }
    break :commands commands;
};

/// The events each fuzzer runs, one count per fuzzer, as
/// TigerBeetle's devhub names each coverage command's count. Each
/// fuzzer has a 10-minute limit; a count is sized to end
/// well inside it, not the limit raised for all. Times measured
/// 2026-12-10 on a 28-thread workstation with kcov 43, ReleaseSafe,
/// seed 92; CI's runner (4 vCPU, kcov 38) is slower by a factor not
/// measured, so each count leaves room of more than ten times.
const events_max = .{
    .state_machine = 100_000, // 2.6 s.
    .replay = 100_000, // 3.0 s.
    // A fuzzer's work grows faster than its events: its log and its
    // transactions grow with the run, and each restart reads the
    // whole log and checks every transaction. Without kcov: 2,000
    // events 0.2 s, 10,000 7.5 s, 20,000 22.7 s; at 100,000 it passed
    // 10 minutes under kcov on CI (run 48523276263). 10,000 under kcov:
    // 8.7 s. Its own default is 2,000; its generator-coverage gate
    // holds from 1,000.
    .wal_recovery = 10_000,
    .message_bus = 100_000, // 2.3 s.
    .row_format = 100_000, // 39.7 s: the slowest left at 100,000.
    .worker_dispatch = 100_000, // 2.4 s.
    .codec = 100_000, // 2.3 s.
    .render = 100_000, // 5.8 s.
    .cron = 100_000, // A pure state machine: under a second without kcov.
    .live = 100_000, // A pure state machine against its model.
    .failure_record = 1_000, // Each event writes, damages and reads a file.
    .call_text = 10_000,
    .json_validate = 100_000, // Bytes against std.json: no server, no file.
    .client_markup = 2_000, // A page through the client's build: about 1 ms each.
    .client_page = 2_000, // The same build, on pages written as bytes.
    .json_check = 10_000,
    .prefetch_params = 100_000, // Bytes through the parameter builder: no server, no file.
    .migrations = 5_000, // Its default: files, and a sync for each commit.
    .check_steps = 10_000, // Its default: no file and no server.
    .check_random = 500, // The least at which its coverage asserts hold.
    .pack_name = 50_000, // Texts in memory: under 4 s without kcov.
    .pack_store = 20_000, // The store in memory: under a second without kcov.
    // Each event is a request through the whole server: fewer of them.
    .sidecar_answer = 10_000, // 3.7 s.
    .mutation_turn = 10_000, // 2.6 s without kcov.
    .streams = 10_000,
    .worker_lifecycle = 10_000, // Not measured.
    .files = 20_000, // Its default: most events are a tick.
    .packs = 5_000, // Its default.
    .supervisor = 3_000, // Not measured.
};

/// TigerBeetle's.
const seed = 92;

/// The commands, shared by the threads that run them.
const Run = struct {
    gpa: std.mem.Allocator,
    commands: []const Command,
    kcov: @FieldType(CLIArgs, "kcov"),
    next: std.atomic.Value(u32) = .init(0),
    failures: std.atomic.Value(u32) = .init(0),

    fn work(run: *Run) void {
        for (0..run.commands.len) |_| {
            const index = run.next.fetchAdd(1, .monotonic);
            if (index >= run.commands.len) return;
            run.work_command(run.commands[index]) catch |err| {
                log.err("{s}: {s}", .{ run.commands[index].name, @errorName(err) });
                _ = run.failures.fetchAdd(1, .monotonic);
            };
        }
    }

    /// Run one command. When it fails the shell says it whole, with what
    /// it wrote.
    fn work_command(run: *Run, command: Command) !void {
        // Its own: a shell is not made for two threads.
        const shell = try Shell.create(run.gpa);
        defer shell.destroy();

        // The stdx tests read it, as the build gives it to them.
        try shell.env.put("ZIG_EXE", shell.zig_exe.?);

        const program = try shell.fmt("./{s}/bin/{s}", .{ install_path, command.program });
        const program_args: []const []const u8 = if (command.events_max) |count| &.{
            try shell.fmt("--events-max={d}", .{count}),
            command.name,
            std.fmt.comptimePrint("{d}", .{seed}),
        } else &.{try shell.fmt("--part={}", .{command.part})};

        var timer = try std.time.Timer.start();
        // A command with no count of events is a test program.
        if (run.kcov == .all or command.events_max == null) {
            assert(run.kcov != .none);
            // Whole, not from this folder: kcov puts a library of its own
            // that lies there in `LD_PRELOAD`, as the path is given here, and
            // a program that a test starts in another folder would not find
            // it, and say so on the standard error the test reads.
            const parts = try shell.project_root.realpathAlloc(shell.arena.allocator(), parts_path);
            const report = try shell.fmt("{s}/{s}", .{ parts, command.name });
            // The unit tests are the longest: see `commands_tests`.
            const timeout_min: u64 = if (command.events_max == null) 20 else 10;
            try shell.exec_options(
                .{ .timeout = .minutes(timeout_min) },
                "kcov --include-path=./ {report} {program} {program_args}",
                .{ .report = report, .program = program, .program_args = program_args },
            );
        } else {
            try shell.exec("{program} {program_args}", .{
                .program = program,
                .program_args = program_args,
            });
        }
        log.info("{s}: {d} ms", .{ command.name, timer.read() / std.time.ns_per_ms });
    }
};

pub fn main(shell: *Shell, gpa: std.mem.Allocator, cli_args: CLIArgs) !void {
    if (cli_args.kcov != .none) {
        const kcov_version = shell.exec_stdout("kcov --version", .{}) catch {
            return error.NoKcov;
        };
        log.info("kcov version {s}", .{kcov_version});
        try shell.exec_zig("build --prefix {prefix} unit-test-build", .{ .prefix = install_path });
    }
    // Release, for the time the counts take, with safety on.
    try shell.exec_zig(
        "build --release=safe --prefix {prefix} fuzz:build fuzz-sidecar:build",
        .{ .prefix = install_path },
    );

    const processors: u32 = @intCast(try std.Thread.getCpuCount());
    const concurrency = @min(cli_args.concurrency orelse processors, concurrency_max);
    if (concurrency == 0) {
        log.err("--concurrency: at least 1", .{});
        return error.NoConcurrency;
    }

    // Of this run alone: kcov adds to a report that is there.
    try shell.project_root.deleteTree(parts_path);
    try shell.project_root.deleteTree(report_path);
    if (cli_args.kcov != .none) try shell.project_root.makePath(parts_path);

    const commands: []const Command =
        if (cli_args.kcov != .none) &commands_tests ++ commands_fuzz else commands_fuzz;
    var run: Run = .{ .gpa = gpa, .commands = commands, .kcov = cli_args.kcov };
    var threads: [concurrency_max]std.Thread = undefined;
    for (threads[0..concurrency]) |*thread| {
        thread.* = try std.Thread.spawn(.{}, Run.work, .{&run});
    }
    for (threads[0..concurrency]) |thread| thread.join();
    assert(run.next.load(.monotonic) >= commands.len);

    // Before the report: one that is short of a command is not made.
    const failures = run.failures.load(.monotonic);
    if (failures > 0) {
        log.err("{d} of {d} commands failed", .{ failures, commands.len });
        return error.CoverageFailed;
    }
    if (cli_args.kcov == .all) try report_merge(shell, commands);
}

fn report_merge(shell: *Shell, commands: []const Command) !void {
    const parts = try shell.arena.allocator().alloc([]const u8, commands.len);
    for (parts, commands) |*part, command| {
        part.* = try shell.fmt("{s}/{s}", .{ parts_path, command.name });
    }
    try shell.exec("kcov --merge ./{report} {parts}", .{ .report = report_path, .parts = parts });

    // kcov adds some symlinks to the output, which prevents upload to
    // GitHub actions from working. Verbatim from TB:88-93.
    var coverage_dir = try shell.project_root.openDir(report_path, .{ .iterate = true });
    defer coverage_dir.close();

    var it = coverage_dir.iterate();
    while (try it.next()) |entry| {
        if (entry.kind == .sym_link) {
            try coverage_dir.deleteFile(entry.name);
        }
    }
}
