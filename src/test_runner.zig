//! The root of every test program: Zig 0.14.1's own runner
//! (`zig/lib/compiler/test_runner.zig`), with four things of ours, each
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
//!     is read is that failure (`framework/marks.zig`).
//!
//! Left out of Zig's: the coverage-guided fuzzing of `std.testing.fuzz`,
//! which no test uses (the fuzzers are programs of their own,
//! `fuzz_tests.zig`), and what is for compiler backends and SPIR-V that
//! this repository is not built with.
const builtin = @import("builtin");

const std = @import("std");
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

/// Set by what a test may leave behind when it fails and the next test
/// is not to find: `framework/marks.zig` (ours).
pub var after_failure: ?*const fn () void = null;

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

/// Run one test, bounded and with its name at hand (ours).
fn test_run(test_fn: std.builtin.TestFn) anyerror!void {
    @disableInstrumentation();
    const build = "./zig/zig build ";
    stdx.panic_bounded.doing_set("in the test '{s}', seed 0x{x}; again: {s}{s} --seed{s}0x{x}", .{
        test_fn.name,
        testing.random_seed,
        if (step_name.len > 0) build else "this program",
        step_name,
        if (step_name.len > 0) " " else "=",
        testing.random_seed,
    });
    stdx.panic_bounded.limit_start(time_limit_s);
    defer stdx.panic_bounded.limit_stop();

    errdefer if (after_failure) |clear| clear();

    return test_fn.func();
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

                for (test_fns, names, expected_panic_msgs) |test_fn, *name, *expected_panic_msg| {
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
                const test_fn = builtin.test_functions[index];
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
