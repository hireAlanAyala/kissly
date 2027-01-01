//! The main help: what `kissly`, typed alone or with `--help`, says
//! there is to type. One table, and two programs whose help is made from
//! it when they are compiled: the CLI's (`cli_arguments.zig`), with every
//! command, and that of a project's server (`server_arguments.zig`), all
//! there is on the machine a site runs on, with the commands it takes. A
//! command's line is the same in both, word for word.
//!
//! Each command's own `--help` is beside its flags, in the two files
//! above. The order here is what a person is doing, and not whose command
//! it is. That every command is here once, and that the help fits a
//! screen, is tested in `reference.zig`.

const std = @import("std");
const assert = std.debug.assert;

/// A screen of the terminal's old size, whose lines every terminal shows
/// unbroken, and what is read before a person looks elsewhere: the help
/// was 28 lines and nobody was helped by it, and what was tried on people
/// who had never seen the program (2026-12-28) is 26.
pub const help_columns_max = 80;
pub const help_lines_max = 30;
/// A command's own `--help`: what is over it belongs in the guide.
pub const command_help_lines_max = 40;

const Command = struct {
    name: []const u8,
    /// What is typed after the name: what is always given, and what is
    /// most often wanted beside it.
    form: []const u8,
    /// What it does, a line or two.
    what: []const []const u8,
};

const Group = struct {
    title: []const u8,
    commands: []const Command,
};

const groups = [_]Group{
    .{ .title = "Write it", .commands = &.{
        .{ .name = "new", .form = " --ts <name>", .what = &.{
            "Make a project, in TypeScript, or Zig with --zig",
        } },
        .{ .name = "dev", .form = "", .what = &.{
            "Run it while you write: it builds at each save",
        } },
        .{ .name = "check", .form = " [tests/a.test]", .what = &.{
            "Test it: every tests/*.test and requests of its own,",
            "or only the tests named",
        } },
        .{ .name = "repl", .form = " empty < steps", .what = &.{
            "Play steps of a test one by one, and see what",
            "passes between the phases of each action",
        } },
        .{ .name = "reset", .form = "", .what = &.{
            "Delete the development data, to begin again",
        } },
    } },
    .{ .title = "When something fails, or is slow", .commands = &.{
        .{ .name = "failures", .form = " [<reference>]", .what = &.{
            "List what failed, or show one",
        } },
        .{ .name = "replay", .form = " <reference>", .what = &.{
            "Run a failed request again; it changes no data",
        } },
        .{ .name = "trace", .form = " --port=<n> --seconds=<n>", .what = &.{
            "Say where a running server's time goes",
        } },
        .{ .name = "benchmark", .form = " ... -- <program>", .what = &.{
            "Time each action; say which got slower",
        } },
    } },
    .{
        .title = "Run it as a site: `build` on your machine, the rest on the server's",
        .commands = &.{
            .{ .name = "build", .form = "", .what = &.{"Build the server to ship"} },
            .{ .name = "create", .form = "  --data=<folder>", .what = &.{
                "Make a site's data, once",
            } },
            .{
                .name = "start",
                .form = "   --data=<folder> --address=<ip> [--port=<n>]",
                .what = &.{"Run the server on it"},
            },
            .{ .name = "backup", .form = "  --data=<folder> <file>", .what = &.{
                "Copy it, running or not",
            } },
            .{ .name = "restore", .form = " --as=<site|trial> --data=<folder> <file>", .what = &.{
                "Put a copy in its place;",
                "the old is moved aside",
            } },
        },
    },
};

/// The groups' lines, of the commands in `names`; a group with none of
/// them is left out.
fn lines(comptime names: []const []const u8) []const u8 {
    comptime {
        @setEvalBranchQuota(100_000);
        var text: []const u8 = "";
        var listed: usize = 0;
        for (groups) |group| {
            var column: usize = 0;
            for (group.commands) |command| {
                if (listed_in(names, command.name)) column = @max(column, width(command));
            }
            if (column == 0) continue;
            text = text ++ group.title ++ "\n";
            for (group.commands) |command| {
                if (!listed_in(names, command.name)) continue;
                listed += 1;
                text = text ++ command_lines(command, column);
            }
            text = text ++ "\n";
        }
        // One that is parsed and has no line here is not compiled.
        assert(listed == names.len);
        return text;
    }
}

/// The first column's width for a command: the indent, what is typed, and
/// two spaces.
fn width(comptime command: Command) usize {
    return 2 + command.name.len + command.form.len + 2;
}

fn command_lines(comptime command: Command, comptime column: usize) []const u8 {
    comptime {
        assert(command.what.len > 0);
        assert(column >= width(command));
        var text: []const u8 = "  " ++ command.name ++ command.form;
        for (command.what, 0..) |what, index| {
            text = text ++ " " ** (column - if (index == 0) width(command) - 2 else 0);
            text = text ++ what ++ "\n";
        }
        return text;
    }
}

/// The whole main help, for the commands in `names`.
pub fn main_help(comptime names: []const []const u8) []const u8 {
    return "kissly: a web application from actions you write, on a server built for it.\n" ++
        "\nUsage: kissly <command> [--option=value]\n\n" ++ comptime lines(names) ++
        \\kissly <command> --help  its options, an example, what its exit codes mean
        \\kissly --version         which release this is, and of which commit
        \\The guide is in every project: framework/guide/start.md
        \\
    ;
}

fn listed_in(comptime names: []const []const u8, comptime name: []const u8) bool {
    for (names) |other| if (std.mem.eql(u8, other, name)) return true;
    return false;
}
