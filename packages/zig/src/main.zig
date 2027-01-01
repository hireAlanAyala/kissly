//! The program that runs a project's Zig actions beside its server.
//! Working, not official. `serve` answers a running server's CALLs, and
//! `replay` those of a pipe, which `kissly replay` and `kissly check` use.
//! `worker-run` runs a worker's own code for `kissly check`.

const std = @import("std");
const adapter = @import("adapter");
const serve = @import("serve.zig").serve;
const stdx = @import("stdx");

const Adapter = adapter.AdapterType(@import("actions").actions);
const Runner = adapter.worker.RunnerType(@import("actions").actions);

/// A panic is plain death: its words and its stack on standard error, no
/// answer sent, and the server fails the CALL the process held.
pub const panic = stdx.panic_bounded.panic;

pub fn main() u8 {
    stdx.panic_bounded.faults_install();
    var args = std.process.args();
    _ = args.skip();
    const command = args.next() orelse "";
    const alone = args.next() == null;
    if (alone and std.mem.eql(u8, command, "serve")) return serve(Adapter, Runner);
    if (alone and std.mem.eql(u8, command, "replay")) return replay();
    if (alone and std.mem.eql(u8, command, "worker-run")) return worker_run();
    std.debug.print("usage: <this program> serve | replay | worker-run\n" ++
        "serve answers the server that started it, replay the CALLs of a pipe,\n" ++
        "worker-run the runs `kissly check` asks for.\n", .{});
    return 2;
}

/// The descriptor a variable names, which answers go to. Below 3 are the
/// input and the two the developer reads.
fn answers_of(command: []const u8, name: []const u8) ?std.fs.File {
    const number = std.posix.getenv(name) orelse "";
    const answers = std.fmt.parseInt(u31, number, 10) catch 0;
    if (answers >= 3) return .{ .handle = answers };
    std.debug.print("{s}: {s} is `{s}`: it names the file descriptor answers go to\n", .{
        command, name, number,
    });
    return null;
}

fn worker_run() u8 {
    const answers = answers_of("worker-run", adapter.worker_run.answers_variable) orelse return 2;
    adapter.worker_run.serve(Runner, std.io.getStdIn(), answers) catch |err| switch (err) {
        // Said where it was found.
        error.InputMalformed, error.PipeBroken => return 1,
        // A panic, which said itself: plain death, of this process too.
        error.RunDied => return 1,
    };
    return 0;
}

fn replay() u8 {
    const answers = answers_of("replay", adapter.replay_pipe.answers_variable) orelse return 2;
    adapter.replay_pipe.serve(Adapter, std.io.getStdIn(), answers) catch |err| switch (err) {
        // Said where it was found.
        error.InputMalformed, error.PipeBroken => return 1,
    };
    return 0;
}
