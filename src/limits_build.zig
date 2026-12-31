//! The limits a developer can meet outside the framework, in the words
//! and the shape of `dte/limits.zig`: what the build reads of a
//! project, and what `kissly check` runs of its tests. `all` is both
//! tables in the page's order (docs/guide/reference-limits.md).
//!
//! A table of its own because the framework names no file outside it.

const std = @import("std");
const assert = std.debug.assert;

const build_diagnostic = @import("build_diagnostic.zig");
const check_kept = @import("check_kept.zig");
const check_steps = @import("check_steps.zig");
const check_units = @import("check_units.zig");
const client_closure = @import("client_closure.zig");
const data_folder = @import("data_folder.zig");
const framework = @import("dte/limits.zig");

pub const Group = framework.Group;
pub const Limit = framework.Limit;
pub const Unit = framework.Unit;

const met = [_]Limit{
    framework.of(.project, build_diagnostic, "files_max", .count, .{
        .what = "Files of handlers the build reads",
        .why = "A file is named by a number of two bytes in what the build says.",
    }),
    .{
        .group = .project,
        .name = "build_diagnostic.file_size_max",
        .value = build_diagnostic.file_size_max,
        .unit = .bytes,
        .what = "One file of handlers",
        .why = "Hundreds of actions fit; move some to a file of their own.",
    },
    .{
        .group = .project,
        .name = "client_closure.bytes_max",
        .value = client_closure.bytes_max,
        .unit = .bytes,
        .what = "The files of handlers and what they import from the project, together",
        .why = "A project that reaches it imports code someone else wrote, which belongs in a " ++
            "package.",
    },
    .{
        .group = .database,
        .name = "data_folder.socket_folder_max",
        .value = data_folder.socket_folder_max,
        .unit = .bytes,
        .what = "The path of the folder `--data` names, as it is given, when the server " ++
            "starts the handlers' processes",
        .why = "Their socket is a file in that folder, and the system gives a socket's whole " ++
            "path 107 bytes. A longer one is refused at the start; a path counted from " ++
            "where the server is started is as good as a whole one.",
    },
    framework.of(.tests, check_steps, "tests_max", .count, .{
        .what = "Tests of a project, the files of `tests/`",
        .why = "More are refused and none is run, because a part run in silence would read as " ++
            "all of them.",
    }),
    .{
        .group = .tests,
        .name = "check_steps.file_size_max",
        .value = check_steps.file_size_max,
        .unit = .bytes,
        .what = "One test's file",
        .why = "It is read into memory before it is run.",
    },
    .{
        .group = .tests,
        .name = "check_kept.file_size_max",
        .value = check_kept.file_size_max,
        .unit = .bytes,
        .what = "One file of kept rows, `tests/kept/*.sql`",
        .why = "A migration's own limit, as it is run where one is. A table's whole content " ++
            "is a backup, not a test's rows.",
    },
    framework.of(.tests, check_steps, "steps_max", .count, .{
        .what = "Steps of one test",
        .why = "Five times a run of 200 requests kept as a test.",
    }),
    framework.of(.tests, check_steps, "step_operations_max", .count, .{
        .what = "Actions one step runs, crons among them, before it fails",
        .why = "Three crons of every ten seconds run 777,600 times in 30 days, the longest an " ++
            "`after` need pass to see a session end. That takes about two minutes.",
    }),
    .{
        .group = .tests,
        .name = "after_seconds_max",
        .value = check_steps.after_seconds_max * std.time.ms_per_s,
        .unit = .milliseconds,
        .what = "The time one `after` lets pass",
        .why = "Longer than anything the framework keeps.",
    },
    framework.of(.tests, check_steps, "lists_max", .count, .{
        .what = "Lists of steps of a project, the files `tests/*.steps`",
        .why = "Past that, tests are read by looking lists up.",
    }),
    framework.of(.tests, check_steps, "play_values_size_max", .bytes, .{
        .what = "The values one `plays` gives a list of steps",
        .why = "Each is written wherever the list uses it.",
    }),
    framework.of(.tests, check_steps, "people_max", .count, .{
        .what = "People in one test",
        .why = "Each is a browser of its own; a story with more is not one a person follows.",
    }),
    framework.of(.tests, check_steps, "names_max", .count, .{
        .what = "`$names` in one test",
        .why = "A run of 200 requests that each make a row needs 200.",
    }),
    framework.of(.tests, check_steps, "page_lines_max", .count, .{
        .what = "The `shows` and `hides` of one request",
        .why = "A test that needs more is checking a page whole.",
    }),
    framework.of(.tests, check_steps, "page_answers_max", .count, .{
        .what = "The `->` under one step on a page, the requests one press sends",
        .why = "A button calls an action, or a few one after another; more is a loop.",
    }),
    framework.of(.tests, check_steps, "page_text_size_max", .bytes, .{
        .what = "The text a step presses or types, and the name of the field",
        .why = "What a person types in a field is a line; a longer text is a request's body.",
    }),
    framework.of(.tests, check_steps, "rows_max", .count, .{
        .what = "Rows one `expect` lists",
        .why = "A test that needs more says it with `count(*)` or `sum(...)`.",
    }),
    .{
        .group = .tests,
        .name = "check_steps.columns_max",
        .value = check_steps.columns_max,
        .unit = .count,
        .what = "Values in one row of an `expect`",
        .why = "A longer line is past what a person compares.",
    },
    .{
        .group = .tests,
        .name = "check_units.timeout_ms_default",
        .value = check_units.timeout_ms_default,
        .unit = .milliseconds,
        .what = "The tests of functions, the command `unit_tests` of `.framework`, all together",
        .why = "A function's test takes milliseconds: one in a loop that does not end is " ++
            "stopped, and fails.",
    },
    .{
        .group = .tests,
        .name = "check_units.output_kept_max",
        .value = check_units.output_kept_max,
        .unit = .bytes,
        .what = "What `check` shows of the output of that command when it fails, the end of it",
        .why = "Some 200 lines, and a test tool says what failed at its end.",
    },
};

/// Every limit of the page: the framework's and these, a group at a
/// time, the framework's first in each.
pub const all: [framework.met.len + met.len]Limit = limits: {
    @setEvalBranchQuota(100_000);
    var limits: [framework.met.len + met.len]Limit = undefined;
    var count: usize = 0;
    for (std.enums.values(Group)) |group| {
        for (framework.met ++ met) |limit| {
            if (limit.group != group) continue;
            limits[count] = limit;
            count += 1;
        }
    }
    assert(count == limits.len);
    break :limits limits;
};

comptime {
    @setEvalBranchQuota(10_000_000);
    for (all, 0..) |limit, index| {
        assert(limit.what.len > 0);
        assert(limit.why[limit.why.len - 1] == '.');
        // The page names each by its constant.
        for (all[0..index]) |other| assert(!std.mem.eql(u8, other.name, limit.name));
    }
}
