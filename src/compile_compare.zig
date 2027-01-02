//! Two ways to build a project leave the same files: `zig build test-compile`.
//!
//! A way is what makes a project's files from its source (`Way`). Each is
//! run as the program a developer is handed (`zig-out/dist`), in the
//! project's folder, as `build` and as `dev`; it stops before the server
//! is compiled (`product.env_generate_only`). Everything each left is then
//! compared: every file of the folder, the source too, byte by byte, what
//! was printed, and how it ended. Nothing is left out and nothing is made
//! alike first. A difference between two runs of one way is a finding
//! about that way, and is mended there.
//!
//! Both ways are today's scanner (`way_second`), so what is proved is that
//! a build is the same twice, and that this program would see one that is
//! not.
//!
//! That it would is asked of it at each run (`Damage`): six faults are
//! planted in what the second way left, one at a time, and each must be
//! seen, and be the one thing seen.
//!
//! The samples are one list (`compile_compare_samples.zig`). Each says how
//! its build ends, so two ways that both fail for a reason of this machine
//! are not taken for two that agree.
//!
//!     ./zig/zig build test-compile
//!     ./zig/zig build test-compile -- --sample=examples/first-app
//!     ./zig/zig build test-compile -- --sample=examples/first-app --damage=file_missing
//!     ./zig/zig build test-compile -- --quick
//!
//! Not in `fuzzers.zig` nor `cfo.zig`: a fuzzer there is one process, and
//! this starts thousands. `test-transfer` is the precedent.

const std = @import("std");
const builtin = @import("builtin");
const assert = std.debug.assert;
const stdx = @import("stdx");

const diagnostic = @import("build_diagnostic.zig");
const product = @import("product.zig");
const samples_list = @import("compile_compare_samples.zig");
const tree = @import("compile_compare_tree.zig");

const Sample = samples_list.Sample;
const Difference = tree.Difference;

comptime {
    // It starts a process group and kills it.
    assert(builtin.os.tag == .linux);
}

/// What makes a project's files: a value of `product.env_compile_with`
/// (`CompileWith` in cli.zig).
const Way = enum { scanner, app };

const way_first: Way = .scanner;
/// The application takes its place here when it is made.
const way_second: Way = .scanner;

/// How a project is built: the two differ in what they write
/// (`annotation_client.Options`).
const Mode = enum { build, dev };

/// A fault planted in what the second way left (`Damage.plant`), which the
/// comparison must see. Each is one a second way could make.
const Damage = enum {
    /// One byte of a generated file.
    byte_changed,
    file_missing,
    file_more,
    /// One line of what the build said.
    line_dropped,
    /// A refused build that ended as one that passed.
    exit_code_zero,
    /// Two actions with each other's numbers.
    numbers_swapped,

    const byte_path = "framework/manifest.json";
    const missing_path = "framework/project.generated.zig";
    const more_path = "framework/run/more.js";
    const numbers_path = "operations.json";

    /// A sample that has what the damage is done to.
    fn sample_name(damage: Damage) []const u8 {
        return switch (damage) {
            .byte_changed, .file_missing, .file_more, .numbers_swapped => "examples/first-app",
            .line_dropped, .exit_code_zero => "mistakes/ts/01-annotation_not_read",
        };
    }

    fn plant(damage: Damage, arena: std.mem.Allocator, built: std.fs.Dir, ended: *Ended) !void {
        switch (damage) {
            .byte_changed => {
                const text = try built.readFileAlloc(arena, byte_path, tree.file_size_max);
                text[text.len / 2] ^= 1;
                try built.writeFile(.{ .sub_path = byte_path, .data = text });
            },
            .file_missing => try built.deleteFile(missing_path),
            .file_more => try built.writeFile(.{ .sub_path = more_path, .data = "" }),
            .line_dropped => {
                const first = std.mem.indexOfScalar(u8, ended.stderr, '\n') orelse
                    return error.NothingToDamage;
                ended.stderr = ended.stderr[first + 1 ..];
            },
            .exit_code_zero => {
                if (ended.code() != 1) return error.NothingToDamage;
                ended.term = .{ .Exited = 0 };
            },
            .numbers_swapped => {
                const text = try built.readFileAlloc(arena, numbers_path, tree.file_size_max);
                // Two that are there, each once: `: 1,` and `: 2,`.
                const one = std.mem.indexOf(u8, text, ": 1,") orelse return error.NothingToDamage;
                const two = std.mem.indexOf(u8, text, ": 2,") orelse return error.NothingToDamage;
                text[one + 2] = '2';
                text[two + 2] = '1';
                try built.writeFile(.{ .sub_path = numbers_path, .data = text });
            },
        }
    }

    /// Whether what was seen is the damage and nothing else.
    fn seen(damage: Damage, compared: *const Compared) bool {
        const ends_same = std.meta.eql(compared.a.term, compared.b.term);
        const stderr_same = compared.stderr == null;
        if (compared.stdout != null) return false;
        switch (damage) {
            .line_dropped => return !stderr_same and ends_same and compared.files.len == 0,
            .exit_code_zero => return !ends_same and stderr_same and compared.files.len == 0,
            else => {},
        }
        if (!ends_same or !stderr_same or compared.files.len != 1) return false;
        const file = &compared.files[0];
        return switch (damage) {
            .byte_changed => file.what == .text and std.mem.eql(u8, file.path, byte_path),
            .file_missing => file.what == .only_a and std.mem.eql(u8, file.path, missing_path),
            .file_more => file.what == .only_b and std.mem.eql(u8, file.path, more_path),
            .numbers_swapped => file.what == .text and std.mem.eql(u8, file.path, numbers_path),
            .line_dropped, .exit_code_zero => unreachable, // Answered above.
        };
    }
};

/// How many builds run at once: as many as there are processors, and no
/// more than this. Each holds some 100 MB and most of one processor; with
/// more, a desk's computer has no room for what else runs on it.
const jobs_max = 8;

/// How long one build may take before it is killed and the run fails. The
/// largest sample takes about 20 s alone (`project_tests_size.zig`), and
/// several times that beside seven others. As long as one test may take
/// (`test_runner.zig`).
const build_time_max_ms = 5 * std.time.ms_per_min;

/// The most bytes a build prints on one stream. An error is a screen, and
/// a build shows at most `diagnostic.errors_max` of them.
const printed_max = 4 * 1024 * 1024;

/// How many samples with a fault are shown in full, and how many files of
/// each: the first ones say what is wrong, and one cause makes hundreds.
/// The rest are counted.
const samples_shown_max = 10;
const files_shown_max = 3;

const work_path = ".zig-cache/tmp/test-compile";
const kinds_not_reached_path = work_path ++ "-kinds-not-reached.txt";
const kinds_path = "src/testdata/compile_compare_kinds.txt";

const CLIArgs = struct {
    /// The command as a developer has it.
    cli: []const u8,
    /// What this repository's own build scans with.
    scanner: []const u8,
    /// The pinned compiler, for what asks for it.
    zig: []const u8,
    /// One sample, by its name.
    sample: ?[]const u8 = null,
    /// Left in what the second way made of every sample: the run fails, and
    /// shows what a difference looks like.
    damage: ?Damage = null,
    /// The samples but the largest, which takes longer than all others:
    /// `gates.sh --quick`.
    quick: bool = false,
};

pub fn main() !u8 {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{ .thread_safe = true }){};
    defer assert(gpa_state.deinit() == .ok);

    const gpa = gpa_state.allocator();
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    var args = try std.process.argsWithAllocator(arena);
    const cli_args = stdx.flags(&args, CLIArgs);

    // Another run in this tree has the same folder: this one waits for it.
    try std.fs.cwd().makePath(work_path);
    const lock = try std.fs.cwd().createFile(work_path ++ ".lock", .{ .truncate = false });
    defer lock.close();

    try lock.lock(.exclusive);
    // Emptied here and not at the end of the run before, which may have
    // been killed.
    try std.fs.cwd().deleteTree(work_path);
    try std.fs.cwd().makePath(work_path);
    defer std.fs.cwd().deleteTree(work_path) catch {};

    var run = try Run.init(gpa, arena, &cli_args);
    defer run.deinit();

    return if (try run.all(arena)) 0 else 1;
}

/// How a build ended, and what it printed.
const Ended = struct {
    term: std.process.Child.Term,
    stdout: []const u8,
    stderr: []const u8,

    /// As a shell says it: a signal's number is added to 128.
    fn code(ended: *const Ended) u32 {
        return switch (ended.term) {
            .Exited => |exit_code| exit_code,
            .Signal => |signal| 128 + signal,
            .Stopped, .Unknown => unreachable, // Waited for to its end.
        };
    }
};

/// What is the same for every sample, and what they have found so far.
const Run = struct {
    gpa: std.mem.Allocator,
    cli_args: *const CLIArgs,
    cli: []const u8,
    scanner: []const u8,
    work: std.fs.Dir,
    bases: samples_list.Bases,
    environments: std.EnumArray(Way, std.process.EnvMap),
    samples: []const Sample,
    /// Where what differed is kept.
    kept_path: []const u8,

    /// Of `samples`, twice over: once for each mode.
    next: std.atomic.Value(u32) = .init(0),
    /// Held to print, and for what is below.
    mutex: std.Thread.Mutex = .{},
    compared: u32 = 0,
    different: u32 = 0,
    kinds: std.EnumSet(diagnostic.Kind) = .{},
    /// The first fault of the run itself: nothing more is begun after it.
    fault: ?anyerror = null,

    fn init(gpa: std.mem.Allocator, arena: std.mem.Allocator, cli_args: *const CLIArgs) !Run {
        const cwd = std.fs.cwd();
        const root = try cwd.realpathAlloc(arena, ".");
        var environments: std.EnumArray(Way, std.process.EnvMap) = undefined;
        for (std.enums.values(Way)) |way| {
            var environment = try std.process.getEnvMap(arena);
            try environment.put(product.env_zig, try cwd.realpathAlloc(arena, cli_args.zig));
            // No build here reaches the compiler; if one did, it would not
            // write in the caches of whoever runs this.
            const cache = try std.fs.path.join(arena, &.{ root, work_path, "cache" });
            try environment.put(product.env_cache, cache);
            try environment.put(product.env_generate_only, "1");
            try environment.put(product.env_compile_with, @tagName(way));
            environments.set(way, environment);
        }
        const git = try command_run(arena, .{
            .argv = &.{ "git", "rev-parse", "--git-path", "gates/failures" },
            .cwd = ".",
            .environment = environments.getPtrConst(.scanner),
        });
        if (git.code() != 0) return error.GitFailed;
        const failures = std.mem.trimRight(u8, git.stdout, "\n");
        var run: Run = .{
            .gpa = gpa,
            .cli_args = cli_args,
            .cli = try cwd.realpathAlloc(arena, cli_args.cli),
            .scanner = try cwd.realpathAlloc(arena, cli_args.scanner),
            .work = try cwd.openDir(work_path, .{ .iterate = true }),
            .bases = undefined,
            .environments = environments,
            .samples = try samples_list.samples_make(arena),
            .kept_path = try std.fmt.allocPrint(arena, "{s}/test-compile-{d}", .{
                failures, std.time.timestamp(),
            }),
        };
        errdefer run.work.close();

        try run.bases_make(arena);
        return run;
    }

    fn deinit(run: *Run) void {
        for (&run.bases.values) |*base| base.close();
        run.work.close();
    }

    /// What `kissly new` makes, once for each language.
    fn bases_make(run: *Run, arena: std.mem.Allocator) !void {
        const environment = run.environments.getPtrConst(.scanner);
        for (std.enums.values(samples_list.Language)) |language| {
            const name = try std.fmt.allocPrint(arena, "new-{s}", .{@tagName(language)});
            const made = try command_run(arena, .{
                .argv = &.{
                    run.cli,
                    "new",
                    try std.fmt.allocPrint(arena, "--{s}", .{@tagName(language)}),
                    name,
                },
                .cwd = work_path,
                .environment = environment,
            });
            if (made.code() != 0) return fault_say("`new`", &made);
            if (language == .ts) {
                // As `project_new` in project_tests.zig, which says why.
                const installed = try command_run(arena, .{
                    .argv = &.{ "npm", "ci", "--prefer-offline", "--no-audit", "--no-fund" },
                    .cwd = try std.fs.path.join(arena, &.{ work_path, name }),
                    .environment = environment,
                });
                if (installed.code() != 0) return fault_say("`npm ci`", &installed);
            }
            run.bases.set(language, try run.work.openDir(name, .{ .iterate = true }));
        }
    }

    fn all(run: *Run, arena: std.mem.Allocator) !bool {
        const stdout = std.io.getStdOut().writer();
        const folders_missing = try run.folders_check(arena);
        if (run.cli_args.sample) |name| {
            const chosen = for (run.samples) |*sample| {
                if (std.mem.eql(u8, sample.name, name)) break sample;
            } else {
                std.debug.print("test-compile: no sample is named {s}. They are:\n", .{name});
                for (run.samples) |sample| std.debug.print("  {s}\n", .{sample.name});
                return false;
            };
            run.samples = chosen[0..1];
        }
        // The largest is the first of the list.
        if (run.cli_args.quick and run.samples.len > 1) run.samples = run.samples[1..];

        try stdout.print("test-compile: {s} against {s}\n", .{
            @tagName(way_first), @tagName(way_second),
        });
        const damages_seen = try run.damages_check(arena, stdout);
        const jobs = @min(try std.Thread.getCpuCount(), jobs_max);
        var threads: [jobs_max]std.Thread = undefined;
        for (threads[0..jobs], 0..) |*thread, job| {
            thread.* = try std.Thread.spawn(.{}, job_run, .{ run, @as(u32, @intCast(job)) });
        }
        for (threads[0..jobs]) |thread| thread.join();
        if (run.fault) |fault| return fault;

        try stdout.print("  samples: {d}, built {d} times each way: {d} different " ++
            "or with another end than theirs\n", .{
            run.samples.len, run.compared, run.different,
        });
        if (run.different > samples_shown_max) {
            try stdout.print("  not shown: {d} more\n", .{
                run.different - samples_shown_max,
            });
        }
        const kinds_kept = run.cli_args.sample != null or try run.kinds_check(arena, stdout);
        return run.different == 0 and folders_missing == 0 and kinds_kept and damages_seen;
    }

    /// Plant each damage and see that it is seen. Before the samples: when
    /// this program is blind, what it says of them is worth nothing.
    fn damages_check(run: *Run, arena: std.mem.Allocator, writer: anytype) !bool {
        // One is left in by hand, in one sample or all.
        if (run.cli_args.damage != null or run.cli_args.sample != null) return true;
        const damages = std.enums.values(Damage);
        var seen: u32 = 0;
        for (damages) |damage| {
            const sample = for (run.samples) |*sample| {
                if (std.mem.eql(u8, sample.name, damage.sample_name())) break sample;
            } else return error.SampleOfDamageNotFound;
            var folder = try run.work.makeOpenPath("damage", .{ .iterate = true });
            defer folder.close();

            const name = "damage";
            const compared = try run.sample_compare(arena, folder, name, sample, .build, damage);
            if (damage.seen(&compared)) {
                seen += 1;
            } else {
                try writer.print("test-compile: NOT SEEN  {s}, planted in {s}. What was seen:\n", .{
                    @tagName(damage), sample.name,
                });
                try compared.print(writer);
            }
            try run.work.deleteTree("damage");
        }
        try writer.print("  planted damage seen: {d} of {d}\n", .{ seen, damages.len });
        return seen == damages.len;
    }

    fn folders_check(run: *Run, arena: std.mem.Allocator) !u32 {
        const listed = try command_run(arena, .{
            .argv = &.{ "git", "ls-files", "--cached", "--others", "--exclude-standard" },
            .cwd = ".",
            .environment = run.environments.getPtrConst(.scanner),
        });
        if (listed.code() != 0) return fault_say("`git ls-files`", &listed);
        return samples_list.folders_check(listed.stdout, run.samples, std.io.getStdErr().writer());
    }

    /// How many kinds of build error the samples reached: kept in a file,
    /// and it may only rise.
    fn kinds_check(run: *Run, arena: std.mem.Allocator, writer: anytype) !bool {
        const reached: u32 = @intCast(run.kinds.count());
        const text = try std.fs.cwd().readFileAlloc(arena, kinds_path, 4096);
        const kept = try std.fmt.parseInt(u32, std.mem.trim(u8, text, "\n"), 10);
        try writer.print("  kinds of error reached: {d} of {d} (the others: {s})\n", .{
            reached, std.enums.values(diagnostic.Kind).len, kinds_not_reached_path,
        });
        var not_reached = std.ArrayList(u8).init(arena);
        for (std.enums.values(diagnostic.Kind)) |kind| {
            if (!run.kinds.contains(kind)) try not_reached.writer().print("{s}\n", .{
                @tagName(kind),
            });
        }
        try std.fs.cwd().writeFile(.{
            .sub_path = kinds_not_reached_path,
            .data = not_reached.items,
        });
        if (reached > kept) try writer.print("  more than before: write {d} in {s}\n", .{
            reached, kinds_path,
        });
        if (reached < kept) try writer.print("  FEWER than before, {d} ({s}): a sample that " ++
            "reached one is gone, or its build stops at another\n", .{ kept, kinds_path });
        return reached >= kept;
    }

    /// One thread: a sample after another, each in this thread's folder.
    fn job_run(run: *Run, job: u32) void {
        while (true) {
            const index = run.next.fetchAdd(1, .monotonic);
            const modes = std.enums.values(Mode);
            if (index >= run.samples.len * modes.len) return;
            {
                run.mutex.lock();
                defer run.mutex.unlock();

                if (run.fault != null) return;
            }
            const sample = &run.samples[index / modes.len];
            const mode = modes[index % modes.len];
            // Scanned with one set of arguments: there is no `dev` of it.
            if (sample.scan != null and mode != .build) continue;
            run.sample_run(job, sample, mode) catch |err| {
                run.mutex.lock();
                defer run.mutex.unlock();

                std.debug.print("test-compile: {s}, as {s}: {s}\n", .{
                    sample.name, @tagName(mode), @errorName(err),
                });
                if (run.fault == null) run.fault = err;
                return;
            };
        }
    }

    fn sample_run(run: *Run, job: u32, sample: *const Sample, mode: Mode) !void {
        var arena_state = std.heap.ArenaAllocator.init(run.gpa);
        defer arena_state.deinit();

        const arena = arena_state.allocator();
        const name = try std.fmt.allocPrint(arena, "job-{d}", .{job});
        try run.work.deleteTree(name);
        var folder = try run.work.makeOpenPath(name, .{ .iterate = true });
        defer folder.close();

        const damage = run.cli_args.damage;
        const compared = try run.sample_compare(arena, folder, name, sample, mode, damage);
        const expected = end_expected(sample, &compared.a);

        run.mutex.lock();
        defer run.mutex.unlock();

        run.compared += 1;
        kinds_add(&run.kinds, compared.a.stderr);
        if (compared.same() and expected) return;
        run.different += 1;
        if (run.different > samples_shown_max) return;
        try run.difference_print(arena, folder, sample, mode, &compared);
    }

    /// The sample made in `before/`, built one way into `a/` and the other
    /// into `b/`, and the two compared.
    fn sample_compare(
        run: *Run,
        arena: std.mem.Allocator,
        folder: std.fs.Dir,
        folder_name: []const u8,
        sample: *const Sample,
        mode: Mode,
        damage: ?Damage,
    ) !Compared {
        {
            var before = try folder.makeOpenPath("before", .{ .iterate = true });
            defer before.close();

            try samples_list.prepare(arena, sample, &run.bases, before);
        }
        const a = try run.way_run(arena, folder, folder_name, "a", sample, mode, way_first);
        var b = try run.way_run(arena, folder, folder_name, "b", sample, mode, way_second);
        if (damage) |planted| {
            var built = try folder.openDir("b", .{});
            defer built.close();

            try planted.plant(arena, built, &b);
        }
        return Compared.make(arena, folder, a, b);
    }

    /// Build a copy of `before` one way, in a folder whose path is the same
    /// for both: one that gets into a file is then the same in both, and is
    /// no difference. Then it is moved to `to`.
    fn way_run(
        run: *Run,
        arena: std.mem.Allocator,
        folder: std.fs.Dir,
        folder_name: []const u8,
        to: []const u8,
        sample: *const Sample,
        mode: Mode,
        way: Way,
    ) !Ended {
        {
            var before = try folder.openDir("before", .{ .iterate = true });
            defer before.close();

            var project = try folder.makeOpenPath("p", .{});
            defer project.close();

            try tree.copy(arena, before, project, &.{});
        }
        const argv: []const []const u8 = if (sample.scan) |arguments|
            try std.mem.concat(arena, []const u8, &.{ &.{run.scanner}, arguments })
        else
            try arena.dupe([]const u8, &.{ run.cli, @tagName(mode) });
        const ended = try command_run(arena, .{
            .argv = argv,
            .cwd = try std.fs.path.join(arena, &.{ work_path, folder_name, "p" }),
            .environment = run.environments.getPtrConst(way),
        });
        try folder.rename("p", to);
        return ended;
    }

    fn difference_print(
        run: *Run,
        arena: std.mem.Allocator,
        folder: std.fs.Dir,
        sample: *const Sample,
        mode: Mode,
        compared: *const Compared,
    ) !void {
        const stdout = std.io.getStdOut().writer();
        try stdout.print("test-compile: {s}  {s}, as {s}\n  A: {s}, from nothing\n" ++
            "  B: {s}, from nothing{s}{s}\n", .{
            if (compared.same()) "WRONG END" else "DIFFERENT",
            sample.name,
            @tagName(mode),
            @tagName(way_first),
            @tagName(way_second),
            if (run.cli_args.damage == null) "" else ", then the damage ",
            if (run.cli_args.damage) |damage| @tagName(damage) else "",
        });
        try compared.print(stdout);
        if (!end_expected(sample, &compared.a)) {
            try stdout.print("  A was to end with {s}, and said:\n{s}{s}\n", .{
                if (sample.refused) |kind| @tagName(kind) else "exit code 0",
                compared.a.stdout,
                compared.a.stderr,
            });
        }
        const kept = try std.fmt.allocPrint(arena, "{s}/{d}", .{ run.kept_path, run.different });
        try std.fs.cwd().makePath(kept);
        for ([_][]const u8{ "before", "a", "b" }) |part| {
            try std.fs.cwd().makePath(try std.fs.path.join(arena, &.{ kept, part }));
            var from = try folder.openDir(part, .{ .iterate = true });
            defer from.close();

            var to = try std.fs.cwd().openDir(
                try std.fs.path.join(arena, &.{ kept, part }),
                .{},
            );
            defer to.close();

            try tree.copy(arena, from, to, &.{});
        }
        try stdout.print("  kept:  {s}/  (a/, b/, before/)\n" ++
            "  again: ./zig/zig build test-compile -- --sample={s}\n", .{ kept, sample.name });
    }
};

/// Two builds side by side.
const Compared = struct {
    a: Ended,
    b: Ended,
    files: []const Difference,
    stdout: ?Difference.Text,
    stderr: ?Difference.Text,

    fn make(arena: std.mem.Allocator, folder: std.fs.Dir, a: Ended, b: Ended) !Compared {
        var tree_a = try folder.openDir("a", .{ .iterate = true });
        defer tree_a.close();

        var tree_b = try folder.openDir("b", .{ .iterate = true });
        defer tree_b.close();

        return .{
            .a = a,
            .b = b,
            .files = try tree.compare(arena, tree_a, tree_b),
            .stdout = tree.text_difference(a.stdout, b.stdout),
            .stderr = tree.text_difference(a.stderr, b.stderr),
        };
    }

    fn same(compared: *const Compared) bool {
        if (compared.files.len > 0) return false;
        if (compared.stdout != null) return false;
        if (compared.stderr != null) return false;
        return std.meta.eql(compared.a.term, compared.b.term);
    }

    fn print(compared: *const Compared, writer: anytype) !void {
        const shown = @min(compared.files.len, files_shown_max);
        for (compared.files[0..shown]) |*difference| try difference.print(writer);
        if (compared.files.len > shown) {
            try writer.print("  and {d} more files\n", .{compared.files.len - shown});
        }
        const streams = [_]Difference{
            .{ .path = "stdout", .what = .{ .text = compared.stdout orelse undefined } },
            .{ .path = "stderr", .what = .{ .text = compared.stderr orelse undefined } },
        };
        if (compared.stdout != null) try streams[0].print(writer);
        if (compared.stderr != null) try streams[1].print(writer);
        try writer.print("  {s}exit code: {d} and {d}\n", .{
            if (compared.stdout == null and compared.stderr == null)
                "what was printed: the same    "
            else
                "",
            compared.a.code(),
            compared.b.code(),
        });
    }
};

/// Whether a build ended as its sample says it does.
fn end_expected(sample: *const Sample, ended: *const Ended) bool {
    const kind = sample.refused orelse return ended.code() == 0;
    if (ended.code() != 1) return false;
    var kinds: std.EnumSet(diagnostic.Kind) = .{};
    kinds_add(&kinds, ended.stderr);
    return kinds.contains(kind);
}

/// The kinds a build's errors are of, each written `error[<kind>]` at the
/// start of a line.
fn kinds_add(kinds: *std.EnumSet(diagnostic.Kind), stderr: []const u8) void {
    var lines = std.mem.splitScalar(u8, stderr, '\n');
    while (lines.next()) |line| {
        const head = "error[";
        if (!std.mem.startsWith(u8, line, head)) continue;
        const end = std.mem.indexOfScalar(u8, line, ']') orelse continue;
        // Another list's (`command_error.zig`) is none of these.
        const kind = std.meta.stringToEnum(diagnostic.Kind, line[head.len..end]) orelse continue;
        kinds.insert(kind);
    }
}

fn fault_say(what: []const u8, ended: *const Ended) error{CommandFailed} {
    std.debug.print("test-compile: {s} ended with {d}:\n{s}{s}\n", .{
        what, ended.code(), ended.stdout, ended.stderr,
    });
    return error.CommandFailed;
}

const Command = struct {
    argv: []const []const u8,
    cwd: []const u8,
    environment: *const std.process.EnvMap,
};

/// Run a command to its end, in a process group of its own, which is killed
/// when it passes its time: a build starts `node`, and that one others.
fn command_run(arena: std.mem.Allocator, command: Command) !Ended {
    var child = std.process.Child.init(command.argv, arena);
    child.cwd = command.cwd;
    child.env_map = command.environment;
    child.stdin_behavior = .Ignore;
    child.stdout_behavior = .Pipe;
    child.stderr_behavior = .Pipe;
    child.pgid = 0;
    try child.spawn();
    try child.waitForSpawn();
    errdefer {
        std.posix.kill(-child.id, std.posix.SIG.KILL) catch {};
        _ = child.wait() catch {};
    }

    const Streams = enum { stdout, stderr };
    var poller = std.io.poll(arena, Streams, .{
        .stdout = child.stdout.?,
        .stderr = child.stderr.?,
    });
    defer poller.deinit();

    var timer = try std.time.Timer.start();
    while (true) {
        const time_left = build_time_max_ms * std.time.ns_per_ms -| timer.read();
        if (time_left == 0) return error.BuildTookTooLong;
        if (!try poller.pollTimeout(time_left)) break;
        inline for (comptime std.enums.values(Streams)) |stream| {
            if (poller.fifo(stream).count > printed_max) return error.BuildPrintedTooMuch;
        }
    }
    return .{
        .stdout = try arena.dupe(u8, poller.fifo(.stdout).readableSlice(0)),
        .stderr = try arena.dupe(u8, poller.fifo(.stderr).readableSlice(0)),
        .term = try child.wait(),
    };
}
