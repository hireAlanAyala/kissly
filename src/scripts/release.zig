// cp-discipline: cp from tigerbeetle@5d934474eac1c0e7bb975b9a3f23dff1b5166c55:
// src/scripts/release.zig, first adapted in phase 5a of docs/plans/release.md.
//
// What is left of it is its order: the version from the changelog; `--build`
// apart from `--publish`; a draft first, made public once every file is in
// it; the files spelled out where they are published. Dropped 2026-12-29,
// each because it could not have run (docs/internal/decision-install.md):
//   - The multiversion binary, the release before this one it is built
//     with, and the oldest client (Principled: a program that upgrades
//     itself while it runs is VSR's. `kissly` is a command, and a server is
//     built by the project it is of).
//   - Windows and macOS (Principled: the server needs io_uring).
//   - The debug builds (Principled: a release keeps its debugging data and
//     its assertions).
//   - The client packages (Principled: `kissly` carries the package into a
//     project) and Docker (Principled: a project has its own Dockerfile).
//   - The zip (Principled: `unzip` is on few machines, `gzip` on all).
//   - --devhub (Principled: devhub.zig builds what it measures itself).
// Ours, not TB's: the hashes, the install script, and `--trial`.

//! Makes a release: the program `kissly`, for both kinds of machine it runs
//! on, and what a person installs it with.
//!
//!     zig build scripts -- release --sha=<sha> --build [--trial]
//!     zig build scripts -- release --sha=<sha> --publish
//!
//! `--build` writes into zig-out/release:
//!
//!     kissly-x86_64-linux.gz, kissly-aarch64-linux.gz
//!     SHA256SUMS    of the two, as `sha256sum` writes and reads them
//!     install.sh    src/scripts/install.sh with this version and hashes
//!
//! and sends nothing anywhere. `--trial` is a build of a commit that is no
//! release: its version is 0.0.0-trial, and it cannot be published.
//!
//! `--publish` makes the release v<version> of those four files on GitHub.
//! It is run by .github/workflows/release.yml, after what `--build` made was
//! installed and used on a machine of each kind (src/scripts/install_try.sh).
//!
//! Note on verbosity: to ease debugging, try to keep the output to O(1) lines per command. The idea
//! here is that, if something goes wrong, you can see _what_ goes wrong and easily copy-paste
//! specific commands to your local terminal, but, at the same time, you don't want to sift through
//! megabytes of info-level noise first.

const builtin = @import("builtin");
const std = @import("std");
const stdx = @import("stdx");
const log = std.log;
const assert = std.debug.assert;

const Shell = @import("../shell.zig");
const changelog = @import("./changelog.zig");

const MiB = stdx.MiB;

pub const CLIArgs = struct {
    sha: []const u8,
    build: bool = false,
    publish: bool = false,
    trial: bool = false,
};

const release_dir = "zig-out/release";
const version_trial = "0.0.0-trial";

const Target = struct {
    name: []const u8,
    arch: std.Target.Cpu.Arch,
    file: []const u8,
    /// Where the hash goes in install.sh.
    placeholder: []const u8,
};

const targets = [_]Target{
    .{
        .name = "x86_64-linux",
        .arch = .x86_64,
        .file = "kissly-x86_64-linux.gz",
        .placeholder = "@SHA256_X86_64@",
    },
    .{
        .name = "aarch64-linux",
        .arch = .aarch64,
        .file = "kissly-aarch64-linux.gz",
        .placeholder = "@SHA256_AARCH64@",
    },
};

/// `kissly` has 32 MB (2026-12-29). install.sh says that 45 MB have to be
/// free, for the program and its download, and that the download has about
/// 12: past either, its words are to be changed with these.
const program_size_max = 34 * MiB;
const file_size_max = 14 * MiB;

/// GitHub takes 125,000 characters.
const notes_size_max = 120_000;

const Version = struct {
    /// As the program says it, and in the tag `v<text>`.
    text: []const u8,
    /// The changelog's entry.
    notes: []const u8,
};

pub fn main(shell: *Shell, gpa: std.mem.Allocator, cli_args: CLIArgs) !void {
    _ = gpa;
    if (cli_args.sha.len != 40) return refuse("--sha is a commit's 40 digits", .{});
    if (cli_args.build == cli_args.publish) {
        return refuse("one of --build and --publish is given", .{});
    }
    if (cli_args.publish and cli_args.trial) return refuse("a trial is not published", .{});

    // What is built is the files that are here, whatever --sha says.
    const head = try shell.exec_stdout("git rev-parse HEAD", .{});
    if (!std.mem.eql(u8, head, cli_args.sha)) {
        return refuse("--sha is {s}, and the files here are of {s}", .{ cli_args.sha, head });
    }

    const version: Version = if (cli_args.trial)
        .{ .text = version_trial, .notes = "" }
    else
        try version_read(shell);
    log.info("release={s} sha={s}", .{ version.text, cli_args.sha });

    if (cli_args.build) try build(shell, version, cli_args.sha);
    if (cli_args.publish) try publish(shell, version, cli_args.sha);
}

/// Said, and the script ends: what is wrong is outside this program.
fn refuse(comptime format: []const u8, args: anytype) error{ReleaseRefused} {
    log.err(format, args);
    return error.ReleaseRefused;
}

/// The changelog's newest entry, which the program has to be of too.
fn version_read(shell: *Shell) !Version {
    const arena = shell.arena.allocator();
    const text = try shell.project_root.readFileAlloc(arena, "CHANGELOG.md", 10 * MiB);
    var entries = changelog.ChangelogIterator.init(text);
    const entry = entries.next_changelog().?;
    const release = entry.release orelse return refuse(
        "the newest entry of CHANGELOG.md is \"unreleased\": give it its version " ++
            "(\"## Kissly 0.1.0\") and a line \"Released: <date>\"",
        .{},
    );
    const triple = release.triple();
    const version = try shell.fmt("{d}.{d}.{d}", .{ triple.major, triple.minor, triple.patch });

    // The compiler holds the other places it is written in to this one.
    const program = try shell.project_root.readFileAlloc(arena, "cli.zig", 1 * MiB);
    const line = try shell.fmt("\npub const version = \"{s}\";\n", .{version});
    if (std.mem.indexOf(u8, program, line) == null) {
        return refuse("CHANGELOG.md is at {s}, and `version` in cli.zig is not", .{version});
    }
    return .{ .text = version, .notes = entry.text_body };
}

fn build(shell: *Shell, version: Version, sha: []const u8) !void {
    var section = try shell.open_section("build all");
    defer section.close();

    try shell.project_root.deleteTree(release_dir);
    var dir = try shell.project_root.makeOpenPath(release_dir, .{});
    defer dir.close();

    const arena = shell.arena.allocator();
    const script = try shell.project_root.readFileAlloc(arena, "src/scripts/install.sh", 1 * MiB);
    var install = try replace_once(arena, script, "@VERSION@", version.text);
    var sums = std.ArrayList(u8).init(arena);
    for (targets) |target| {
        const hash = try build_target(shell, version, sha, target, dir);
        install = try replace_once(arena, install, target.placeholder, &hash);
        try sums.writer().print("{s}  {s}\n", .{ &hash, target.file });
    }
    try dir.writeFile(.{ .sub_path = "SHA256SUMS", .data = sums.items });
    try dir.writeFile(.{ .sub_path = "install.sh", .data = install });
    log.info("written to {s}:\n{s}", .{ release_dir, sums.items });
}

/// Builds `kissly` for `target`, checks it, and writes it packed. Returns
/// the hash of the packed file.
fn build_target(
    shell: *Shell,
    version: Version,
    sha: []const u8,
    target: Target,
    dir: std.fs.Dir,
) ![64]u8 {
    var section = try shell.open_section(target.name);
    defer section.close();

    const arena = shell.arena.allocator();
    // A folder of its own: `zig-out/dist` has the developer's.
    const prefix = try shell.fmt("zig-out/release-build/{s}", .{target.name});
    try shell.exec_zig(
        "build cli --release=safe -Dtarget={target} -Dgit-commit={sha} --prefix {prefix}",
        .{ .target = target.name, .sha = sha, .prefix = prefix },
    );
    const path = try shell.fmt("{s}/dist/kissly", .{prefix});
    const program = try shell.project_root.readFileAlloc(arena, path, 512 * MiB);

    try program_check(shell, version, sha, target, path, program);

    // By Zig's own gzip, with no name and no time in it: the same program
    // is the same file on every machine.
    var stream = std.io.fixedBufferStream(program);
    var packed_bytes = std.ArrayList(u8).init(arena);
    try std.compress.gzip.compress(stream.reader(), packed_bytes.writer(), .{ .level = .best });
    if (packed_bytes.items.len > file_size_max) {
        return refuse("{s} is over {d} bytes: change what install.sh says, and this limit", .{
            target.file, file_size_max,
        });
    }
    try dir.writeFile(.{ .sub_path = target.file, .data = packed_bytes.items });
    var hash: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(packed_bytes.items, &hash, .{});
    return std.fmt.bytesToHex(hash, .lower);
}

/// Refuses a program that is not what a release promises.
fn program_check(
    shell: *Shell,
    version: Version,
    sha: []const u8,
    target: Target,
    path: []const u8,
    program: []const u8,
) !void {
    const arena = shell.arena.allocator();
    // A Debug build unpacks the compiler in 11 s, and this one in 4. The
    // text is what `--version --verbose` writes: read here, since a program
    // for the other processor does not run on this machine.
    if (std.mem.indexOf(u8, program, "build.mode=ReleaseSafe") == null) {
        return refuse("{s} is not built for release (--release=safe)", .{path});
    }
    if (program.len > program_size_max) {
        return refuse(
            "{s} is over {d} bytes: change what install.sh says of its size, and this limit",
            .{ path, program_size_max },
        );
    }

    // What `HandedOut` in build_project.zig took out is not there: the
    // folders of whoever built it, and so their name.
    const folders = [_][]const u8{
        try shell.env_get("HOME"),
        try shell.project_root.realpathAlloc(arena, "."),
    };
    for (folders) |folder| {
        if (std.mem.indexOf(u8, program, folder) != null) {
            return refuse("{s} has the builder's folder in it, {s}", .{ path, folder });
        }
    }
    if (target.arch == builtin.target.cpu.arch) {
        const said = try shell.exec_stdout("{program} --version", .{
            .program = try shell.project_root.realpathAlloc(arena, path),
        });
        log.info("{s}", .{said});
        const commit = try shell.fmt("({s})", .{sha[0..12]});
        assert(std.mem.endsWith(u8, said, commit));
        if (!std.mem.eql(u8, version.text, version_trial)) {
            assert(std.mem.startsWith(u8, said, try shell.fmt("kissly {s} ", .{version.text})));
        }
    }
}

fn replace_once(
    arena: std.mem.Allocator,
    text: []const u8,
    placeholder: []const u8,
    value: []const u8,
) ![]const u8 {
    if (std.mem.count(u8, text, placeholder) != 1) {
        return refuse("install.sh: {s} is not there once", .{placeholder});
    }
    return std.mem.replaceOwned(u8, arena, text, placeholder, value);
}

fn publish(shell: *Shell, version: Version, sha: []const u8) !void {
    var section = try shell.open_section("publish all");
    defer section.close();

    // Here and elsewhere for publishing we explicitly spell out the files we are uploading
    // instead of using a for loop to double-check the logic in `build`.
    const artifacts: []const []const u8 = &.{
        release_dir ++ "/kissly-x86_64-linux.gz",
        release_dir ++ "/kissly-aarch64-linux.gz",
        release_dir ++ "/SHA256SUMS",
        release_dir ++ "/install.sh",
    };
    for (artifacts) |artifact| {
        if (!shell.file_exists(artifact)) return refuse("{s} is not there", .{artifact});
    }
    // Of this version, and whole since it was built: they came from another
    // machine.
    const install = try shell.project_root.readFileAlloc(
        shell.arena.allocator(),
        release_dir ++ "/install.sh",
        1 * MiB,
    );
    const line = try shell.fmt("\nversion_here={s}\n", .{version.text});
    if (std.mem.indexOf(u8, install, line) == null) {
        return refuse("{s}/install.sh is not of {s}", .{ release_dir, version.text });
    }
    {
        try shell.pushd(release_dir);
        defer shell.popd();

        try shell.exec("sha256sum --check --strict SHA256SUMS", .{});
    }

    _ = try shell.env_get("GITHUB_TOKEN");
    const tag = try shell.fmt("v{s}", .{version.text});
    const tags_existing = try shell.exec_stdout(
        "gh release list --limit 1000 --json tagName --jq {query}",
        .{ .query = ".[].tagName" },
    );
    var it = std.mem.splitScalar(u8, tags_existing, '\n');
    while (it.next()) |tag_existing| {
        if (std.mem.eql(u8, tag_existing, tag)) {
            return refuse("{s} is there already: a draft that was left is deleted by hand", .{tag});
        }
    }

    const notes = if (version.notes.len <= notes_size_max) version.notes else try shell.fmt(
        "What changed: https://github.com/hireAlanAyala/kissly/blob/{s}/CHANGELOG.md\n",
        .{tag},
    );
    try shell.project_root.writeFile(.{ .sub_path = "zig-out/release-notes.md", .data = notes });
    try shell.exec(
        \\gh release create --draft
        \\  --target {sha}
        \\  --title {title}
        \\  --notes-file zig-out/release-notes.md
        \\  {tag} {artifacts}
    , .{
        .sha = sha,
        .title = try shell.fmt("Kissly {s}", .{version.text}),
        .tag = tag,
        .artifacts = artifacts,
    });
    try shell.exec("gh release edit --draft=false --latest=true {tag}", .{ .tag = tag });
}

test "install.sh: each place a release writes in is there once" {
    var arena_instance = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_instance.deinit();

    const arena = arena_instance.allocator();
    // Tests run with the repository root as working directory.
    var text: []const u8 =
        try std.fs.cwd().readFileAlloc(arena, "src/scripts/install.sh", 1 * MiB);
    text = try replace_once(arena, text, "@VERSION@", "1.2.3");
    for (targets) |target| text = try replace_once(arena, text, target.placeholder, "0" ** 64);
    try std.testing.expect(std.mem.indexOf(u8, text, "\nversion_here=1.2.3\n") != null);
    // None is left that nothing fills.
    try std.testing.expectEqual(null, std.mem.indexOf(u8, text, "=@"));
}
