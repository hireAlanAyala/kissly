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
        NewArgs.usage ++ BuildArgs.usage ++ DevArgs.usage ++ CheckArgs.usage ++ path_help ++
        \\
        \\  In a project that has been built, the commands of its server
        \\  (tigerweb/bin/tiger-web), which this program passes on to it:
        \\  tiger-web create | start | trace | schema | backup | restore | failures |
        \\            replay | benchmark                   [their own arguments]
        \\  `failures` and `replay` only read: with no build, they go to the server
        \\  `dev` runs, and those of a failed test's record (tigerweb/check/runs/) to
        \\  the program that ran it. `replay` runs the handlers with the TypeScript SDK's
        \\  command unless given --handlers=<command>.
        \\
        \\  tiger-web <command> --help says more of one command.
        \\
    ;
};

const path_help =
    \\  <path> is the folder of the project's actions: when not given, src/ or
    \\  handlers/, whichever the project has.
    \\
;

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
        \\  tiger-web build [--check] [--cpu=native] [<path>]
        \\                                                 Scan, generate, compile the server
        \\
    ;
    pub const help = "Usage:\n" ++ usage ++ path_help ++
        \\
        \\    --check              Fail if the build would add an action to
        \\                         tigerweb/operations.json, whose numbers are kept
        \\                         in the data: for CI, so that they are reviewed
        \\    --cpu=native         Compile for this machine's processor, for a server
        \\                         that is built where it runs. Otherwise, for
        \\                         every machine of its kind (baseline)
        \\
        \\  The server is tigerweb/bin/tiger-web. Exit 0: built; 1: refused, and why
        \\  is said.
        \\
    ;

    /// Fail if the build would add to the operation registry
    /// (tigerweb/operations.json). For CI: the registry assigns the numbers
    /// stored in the write-ahead log, so a change to it must arrive as a
    /// committed, reviewed diff.
    check: bool = false,
    /// The CPU the server is compiled for. `baseline`: every machine of
    /// this architecture runs it. `native`: this machine's CPU, for a
    /// server built where it runs.
    cpu: toolchain.Cpu = .baseline,
    /// Positional: handler source path, optional (`CheckArgs`).
    @"--": void,
    path: ?[]const u8 = null,
};

pub const DevArgs = struct {
    const usage =
        \\  tiger-web dev [--port=N] [--timeout=N] [<path>]
        \\                                                 Build + server + sidecar + watch + reload
        \\
    ;
    pub const help = "Usage:\n" ++ usage ++ path_help ++
        \\
        \\    --port=N             The port to listen on. Otherwise a free one is
        \\                         picked, and the address is printed
        \\    --timeout=N          Stop after N seconds
        \\
    ;

    /// Server port (0 = random).
    port: u16 = 0,
    /// Exit after this many seconds (for CI/testing). 0 = run forever.
    timeout: u32 = 0,
    /// Positional: handler source path, optional (`CheckArgs`).
    @"--": void,
    path: ?[]const u8 = null,
};

pub const CheckArgs = struct {
    const usage =
        \\  tiger-web check [<path>] [tests/<name>.test ...]
        \\                                                 Play the project's tests, tests/*.test,
        \\                                                 or the ones named, against its handlers
        \\                                                 and a database, in the simulated server.
        \\                                                 Exit 0: all passed; 1: one failed, or
        \\                                                 audit.txt waits for you; 2: one was
        \\                                                 refused, or there is none
        \\
    ;
    pub const help = "Usage:\n" ++ usage ++ path_help ++
        \\
        \\  A refused test (one with a mistake in it) is said, and the others are
        \\  played. The results are on standard output; a refusal, a note and what a
        \\  build says are on standard error.
        \\
        \\  When all of the project's tests pass, its rules and what tested each are
        \\  written to audit.txt, to be committed (docs/guide/testing.md).
        \\
    ;

    /// Positional: handler source path; when not given, `src/` or
    /// `handlers/`, whichever the project has (`build` and `dev` too).
    @"--": void,
    path: ?[]const u8 = null,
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
