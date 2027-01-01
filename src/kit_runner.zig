//! The adapter kit's runner: one language adapter, given as a folder, judged
//! from outside against the one rule list (`packages/kit/rules.json`), and a
//! plain report of what it meets, does not meet, what the kit cannot check
//! yet, and what its author only declares (`docs/plans/adapter-kit.md`; the
//! forms are `kit_forms.zig`).
//!
//!   kit-runner --kit=packages/kit --vectors=packages/vectors \
//!       --adapter=packages/ts --tmp=<folder> --scanner=<program>
//!       [--report=check|write|print]
//!       [--controls] [--seed=<n>] [--cases=<n>] [--skip=<rule>,...]
//!       [--limit-s=<n>]
//!
//! The adapter supplies code. The kit supplies the questions and judges the
//! answers itself: nothing an adapter says of itself counts as evidence. It
//! knows no language. What it learns of an adapter it learns from running
//! the commands `adapter.json` names, each under `sh -c` in the adapter's
//! folder, in a process group of its own, with a time limit. A command is
//! given:
//!
//!   KIT_VECTORS   the folder of vectors to read (not always the true ones)
//!   KIT_ORIGIN    the adapter's own folder
//!   KIT_TMP       a folder for what it writes, empty at the start
//!
//! The kit must be trusted itself, so `--controls` first runs it on the
//! broken adapters of `packages/kit/controls/`: each must be refused, or fail
//! its rule, in the words `controls.json` keeps for it; and the one honest
//! adapter there must pass. A kit that no longer notices one of them fails
//! before it judges anything.
//!
//! The report it compares with is the one the kit's own folder keeps
//! (`packages/kit/reports/<name>.txt`), never one in the adapter's folder.
//! Exit 0: the report is the kept one (or was written, or none is kept and no
//! rule the kit tests is unmet). Exit 1: anything else.
//!
//! Running this on a stranger's adapter runs their code, with your rights.

const std = @import("std");

/// The server's code the kit runs (`kit_serve.zig`) says what it does at
/// `debug`: a report is the kit's words only.
pub const std_options: std.Options = .{ .log_level = .warn };
const builtin = @import("builtin");
const assert = std.debug.assert;
const forms = @import("kit_forms.zig");
const pipe = @import("kit_pipe.zig");

/// A command's time, unless `--limit-s` says another. An adapter's own tests
/// are the longest thing run: TypeScript's are thirty programs.
const limit_s_default = 300;
/// The controls' commands are `true`, `false` and `cmp`: one that takes this
/// long is the control that never ends.
const limit_s_controls = 3;

/// How many commands run at once. The vector commands are short and many
/// (two for each file); CI's machines have two to four cores.
const at_once_max = 4;

/// A job's time is counted in polls, each a sleep apart: no clock is read. On
/// a loaded machine a sleep is longer, so a job gets at least its time.
const polls_per_s = 200;

/// What is kept of a command's output, for the words of a failure.
const output_size_max = 64 * 1024;

/// How many times each vector file is damaged, a case each time, unless
/// `--cases` says another. One run reaches few of a file's cases: every run
/// has a new seed, so the runs of many changes reach them all.
const cases_default = 4;

const Options = struct {
    kit: []const u8,
    vectors: []const u8,
    adapter: []const u8,
    tmp: []const u8,
    /// The build's scanner, which reads an adapter's copy of the kit's app.
    scanner: []const u8,
    report: enum { check, write, print } = .check,
    controls: bool = false,
    /// The long runs are made too: the rule `memory` and its controls. In
    /// CI and by hand; the quick gates leave them out.
    long: bool = false,
    limit_s: u32 = limit_s_default,
    seed: u64 = 0,
    cases: u32 = cases_default,
    /// The rules this run leaves out, which the report lists as not run.
    skip: []const u8 = "",

    fn skips(options: *const Options, id: []const u8) bool {
        var ids = std.mem.splitScalar(u8, options.skip, ',');
        while (ids.next()) |one| {
            if (std.mem.eql(u8, one, id)) return true;
        }
        return false;
    }
};

const Control = struct {
    folder: []const u8,
    /// The rules the control is judged by: the others are not run on it.
    rules: []const []const u8,
    /// Changes to the copy of the adapter's app: the fault it plants.
    fault: []const forms.Replace = &.{},
    expect: enum { passes, fails, refused, skipped },
    says: []const u8,
    /// A control of a long run: made only in one (`--long`).
    long: bool = false,
    /// What the report says as well, each of them: one run judged by
    /// several lines, where a run for each would be the same run again.
    also: []const []const u8 = &.{},
};

/// What one run of an adapter is narrowed to: a control's.
const Narrowed = struct {
    rules: ?[]const []const u8 = null,
    fault: []const forms.Replace = &.{},

    fn leaves_out(narrowed: *const Narrowed, id: []const u8) bool {
        const rules = narrowed.rules orelse return false;
        for (rules) |one| {
            if (std.mem.eql(u8, one, id)) return false;
        }
        return true;
    }
};

/// What became of one adapter.
const Outcome = struct {
    end: enum { refused, skipped, ran },
    /// The report, or the refusal's words.
    text: []const u8,
    /// The report as it is kept: `text`, but for the rules of a long run
    /// when this was not one, whose lines are the kept report's.
    keepable: []const u8 = "",
    /// Of the rules the kit tests: how many are not met.
    not_met: u32 = 0,
    kept: enum { none, same, differs } = .none,
    adapter: ?forms.Adapter = null,
    version: []const u8 = "",
    version_is_oldest: bool = false,
};

pub fn main() !u8 {
    var arena_state = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();

    const options = options_read(arena) orelse return 1;
    kept_prune(options.tmp);
    const stdout = std.io.getStdOut().writer();

    var refusal: []const u8 = "";
    const rules = rules_read(arena, options.kit, &refusal) orelse {
        try stdout.print("{s}\n", .{refusal});
        return 1;
    };

    if (options.controls) {
        const failed = try controls_run(arena, &options, &rules);
        if (failed > 0) {
            try stdout.print("\nthe kit failed {d} of its own controls: it judges nothing\n", .{
                failed,
            });
            return 1;
        }
    }

    const outcome = try adapter_run(arena, &options, &rules, options.adapter, options.limit_s, .{});
    try stdout.print("\n{s}\n", .{outcome.text});
    switch (outcome.end) {
        .refused => return 1,
        .skipped => return 0,
        .ran => {},
    }

    try stamp_write(arena, stdout, &options, &outcome);
    const report_path = try report_path_of(arena, options.kit, outcome.adapter.?.name);
    switch (options.report) {
        .print => return @intFromBool(outcome.not_met > 0),
        .write => {
            try std.fs.cwd().makePath(std.fs.path.dirname(report_path).?);
            try std.fs.cwd().writeFile(.{ .sub_path = report_path, .data = outcome.keepable });
            try stdout.print("kept: {s}\n", .{report_path});
            return 0;
        },
        .check => switch (outcome.kept) {
            .same => {
                try stdout.print("the kept report is this one: {s}\n", .{report_path});
                return 0;
            },
            .differs => {
                try stdout.print(
                    "THE KEPT REPORT IS NOT THIS ONE: {s}\n" ++
                        "What the adapter meets has changed. Read the difference, and keep " ++
                        "the new report with -Dkit-report=write only if it is meant.\n",
                    .{report_path},
                );
                return 1;
            },
            .none => {
                try stdout.print("the kit keeps no report of this adapter\n", .{});
                return @intFromBool(outcome.not_met > 0);
            },
        },
    }
}

fn options_read(arena: std.mem.Allocator) ?Options {
    var args = std.process.argsWithAllocator(arena) catch @panic("out of memory");
    _ = args.skip();
    var kit: ?[]const u8 = null;
    var vectors: ?[]const u8 = null;
    var adapter: ?[]const u8 = null;
    var tmp: ?[]const u8 = null;
    var scanner: ?[]const u8 = null;
    var options: Options = .{ .kit = "", .vectors = "", .adapter = "", .tmp = "", .scanner = "" };
    while (args.next()) |arg| {
        if (value_of(arg, "--kit=")) |value| {
            kit = value;
        } else if (value_of(arg, "--vectors=")) |value| {
            vectors = value;
        } else if (value_of(arg, "--adapter=")) |value| {
            adapter = std.mem.trimRight(u8, value, "/");
        } else if (value_of(arg, "--tmp=")) |value| {
            tmp = value;
        } else if (value_of(arg, "--scanner=")) |value| {
            scanner = value;
        } else if (value_of(arg, "--seed=")) |value| {
            options.seed = std.fmt.parseInt(u64, value, 0) catch {
                std.debug.print("--seed: a number\n", .{});
                return null;
            };
        } else if (value_of(arg, "--cases=")) |value| {
            options.cases = std.fmt.parseInt(u32, value, 10) catch 0;
        } else if (value_of(arg, "--skip=")) |value| {
            options.skip = value;
        } else if (value_of(arg, "--limit-s=")) |value| {
            options.limit_s = std.fmt.parseInt(u32, value, 10) catch 0;
        } else if (value_of(arg, "--report=")) |value| {
            options.report = std.meta.stringToEnum(@TypeOf(options.report), value) orelse {
                std.debug.print("--report: check, write or print\n", .{});
                return null;
            };
        } else if (std.mem.eql(u8, arg, "--controls")) {
            options.controls = true;
        } else if (std.mem.eql(u8, arg, "--long")) {
            options.long = true;
        } else {
            std.debug.print("kit-runner: {s}: not an option (see the top of its source)\n", .{
                arg,
            });
            return null;
        }
    }
    if (kit == null or vectors == null or adapter == null or tmp == null or scanner == null) {
        std.debug.print(
            "kit-runner: --kit, --vectors, --adapter, --tmp and --scanner are all needed\n",
            .{},
        );
        return null;
    }
    if (options.cases == 0 or options.cases > 1000) {
        std.debug.print("--cases: 1 to 1000\n", .{});
        return null;
    }
    // A seed short enough to read aloud, and never the 0 that means "none given".
    if (options.seed == 0) options.seed = (std.crypto.random.int(u64) >> 16) | 1;
    if (options.limit_s == 0 or options.limit_s > 600) {
        std.debug.print("--limit-s: 1 to 600\n", .{});
        return null;
    }
    std.fs.cwd().makePath(tmp.?) catch |err| {
        std.debug.print("--tmp: {s}: {s}\n", .{ tmp.?, @errorName(err) });
        return null;
    };
    options.kit = absolute(arena, kit.?);
    options.vectors = absolute(arena, vectors.?);
    options.adapter = absolute(arena, adapter.?);
    options.tmp = absolute(arena, tmp.?);
    options.scanner = absolute(arena, scanner.?);
    return options;
}

fn value_of(arg: []const u8, comptime name: []const u8) ?[]const u8 {
    if (!std.mem.startsWith(u8, arg, name)) return null;
    return arg[name.len..];
}

fn absolute(arena: std.mem.Allocator, path: []const u8) []const u8 {
    return std.fs.cwd().realpathAlloc(arena, path) catch |err| {
        std.debug.panic("kit-runner: {s}: {s}", .{ path, @errorName(err) });
    };
}

fn report_path_of(arena: std.mem.Allocator, kit: []const u8, name: []const u8) ![]const u8 {
    const file = try std.fmt.allocPrint(arena, "{s}.txt", .{name});
    return std.fs.path.join(arena, &.{ kit, forms.reports_folder, file });
}

fn rules_read(arena: std.mem.Allocator, kit: []const u8, refusal: *[]const u8) ?forms.Rules {
    const path = std.fs.path.join(arena, &.{ kit, "rules.json" }) catch @panic("out of memory");
    const bytes = std.fs.cwd().readFileAlloc(arena, path, forms.file_size_max) catch |err| {
        refusal.* = print(arena, "{s}: {s}", .{ path, @errorName(err) });
        return null;
    };
    const rules = forms.json_read(forms.Rules, arena, path, bytes, refusal) orelse return null;
    forms.rules_check(&rules);
    return rules;
}

/// The kit on its own broken adapters. How many it judged otherwise than
/// `controls.json` says it must.
fn controls_run(arena: std.mem.Allocator, options: *const Options, rules: *const forms.Rules) !u32 {
    const stdout = std.io.getStdOut().writer();
    const path = try std.fs.path.join(arena, &.{ options.kit, "controls.json" });
    const bytes = try std.fs.cwd().readFileAlloc(arena, path, forms.file_size_max);
    var refusal: []const u8 = "";
    const controls = forms.json_read([]const Control, arena, path, bytes, &refusal) orelse {
        try stdout.print("{s}\n", .{refusal});
        return 1;
    };
    // A list of controls with nothing in it would pass, having tried nothing.
    assert(controls.len > 0);

    // The long controls are started first and run beside the others: each
    // is minutes of requests that depend on nothing else here, and what
    // they measure counts requests and a process's own memory, not time,
    // so company changes no reading.
    var long_runs: [long_runs_max]LongRun = undefined;
    var long_count: u32 = 0;
    if (options.long) {
        for (controls) |*control| {
            if (!control.long) continue;
            assert(long_count < long_runs_max);
            try long_runs[long_count].start(options, rules, control, long_count);
            long_count += 1;
        }
    }
    var long_taken: u32 = 0;

    var failed: u32 = 0;
    var kinds = std.EnumArray(@TypeOf(controls[0].expect), u32).initFill(0);
    for (controls) |control| {
        if (control.long and !options.long) {
            try stdout.print("control {s}: left out, a long run's: {s}\n", .{
                control.folder, control.says,
            });
            continue;
        }
        for (control.rules) |id| assert(rules.find(id) != null);
        const outcome = if (control.long) taken: {
            defer long_taken += 1;

            break :taken try long_runs[long_taken].end();
        } else try adapter_run(
            arena,
            options,
            rules,
            try std.fs.path.join(arena, &.{ options.kit, control.folder }),
            limit_s_controls,
            .{ .rules = control.rules, .fault = control.fault },
        );
        const as_expected = switch (control.expect) {
            .passes => outcome.end == .ran and outcome.not_met == 0 and outcome.kept != .differs,
            .fails => outcome.end == .ran and (outcome.not_met > 0 or outcome.kept == .differs),
            .refused => outcome.end == .refused,
            .skipped => outcome.end == .skipped,
        };
        var said = std.mem.indexOf(u8, outcome.text, control.says) != null;
        for (control.also) |words| {
            said = said and std.mem.indexOf(u8, outcome.text, words) != null;
        }
        kinds.getPtr(control.expect).* += 1;
        if (as_expected and said) {
            try stdout.print("control {s}{s}: {s}, as it must: {s}\n", .{
                control.folder,
                if (control.fault.len > 0) " with a fault planted" else "",
                @tagName(control.expect),
                control.says,
            });
        } else {
            failed += 1;
            try stdout.print(
                "CONTROL {s}: must be {s} and say \"{s}\"; the kit said:\n{s}\n",
                .{ control.folder, @tagName(control.expect), control.says, outcome.text },
            );
        }
    }
    // Each way a control can end is tried: a kit that refused everything,
    // or passed everything, is caught by the others.
    for (std.enums.values(@TypeOf(controls[0].expect))) |kind| assert(kinds.get(kind) > 0);
    assert(long_taken == long_count);
    return failed;
}

/// The most long controls there are; each is a thread and a served app.
const long_runs_max = 4;

/// A long control, run on a thread of its own beside the short ones. It
/// has its own arena and its own scratch folder, so it shares nothing
/// with the run that started it but what neither writes. Its memory is
/// the process's to keep: the outcome's words are read after it ends.
const LongRun = struct {
    arena_state: std.heap.ArenaAllocator,
    options: Options,
    rules: *const forms.Rules,
    control: *const Control,
    result: anyerror!Outcome,
    thread: std.Thread,

    fn start(
        long: *LongRun,
        options: *const Options,
        rules: *const forms.Rules,
        control: *const Control,
        index: u32,
    ) !void {
        assert(options.long);
        assert(control.long);
        long.arena_state = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        const arena = long.arena_state.allocator();
        long.options = options.*;
        long.options.tmp = try std.fs.path.join(arena, &.{
            options.tmp, print(arena, "long-{d}", .{index}),
        });
        try std.fs.cwd().makePath(long.options.tmp);
        long.rules = rules;
        long.control = control;
        long.thread = try std.Thread.spawn(.{}, run, .{long});
    }

    fn run(long: *LongRun) void {
        const arena = long.arena_state.allocator();
        const folder = std.fs.path.join(arena, &.{ long.options.kit, long.control.folder }) catch
            @panic("out of memory");
        long.result = adapter_run(arena, &long.options, long.rules, folder, limit_s_controls, .{
            .rules = long.control.rules,
            .fault = long.control.fault,
        });
    }

    fn end(long: *LongRun) !Outcome {
        long.thread.join();
        return long.result;
    }
};

/// One adapter, from its folder to its report.
fn adapter_run(
    arena: std.mem.Allocator,
    options: *const Options,
    rules: *const forms.Rules,
    folder: []const u8,
    limit_s: u32,
    narrowed: Narrowed,
) !Outcome {
    const json_path = try std.fs.path.join(arena, &.{ folder, forms.adapter_name });
    const bytes = std.fs.cwd().readFileAlloc(arena, json_path, forms.file_size_max) catch |err| {
        return .{ .end = .refused, .text = print(arena, "refused: {s}: {s}", .{
            json_path, @errorName(err),
        }) };
    };
    var refusal: []const u8 = "";
    const adapter = forms.json_read(forms.Adapter, arena, json_path, bytes, &refusal) orelse {
        return .{ .end = .refused, .text = print(arena, "refused: {s}", .{refusal}) };
    };
    if (forms.adapter_refusal(arena, &adapter, rules)) |words| {
        return .{ .end = .refused, .text = print(arena, "refused: {s}: {s}", .{
            json_path, words,
        }) };
    }
    if (adapter.state == .stopped) {
        return .{ .end = .skipped, .adapter = adapter, .text = print(
            arena,
            "{s}: stopped: skipped, and nothing here is proved of it",
            .{adapter.name},
        ) };
    }

    var run: Run = .{
        .arena = arena,
        .options = options,
        .rules = rules,
        .adapter = &adapter,
        .folder = folder,
        .tmp = try tmp_make(arena, options.tmp, adapter.name),
        .limit_s = limit_s,
        .fault = narrowed.fault,
        .narrowed = narrowed,
    };
    const protocol = try constant_read(arena, options.vectors, "protocol_version");
    run.protocol = protocol;

    // The language's version is asked first: on one older than the adapter
    // names, nothing that follows would mean anything.
    const version = try run.version();
    if (version.refusal) |words| {
        return .{ .end = .refused, .text = print(arena, "refused: {s}: {s}", .{
            adapter.name, words,
        }) };
    }

    var findings = std.ArrayList(forms.Finding).init(arena);
    var not_met: u32 = 0;
    for (rules.rules) |rule| {
        if (rule.kind != .checked) continue;
        const finding: forms.Finding = if (!rule.tested.?) .{
            .verdict = .not_checked,
            .words = rule.owed.?,
        } else if (options.skips(rule.id) or narrowed.leaves_out(rule.id)) .{
            .verdict = .not_run,
            .words = "left out of this run",
        } else if (rule_long(rule.id) and !options.long) .{
            .verdict = .not_checked,
            .words = long_left_out,
        } else if (std.mem.eql(u8, rule.id, "bytes"))
            try run.bytes()
        else if (std.mem.eql(u8, rule.id, "benchmark"))
            try run.benchmark()
        else if (std.mem.eql(u8, rule.id, "one-list"))
            try run.one_list()
        else if (pipe_rule(rule.id)) |asked|
            try run.pipe_finding(asked)
        else
            // The list says the kit tests a rule this runner has no test for.
            std.debug.panic("kit: rule `{s}` is marked tested and has no test", .{rule.id});
        assert(finding.words.len > 0);
        not_met += @intFromBool(finding.verdict == .not_met);
        try findings.append(finding);
    }

    const report = forms.report_write(arena, rules, &adapter, &.{
        .protocol = protocol,
        .checked = findings.items,
    });
    const kept_path = try report_path_of(arena, options.kit, adapter.name);
    const kept_bytes: ?[]const u8 =
        std.fs.cwd().readFileAlloc(arena, kept_path, forms.file_size_max) catch |err| switch (err) {
            error.FileNotFound => null,
            else => return err,
        };
    // A run that leaves the long rules out says so, and is compared with
    // the kept report by every other line: for those rules it takes the
    // kept report's own lines, which a long run wrote.
    var keepable = report;
    if (!options.long and kept_bytes != null) {
        var index: usize = 0;
        for (rules.rules) |rule| {
            if (rule.kind != .checked) continue;
            defer index += 1;

            if (!rule_long(rule.id)) continue;
            if (findings.items[index].verdict != .not_checked) continue;
            if (forms.report_finding(kept_bytes.?, rule.id)) |finding| {
                findings.items[index] = finding;
            }
        }
        keepable = forms.report_write(arena, rules, &adapter, &.{
            .protocol = protocol,
            .checked = findings.items,
        });
    }
    const kept: @FieldType(Outcome, "kept") = if (kept_bytes) |held|
        (if (std.mem.eql(u8, held, keepable)) .same else .differs)
    else
        .none;
    return .{
        .end = .ran,
        .text = report,
        .keepable = keepable,
        .not_met = not_met,
        .kept = kept,
        .adapter = adapter,
        .version = version.said,
        .version_is_oldest = version.number == adapter.version_oldest,
    };
}

/// What is printed after a report and is not in the copy the repository
/// keeps: whose run this was, of exactly which bytes, on what, from which
/// seed. The word "official" is not here to print: a report counts only when
/// our CI or this machine made it, and one that leaves us is stamped then.
fn stamp_write(
    arena: std.mem.Allocator,
    stdout: anytype,
    options: *const Options,
    outcome: *const Outcome,
) !void {
    const adapter = outcome.adapter.?;
    var folder = try std.fs.cwd().openDir(options.adapter, .{ .iterate = true });
    defer folder.close();

    const source = forms.digest(arena, folder, adapter.built) catch |err| {
        try stdout.print("no digest: {s} (a link in the folder is refused)\n", .{@errorName(err)});
        return err;
    };
    try stdout.print("run by you, on {s} {s}; seed {d}\n", .{
        @tagName(builtin.cpu.arch), @tagName(builtin.os.tag), options.seed,
    });
    try stdout.print("{s} {s}: {s}\n", .{
        adapter.language,
        std.mem.trim(u8, outcome.version, " \t\r\n"),
        if (outcome.version_is_oldest)
            "the oldest it names, so that is checked by this run"
        else
            "newer than the oldest it names, which stays declared",
    });
    try stdout.print("source {s}\n", .{std.fmt.fmtSliceHexLower(&source)});
    for (adapter.built) |built| {
        var built_folder = folder.openDir(built, .{ .iterate = true }) catch {
            try stdout.print("built  {s}: not there\n", .{built});
            continue;
        };
        defer built_folder.close();

        const digest = try forms.digest(arena, built_folder, &.{});
        try stdout.print("built  {s} {s}\n", .{ std.fmt.fmtSliceHexLower(&digest), built });
    }
    try stdout.print("speed: not measured\n", .{});
}

/// A new folder under `tmp` for one adapter's run. What an earlier run left
/// under the same name is removed first.
/// The rules of a long run, and what a run that leaves them out says of
/// each: never that it is met.
fn rule_long(id: []const u8) bool {
    return std.mem.eql(u8, id, "memory");
}

const long_left_out = "left out of this run, which is not a long one: it is run in CI and by " ++
    "hand (zig build test-kit -Dkit-long)";

/// Under the kit's folder of runs, what failed commands wrote
/// (`kit_pipe.zig`, `log_keep`). No adapter can have the name: an
/// adapter's has no `_`. A file stays a day, so that the run after a
/// failure does not take it and the folder does not grow.
const kept_folder = "_kept";
const kept_age_max_ns = 24 * std.time.ns_per_hour;

fn kept_prune(tmp: []const u8) void {
    var path_buffer: [std.fs.max_path_bytes]u8 = undefined;
    const path = std.fmt.bufPrint(&path_buffer, "{s}/{s}", .{ tmp, kept_folder }) catch return;
    var folder = std.fs.cwd().openDir(path, .{ .iterate = true }) catch return;
    defer folder.close();

    const now = std.time.nanoTimestamp();
    var entries = folder.iterate();
    while (entries.next() catch return) |entry| {
        if (entry.kind != .file) continue;
        const stat = folder.statFile(entry.name) catch continue;
        if (now - stat.mtime > kept_age_max_ns) folder.deleteFile(entry.name) catch {};
    }
}

fn tmp_make(arena: std.mem.Allocator, tmp: []const u8, name: []const u8) ![]const u8 {
    const path = try std.fs.path.join(arena, &.{ tmp, name });
    try std.fs.cwd().deleteTree(path);
    try std.fs.cwd().makePath(path);
    return path;
}

fn pipe_rule(id: []const u8) ?pipe.Rule {
    for (std.enums.values(pipe.Rule)) |rule| {
        if (std.mem.eql(u8, pipe.rule_ids.get(rule), id)) return rule;
    }
    return null;
}

/// One of the protocol's numbers, from the vectors the server wrote.
fn constant_read(arena: std.mem.Allocator, vectors: []const u8, comptime name: []const u8) !u32 {
    const path = try std.fs.path.join(arena, &.{ vectors, "primitives.json" });
    const bytes = try std.fs.cwd().readFileAlloc(arena, path, forms.file_size_max);
    const parsed = try std.json.parseFromSliceLeaky(std.json.Value, arena, bytes, .{});
    const number = parsed.object.get("constants").?.object.get(name).?.integer;
    assert(number > 0);
    return @intCast(number);
}

fn print(arena: std.mem.Allocator, comptime format: []const u8, args: anytype) []const u8 {
    return std.fmt.allocPrint(arena, format, args) catch @panic("out of memory");
}

/// One command to run, and how it ended.
const Job = struct {
    command: []const u8,
    vectors: []const u8,
    log: []const u8,
    end: enum { waiting, running, passed, failed, late } = .waiting,
    child: ?std.process.Child = null,
    /// How many times it was asked whether it had ended: its time, in polls.
    polls: u32 = 0,
};

const Run = struct {
    arena: std.mem.Allocator,
    options: *const Options,
    rules: *const forms.Rules,
    adapter: *const forms.Adapter,
    folder: []const u8,
    tmp: []const u8,
    limit_s: u32,
    logs: u32 = 0,
    protocol: u32 = 0,
    fault: []const forms.Replace = &.{},
    /// What a control narrows the run to.
    narrowed: Narrowed = .{},
    /// The rules asked over the pipe are judged in one run of the app.
    piped: ?pipe.Findings = null,

    fn asks(run: *const Run, id: []const u8) bool {
        return !run.options.skips(id) and !run.narrowed.leaves_out(id);
    }

    fn pipe_finding(run: *Run, rule: pipe.Rule) !forms.Finding {
        if (run.piped == null) {
            run.piped = try pipe.run(&.{
                .arena = run.arena,
                .kit = run.options.kit,
                .adapter = run.adapter,
                .folder = run.folder,
                .tmp = try tmp_make(run.arena, run.tmp, "pipe"),
                .kept = try std.fs.path.join(run.arena, &.{ run.options.tmp, kept_folder }),
                .scanner = run.options.scanner,
                .seed = run.options.seed,
                .protocol = run.protocol,
                .frame_max = try constant_read(run.arena, run.options.vectors, "frame_max"),
                .limits = .{
                    .writes_max = try constant_read(run.arena, run.options.vectors, "writes_max"),
                    .cell_value_max = try constant_read(
                        run.arena,
                        run.options.vectors,
                        "cell_value_max",
                    ),
                    .page_max = try constant_read(run.arena, run.options.vectors, "page_max"),
                    .items_max = try constant_read(run.arena, run.options.vectors, "items_max"),
                },
                .fault = run.fault,
                .serve = run.asks("served") or run.asks("sleeps") or run.asks("wakes") or
                    run.asks("hand-off") or run.asks("after-bug") or
                    run.asks("failure"),
                .worker = run.asks("says-worker"),
                .memory = run.options.long and run.asks("memory"),
                // The run of the adapter itself keeps; a control's never does.
                .keep_write = run.options.report == .write and run.narrowed.rules == null and
                    run.fault.len == 0,
            });
        }
        return run.piped.?.get(rule);
    }

    /// The rule `bytes`. Each required file's command is run on the true
    /// vectors, where it must pass, and then several times on a folder in
    /// which one value of one case of that file is changed, where it must
    /// fail. A command that passes there does not decode that case,
    /// whatever the adapter says.
    fn bytes(run: *Run) !forms.Finding {
        const files = run.rules.vectors;
        const cases = run.options.cases;
        var jobs = std.ArrayList(Job).init(run.arena);
        var places = std.ArrayList([]const u8).init(run.arena);
        var unread = std.ArrayList(u8).init(run.arena);
        for (files) |*file| {
            const command = run.adapter.vectors.map.get(file.file) orelse {
                if (unread.items.len > 0) try unread.appendSlice(", ");
                try unread.appendSlice(file.file);
                continue;
            };
            try jobs.append(run.job(command, run.options.vectors));
            try places.append("");
            for (0..cases) |case| {
                const damaged = try run.vectors_damaged(file, @intCast(case));
                try jobs.append(run.job(command, damaged.folder));
                try places.append(damaged.place);
            }
        }
        if (jobs.items.len > 0) try run.jobs_run(jobs.items);

        var job_index: u32 = 0;
        var damaged_count: u32 = 0;
        var unnoticed_count: u32 = 0;
        var unnoticed_first: []const u8 = "";
        for (files) |file| {
            if (run.adapter.vectors.map.get(file.file) == null) continue;
            const clean = &jobs.items[job_index];
            if (clean.end != .passed) {
                return .{ .verdict = .not_met, .words = print(
                    run.arena,
                    "{s}: its command {s} on the true file: {s}",
                    .{ file.file, end_words(clean.end), run.output_last(clean) },
                ) };
            }
            for (job_index + 1..job_index + 1 + cases) |index| {
                const damaged = &jobs.items[index];
                damaged_count += 1;
                if (damaged.end == .failed) continue;
                const words = print(run.arena, "{s}: a case changed and {s}: {s}", .{
                    file.file,
                    if (damaged.end == .passed) "not noticed" else end_words(.late),
                    places.items[index],
                });
                // Every one is said as it is found; the report has room for one.
                std.debug.print("kit: {s}: {s}\n", .{ run.adapter.name, words });
                if (unnoticed_count == 0) unnoticed_first = words;
                unnoticed_count += 1;
            }
            job_index += 1 + cases;
        }
        if (unnoticed_count > 0) {
            return .{ .verdict = .not_met, .words = print(
                run.arena,
                "{s} ({d} of {d} changes; seed {d})",
                .{ unnoticed_first, unnoticed_count, damaged_count, run.options.seed },
            ) };
        }
        assert(job_index == jobs.items.len);
        if (unread.items.len > 0) {
            return .{ .verdict = .not_met, .words = print(
                run.arena,
                "no command reads {s}",
                .{unread.items},
            ) };
        }
        // Every file was run on its true bytes and on damaged ones: nothing
        // passes by having run nothing.
        assert(damaged_count == files.len * cases);
        assert(damaged_count > 0);
        var skipped: u32 = 0;
        for (files) |*file| {
            if (file.cases.len == 0) continue;
            const path = try std.fs.path.join(run.arena, &.{ run.options.vectors, file.file });
            const original = try std.fs.cwd().readFileAlloc(run.arena, path, forms.file_size_max);
            skipped += try forms.skips_count(run.arena, original, forms.skips_of(run.adapter));
        }
        return .{ .verdict = .met, .words = print(
            run.arena,
            "{d} vector files: a case of each changed by seed, each change noticed; " ++
                "{d} rows the vectors mark for a language of {d} number {s} left alone",
            .{
                files.len,                skipped,
                run.adapter.number_types, if (run.adapter.number_types == 1) "type" else "types",
            },
        ) };
    }

    /// A folder that holds every vector file, one of them with one case
    /// changed. The others are links to the true files.
    fn vectors_damaged(
        run: *Run,
        file: *const forms.VectorFile,
        case: u32,
    ) !struct { folder: []const u8, place: []const u8 } {
        const name = print(run.arena, "{s}-{d}", .{ file.file, case });
        const path = try std.fs.path.join(run.arena, &.{ run.tmp, "vectors", name });
        try std.fs.cwd().makePath(path);
        var source = try std.fs.cwd().openDir(run.options.vectors, .{ .iterate = true });
        defer source.close();

        var target = try std.fs.cwd().openDir(path, .{});
        defer target.close();

        var place: ?[]const u8 = null;
        var entries = source.iterate();
        while (try entries.next()) |entry| {
            if (entry.kind != .file) continue;
            if (!std.mem.eql(u8, entry.name, file.file)) {
                const true_path = try std.fs.path.join(run.arena, &.{
                    run.options.vectors, entry.name,
                });
                try target.symLink(true_path, entry.name, .{});
                continue;
            }
            const original = try source.readFileAlloc(run.arena, entry.name, forms.file_size_max);
            // One seed for a run; each file and each of its cases draws its own.
            var hash = std.hash.Wyhash.init(run.options.seed);
            hash.update(file.file);
            hash.update(std.mem.asBytes(&case));
            const damaged = forms.damage(
                run.arena,
                file,
                original,
                forms.skips_of(run.adapter),
                hash.final(),
            ) catch |err| {
                std.debug.panic("kit: {s}: {s}: the rule list names no case this file has", .{
                    file.file, @errorName(err),
                });
            };
            assert(!std.mem.eql(u8, original, damaged.bytes));
            try target.writeFile(.{ .sub_path = entry.name, .data = damaged.bytes });
            place = damaged.place;
        }
        if (place == null) {
            std.debug.panic("kit: the rule list requires {s}, which is not in {s}", .{
                file.file, run.options.vectors,
            });
        }
        return .{ .folder = path, .place = place.? };
    }

    /// The rule `benchmark`: it runs, and prints at least one figure. The
    /// figures are not kept and not judged: a speed means something only on
    /// a machine that is named and quiet.
    fn benchmark(run: *Run) !forms.Finding {
        if (run.adapter.commands.benchmark.len == 0) {
            return .{ .verdict = .not_met, .words = print(run.arena, "it has none: {s}", .{
                run.adapter.absent.map.get("benchmark").?,
            }) };
        }
        var jobs = [_]Job{run.job(run.adapter.commands.benchmark, run.options.vectors)};
        try run.jobs_run(&jobs);
        if (jobs[0].end != .passed) {
            return .{ .verdict = .not_met, .words = print(run.arena, "its command {s}: {s}", .{
                end_words(jobs[0].end), run.output_last(&jobs[0]),
            }) };
        }
        const figures = forms.figures_count(try run.output(&jobs[0]));
        if (figures == 0) {
            return .{
                .verdict = .not_met,
                .words = "its command passed and printed no figure (`<name> = <number> ns`)",
            };
        }
        return .{ .verdict = .met, .words = "it ran and printed its figures; no speed is judged" };
    }

    /// The rule `one-list`. The repository's check of the one list reads
    /// each SDK under `packages/` by its language's compiler; the kit asks
    /// it of this adapter's folder. An adapter somewhere else has no
    /// reader, and is not checked.
    fn one_list(run: *Run) !forms.Finding {
        const folder = std.mem.trimRight(u8, run.folder, "/");
        const parent = std.fs.path.dirname(folder) orelse "";
        if (!std.mem.eql(u8, std.fs.path.basename(parent), "packages")) {
            return .{
                .verdict = .not_checked,
                .words = "its folder is not one under packages/, where the check of the one " ++
                    "list reads an SDK",
            };
        }
        const command = print(
            run.arena,
            "cd ../.. && npx --no -- tsx src/scripts/surface_check.ts --kit={s}",
            .{std.fs.path.basename(folder)},
        );
        var jobs = [_]Job{run.job(command, run.options.vectors)};
        try run.jobs_run(&jobs);
        if (jobs[0].end != .passed) {
            return .{ .verdict = .not_met, .words = print(
                run.arena,
                "the check of the one list {s}: {s}",
                .{ end_words(jobs[0].end), run.output_last(&jobs[0]) },
            ) };
        }
        return try forms.surface_finding(run.arena, try run.output(&jobs[0]));
    }

    /// The language's version on this machine. The oldest version an
    /// adapter names is its author's word, unless this run is on it; a run
    /// on an older one is refused.
    fn version(run: *Run) !struct { said: []const u8, number: u32, refusal: ?[]const u8 } {
        var jobs = [_]Job{run.job(run.adapter.version_command, run.options.vectors)};
        try run.jobs_run(&jobs);
        if (jobs[0].end != .passed) {
            return .{ .said = "", .number = 0, .refusal = print(
                run.arena,
                "its version command {s}: {s}",
                .{ end_words(jobs[0].end), run.output_last(&jobs[0]) },
            ) };
        }
        const said = try run.output(&jobs[0]);
        const number = forms.version_read(said) orelse {
            return .{
                .said = said,
                .number = 0,
                .refusal = "its version command printed no number",
            };
        };
        if (number < run.adapter.version_oldest) {
            return .{ .said = said, .number = number, .refusal = print(
                run.arena,
                "this run's {s} is {d}, older than the oldest it names, {d}",
                .{ run.adapter.language, number, run.adapter.version_oldest },
            ) };
        }
        return .{ .said = said, .number = number, .refusal = null };
    }

    fn job(run: *Run, command: []const u8, vectors: []const u8) Job {
        assert(command.len > 0);
        run.logs += 1;
        return .{
            .command = command,
            .vectors = vectors,
            .log = std.fs.path.join(run.arena, &.{
                run.tmp, print(run.arena, "log-{d}.txt", .{run.logs}),
            }) catch @panic("out of memory"),
        };
    }

    /// Every job run to its end, at most `at_once_max` at a time.
    fn jobs_run(run: *Run, jobs: []Job) !void {
        assert(jobs.len > 0);
        var done: u32 = 0;
        var running: u32 = 0;
        while (done < jobs.len) {
            for (jobs) |*one| {
                switch (one.end) {
                    .waiting => if (running < at_once_max) {
                        try run.job_start(one);
                        running += 1;
                    },
                    .running => if (try run.job_poll(one)) {
                        running -= 1;
                        done += 1;
                    },
                    .passed, .failed, .late => {},
                }
            }
            if (done < jobs.len) std.time.sleep(std.time.ns_per_s / polls_per_s);
        }
        assert(running == 0);
        for (jobs) |one| assert(one.end != .waiting and one.end != .running);
    }

    fn job_start(run: *Run, one: *Job) !void {
        assert(one.end == .waiting);
        var env = try std.process.getEnvMap(run.arena);
        try env.put("KIT_VECTORS", one.vectors);
        try env.put("KIT_ORIGIN", run.folder);
        try env.put("KIT_TMP", run.tmp);
        try env.put("KIT_LOG", one.log);
        // The adapter's command, with everything it writes kept in its log.
        const script = print(run.arena, "( {s}\n) >\"$KIT_LOG\" 2>&1 </dev/null", .{one.command});
        var child = std.process.Child.init(&.{ "sh", "-c", script }, run.arena);
        child.cwd = run.folder;
        child.env_map = &env;
        child.stdin_behavior = .Ignore;
        child.stdout_behavior = .Ignore;
        child.stderr_behavior = .Ignore;
        // A group of its own, so that what it started ends with it.
        child.pgid = 0;
        try child.spawn();
        one.child = child;
        one.end = .running;
    }

    /// Whether the job has ended. One over its time is killed, with
    /// everything in its group.
    fn job_poll(run: *Run, one: *Job) !bool {
        assert(one.end == .running);
        const pid = one.child.?.id;
        const result = std.posix.waitpid(pid, std.posix.W.NOHANG);
        if (result.pid == pid) {
            const exited = std.posix.W.IFEXITED(result.status);
            const passed = exited and std.posix.W.EXITSTATUS(result.status) == 0;
            one.end = if (passed) .passed else .failed;
            // What the command left running would write into the next
            // command's files, or hold the machine.
            std.posix.kill(-pid, std.posix.SIG.KILL) catch {};
            return true;
        }
        assert(result.pid == 0);
        one.polls += 1;
        if (one.polls < run.limit_s * polls_per_s) return false;
        std.posix.kill(-pid, std.posix.SIG.KILL) catch {};
        _ = std.posix.waitpid(pid, 0);
        one.end = .late;
        return true;
    }

    fn output(run: *Run, one: *const Job) ![]const u8 {
        const file = try std.fs.cwd().openFile(one.log, .{});
        defer file.close();

        const size = (try file.stat()).size;
        if (size > output_size_max) try file.seekTo(size - output_size_max);
        return try file.readToEndAlloc(run.arena, output_size_max);
    }

    /// The last line a command wrote: what a failure usually says.
    fn output_last(run: *Run, one: *const Job) []const u8 {
        const all = run.output(one) catch return "(its output could not be read)";
        const trimmed = std.mem.trim(u8, all, " \t\r\n");
        if (trimmed.len == 0) return "(it wrote nothing)";
        const start = if (std.mem.lastIndexOfScalar(u8, trimmed, '\n')) |index| index + 1 else 0;
        const line = trimmed[start..];
        return line[0..@min(line.len, 200)];
    }
};

fn end_words(end: @FieldType(Job, "end")) []const u8 {
    return switch (end) {
        .passed => "passed",
        .failed => "failed",
        .late => "was not done in its time and was killed",
        .waiting, .running => unreachable,
    };
}
