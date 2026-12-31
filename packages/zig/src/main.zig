//! The program that runs a project's Zig actions beside its server.
//! Working, not official: it answers over a pipe, which `replay` and
//! `check` use, and does not serve a server yet.

const std = @import("std");
const adapter = @import("adapter");
const stdx = @import("stdx");

const Adapter = adapter.AdapterType(@import("actions").actions);

/// A panic is plain death: its words and its stack on standard error, no
/// answer sent, and the server fails the CALL the process held.
pub const panic = stdx.panic_bounded.panic;

pub fn main() u8 {
    stdx.panic_bounded.faults_install();
    var args = std.process.args();
    _ = args.skip();
    const command = args.next() orelse "";
    if (!std.mem.eql(u8, command, "replay") or args.next() != null) {
        std.debug.print("usage: <this program> replay\n" ++
            "It answers CALLs over a pipe. Serving a server is not built in the Zig " ++
            "sidecar.\n", .{});
        return 2;
    }
    const name = adapter.replay_pipe.answers_variable;
    const number = std.posix.getenv(name) orelse "";
    // Below 3 are the input and the two the developer reads.
    const answers = std.fmt.parseInt(u31, number, 10) catch 0;
    if (answers < 3) {
        std.debug.print("replay: {s} is `{s}`: it names the file descriptor answers go to\n", .{
            name, number,
        });
        return 2;
    }
    adapter.replay_pipe.serve(Adapter, std.io.getStdIn(), .{ .handle = answers }) catch |err|
        switch (err) {
            // Said where it was found.
            error.InputMalformed, error.PipeBroken => return 1,
        };
    return 0;
}
