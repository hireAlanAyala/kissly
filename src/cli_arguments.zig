//! The commands of the `tiger-web` CLI (`cli.zig`) and the flags each
//! takes: the structs `stdx.flags` parses the command line into and the
//! text `tiger-web <command> --help` prints. In a file of their own so
//! that the reference page of the command line (`reference.zig`, written
//! to docs/guide/reference-cli.md) is made from these definitions and not
//! from a copy of them. The order each help is in: `server_arguments.zig`.

const std = @import("std");

const commands = @import("commands.zig");
const server_arguments = @import("server_arguments.zig");
const toolchain = @import("toolchain.zig");

pub const CLIArgs = union(enum) {
    new: NewArgs,
    build: BuildArgs,
    dev: DevArgs,
    check: CheckArgs,

    /// Every command there is to type, the server's too.
    pub const help = commands.main_help(std.meta.fieldNames(CLIArgs) ++ server_commands);
};

pub const NewArgs = struct {
    pub const help =
        \\tiger-web new: make a project
        \\
        \\Usage:
        \\  tiger-web new --ts <name>
        \\
        \\Example:
        \\  tiger-web new --ts my-app
        \\
        \\Always given:
        \\  --ts                The language of its actions: TypeScript
        \\  <name>              The folder to make, and the project's name
        \\
        \\The files are the project's own from then on: nothing writes them again.
        \\
        \\Exit 0: made. 1: refused, and nothing was made.
        \\Guide: tigerweb/guide/your-first-app.md, in the project
        \\
    ;

    ts: bool = false,
    // go: bool = false,  // future
    // py: bool = false,  // future
    /// Positional: project name
    @"--": void,
    name: []const u8,
};

pub const BuildArgs = struct {
    pub const help =
        \\tiger-web build: build the server you ship, tigerweb/bin/tiger-web
        \\
        \\Usage:
        \\  tiger-web build [options]
        \\
        \\Example:
        \\  tiger-web build
        \\
        \\Options:
        \\  --locked            Refuse to build when operations.json would change: it
        \\                      keeps each action's number, which is in the saved data.
        \\                      For CI, so that a new number is read before it is used
        \\  --cpu=<kind>        baseline: runs on every machine of this one's kind.
        \\                      native: made for this machine's processor, for a server
        \\                      built where it runs (baseline)
        \\
        \\Exit 0: built. 1: refused, and why is said. The server built before is left.
        \\Guide: tigerweb/guide/build-dev-deploy.md
        \\
    ;

    /// Refuse when the build would add to the operation registry
    /// (operations.json). For CI: the registry assigns the numbers
    /// stored in the write-ahead log, so a change to it must arrive as a
    /// committed, reviewed diff.
    locked: bool = false,
    /// The CPU the server is compiled for. `baseline`: every machine of
    /// this architecture runs it. `native`: this machine's CPU, for a
    /// server built where it runs.
    cpu: toolchain.Cpu = .baseline,
};

pub const DevArgs = struct {
    pub const help =
        \\tiger-web dev: run the project while you write it: it builds at each save
        \\
        \\Usage:
        \\  tiger-web dev [options]
        \\
        \\Example:
        \\  tiger-web dev --port=3000
        \\
        \\Options:
        \\  --port=<n>          The port (a free one, which is said)
        \\  --address=<ip>      Where it listens (127.0.0.1, which only this machine
        \\                      reaches). For a phone on your network, or in a
        \\                      container: 0.0.0.0
        \\  --timeout=<n>       Stop after so many seconds (0: never)
        \\
        \\Its data is there to be thrown away: `tiger-web reset` deletes it.
        \\
        \\Exit 0: it was stopped, or its time was over. 1: refused, or its server ended,
        \\and why is said.
        \\Guide: tigerweb/guide/build-dev-deploy.md
        \\
    ;

    /// As `start`'s (`start_address.zig`).
    address: ?[]const u8 = null,
    /// Server port (0 = random).
    port: u16 = 0,
    /// Exit after this many seconds (for CI/testing). 0 = run forever.
    timeout: u32 = 0,
};

pub const CheckArgs = struct {
    /// What the guide leans on (`docs/guide/testing.md` and the pages
    /// beside it): the order of a run, where each kind of line goes, the
    /// exit codes and the line for CI are said here and on no page.
    pub const help =
        \\tiger-web check: test the project: its tests, then requests of its own
        \\
        \\Usage:
        \\  tiger-web check [tests/<name>.test ...]
        \\  tiger-web check --keep=tests/kept/<NNNN>_<name>.sql tests/<name>.test
        \\
        \\Example:
        \\  tiger-web check
        \\
        \\With no test named, in this order:
        \\  every test of tests/*.test
        \\  audit.txt: the project's rules, and what reached each. Commit it
        \\  the tests it found before, that you have not kept
        \\      (tigerweb/check/found/: keep one with mv to tests/)
        \\  6,400 requests of its own. A mistake is kept as a test
        \\  the tests of your functions, by the command unit_tests of .tigerweb: 5 minutes
        \\The three in the middle only when every test passed. With tests named, only
        \\those are played, on data made for them, and audit.txt is left alone.
        \\
        \\Options:
        \\  --keep=<file>       With one test named that passed: write the rows it left,
        \\                      for a test to begin from (`from kept/<NNNN>_<name>.sql`).
        \\                      NNNN is the newest migration's number. Never over a
        \\                      file that is there, nor while a worker still runs
        \\
        \\Results, failures and the notes on tests: standard output. A refused test, and
        \\what is said of audit.txt: standard error. A refused test does not stop the
        \\others. The same code and tests give the same output. What your actions print
        \\is not shown: tiger-web dev shows it.
        \\
        \\In CI:
        \\  tiger-web check && git diff --exit-code audit.txt
        \\
        \\Exit 0: every test passed, of both kinds, and no request of its own went wrong.
        \\     1: a test or a request of its own failed, the build refused the project,
        \\        or audit.txt waits for you: grep "NOT ACCEPTED" audit.txt
        \\     2: a test was refused (error[...]), or there is none.
        \\Guide: tigerweb/guide/testing.md
        \\
    ;

    /// Where the rows the one test named left are written
    /// (`check_kept.zig`): read by `cli.zig` (`check_arguments`).
    keep: ?[]const u8 = null,
    @"--": void,
    /// The tests to play, any number of them: read by `cli.zig`
    /// (`check_arguments`), as `stdx.flags` has no list.
    tests: ?[]const u8 = null,
};

/// The commands of a project's server, which the CLI passes on to it.
pub const server_commands = std.meta.fieldNames(server_arguments.Command);

/// The commands that are the same from either of the project's servers:
/// they read, copy or delete files a server left. A project that has only
/// been run with `dev` has only the Debug one. The others run or measure
/// as the server that ships, and take only that one.
pub const server_commands_either = [_][]const u8{
    "reset", "backup", "restore", "failures", "replay",
};
