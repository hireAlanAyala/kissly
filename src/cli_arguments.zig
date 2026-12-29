//! The commands of the `tiger-web` CLI (`cli.zig`) and the flags each
//! takes: the structs `stdx.flags` parses the command line into, the
//! text `--help` prints, whole and for each command, and the names of the
//! server's commands the CLI passes on. In a file of their own so that the reference page of
//! the command line (`reference.zig`, written to
//! docs/guide/reference-cli.md) is made from these definitions and not
//! from a copy of them.

const toolchain = @import("toolchain.zig");

pub const CLIArgs = union(enum) {
    new: NewArgs,
    build: BuildArgs,
    dev: DevArgs,
    check: CheckArgs,

    pub const help = "Usage:\n" ++
        NewArgs.usage ++ BuildArgs.usage ++ DevArgs.usage ++ CheckArgs.usage ++
        \\
        \\  Each works in the whole project: from the folder that has .tigerweb, found
        \\  from the current one upward. The project's actions are in its src/.
        \\
        \\  In a project that has been built, the commands of its server
        \\  (tigerweb/bin/tiger-web), which this program passes on to it:
        \\  tiger-web create | start | trace | schema | backup | restore | failures |
        \\            replay | benchmark                   [their own arguments]
        \\  `failures` only reads: with no build, it goes to the server `dev` runs, and
        \\  that of a failed test's record (tigerweb/check/runs/) to the program that ran
        \\  it. `replay` builds first, so that it runs the source as it is now, and leaves
        \\  tigerweb/bin/tiger-web as it is. It runs the handlers with the TypeScript
        \\  SDK's command unless given --handlers=<command>.
        \\
        \\  tiger-web <command> --help says more of one command.
        \\  tiger-web --version says which this is, and the commit it was made from.
        \\
    ;
};

pub const NewArgs = struct {
    const usage =
        \\  tiger-web new --ts <name>                      Scaffold a TypeScript project
        \\
    ;
    pub const help = "Usage:\n" ++ usage ++ "\n" ++
        \\  <name> is the folder to make, and the project's name. The files are the
        \\  project's own from then on: nothing writes them again.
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
    const usage =
        \\  tiger-web build [--check] [--cpu=native]
        \\                                                 Scan, generate, compile the server
        \\
    ;
    pub const help = "Usage:\n" ++ usage ++
        \\
        \\    --check              Fail if the build would add an action to
        \\                         operations.json, whose numbers are kept in the
        \\                         data: for CI, so that they are reviewed
        \\    --cpu=native         Compile for this machine's processor, for a server
        \\                         that is built where it runs. Otherwise, for
        \\                         every machine of its kind (baseline)
        \\
        \\  The server is tigerweb/bin/tiger-web. Exit 0: built; 1: refused, and why
        \\  is said.
        \\
    ;

    /// Fail if the build would add to the operation registry
    /// (operations.json). For CI: the registry assigns the numbers
    /// stored in the write-ahead log, so a change to it must arrive as a
    /// committed, reviewed diff.
    check: bool = false,
    /// The CPU the server is compiled for. `baseline`: every machine of
    /// this architecture runs it. `native`: this machine's CPU, for a
    /// server built where it runs.
    cpu: toolchain.Cpu = .baseline,
};

pub const DevArgs = struct {
    const usage =
        \\  tiger-web dev [--address=<ip>] [--port=N] [--timeout=N]
        \\                                                 Build + server + sidecar + watch + reload
        \\
    ;
    pub const help = "Usage:\n" ++ usage ++
        \\
        \\    --address=<ip>       The address to listen on. Otherwise 127.0.0.1, which
        \\                         only this machine reaches. 0.0.0.0: every address,
        \\                         for a phone on your network, or in a container
        \\    --port=N             The port to listen on. Otherwise a free one is
        \\                         picked, and the address is printed
        \\    --timeout=N          Stop after N seconds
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
    const usage =
        \\  tiger-web check [--keep=<file>] [tests/<name>.test ...]
        \\                                                 Play the project's tests, tests/*.test,
        \\                                                 or the ones named, against its handlers
        \\                                                 and a database, in the simulated server.
        \\                                                 Exit 0: all passed; 1: one failed, or
        \\                                                 audit.txt waits for you; 2: one was
        \\                                                 refused, or there is none
        \\
    ;
    /// What the guide leans on (`docs/guide/testing.md` and the pages
    /// beside it): the order of a run, where each kind of line goes, the
    /// exit codes and the line for CI are said here and on no page.
    pub const help =
        \\Usage:
        \\  tiger-web check [tests/<name>.test ...]
        \\  tiger-web check --keep=tests/kept/<NNNN>_<name>.sql tests/<name>.test
        \\
        \\  Plays the project's tests against its handlers and a database of
        \\  their own, in a simulated server, and runs the tests of its
        \\  functions.
        \\
        \\  With no test named, in this order:
        \\    every test of tests/*.test
        \\    audit.txt: the project's rules, and what reached each. Commit it
        \\    the tests it found before, that you have not kept
        \\        (tigerweb/check/found/: keep one with mv to tests/)
        \\    6,400 requests of its own. A mistake is kept as a test
        \\  All but the first only when every test passed.
        \\  Then, whatever came of these:
        \\    the tests of functions: unit_tests in .tigerweb, a command. It
        \\        has 5 minutes; of a failure, the last 16 KiB are shown
        \\  With tests named, only those are played: audit.txt is left alone,
        \\  and the tests of functions are not run, which is said.
        \\
        \\  --keep=<file>  With one test named: when it passed, write the rows it
        \\                 left as INSERTs, for a later test to begin from
        \\                 (`from kept/<NNNN>_<name>.sql`). NNNN is the newest
        \\                 migration's number. Never written over a file, nor
        \\                 while a worker still runs
        \\
        \\  Results, failures and the notes on tests: standard output. A refused
        \\  test, and what is said of audit.txt: standard error. A refused test
        \\  does not stop the others.
        \\  The same code and tests give the same output. What your handlers
        \\  print is not shown: tiger-web dev shows it.
        \\
        \\  Exit 0  every test of both kinds passed, and no request of its own
        \\          went wrong
        \\       1  a test or a request of its own failed, the build refused
        \\          the project, or audit.txt waits for you:
        \\          grep "NOT ACCEPTED" audit.txt
        \\       2  a test was refused (error[...]), or there is none
        \\
        \\  In CI:  tiger-web check && git diff --exit-code audit.txt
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

/// The commands of a project's server (`src/main.zig`, `CLIArgs`).
pub const server_commands = [_][]const u8{
    "create",
    "start",
    "trace",
    "schema",
    "backup",
    "restore",
    "failures",
    "replay",
    "benchmark",
};

/// The commands that are the same from either of the project's servers:
/// they read, copy or delete files a server left. A project that has only
/// been run with `dev` has only the Debug one. The others run or measure
/// as the server that ships, and take only that one.
pub const server_commands_either = [_][]const u8{
    "schema", "backup", "restore", "failures", "replay",
};
