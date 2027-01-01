//! The root of every test program: Zig 0.14.1's own runner
//! (`zig/lib/compiler/test_runner.zig`), with seven things of ours, each
//! marked "(ours)" where it is. `test_add` in `build.zig` gives it to
//! every test program.
//!
//!   - A panic or a fault stops the program (`stdx/panic.zig`). Zig's own
//!     handler can write a trace without end on aarch64 Linux, and a
//!     test that failed held CI's job there for hours, twice.
//!   - It says the test and the seed: `zig build` gives each run a new
//!     one, and holds back what a test program writes until it ends.
//!     (The build says the seed first, `seed_say`, for a program that is
//!     killed.)
//!   - A test has a time limit, kept by the kernel: a loop that never
//!     ends and a wait that nothing answers fail like any other.
//!   - The coverage mark a failed test left set is cleared, so that what
//!     is read is that failure (`dte/marks.zig`).
//!   - A harness can fail a test after it has ended (`after_test`).
//!   - One program can be run as several processes that share its tests
//!     (`--shared=`): each takes the next one nobody has, and writes
//!     down what it ran, for the build to check (`test_shared` in
//!     `build.zig`). And they can be given one part of the tests
//!     (`--part=2/3`), the rest being for other machines.
//!   - The tests a file names are run first (`--longest=`), so that no
//!     long one is begun when the others are done, and the parts take
//!     about as long as each other.
//!
//! Left out of Zig's: the coverage-guided fuzzing of `std.testing.fuzz`,
//! which no test uses (the fuzzers are programs of their own,
//! `fuzz_tests.zig`), and what is for compiler backends and SPIR-V that
//! this repository is not built with.
const builtin = @import("builtin");

const std = @import("std");
const assert = std.debug.assert;
const testing = std.testing;
const stdx = @import("stdx");

/// (ours)
pub const panic = stdx.panic_bounded.panic;

/// How long one test may take, in seconds, when the build gives it no
/// other (`--time-limit-s=`). The slowest test, the simulation's
/// `PRNG fuzz`, takes 43 s in Debug on a busy workstation, and the next
/// 2 s (2026-12-26). A bound for what does not end, not a budget: far
/// above that, for a machine that is slow, and still minutes (ours).
const time_limit_default_s = 5 * 60;

/// What a panic is given to be written. The server's five seconds are for
/// a server that holds its port meanwhile; a test program holds nothing,
/// and reading its debug information takes longer (ours).
const panic_write_max_s = 60;

var time_limit_s: u32 = time_limit_default_s;

/// The `zig build` step that runs this program (`--step=`), for the
/// command that runs it again (ours).
var step_name: []const u8 = "";
var step_buffer: [64]u8 = undefined;

/// The directory in which the processes that share this program's tests
/// take them, and this process's record there of those it ran. Null for
/// a program that runs all of its own (ours).
var shared_dir: ?std.fs.Dir = null;
var shared_record: std.fs.File = undefined;

/// The tests this program is for: the others are another machine's (ours).
var part: stdx.Part = .whole;

/// The tests by their number in `builtin.test_functions`, in the order the
/// build is told of them: the program's own but for `--longest=` (ours).
var order: []u32 = &.{};

/// Set by what a test may leave behind when it fails and the next test
/// is not to find: `dte/marks.zig` (ours).
pub var after_failure: ?*const fn () void = null;

/// Set by a harness that judges something once a test has ended, where
/// nothing can be returned as it happens (a server stopped in a `defer`):
/// `dte/testing/bridge_log.zig`. Asked after every test; its error is the
/// test's, when the test had none of its own (ours).
pub var after_test: ?*const fn () anyerror!void = null;

pub const std_options: std.Options = .{
    .logFn = log,
};

var log_err_count: usize = 0;
var fba_buffer: [8192]u8 = undefined;
var fba = std.heap.FixedBufferAllocator.init(&fba_buffer);

pub fn main() void {
    @disableInstrumentation();
    stdx.panic_bounded.faults_install();
    stdx.panic_bounded.write_max_tests_s = panic_write_max_s;

    const args = std.process.argsAlloc(fba.allocator()) catch
        @panic("unable to parse command line args");

    var listen = false;
    order = std.heap.page_allocator.alloc(u32, builtin.test_functions.len) catch
        @panic("out of memory");
    for (order, 0..) |*index, at| index.* = @intCast(at);

    for (args[1..]) |arg| {
        if (std.mem.eql(u8, arg, "--listen=-")) {
            listen = true;
        } else if (std.mem.startsWith(u8, arg, "--seed=")) {
            testing.random_seed = std.fmt.parseUnsigned(u32, arg["--seed=".len..], 0) catch
                @panic("unable to parse --seed command line argument");
        } else if (std.mem.startsWith(u8, arg, "--cache-dir")) {
            // The build gives it, for the fuzzing left out.
        } else if (std.mem.startsWith(u8, arg, "--time-limit-s=")) {
            time_limit_s = std.fmt.parseUnsigned(u32, arg["--time-limit-s=".len..], 10) catch
                @panic("unable to parse --time-limit-s command line argument");
            if (time_limit_s == 0) @panic("--time-limit-s: at least 1");
        } else if (std.mem.startsWith(u8, arg, "--step=")) {
            step_name = std.fmt.bufPrint(&step_buffer, "{s}", .{arg["--step=".len..]}) catch
                @panic("--step: too long");
        } else if (std.mem.startsWith(u8, arg, "--shared=")) {
            shared_open(arg["--shared=".len..]) catch
                @panic("--shared: the record could not be made");
        } else if (std.mem.startsWith(u8, arg, "--part=")) {
            part = stdx.Part.parse(arg["--part=".len..]) orelse
                @panic("--part: a number and how many, as 2/3");
        } else if (std.mem.startsWith(u8, arg, "--longest=")) {
            order_longest(arg["--longest=".len..]) catch
                @panic("--longest: the file of names could not be read");
        } else {
            @panic("unrecognized command line argument");
        }
    }

    fba.reset();
    // Started by hand, or by `scripts -- seeds`: nobody else says it.
    if (!listen) std.debug.print("seed 0x{x}\n", .{testing.random_seed});
    if (listen) {
        return mainServer() catch @panic("internal test runner failure");
    } else {
        return mainTerminal();
    }
}

/// Begin the record at `path` with how many tests the program has. The
/// first process to come makes the directory it is in (ours).
fn shared_open(path: []const u8) !void {
    assert(shared_dir == null);
    const dir_path = std.fs.path.dirname(path) orelse return error.NoDirectory;
    shared_dir = try std.fs.cwd().makeOpenPath(dir_path, .{});
    shared_record = try shared_dir.?.createFile(std.fs.path.basename(path), .{
        .exclusive = true,
    });
    try shared_record.writer().print("{d} tests\n", .{builtin.test_functions.len});
}

/// Put the tests that the file at `path` names, one on a line, before the
/// others, as it has them. A name this program does not have is passed
/// over: it may be compiled with a part of its tests (`--test-filter`).
/// That each is some test's is tidy's to say ("tidy longest tests")
/// (ours).
fn order_longest(path: []const u8) !void {
    const text = try std.fs.cwd().readFileAlloc(std.heap.page_allocator, path, 64 * 1024);
    var placed: usize = 0;
    var lines = std.mem.tokenizeScalar(u8, text, '\n');
    while (lines.next()) |name| {
        for (order[placed..], placed..) |index, at| {
            if (!std.mem.eql(u8, builtin.test_functions[index].name, name)) continue;
            std.mem.rotate(u32, order[placed .. at + 1], at - placed);
            placed += 1;
            break;
        }
    }
}

/// Whether test `index` is this process's to run: it is the first to make
/// the file of its number, which the file system lets one do (ours).
fn shared_take(index: u32) !bool {
    const dir = shared_dir orelse return true;
    var name_buffer: [32]u8 = undefined;
    const name = try std.fmt.bufPrint(&name_buffer, "test-{d}", .{index});
    const file = dir.createFile(name, .{ .exclusive = true }) catch |err| switch (err) {
        error.PathAlreadyExists => return false,
        else => return err,
    };
    file.close();
    return true;
}

/// Run one test, bounded and with its name at hand (ours).
fn test_run(test_fn: std.builtin.TestFn) anyerror!void {
    @disableInstrumentation();
    const build = "./zig/zig build ";
    // A step whose tests are shared is a long one, and can be given one
    // test's name (`test_shared` in `build.zig`).
    var one_buffer: [512]u8 = undefined;
    const one = if (shared_dir == null) "" else std.fmt.bufPrint(
        &one_buffer,
        " -D{s}-filter=\"{s}\"",
        .{ step_name, test_fn.name },
    ) catch "";
    stdx.panic_bounded.doing_set("in the test '{s}', seed 0x{x}; " ++
        "again: {s}{s}{s} --seed{s}0x{x}", .{
        test_fn.name,
        testing.random_seed,
        if (step_name.len > 0) build else "this program",
        step_name,
        one,
        if (step_name.len > 0) " " else "=",
        testing.random_seed,
    });
    stdx.panic_bounded.limit_start(time_limit_s);
    defer stdx.panic_bounded.limit_stop();

    errdefer if (after_failure) |clear| clear();

    const result = test_fn.func();
    const after: anyerror!void = if (after_test) |check| check() else {};
    try result;
    return after;
}

fn mainServer() !void {
    @disableInstrumentation();
    var server = try std.zig.Server.init(.{
        .gpa = fba.allocator(),
        .in = std.io.getStdIn(),
        .out = std.io.getStdOut(),
        .zig_version = builtin.zig_version_string,
    });
    defer server.deinit();

    while (true) {
        const hdr = try server.receiveMessage();
        switch (hdr.tag) {
            .exit => {
                return std.process.exit(0);
            },
            .query_test_metadata => {
                testing.allocator_instance = .{};
                defer if (testing.allocator_instance.deinit() == .leak) {
                    @panic("internal test runner memory leak");
                };

                var string_bytes: std.ArrayListUnmanaged(u8) = .empty;
                defer string_bytes.deinit(testing.allocator);

                try string_bytes.append(testing.allocator, 0); // Reserve 0 for null.

                const test_fns = builtin.test_functions;
                const names = try testing.allocator.alloc(u32, test_fns.len);
                defer testing.allocator.free(names);

                const expected_panic_msgs = try testing.allocator.alloc(u32, test_fns.len);
                defer testing.allocator.free(expected_panic_msgs);

                for (order, names, expected_panic_msgs) |at, *name, *expected_panic_msg| {
                    const test_fn = test_fns[at];
                    name.* = @as(u32, @intCast(string_bytes.items.len));
                    try string_bytes.ensureUnusedCapacity(testing.allocator, test_fn.name.len + 1);
                    string_bytes.appendSliceAssumeCapacity(test_fn.name);
                    string_bytes.appendAssumeCapacity(0);
                    expected_panic_msg.* = 0;
                }

                try server.serveTestMetadata(.{
                    .names = names,
                    .expected_panic_msgs = expected_panic_msgs,
                    .string_bytes = string_bytes.items,
                });
            },

            .run_test => {
                testing.allocator_instance = .{};
                log_err_count = 0;
                const index = try server.receiveBody_u32();
                // Another machine's, or another process has it: to the
                // build, skipped here (ours).
                if (!part.holds(index) or !try shared_take(index)) {
                    try server.serveTestResults(.{ .index = index, .flags = .{
                        .fail = false,
                        .skip = true,
                        .leak = false,
                        .fuzz = false,
                        .log_err_count = 0,
                    } });
                    continue;
                }
                var timer = try std.time.Timer.start();
                const test_fn = builtin.test_functions[order[index]];
                var fail = false;
                var skip = false;
                test_run(test_fn) catch |err| switch (err) {
                    error.SkipZigTest => skip = true,
                    else => {
                        fail = true;
                        if (@errorReturnTrace()) |trace| {
                            std.debug.dumpStackTrace(trace.*);
                        }
                    },
                };

                const leak = testing.allocator_instance.deinit() == .leak;
                if (shared_dir != null) {
                    try shared_record.writer().print("{d} {d} {s} {s}\n", .{
                        index,
                        @divFloor(timer.read(), std.time.ns_per_ms),
                        if (skip) "skipped" else "ran",
                        test_fn.name,
                    });
                }
                try server.serveTestResults(.{
                    .index = index,
                    .flags = .{
                        .fail = fail,
                        .skip = skip,
                        .leak = leak,
                        .fuzz = false,
                        .log_err_count = std.math.lossyCast(
                            @FieldType(std.zig.Server.Message.TestResults.Flags, "log_err_count"),
                            log_err_count,
                        ),
                    },
                });
            },
            else => {
                std.debug.print("unsupported message: {x}\n", .{@intFromEnum(hdr.tag)});
                std.process.exit(1);
            },
        }
    }
}

fn mainTerminal() void {
    @disableInstrumentation();
    // The build's to ask for, and to check afterwards (ours).
    if (shared_dir != null) @panic("--shared: only with --listen=-");
    const test_fn_list = builtin.test_functions;
    var ok_count: usize = 0;
    var skip_count: usize = 0;
    var fail_count: usize = 0;
    const root_node = std.Progress.start(.{
        .root_name = "Test",
        .estimated_total_items = test_fn_list.len,
    });
    const have_tty = std.io.getStdErr().isTty();

    var leaks: usize = 0;
    for (test_fn_list, 0..) |test_fn, i| {
        // Another process's (ours): `scripts/coverage.zig` starts them all.
        if (!part.holds(i)) continue;
        testing.allocator_instance = .{};
        defer {
            if (testing.allocator_instance.deinit() == .leak) {
                leaks += 1;
            }
        }

        testing.log_level = .warn;

        const test_node = root_node.start(test_fn.name, 0);
        if (!have_tty) {
            std.debug.print("{d}/{d} {s}...", .{ i + 1, test_fn_list.len, test_fn.name });
        }
        if (test_run(test_fn)) |_| {
            ok_count += 1;
            test_node.end();
            if (!have_tty) std.debug.print("OK\n", .{});
        } else |err| switch (err) {
            error.SkipZigTest => {
                skip_count += 1;
                if (have_tty) {
                    std.debug.print("{d}/{d} {s}...SKIP\n", .{
                        i + 1, test_fn_list.len, test_fn.name,
                    });
                } else {
                    std.debug.print("SKIP\n", .{});
                }
                test_node.end();
            },
            else => {
                fail_count += 1;
                if (have_tty) {
                    std.debug.print("{d}/{d} {s}...FAIL ({s})\n", .{
                        i + 1, test_fn_list.len, test_fn.name, @errorName(err),
                    });
                } else {
                    std.debug.print("FAIL ({s})\n", .{@errorName(err)});
                }
                if (@errorReturnTrace()) |trace| {
                    std.debug.dumpStackTrace(trace.*);
                }
                test_node.end();
            },
        }
    }
    root_node.end();
    if (ok_count == test_fn_list.len) {
        std.debug.print("All {d} tests passed.\n", .{ok_count});
    } else {
        std.debug.print("{d} passed; {d} skipped; {d} failed.\n", .{
            ok_count, skip_count, fail_count,
        });
    }
    if (log_err_count != 0) {
        std.debug.print("{d} errors were logged.\n", .{log_err_count});
    }
    if (leaks != 0) {
        std.debug.print("{d} tests leaked memory.\n", .{leaks});
    }
    if (leaks != 0 or log_err_count != 0 or fail_count != 0) {
        std.process.exit(1);
    }
}

pub fn log(
    comptime message_level: std.log.Level,
    comptime scope: @Type(.enum_literal),
    comptime format: []const u8,
    args: anytype,
) void {
    @disableInstrumentation();
    if (@intFromEnum(message_level) <= @intFromEnum(std.log.Level.err)) {
        log_err_count +|= 1;
    }
    if (@intFromEnum(message_level) <= @intFromEnum(testing.log_level)) {
        std.debug.print(
            "[" ++ @tagName(scope) ++ "] (" ++ @tagName(message_level) ++ "): " ++ format ++ "\n",
            args,
        );
    }
}
