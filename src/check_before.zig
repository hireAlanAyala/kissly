//! What is refused of a written test before it runs, from what the build
//! knows of the project: a path no action has, an action the path does
//! not reach, a status it never answers, a worker or an ending it does
//! not have, SQL that does not prepare on its database, a `$name` with
//! no value (`docs/internal/decision-test-format.md`). Such a test could only fail,
//! or pass for a reason that is not the one it states.
//!
//! What a request's body holds is not checked: that is the application's
//! own answer.
//!
//! `BeforeType` takes the project: the server's own tables of it
//! (`app.zig`), so that what is let through is what the server does.

const std = @import("std");
const assert = std.debug.assert;
const authorizer = @import("dte/authorizer.zig");
const build_diagnostic = @import("build_diagnostic.zig");
const check_lists = @import("check_lists.zig");
const check_names = @import("check_names.zig");
const check_refusal = @import("check_refusal.zig");
const check_steps = @import("check_steps.zig");
const http = @import("dte/http.zig");
const route_table = @import("dte/route_table.zig");
const protocol = @import("dte/protocol.zig");
const project_shapes = @import("dte/project.zig");
const sqlite = @import("dte/sqlite.zig");
const stdx = @import("stdx");
const c = sqlite.c;

const Refusals = check_refusal.Refusals;
const Word = check_steps.Word;

/// The most paths a refused path is shown beside: enough to see the one
/// that was meant, those that begin as it does first.
const paths_shown_max = 12;

/// `Project` gives `Operation` (with `is_worker`), `operations`,
/// `operation_name`, `operation_from_name`, `status_name`, `routes`,
/// `operation_statuses`, `worker_failures`, `worker_operations`,
/// `cron_intervals_ms`, `request_body_max` and `uses_pack`, as `app.zig` does.
pub fn BeforeType(comptime Project: type) type {
    return struct {
        const Before = @This();
        const Operation = Project.Operation;

        arena: std.mem.Allocator,
        /// A database with the project's tables, whose rows are not read.
        db: *c.sqlite3,
        refusals: *Refusals,
        /// The project's lists of steps, those that were refused too.
        lists: []const check_lists.List,
        people: stdx.BoundedArrayType([]const u8, check_steps.people_max) = .{},
        /// Those of them with a page open.
        opened: stdx.BoundedArrayType([]const u8, check_steps.people_max) = .{},
        /// The `$names` with a value, in the order they were given one.
        names: stdx.BoundedArrayType([]const u8, check_steps.names_max) = .{},
        /// The clock, in seconds since 1970. What a worker's timeout
        /// adds to it is known only as the test runs.
        now_seconds: u64 = @as(u64, check_steps.start_minutes) * std.time.s_per_min,

        const Error = error{OutOfMemory};

        /// Check every step, in order: what a step gives a name is known
        /// to the ones after it, refused or not.
        pub fn check(
            arena: std.mem.Allocator,
            db: *c.sqlite3,
            lists: []const check_lists.List,
            written: *const check_steps.Test,
            refusals: *Refusals,
        ) Error!void {
            assert(refusals.total == 0);
            var before: Before = .{
                .arena = arena,
                .db = db,
                .refusals = refusals,
                .lists = lists,
            };
            try before.steps_check(written.steps);
        }

        /// Check the steps of a list, once and whoever plays it: the values
        /// a call gives are known from the first step on, and no time is
        /// known that `at` could go back from.
        pub fn check_list(
            arena: std.mem.Allocator,
            db: *c.sqlite3,
            written: *const check_steps.Test,
            values: []const check_lists.ValueUsed,
            refusals: *Refusals,
        ) Error!void {
            assert(refusals.total == 0);
            var before: Before = .{
                .arena = arena,
                .db = db,
                .refusals = refusals,
                .lists = &.{},
                .now_seconds = 0,
            };
            if (values.len > check_steps.names_max) {
                return before.refuse(.limit, written.name, "{d} `$names`", .{values.len}, "a " ++
                    "test, with the steps of its lists in it, has at most {d}", .{
                    check_steps.names_max,
                });
            }
            for (values) |*value| before.names.push(value.name);
            try before.steps_check(written.steps);
        }

        fn steps_check(before: *Before, steps: []const check_steps.Step) Error!void {
            assert(steps.len > 0);
            for (steps, 0..) |*step, index| {
                // `repl`'s step may leave its `->` out
                // (`check_steps.Step.answer`): what it does not say is not
                // held to the project, and all the rest of it is.
                const said = step.answer == .said;
                switch (step.action) {
                    .request => |*request| try before.request_check(request, said),
                    .worker_end => |*end| try before.worker_end_check(end, said),
                    .expect => |*expect| try before.expect_check(expect, said),
                    .let => |*let| try before.let_check(let),
                    .at => |at| before.at_check(at, step.line, index == 0),
                    .after => |after| before.now_seconds += after.seconds(),
                    .packs => |*packs| try before.packs_check(packs),
                    .runs_late => |*late| try before.runs_late_check(late),
                    .plays => |*plays| try before.plays_check(plays, step.line, index == 0),
                    .page => |*page| try before.page_step_check(page),
                }
            }
        }

        fn refuse(
            before: *Before,
            kind: check_refusal.Kind,
            word: Word,
            comptime label: []const u8,
            label_args: anytype,
            comptime help: []const u8,
            help_args: anytype,
        ) Error!void {
            before.refusals.add(
                kind,
                word,
                try std.fmt.allocPrint(before.arena, label, label_args),
                try std.fmt.allocPrint(before.arena, help, help_args),
            );
        }

        // --- Lists of steps ---

        fn plays_check(
            before: *Before,
            plays: *const check_steps.Plays,
            line: Word,
            first: bool,
        ) Error!void {
            try before.person_note(plays.who);
            const list = check_lists.find(before.lists, plays.list.text) orelse {
                return before.list_refuse(plays.list);
            };
            // Its own mistakes are said once, at their places.
            const written = list.written orelse return;
            // First those that need a value from the steps above: a new id
            // of this same line has none before the list first sends it.
            for ([_]bool{ false, true }) |makes_id| {
                for (plays.values) |*field| {
                    const used = list.value_used(field.name.text);
                    if ((used == null or used.?.makes_id) != makes_id) continue;
                    try before.list_value_check(list, field);
                }
            }

            var missing: std.ArrayListUnmanaged(u8) = .empty;
            var example: std.ArrayListUnmanaged(u8) = .empty;
            for (list.values, 0..) |*value, index| {
                const writer = example.writer(before.arena);
                try writer.print("{s}\"{s}\": ...", .{ if (index > 0) ", " else "", value.name });
                const given = for (plays.values) |*field| {
                    if (std.mem.eql(u8, field.name.text, value.name)) break true;
                } else false;
                if (given) continue;
                const comma = if (missing.items.len > 0) ", " else "";
                try missing.writer(before.arena).print("{s}`${s}`", .{ comma, value.name });
            }
            if (missing.items.len > 0) try before.refuse(
                .list_value_missing,
                plays.list,
                "it uses {s}",
                .{missing.items},
                "write `{s} plays {s} {{{s}}}`; an id its steps make is a new `$name` of the " ++
                    "test: `\"id\": \"$order\"`",
                .{ plays.who.text, list.name, example.items },
            );
            for (written.steps, 0..) |*step, index| switch (step.action) {
                .at => |at| before.at_check(at, line, first and index == 0),
                .after => |after| before.now_seconds += after.seconds(),
                // The page a list opens is its player's from then on.
                .request => |*request| if (request.opens) before.opened_note(plays.who.text),
                else => {},
            };
        }

        fn list_refuse(before: *Before, name: Word) Error!void {
            const near = check_lists.nearest(before.lists, name.text) orelse {
                return before.refuse(
                    .list_unknown,
                    name,
                    "no tests/{s}.steps",
                    .{name.text},
                    "the project has no list: write that file, whose first line is `steps: ...`",
                    .{},
                );
            };
            var names: std.ArrayListUnmanaged(u8) = .empty;
            for (before.lists[0..@min(before.lists.len, paths_shown_max)], 0..) |*list, index| {
                if (index > 0) try names.appendSlice(before.arena, ", ");
                try names.appendSlice(before.arena, list.name);
            }
            const more = before.lists.len - @min(before.lists.len, paths_shown_max);
            if (more > 0) try names.writer(before.arena).print(", and {d} more", .{more});
            try before.refuse(
                .list_unknown,
                name,
                "no tests/{s}.steps",
                .{name.text},
                "did you mean `{s}`? The project's lists: {s}",
                .{ near.name, names.items },
            );
        }

        /// A value given to a list: one it uses, which has a value here.
        fn list_value_check(
            before: *Before,
            list: *const check_lists.List,
            field: *const check_steps.Plays.Field,
        ) Error!void {
            const used = list.value_used(field.name.text);
            switch (field.value) {
                .name => |name| if (used == null or used.?.makes_id) {
                    try before.name_note(field.source.part(1, field.source.text.len - 1));
                } else if (!before.name_known(name)) {
                    try before.unknown_refuse(field.source, name);
                },
                .text => |text| if (before.name_known_in(text)) |name| {
                    try before.refuse(.value_inside_text, field.source, "not the value of " ++
                        "`${s}`", .{name}, "a value is the whole text: `\"id\": \"${s}\"`", .{
                        name,
                    });
                },
                .number => {},
            }
            if (used) |value| {
                if (!value.of_worker or field.value == .name) return;
                return before.refuse(.plays_form, field.source, "not a `$name`", .{}, "`{s}` " ++
                    "ends a worker by `${s}`, the id it was asked for with: give a `$name` of " ++
                    "the test", .{ list.name, value.name });
            }
            if (check_steps.name_valid(field.name.text) and list.value_own(field.name.text)) {
                return before.refuse(.list_value_unused, field.name, "`{s}` finds it itself", .{
                    list.name,
                }, "leave it out: a step of the list gives `${s}`", .{field.name.text});
            }
            var names: std.ArrayListUnmanaged(u8) = .empty;
            for (list.values, 0..) |*value, index| {
                if (index > 0) try names.appendSlice(before.arena, ", ");
                try names.appendSlice(before.arena, value.name);
            }
            try before.refuse(.list_value_unused, field.name, "no step of `{s}` uses it", .{
                list.name,
            }, "the values it uses: {s}", .{if (names.items.len == 0) "none" else names.items});
        }

        // --- Files ---

        fn packs_check(before: *Before, packs: *const check_steps.Packs) Error!void {
            try before.person_note(packs.who);
            if (!Project.uses_pack()) {
                try before.refuse(.packs_unused, packs.name, "no file is taken here", .{}, "a " ++
                    "page adds one with `pack(input.files[0], {{ public: false }})` in the data " ++
                    "of an action's call: framework/guide/files.md", .{});
            }
            try before.name_give(packs.name);
        }

        // --- Requests ---

        // --- A person's page ---

        fn opened_note(before: *Before, who: []const u8) void {
            for (before.opened.const_slice()) |person| {
                if (std.mem.eql(u8, person, who)) return;
            }
            // A person too many was refused where they were first named.
            if (!before.opened.full()) before.opened.push(who);
        }

        /// A press, a text typed or a look: on a page the person opened
        /// above, each request it names an action's and one of its
        /// statuses. Which request a press sends is the page's code, and
        /// shows as the test runs.
        fn page_step_check(before: *Before, page: *const check_steps.PageStep) Error!void {
            try before.person_note(page.who);
            const opened = for (before.opened.const_slice()) |person| {
                if (std.mem.eql(u8, person, page.who.text)) break true;
            } else false;
            if (!opened) try before.refuse(
                .page_closed,
                page.who,
                "`{s}` has no page open",
                .{page.who.text},
                "a person opens one first, and it stays open: `{s} opens /orders`. `{s} GET " ++
                    "/orders` reads a page once and keeps none",
                .{ page.who.text, page.who.text },
            );
            if (page.in) |in| try before.names_known_check(in);
            switch (page.act) {
                .clicks => |text| try before.names_literal_check(text.source, text.text),
                .types => |types| {
                    try before.names_literal_check(types.control.source, types.control.text);
                    if (check_steps.PageStep.name_typed(types.text.text)) |name| {
                        if (!before.name_known(name)) {
                            try before.unknown_refuse(types.text.source, name);
                        }
                    } else try before.names_literal_check(types.text.source, types.text.text);
                },
                .sees => {},
            }
            for (page.expected) |answer| {
                const operation = Project.operation_from_name(answer.action.text) orelse {
                    try before.refuse(.action_unreached, answer.action, "the project has no " ++
                        "action `{s}`", .{answer.action.text}, "write the action the press " ++
                        "calls and the status it answers: `-> retry_payment ok`", .{});
                    continue;
                };
                try before.status_check(operation, answer.status);
            }
            for (page.page) |*line| try before.page_line_check(line);
        }

        /// Every `$name` of an id a step is narrowed to has a value.
        fn names_known_check(before: *Before, word: Word) Error!void {
            var pos: usize = 0;
            while (check_steps.name_next(word.text, pos)) |name| {
                const text = word.text[name.start + 1 .. name.end];
                if (!before.name_known(text)) {
                    try before.unknown_refuse(word.part(name.start, name.end), text);
                }
                pos = name.end;
            }
        }

        /// The words on a button are taken as they are, as a page's text
        /// is: one with a known `$name` in it would never be found.
        fn names_literal_check(before: *Before, source: Word, text: []const u8) Error!void {
            const name = before.name_known_in(text) orelse return;
            try before.refuse(.value_in_page_text, source, "`${s}` is not looked up here", .{
                name,
            }, "write the words the page shows. A value is typed whole: `ann types " ++
                "\"${s}\" in \"Code\"`", .{name});
        }

        fn request_check(
            before: *Before,
            request: *const check_steps.Request,
            said: bool,
        ) Error!void {
            try before.person_note(request.who);
            if (request.opens) before.opened_note(request.who.text);
            // The path's names, then the body's: in the order written.
            var pos: usize = 0;
            while (check_steps.name_next(request.path.text, pos)) |name| {
                try before.name_note(request.path.part(name.start, name.end));
                pos = name.end;
            }
            if (request.body) |body| {
                try before.data_check(body);
                if (body.text.len > Project.request_body_max()) {
                    try before.refuse(.limit, body, "{d} bytes", .{body.text.len}, "the " ++
                        "project's `body_max` is {d} bytes: the server answers a longer one " ++
                        "itself, before any handler", .{
                        Project.request_body_max(),
                    });
                }
            }
            for (request.page) |*line| try before.page_line_check(line);

            const path = try before.path_with_ids(request.path.text);
            const reached = operation_reached(request.method, path) orelse
                return before.path_refuse(request);
            if (!said) return;
            const expected = request.expected;
            if (std.mem.eql(u8, expected.action.text, Project.operation_name(reached))) {
                return before.status_check(reached, expected.status);
            }
            try before.refuse(
                .action_unreached,
                expected.action,
                "this path reaches `{s}`",
                .{Project.operation_name(reached)},
                "write `-> {s} <status>`, one of its statuses: {s}",
                .{ Project.operation_name(reached), try before.statuses_list(reached) },
            );
        }

        fn person_note(before: *Before, who: Word) Error!void {
            for (before.people.const_slice()) |person| {
                if (std.mem.eql(u8, person, who.text)) return;
            }
            if (before.people.full()) return before.refuse(
                .limit,
                who,
                "one person too many",
                .{},
                "a test has at most {d} people",
                .{check_steps.people_max},
            );
            before.people.push(who.text);
        }

        /// The path as the server matches it: each `$name` an id, and no
        /// query. A value of `let` may be other than an id; whether the
        /// path is then one of the action's shows as the test runs.
        fn path_with_ids(before: *Before, text: []const u8) Error![]const u8 {
            const id = "f" ** 32;
            var path: std.ArrayListUnmanaged(u8) = .empty;
            var pos: usize = 0;
            while (check_steps.name_next(text, pos)) |name| {
                try path.appendSlice(before.arena, text[pos..name.start]);
                try path.appendSlice(before.arena, id);
                pos = name.end;
            }
            try path.appendSlice(before.arena, text[pos..]);
            const query = std.mem.indexOfScalar(u8, path.items, '?') orelse path.items.len;
            return path.items[0..query];
        }

        /// The action a request is for, as the server finds it
        /// (`route_table.zig`), or null.
        fn operation_reached(method: http.Method, path: []const u8) ?Operation {
            const found = Project.route_find(method, path) orelse return null;
            return Project.routes()[found.index].operation;
        }

        fn path_refuse(before: *Before, request: *const check_steps.Request) Error!void {
            var list: std.ArrayListUnmanaged(u8) = .empty;
            var shown: u32 = 0;
            const first = path_first(request.path.text);
            // Those that begin as it does, then the others.
            for ([_]bool{ true, false }) |alike| {
                for (Project.routes()) |route| {
                    // `/order` and `/orders`: one begins the other.
                    const start = path_first(route.pattern);
                    const begins = std.mem.startsWith(u8, start, first) or
                        (start.len > 1 and std.mem.startsWith(u8, first, start));
                    if (begins != alike) continue;
                    if (shown == paths_shown_max) break;
                    if (shown > 0) try list.appendSlice(before.arena, ", ");
                    shown += 1;
                    try list.writer(before.arena).print("{s} {s}", .{
                        check_steps.method_text(route.method),
                        route.pattern,
                    });
                }
            }
            if (Project.routes().len == 0) try list.appendSlice(before.arena, "none");
            const more = Project.routes().len - shown;
            if (more > 0) try list.writer(before.arena).print(", and {d} more", .{more});
            try before.refuse(.path_unknown, request.path, "no action has {s} {s}", .{
                check_steps.method_text(request.method),
                request.path.text,
            }, "the project's paths: {s}; an `:id` is a `$name`, in lowercase letters, digits " ++
                "and `_`, or 32 hex digits", .{list.items});
        }

        /// `/orders` of `/orders/:id/cancel`.
        fn path_first(path: []const u8) []const u8 {
            assert(path[0] == '/');
            return path[0 .. std.mem.indexOfAnyPos(u8, path, 1, "/?") orelse path.len];
        }

        fn page_line_check(before: *Before, line: *const check_steps.PageLine) Error!void {
            // A selector's `$names` are filled in, as an id's of `in #...`.
            if (line.has) |has| try before.names_known_check(has.selector);
            const name = before.name_known_in(line.text) orelse return;
            const at = if (line.has) |has| has.text_source orelse line.source else line.source;
            try before.refuse(.value_in_page_text, at, "`${s}` is not looked up here", .{
                name,
            }, "write what the page says around it; what the app keeps is `expect " ++
                "SELECT ...`", .{});
        }

        fn status_check(before: *Before, operation: Operation, status: Word) Error!void {
            for (Project.operation_statuses()[@intFromEnum(operation)]) |answered| {
                if (std.mem.eql(u8, Project.status_name(answered), status.text)) return;
            }
            try before.refuse(.status_never, status, "`{s}` does not answer `{s}`", .{
                Project.operation_name(operation),
                status.text,
            }, "its statuses: {s}", .{try before.statuses_list(operation)});
        }

        fn statuses_list(before: *Before, operation: Operation) Error![]const u8 {
            const statuses = Project.operation_statuses()[@intFromEnum(operation)];
            const names = try before.arena.alloc([]const u8, statuses.len);
            for (names, statuses) |*name, status| name.* = Project.status_name(status);
            return before.names_list(names);
        }

        fn operations_list(before: *Before, operations: []const Operation) Error![]const u8 {
            const names = try before.arena.alloc([]const u8, operations.len);
            for (names, operations) |*name, operation| name.* = Project.operation_name(operation);
            return before.names_list(names);
        }

        /// `ok, not_found`, or `none`.
        fn names_list(before: *Before, names: []const []const u8) Error![]const u8 {
            if (names.len == 0) return "none";
            return std.mem.join(before.arena, ", ", names);
        }

        // --- Workers ---

        fn worker_end_check(
            before: *Before,
            end: *const check_steps.WorkerEnd,
            said: bool,
        ) Error!void {
            if (!before.name_known(end.id.text)) try before.unknown_refuse(end.id, end.id.text);
            // Before the data it ended with: a worker was given nothing
            // that its own end is the first to name.
            if (end.given) |given| try before.given_check(given);
            switch (end.ending) {
                .named => |named| if (named.data) |data| {
                    try before.data_check(data);
                    if (data.text.len > protocol.worker_result_max) {
                        try before.refuse(.limit, data, "{d} bytes", .{data.text.len}, "a " ++
                            "worker gives an action at most {d} bytes", .{
                            protocol.worker_result_max,
                        });
                    }
                },
                .threw, .timed_out, .no_answer => {},
            }
            const operation = Project.operation_from_name(end.worker.text);
            if (operation == null or !operation.?.is_worker()) {
                return before.refuse(
                    .worker_unknown,
                    end.worker,
                    "not a worker",
                    .{},
                    "the project's workers: {s}",
                    .{try before.workers_list()},
                );
            }
            try before.ending_check(operation.?, end, said);
        }

        /// The `$names` of what a worker was given: each a whole string,
        /// and one that has a value. A new id was given to no worker.
        fn given_check(before: *Before, given: Word) Error!void {
            assert(given.text[0] == '{');
            assert(given.text.len <= check_steps.given_size_max);
            var texts: check_steps.DataTexts = .{ .data = given.text };
            while (texts.next()) |found| {
                const word = given.part(found.start + 1, found.end - 1);
                if (found.name()) |name| {
                    if (!before.name_known(name)) try before.unknown_refuse(word, name);
                } else if (before.name_known_in(found.text)) |name| {
                    try before.refuse(.value_inside_text, word, "not the value of `${s}`", .{
                        name,
                    }, "a value is the whole text: `\"id\": \"${s}\"`", .{name});
                }
            }
        }

        fn workers_list(before: *Before) Error![]const u8 {
            var workers: std.ArrayListUnmanaged(Operation) = .empty;
            var operations = Project.operations();
            while (operations.next()) |operation| {
                if (operation.is_worker()) try workers.append(before.arena, operation);
            }
            return before.operations_list(workers.items);
        }

        fn ending_check(
            before: *Before,
            worker: Operation,
            end: *const check_steps.WorkerEnd,
            said: bool,
        ) Error!void {
            const failure: Operation = Project.worker_failures()[@intFromEnum(worker)].?;
            const named = Project.worker_operations()[@intFromEnum(worker)];
            switch (end.ending) {
                .named => |ending| {
                    for (named) |operation| {
                        const name = Project.operation_name(operation);
                        if (!std.mem.eql(u8, name, ending.action.text)) continue;
                        // The action is on the step's own line: said or not.
                        if (!said) return;
                        return before.status_check(operation, end.status);
                    }
                    try before.refuse(.ending_never, ending.action, "`{s}` never names it", .{
                        Project.operation_name(worker),
                    }, "the actions it names: {s}; or `ends threw`, `ends timed out`, `ends no " ++
                        "answer`, which run `{s}`", .{
                        try before.operations_list(named), Project.operation_name(failure),
                    });
                },
                .threw, .timed_out, .no_answer => |action| {
                    if (!said) return;
                    if (std.mem.eql(u8, action.text, Project.operation_name(failure))) {
                        return before.status_check(failure, end.status);
                    }
                    try before.refuse(.ending_never, action, "a failed run of `{s}` runs " ++
                        "`{s}`", .{
                        Project.operation_name(worker), Project.operation_name(failure),
                    }, "write `-> {s} " ++
                        "<status>`, one of its statuses: {s}", .{
                        Project.operation_name(failure), try before.statuses_list(failure),
                    });
                },
            }
        }

        // --- The clock ---

        fn at_check(before: *Before, at: check_steps.At, line: Word, first: bool) void {
            const seconds = @as(u64, at.minutes) * std.time.s_per_min;
            if (!first and seconds < before.now_seconds) {
                return before.refusals.add(
                    .time_backwards,
                    line,
                    "before the time it is here",
                    "a test begins at " ++ check_steps.start_text ++ " unless its first step " ++
                        "is `at ...`; after that, write a later time, or `after 10m`",
                );
            }
            before.now_seconds = seconds;
        }

        /// A cron of the project, and no later than a server's own schedule
        /// ever holds one back (`cron.Schedule.invariants`): its interval,
        /// or the longest wait after a run that failed.
        fn runs_late_check(before: *Before, late: *const check_steps.RunsLate) Error!void {
            const operation = Project.operation_from_name(late.cron.text);
            const interval_ms = if (operation) |found|
                Project.cron_intervals_ms()[@intFromEnum(found)]
            else
                null;
            if (interval_ms == null) {
                const crons = try before.crons_list();
                if (crons.len == 0) return before.refuse(
                    .cron_unknown,
                    late.cron,
                    "not a cron",
                    .{},
                    "the project has no cron: one is `// [cron] .{s}` and `// every 30s` " ++
                        "above its `[prefetch]` and `[handle]`",
                    .{late.cron.text},
                );
                return before.refuse(
                    .cron_unknown,
                    late.cron,
                    "not a cron",
                    .{},
                    "the project's crons: {s}",
                    .{crons},
                );
            }
            const most_seconds = @max(interval_ms.?, protocol.cron_backoff_max_ms) /
                std.time.ms_per_s;
            assert(most_seconds <= check_steps.late_seconds_max);
            assert(late.late.seconds() > 0);
            if (late.late.seconds() <= most_seconds) return;
            try before.refuse(.late_range, late.time, "more than {s}", .{
                try before.seconds_text(most_seconds),
            }, "`{s}` is `// every {s}`: write at most `{s} runs {s} late`", .{
                late.cron.text,
                try before.seconds_text(interval_ms.? / std.time.ms_per_s),
                late.cron.text,
                try before.seconds_text(most_seconds),
            });
        }

        fn crons_list(before: *Before) Error![]const u8 {
            var crons: std.ArrayListUnmanaged(Operation) = .empty;
            var operations = Project.operations();
            while (operations.next()) |operation| {
                if (Project.cron_intervals_ms()[@intFromEnum(operation)] == null) continue;
                try crons.append(before.arena, operation);
            }
            return before.operations_list(crons.items);
        }

        /// A length of time as a step writes it: in the largest unit that
        /// holds it whole.
        fn seconds_text(before: *Before, seconds: u64) Error![]const u8 {
            assert(seconds > 0);
            if (seconds % std.time.s_per_hour == 0) {
                return std.fmt.allocPrint(before.arena, "{d}h", .{seconds / std.time.s_per_hour});
            }
            if (seconds % std.time.s_per_min == 0) {
                return std.fmt.allocPrint(before.arena, "{d}m", .{seconds / std.time.s_per_min});
            }
            return std.fmt.allocPrint(before.arena, "{d}s", .{seconds});
        }

        // --- The values of `$names` ---

        fn name_known(before: *const Before, name: []const u8) bool {
            assert(check_steps.name_valid(name));
            for (before.names.const_slice()) |known| {
                if (std.mem.eql(u8, known, name)) return true;
            }
            return false;
        }

        /// The first `$name` with a value in a text, without its `$`.
        fn name_known_in(before: *const Before, text: []const u8) ?[]const u8 {
            var pos: usize = 0;
            while (check_steps.name_next(text, pos)) |name| {
                const known = text[name.start + 1 .. name.end];
                if (before.name_known(known)) return known;
                pos = name.end;
            }
            return null;
        }

        /// A `$name`, with its `$`, where a new one is a new id.
        fn name_note(before: *Before, word: Word) Error!void {
            assert(word.text[0] == '$');
            const name = word.text[1..];
            if (before.name_known(name)) return;
            if (before.names.full()) return before.refuse(
                .limit,
                word,
                "one `$name` too many",
                .{},
                "a test has at most {d}",
                .{check_steps.names_max},
            );
            before.names.push(name);
        }

        fn unknown_refuse(before: *Before, word: Word, name: []const u8) Error!void {
            const known: []const u8 = if (before.names.empty()) "none" else try std.mem.concat(
                before.arena,
                u8,
                &.{ "$", try std.mem.join(before.arena, ", $", before.names.const_slice()) },
            );
            try before.refuse(
                .value_unknown,
                word,
                "nothing gave `${s}` a value",
                .{name},
                "send it in a request above, or take it from the database with `let {s} = " ++
                    "SELECT ...`; the names with a value here: {s}",
                .{ name, known },
            );
        }

        /// The `$names` of a JSON object: a whole string that is a value,
        /// and none anywhere else.
        fn data_check(before: *Before, data: Word) Error!void {
            assert(data.text[0] == '{');
            var texts: check_steps.DataTexts = .{ .data = data.text };
            while (texts.next()) |found| {
                const word = data.part(found.start + 1, found.end - 1);
                if (found.name() != null) {
                    try before.name_note(word);
                } else if (before.name_known_in(found.text)) |name| {
                    try before.refuse(.value_inside_text, word, "not the value of `${s}`", .{
                        name,
                    }, "a value is the whole text: `\"id\": \"${s}\"`", .{name});
                }
            }
        }

        // --- SQL ---

        fn expect_check(
            before: *Before,
            expect: *const check_steps.Expect,
            said: bool,
        ) Error!void {
            // Pair: with no `->`, no row is expected (`check_steps.zig`).
            assert(said == (expect.rows.len > 0));
            const statement = try before.sql_check(expect.sql) orelse return;
            for (expect.rows) |row| {
                if (row.values.len == statement.columns) continue;
                try before.refuse(.row_columns, row.source, "{d} where the SELECT has {d}", .{
                    row.values.len,
                    statement.columns,
                }, "write a value for each column, with commas between: text that holds a " ++
                    "comma is in double quotes", .{});
            }
            if (expect.rows.len > 1 and !statement.ordered) {
                try before.refuse(.rows_unordered, expect.sql, "no ORDER BY", .{}, "add `ORDER " ++
                    "BY` with a column that tells the rows apart", .{});
            }
        }

        fn let_check(before: *Before, let: *const check_steps.Let) Error!void {
            if (try before.sql_check(let.sql)) |statement| {
                if (statement.columns != 1) {
                    try before.refuse(.row_columns, let.sql, "{d} columns", .{
                        statement.columns,
                    }, "a `let` keeps one value: select one column", .{});
                }
            }
            try before.name_give(let.name);
        }

        /// The name a `let` or a `packs` gives a value: a new one.
        fn name_give(before: *Before, name: Word) Error!void {
            if (before.name_known(name.text)) {
                return before.refuse(.value_known, name, "`${s}` has a value already", .{
                    name.text,
                }, "give this one another name", .{});
            }
            if (before.names.full()) return before.refuse(
                .limit,
                name,
                "one `$name` too many",
                .{},
                "a test has at most {d}",
                .{check_steps.names_max},
            );
            before.names.push(name.text);
        }

        const Statement = struct { columns: u32, ordered: bool };

        /// Prepare a step's SQL as a handler's is: null when it was
        /// refused.
        fn sql_check(before: *Before, sql: Word) Error!?Statement {
            assert(sql.text.len > 0);
            assert(sql.text.len <= protocol.sql_max);
            const total = before.refusals.total;
            const ordered = try before.sql_names_check(sql);

            authorizer.statement_begin(.handler);
            defer authorizer.statement_end();

            var stmt: ?*c.sqlite3_stmt = null;
            var tail: [*c]const u8 = null;
            const size: c_int = @intCast(sql.text.len);
            const code = c.sqlite3_prepare_v2(before.db, sql.text.ptr, size, &stmt, &tail);
            defer _ = c.sqlite3_finalize(stmt);

            if (code != c.SQLITE_OK) {
                try before.sql_refuse(sql);
                return null;
            }
            assert(c.sqlite3_stmt_readonly(stmt) != 0);
            const end = @intFromPtr(tail) - @intFromPtr(sql.text.ptr);
            if (std.mem.indexOfNonePos(u8, sql.text, end, " \t\r;")) |more| {
                try before.refuse(.sql_refused, sql.part(more, sql.text.len), "a second " ++
                    "statement", .{}, "a step is one SELECT", .{});
            }
            try before.parameters_check(stmt.?, sql);
            if (before.refusals.total > total) return null;
            const columns = c.sqlite3_column_count(stmt);
            assert(columns > 0);
            return .{ .columns = @intCast(columns), .ordered = ordered };
        }

        /// Its `$names`, in the order they are written, and whether its
        /// rows are ordered: an ORDER BY of the whole query, not of one
        /// inside it.
        fn sql_names_check(before: *Before, sql: Word) Error!bool {
            var tokens: SqlTokens = .{ .sql = sql.text };
            var depth: u32 = 0;
            var ordered = false;
            while (tokens.next()) |token| {
                const word = sql.part(token.start, token.end);
                switch (token.kind) {
                    .open => depth += 1,
                    .close => depth -|= 1,
                    .word => if (depth == 0 and std.ascii.eqlIgnoreCase(word.text, "ORDER")) {
                        ordered = true;
                    },
                    .name => if (!before.name_known(word.text[1..])) {
                        try before.unknown_refuse(word, word.text[1..]);
                    },
                    .quoted => if (before.name_known_in(word.text)) |name| {
                        try before.refuse(.value_inside_text, word, "text, not the value of " ++
                            "`${s}`", .{name}, "in SQL a value stands without quotes: `WHERE id " ++
                            "= ${s}`", .{name});
                    },
                }
            }
            return ordered;
        }

        /// Every parameter is a `$name`, whole.
        fn parameters_check(before: *Before, stmt: *c.sqlite3_stmt, sql: Word) Error!void {
            const count: usize = @intCast(c.sqlite3_bind_parameter_count(stmt));
            for (1..count + 1) |index| {
                const pointer = c.sqlite3_bind_parameter_name(stmt, @intCast(index));
                const parameter: []const u8 = if (pointer == null) "?" else std.mem.span(pointer);
                if (parameter[0] == '$' and check_steps.name_valid(parameter[1..])) continue;
                return before.refuse(.sql_parameter, sql, "`{s}` has no value", .{
                    parameter,
                }, "a parameter is a `$name` of the test: `WHERE id = $lamp`", .{});
            }
        }

        /// SQLite does not prepare it: its words, at the place it gives.
        fn sql_refuse(before: *Before, sql: Word) Error!void {
            const offset = c.sqlite3_error_offset(before.db);
            const place = if (offset < 0 or offset >= sql.text.len) sql else place: {
                const start: usize = @intCast(offset);
                const end = std.mem.indexOfAnyPos(u8, sql.text, start + 1, " \t,;()=<>") orelse
                    sql.text.len;
                break :place sql.part(start, end);
            };
            const help = "schema.sql holds the tables as they are now";
            try before.refuse(.sql_refused, place, "{s}", .{
                sqlite.error_message(before.db),
            }, "{s}", .{if (authorizer.refused()) |effect| effect.words() else help});
        }
    };
}

/// Whether the rows of `sql` are ordered, as `sql_names_check` reads it:
/// an ORDER BY of the whole query. `repl` asks it before it prints
/// several rows as lines of an `expect`, which are refused of a query
/// that is not (`repl_shown.zig`).
pub fn sql_ordered(sql: []const u8) bool {
    var tokens: SqlTokens = .{ .sql = sql };
    var depth: u32 = 0;
    while (tokens.next()) |token| switch (token.kind) {
        .open => depth += 1,
        .close => depth -|= 1,
        .word => {
            const word = sql[token.start..token.end];
            if (depth == 0 and std.ascii.eqlIgnoreCase(word, "ORDER")) return true;
        },
        .name, .quoted => {},
    };
    return false;
}

/// The parts of a statement that the checks read, by SQLite's rules for
/// where a text, a comment and a name end. Everything else is passed
/// over: whether it is SQL is SQLite's to say.
pub const SqlTokens = struct {
    sql: []const u8,
    pos: usize = 0,

    const Token = struct {
        kind: enum { open, close, word, name, quoted },
        start: usize,
        end: usize,
    };

    pub fn next(tokens: *SqlTokens) ?Token {
        const sql = tokens.sql;
        while (tokens.pos < sql.len) {
            const start = tokens.pos;
            switch (sql[start]) {
                '(' => return tokens.take(.open, start + 1),
                ')' => return tokens.take(.close, start + 1),
                '\'', '"', '`' => return tokens.take(.quoted, quoted_end(sql, start, sql[start])),
                '[' => return tokens.take(.quoted, find_end(sql, start + 1, "]")),
                '-' => tokens.pos = if (std.mem.startsWith(u8, sql[start..], "--"))
                    // To the line's end, and a step's SQL is one line.
                    sql.len
                else
                    start + 1,
                '/' => tokens.pos = if (std.mem.startsWith(u8, sql[start..], "/*"))
                    find_end(sql, start + 2, "*/")
                else
                    start + 1,
                '$' => {
                    if (check_steps.name_next(sql, start)) |name| {
                        if (name.start == start) return tokens.take(.name, name.end);
                    }
                    tokens.pos = start + 1;
                },
                else => {
                    if (word_byte(sql[start])) return tokens.take(.word, word_end(sql, start));
                    tokens.pos = start + 1;
                },
            }
            assert(tokens.pos > start);
        }
        return null;
    }

    fn take(tokens: *SqlTokens, kind: @FieldType(Token, "kind"), end: usize) Token {
        const start = tokens.pos;
        assert(end > start);
        assert(end <= tokens.sql.len);
        tokens.pos = end;
        return .{ .kind = kind, .start = start, .end = end };
    }

    /// Past the closing quote: a quote written twice is one of the text.
    fn quoted_end(sql: []const u8, start: usize, quote: u8) usize {
        var pos = start + 1;
        while (std.mem.indexOfScalarPos(u8, sql, pos, quote)) |closing| {
            if (closing + 1 == sql.len or sql[closing + 1] != quote) return closing + 1;
            pos = closing + 2;
        }
        return sql.len;
    }

    fn find_end(sql: []const u8, start: usize, closing: []const u8) usize {
        const at = std.mem.indexOfPos(u8, sql, start, closing) orelse return sql.len;
        return at + closing.len;
    }

    fn word_end(sql: []const u8, start: usize) usize {
        var end = start;
        while (end < sql.len and word_byte(sql[end])) end += 1;
        return end;
    }

    /// A `$` within a word is the word's, as SQLite reads it.
    fn word_byte(byte: u8) bool {
        return std.ascii.isAlphanumeric(byte) or byte == '_' or byte == '$' or byte >= 0x80;
    }
};

// =====================================================================
// Tests
// =====================================================================

const testing = std.testing;
const SqliteStorage = @import("dte/storage.zig").SqliteStorage;

/// A project of each kind of action: two that share a path by another
/// method, one with an id, a worker with one action it names and one it fails to,
/// and two crons: one of every 30 seconds and one of every hour.
const TestProject = struct {
    pub const Operation = enum(u16) {
        list_lamps = 0,
        search_lamps = 1,
        get_lamp = 2,
        make_lamp = 3,
        ship_lamp = 4,
        lamp_shipped = 5,
        ship_failed = 6,
        tidy_lamps = 7,
        count_lamps = 8,

        pub fn is_worker(operation: Operation) bool {
            return operation == .ship_lamp;
        }
    };
    const Status = enum { ok, not_found, sold_out };
    const operations_named = project_shapes.EnumOperationsType(Operation);
    pub const operations = operations_named.operations;
    pub const operation_name = operations_named.operation_name;
    pub const operation_from_name = operations_named.operation_from_name;
    pub fn status_name(status: Status) []const u8 {
        return @tagName(status);
    }
    const Route = struct { operation: Operation, method: http.Method, pattern: []const u8 };
    pub fn route_find(method: http.Method, path: []const u8) ?route_table.Found {
        return route_table.find(routes_said, method, path);
    }
    pub fn routes() []const Route {
        return routes_said;
    }
    const routes_said: []const Route = &.{
        .{ .operation = .get_lamp, .method = .get, .pattern = "/lamps/:id" },
        .{ .operation = .list_lamps, .method = .get, .pattern = "/lamps" },
        .{ .operation = .search_lamps, .method = .get, .pattern = "/lamps/search" },
        .{ .operation = .make_lamp, .method = .post, .pattern = "/lamps" },
    };
    pub fn operation_statuses() []const []const Status {
        return &operation_statuses_said;
    }
    const operation_statuses_said = [_][]const Status{
        &.{.ok}, &.{.ok},               &.{ .ok, .not_found }, &.{ .ok, .sold_out },
        &.{},    &.{ .ok, .not_found }, &.{.ok},               &.{.ok},
        &.{.ok},
    };
    pub fn worker_failures() []const ?Operation {
        return &worker_failures_said;
    }
    const worker_failures_said = [_]?Operation{
        null, null, null, null, .ship_failed, null, null, null, null,
    };
    pub fn worker_operations() []const []const Operation {
        return &worker_operations_said;
    }
    const worker_operations_said = [_][]const Operation{
        &.{}, &.{}, &.{}, &.{}, &.{.lamp_shipped}, &.{}, &.{}, &.{}, &.{},
    };
    pub fn cron_intervals_ms() []const ?u32 {
        return &cron_intervals_ms_said;
    }
    const cron_intervals_ms_said = [_]?u32{
        null, null, null, null, null, null, null, 30_000, 3_600_000,
    };
    fn request_body_max() u32 {
        return 64;
    }
    fn uses_pack() bool {
        return true;
    }
};

const test_tables = "CREATE TABLE lamps (id TEXT PRIMARY KEY, name TEXT NOT NULL, stock INTEGER)";

/// Check a test of these steps against the project above.
fn test_check(arena: std.mem.Allocator, steps: []const u8, refusals: *Refusals) ![]const u8 {
    const Storage = SqliteStorage;
    var storage = try Storage.init(":memory:", null);
    defer storage.deinit();

    storage.script_execute(test_tables);
    const text = try std.fmt.allocPrint(arena, "test: a\n{s}", .{steps});
    const written = try check_steps.parse(arena, text, refusals) orelse {
        try refusals.write(std.io.getStdErr().writer(), .{ .path = "a.test", .content = text });
        return error.TestUnexpectedResult;
    };
    try BeforeType(TestProject).check(arena, storage.db, &.{}, &written, refusals);
    return text;
}

test "check: the help of a line not understood names this project's own" {
    const names = check_names.of(TestProject);
    const Case = struct { check_refusal.Kind, []const u8, []const u8, *const check_names.Names };
    for ([_]Case{
        .{ .answer_missing, "ann POST /lamps {}", "`-> make_lamp ok`; its statuses: ok, " ++
            "sold_out", names },
        .{ .answer_form, "ann GET /lamps/$lamp?a=1\n  -> ok", "`-> get_lamp ok`; its " ++
            "statuses: ok, not_found", names },
        // A path no action has: another action, as one is written.
        .{ .answer_missing, "ann POST /lamp", "`-> make_lamp ok`", names },
        .{ .answer_missing, "ann clicks \"Add\"", "`-> make_lamp ok`; when", names },
        .{ .answer_form, "ship_lamp $lamp ends threw\n  -> ok", "`-> ship_failed ok`; its " ++
            "statuses: ok", names },
        .{ .ending_form, "ship_lamp $lamp ended ok", "`ship_lamp $lamp ends " ++
            "lamp_shipped {...}`, or `ends threw`", names },
        .{ .step_unknown, "ship_lamp ends threw", "`ship_lamp $id ends " ++
            "lamp_shipped {...}`", names },
        .{ .ending_form, "sell_lamp $lamp ended", "the project's workers: ship_lamp;", names },
        .{ .ending_form, "ship_lamp $lamp ended", "the project has no worker,", check_names.of(
            TestProjectBare,
        ) },
    }) |case| {
        errdefer std.debug.print("{s}\n", .{case[1]});
        var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena_state.deinit();

        const arena = arena_state.allocator();
        const text = try std.fmt.allocPrint(arena, "test: a\n{s}\n", .{case[1]});
        var refusals: Refusals = .{ .names = case[3] };
        try testing.expect(try check_steps.parse(arena, text, &refusals) == null);
        try testing.expectEqual(1, refusals.total);
        const refusal = refusals.items.get(0);
        try testing.expectEqual(case[0], refusal.kind);
        errdefer std.debug.print("{s}\n", .{refusal.help});
        try testing.expect(std.mem.indexOf(u8, refusal.help, case[2]) != null);
        try testing.expect(std.mem.indexOf(u8, refusal.help, "order") == null);
        try testing.expect(std.mem.indexOf(u8, refusal.help, "payment") == null);
    }
}

/// A project with one page, and no worker.
const TestProjectBare = struct {
    pub const Operation = enum(u16) {
        home = 0,

        pub fn is_worker(_: Operation) bool {
            return false;
        }
    };
    const Route = struct { operation: Operation, method: http.Method, pattern: []const u8 };
    pub fn route_find(method: http.Method, path: []const u8) ?route_table.Found {
        return route_table.find(routes_said, method, path);
    }
    pub fn routes() []const Route {
        return routes_said;
    }
    const routes_said: []const Route = &.{.{ .operation = .home, .method = .get, .pattern = "/" }};
    const Status = enum { ok };
    const operations_named = project_shapes.EnumOperationsType(Operation);
    pub const operations = operations_named.operations;
    pub const operation_name = operations_named.operation_name;
    pub const operation_from_name = operations_named.operation_from_name;
    pub fn status_name(status: Status) []const u8 {
        return @tagName(status);
    }
    pub fn operation_statuses() []const []const Status {
        return &operation_statuses_said;
    }
    const operation_statuses_said = [_][]const Status{&.{.ok}};
    pub fn worker_failures() []const ?Operation {
        return &worker_failures_said;
    }
    const worker_failures_said = [_]?Operation{null};
    pub fn worker_operations() []const []const Operation {
        return &worker_operations_said;
    }
    const worker_operations_said = [_][]const Operation{&.{}};
};

const test_setup =
    \\ann POST /lamps {"id": "$lamp"}
    \\    -> make_lamp ok
    \\
;

test "check: whether a query's rows are ordered" {
    try std.testing.expect(sql_ordered("SELECT id FROM lamps ORDER BY id"));
    try std.testing.expect(sql_ordered("SELECT id FROM lamps order by id"));
    try std.testing.expect(!sql_ordered("SELECT id FROM lamps"));
    // Of the whole query, not of one inside it, and not in a text.
    try std.testing.expect(!sql_ordered("SELECT 1 FROM (SELECT id FROM lamps ORDER BY id)"));
    try std.testing.expect(!sql_ordered("SELECT 'ORDER BY' FROM lamps"));
}

test "check: a test of what the project has is let through" {
    var arena_instance = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_instance.deinit();

    const arena = arena_instance.allocator();
    for ([_][]const u8{
        "ann GET /lamps\n    -> list_lamps ok",
        "ann GET /lamps?q=red\n    -> list_lamps ok",
        "ann GET /lamps/search?q=red\n    -> search_lamps ok",
        // A lamp nobody made, and one by its digits.
        "ann GET /lamps/$nope\n    -> get_lamp not_found",
        "ann GET /lamps/" ++ "0f" ** 16 ++ "\n    -> get_lamp not_found",
        test_setup ++ "ship_lamp $lamp ends lamp_shipped {\"by\": \"$post\"}\n    -> not_found",
        test_setup ++ "ship_lamp $lamp ends timed out\n    -> ship_failed ok",
        test_setup ++ "let name = SELECT name FROM lamps\nship_lamp $lamp ends lamp_shipped\n" ++
            "    given {\"id\": \"$lamp\", \"to\": [{\"name\": \"$name\"}], \"for\": \"$5\"}\n" ++
            "    -> ok",
        test_setup ++ "let name = SELECT name FROM lamps WHERE id = $lamp\n" ++
            "expect SELECT id, stock FROM lamps WHERE name = $name;\n    -> a, 1",
        "expect SELECT id FROM lamps ORDER BY id\n    -> a\n    -> b",
        // A price is no name, and neither is a text that is not one's.
        "ann POST /lamps {\"name\": \"$5\", \"note\": \"pay $total\"}\n    -> make_lamp ok\n" ++
            "    hides \"$5\"",
        "expect SELECT count(*) FROM lamps WHERE name = '$5' -- (\n    -> 0",
        "at 2000-01-01 00:00\nafter 1h\nat 2000-01-01 01:00",
        "ann packs $photo jpg 48213 public\nann POST /lamps {\"name\": \"$photo\"}\n" ++
            "    -> make_lamp ok\nexpect SELECT id FROM lamps WHERE name = $photo\n    -> a",
        // A cron is late by its interval at most, or by the five minutes
        // a server holds one back after a run that failed.
        "tidy_lamps runs 1s late\ntidy_lamps runs 5m late\ncount_lamps runs 1h late",
        "at 2000-01-01 00:00\ncount_lamps runs 3600s late\nafter 1h",
    }) |steps| {
        var refusals: Refusals = .{};
        const text = try test_check(arena, steps, &refusals);
        try refusals.write(std.io.getStdErr().writer(), .{ .path = "a.test", .content = text });
        try testing.expectEqual(@as(u32, 0), refusals.total);
    }
}

test "check: a step on a page is held to the page a person opened, and to the project" {
    var arena_instance = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_instance.deinit();

    const arena = arena_instance.allocator();
    const opens = "ann opens /lamps\n    -> list_lamps ok\n";
    for ([_][]const u8{
        opens ++ "ann sees\n    shows \"Lamp\"",
        opens ++ "ann clicks \"Make\"\n    -> make_lamp ok\n    -> list_lamps ok",
        test_setup ++ opens ++ "ann clicks \"Make\" in #lamp-$lamp\n    -> nothing",
        test_setup ++ opens ++ "ann types \"$lamp\" in \"Id\"",
        // A price is no name.
        opens ++ "ann types \"$5\" in \"Price\"",
    }) |steps| {
        var refusals: Refusals = .{};
        const text = try test_check(arena, steps, &refusals);
        try refusals.write(std.io.getStdErr().writer(), .{ .path = "a.test", .content = text });
        try testing.expectEqual(@as(u32, 0), refusals.total);
    }

    const Kind = check_refusal.Kind;
    const cases = [_]struct { Kind, []const u8, []const u8 }{
        .{ .page_closed, "ann", "ann sees" },
        .{ .page_closed, "ann", "ann GET /lamps\n  -> list_lamps ok\nann sees" },
        // Each person has a page of their own.
        .{ .page_closed, "bob", opens ++ "bob clicks \"A\"\n  -> nothing" },
        .{ .action_unreached, "make", opens ++ "ann clicks \"A\"\n  -> make ok" },
        .{ .status_never, "sold", opens ++ "ann clicks \"A\"\n  -> make_lamp sold" },
        .{ .value_unknown, "\"$lamp\"", opens ++ "ann types \"$lamp\" in \"Id\"" },
    };
    for (cases) |case| {
        var refusals: Refusals = .{};
        const text = try test_check(arena, case[2], &refusals);
        errdefer {
            const stderr = std.io.getStdErr().writer();
            refusals.write(stderr, .{ .path = "a.test", .content = text }) catch {};
        }
        try testing.expectEqual(@as(u32, 1), refusals.total);
        const refusal = refusals.items.get(0);
        try testing.expectEqual(case[0], refusal.kind);
        try testing.expectEqualStrings(case[1], refusal.span.text(text));
    }
}

test "check: what the project does not have is refused, at its place" {
    var arena_instance = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_instance.deinit();

    const Kind = check_refusal.Kind;
    // The steps after the setup, what is under the caret, and a part of
    // the help.
    const cases = [_]struct { Kind, []const u8, []const u8, []const u8 }{
        .{ .path_unknown, "/lamp", "GET /lamps/:id, GET /lamps,", "ann GET /lamp\n  -> a ok" },
        .{ .path_unknown, "/lamps", "POST /lamps", "ann PUT /lamps\n  -> make_lamp ok" },
        .{ .path_unknown, "/lamps/7", "32 hex digits", "ann GET /lamps/7\n  -> get_lamp ok" },
        .{
            .path_unknown,
            "/lamps/$oldLamp",
            "`$name`, in lowercase letters",
            "ann GET /lamps/$oldLamp\n  -> get_lamp ok",
        },
        .{
            .action_unreached,
            "get_lamp",
            "-> list_lamps <status>",
            "ann GET /lamps\n  -> get_lamp ok",
        },
        .{
            .status_never,
            "sold",
            "its statuses: ok, sold_out",
            "ann POST /lamps {}\n  -> make_lamp sold",
        },
        // The status exists, and is another action's.
        .{
            .status_never,
            "sold_out",
            "its statuses: ok, not_found",
            "ann GET /lamps/$lamp\n  -> get_lamp sold_out",
        },
        .{ .limit, "{" ++ " " ** 63 ++ "}", "64 bytes", "ann POST /lamps {" ++ " " ** 63 ++
            "}\n  -> make_lamp ok" },
        .{ .worker_unknown, "make_lamp", "ship_lamp", "make_lamp $lamp ends threw\n  -> a ok" },
        .{ .worker_unknown, "ship", "ship_lamp", "ship $lamp ends threw\n  -> ship_failed ok" },
        .{
            .ending_never,
            "make_lamp",
            "the actions it names: lamp_shipped;",
            "ship_lamp $lamp ends make_lamp\n  -> ok",
        },
        .{
            .ending_never,
            "lamp_shipped",
            "-> ship_failed <status>",
            "ship_lamp $lamp ends threw\n  -> lamp_shipped ok",
        },
        .{
            .status_never,
            "not_found",
            "its statuses: ok",
            "ship_lamp $lamp ends no answer\n  -> ship_failed not_found",
        },
        .{
            .value_unknown,
            "lmap",
            "with a value here: $lamp",
            "ship_lamp $lmap ends threw\n  -> ship_failed ok",
        },
        .{
            .value_unknown,
            "$lmap",
            "with a value here: $lamp",
            "expect SELECT stock FROM lamps WHERE id = $lmap\n  -> 1",
        },
        // What a worker was given holds no new id, not even one that its
        // end names, or a step below.
        .{
            .value_unknown,
            "$lmap",
            "with a value here: $lamp",
            "ship_lamp $lamp ends threw\n  given {\"a\": [\"$lmap\"]}\n  -> ship_failed ok",
        },
        .{
            .value_unknown,
            "$post",
            "with a value here: $lamp",
            "ship_lamp $lamp ends lamp_shipped {\"by\": \"$post\"}\n" ++
                "  given {\"by\": \"$post\"}\n  -> ok\nann GET /lamps/$post\n  -> get_lamp ok",
        },
        .{
            .value_inside_text,
            "id-$lamp",
            "is the whole text",
            "ship_lamp $lamp ends threw\n  given {\"a\": \"id-$lamp\"}\n  -> ship_failed ok",
        },
        // No cron: an action, a worker, and a name the project has not.
        .{ .cron_unknown, "make_lamp", "crons: tidy_lamps, count_lamps", "make_lamp runs 1s late" },
        .{ .cron_unknown, "ship_lamp", "crons: tidy_lamps, count_lamps", "ship_lamp runs 1s late" },
        .{ .cron_unknown, "tidy", "crons: tidy_lamps, count_lamps", "tidy runs 20s late" },
        // Later than its interval, and than a failed run's five minutes.
        .{
            .late_range,
            "301s",
            "`tidy_lamps` is `// every 30s`: write at most `tidy_lamps runs 5m late`",
            "tidy_lamps runs 301s late",
        },
        .{
            .late_range,
            "61m",
            "`count_lamps` is `// every 1h`: write at most `count_lamps runs 1h late`",
            "count_lamps runs 61m late",
        },
        .{ .value_known, "lamp", "another name", "let lamp = SELECT 1" },
        .{ .value_known, "lamp", "another name", "ann packs $lamp jpg 1 public" },
        .{
            .value_inside_text,
            "id-$lamp",
            "is the whole text",
            "ann POST /lamps {\"id\": \"id-$lamp\"}\n  -> make_lamp ok",
        },
        .{
            .value_inside_text,
            "$lamp",
            "is the whole text",
            "ann POST /lamps {\"$lamp\": 1}\n  -> make_lamp ok",
        },
        .{
            .value_inside_text,
            "'$lamp'",
            "without quotes",
            "expect SELECT stock FROM lamps WHERE id = '$lamp'\n  -> 1",
        },
        .{
            .value_in_page_text,
            "\"lamp $lamp\"",
            "expect SELECT",
            "ann GET /lamps\n  -> list_lamps ok\n  hides \"lamp $lamp\"",
        },
        // A line that looks for an element: its selector's `$names` have
        // values, and its text holds none.
        .{
            .value_unknown,
            "$shade",
            "send it in a request above",
            "ann GET /lamps\n  -> list_lamps ok\n  shows #lamp-$shade",
        },
        .{
            .value_in_page_text,
            "\"lamp $lamp\"",
            "expect SELECT",
            "ann GET /lamps\n  -> list_lamps ok\n  shows #lamps \"lamp $lamp\"",
        },
        .{ .sql_refused, "stok", "schema.sql", "expect SELECT stok FROM lamps\n  -> 1" },
        .{ .sql_refused, "lamps", "schema.sql", "expect SELECT stock FORM lamps x\n  -> 1" },
        .{ .sql_refused, "DELETE FROM lamps", "one SELECT", "expect SELECT 1; " ++
            "DELETE FROM lamps\n  -> 1" },
        .{ .sql_refused, "random", "randomness", "expect SELECT random()\n  -> 1" },
        .{
            .sql_parameter,
            "SELECT name FROM lamps WHERE id = ?",
            "a `$name`",
            "expect SELECT name FROM lamps WHERE id = ?\n  -> 1",
        },
        .{
            .sql_parameter,
            "SELECT name FROM lamps WHERE id = :lamp",
            "a `$name`",
            "expect SELECT name FROM lamps WHERE id = :lamp\n  -> 1",
        },
        .{ .row_columns, "1", "for each column", "expect SELECT id, stock FROM lamps\n  -> 1" },
        .{ .row_columns, "SELECT id, stock FROM lamps", "one column", "let a = SELECT id, " ++
            "stock FROM lamps" },
        // The order of a query inside it, or in its text, is not its own.
        .{
            .rows_unordered,
            "SELECT 'ORDER BY' FROM (SELECT id FROM lamps ORDER BY id)",
            "ORDER BY",
            "expect SELECT 'ORDER BY' FROM (SELECT id FROM lamps ORDER BY id)\n  -> a\n  -> b",
        },
        .{ .time_backwards, "at 2026-01-01 00:00", "a later time", "after 1s\n" ++
            "at 2026-01-01 00:00" },
    };
    for (cases) |case| {
        _ = arena_instance.reset(.retain_capacity);
        const arena = arena_instance.allocator();
        var refusals: Refusals = .{};
        const steps = try std.mem.concat(arena, u8, &.{ test_setup, case[3] });
        const text = try test_check(arena, steps, &refusals);
        errdefer {
            const stderr = std.io.getStdErr().writer();
            stderr.print("for:\n{s}\n", .{text}) catch {};
            refusals.write(stderr, .{ .path = "a.test", .content = text }) catch {};
        }
        try testing.expectEqual(@as(u32, 1), refusals.total);
        const refusal = refusals.items.get(0);
        try testing.expectEqual(case[0], refusal.kind);
        try testing.expectEqualStrings(case[1], refusal.span.text(text));
        try testing.expect(std.mem.indexOf(u8, refusal.help, case[2]) != null);
    }
}

test "check: a file is added only where the project takes them" {
    var arena_instance = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_instance.deinit();

    const arena = arena_instance.allocator();
    const Without = struct {
        const Operation = TestProject.Operation;
        const Status = TestProject.Status;
        const operations = TestProject.operations;
        const operation_name = TestProject.operation_name;
        const operation_from_name = TestProject.operation_from_name;
        const status_name = TestProject.status_name;
        const routes = TestProject.routes;
        const route_find = TestProject.route_find;
        const operation_statuses = TestProject.operation_statuses;
        const worker_failures = TestProject.worker_failures;
        const worker_operations = TestProject.worker_operations;
        const cron_intervals_ms = TestProject.cron_intervals_ms;
        const request_body_max = TestProject.request_body_max;
        fn uses_pack() bool {
            return false;
        }
    };
    var storage = try SqliteStorage.init(":memory:", null);
    defer storage.deinit();

    var refusals: Refusals = .{};
    const text = "test: a\nann packs $photo jpg 1 private";
    const written = (try check_steps.parse(arena, text, &refusals)).?;
    try BeforeType(TestProject).check(arena, storage.db, &.{}, &written, &refusals);
    try testing.expectEqual(0, refusals.total);
    try BeforeType(Without).check(arena, storage.db, &.{}, &written, &refusals);
    try testing.expectEqual(1, refusals.total);
    try testing.expectEqual(.packs_unused, refusals.items.get(0).kind);
}

test "check: at a limit of names, and one over it" {
    var arena_instance = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_instance.deinit();

    const arena = arena_instance.allocator();
    for ([_]struct { []const u8, []const u8, u32 }{
        .{ "ann GET /lamps/$n", "", check_steps.names_max },
        .{ "p", " GET /lamps", check_steps.people_max },
    }) |case| {
        for ([_]u32{ 0, 1 }) |over| {
            var steps: std.ArrayListUnmanaged(u8) = .empty;
            const action = if (case[1].len == 0) "get_lamp" else "list_lamps";
            for (0..case[2] + over) |index| {
                try steps.writer(arena).print("{s}{d}{s}\n  -> {s} ok\n", .{
                    case[0], index, case[1], action,
                });
            }
            var refusals: Refusals = .{};
            _ = try test_check(arena, steps.items, &refusals);
            try testing.expectEqual(over, refusals.total);
            if (over > 0) try testing.expectEqual(.limit, refusals.items.get(0).kind);
        }
    }
}

/// Check a list, and a test of these steps that may play it.
fn test_check_list(
    arena: std.mem.Allocator,
    list_text: []const u8,
    steps: []const u8,
    refusals: *Refusals,
) !struct { list: check_lists.List, content: []const u8 } {
    const Storage = SqliteStorage;
    var storage = try Storage.init(":memory:", null);
    defer storage.deinit();

    storage.script_execute(test_tables);
    var list: check_lists.List = .{
        .name = "make",
        .path = "tests/make.steps",
        .content = list_text,
        .written = null,
        .values = &.{},
        .refusals = .{},
    };
    list.written = (try check_steps.parse_list(arena, list_text, &list.refusals)).?;
    list.values = try check_lists.values_used(arena, list.written.?.steps);
    const Checker = BeforeType(TestProject);
    try Checker.check_list(arena, storage.db, &list.written.?, list.values, &list.refusals);
    const content = try std.fmt.allocPrint(arena, "test: a\n{s}", .{steps});
    const written = (try check_steps.parse(arena, content, refusals)).?;
    try Checker.check(arena, storage.db, &.{list}, &written, refusals);
    return .{ .list = list, .content = content };
}

const test_list =
    \\steps: make a lamp, and read its name
    \\
    \\they POST /lamps {"id": "$lamp", "n": "$count"}
    \\    -> make_lamp ok
    \\let name = SELECT name FROM lamps WHERE id = $lamp AND stock > $least
    \\they GET /lamps/$lamp
    \\    -> get_lamp ok
;

test "check: what a line gives a list is what the list uses" {
    var arena_instance = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_instance.deinit();

    const Kind = check_refusal.Kind;
    const Case = struct { ?Kind, []const u8, []const u8, []const u8 };
    const right = "{\"lamp\": \"$lamp\", \"count\": 2, \"least\": 1}";
    for ([_]Case{
        .{ null, "", "", "ann plays make " ++ right },
        // The id it makes is the test's from then on, and its `let` is not.
        .{ null, "", "", "ann plays make " ++ right ++ "\nexpect SELECT 1 WHERE $lamp = 1\n -> 1" },
        .{ .value_unknown, "$name", "a value here: $lamp", "ann plays make " ++ right ++
            "\nexpect SELECT $name\n    -> 1" },
        .{ null, "", "", "ann plays make " ++ right ++ "\nlet name = SELECT 1\n" ++
            "bob plays make {\"lamp\": \"$two\", \"count\": \"$name\", \"least\": \"$name\"}" },
        .{
            .list_value_missing,
            "make",
            "ann plays make {\"lamp\": ..., \"count\": ..., \"least\": ...}",
            "ann plays make {\"lamp\": \"$lamp\", \"count\": 2}",
        },
        .{ .list_value_missing, "make", "ann plays make {", "ann plays make" },
        .{
            .list_value_unused,
            "colour",
            "the values it uses: lamp, count, least",
            "ann plays make {\"lamp\": \"$lamp\", \"count\": 2, \"least\": 1, \"colour\": \"red\"}",
        },
        .{
            .list_value_unused,
            "name",
            "a step of the list gives `$name`",
            "ann plays make {\"lamp\": \"$lamp\", \"count\": 2, \"least\": 1, \"name\": \"red\"}",
        },
        .{ .list_unknown, "mkae", "did you mean `make`?", "ann plays mkae {}" },
        // New in SQL, before any request sent it.
        .{
            .value_unknown,
            "\"$few\"",
            "a value here: none",
            "ann plays make {\"lamp\": \"$lamp\", \"count\": 2, \"least\": \"$few\"}",
        },
        .{
            .value_unknown,
            "\"$few\"",
            "a value here: none",
            "ann plays make {\"count\": \"$few\", \"lamp\": \"$lamp\", \"least\": \"$few\"}",
        },
        .{
            .value_inside_text,
            "\"a $lamp\"",
            "is the whole text",
            test_setup ++ "ann plays make {\"lamp\": \"a $lamp\", \"count\": 2, \"least\": 1}",
        },
    }) |case| {
        _ = arena_instance.reset(.retain_capacity);
        const arena = arena_instance.allocator();
        var refusals: Refusals = .{};
        const found = try test_check_list(arena, test_list, case[3], &refusals);
        errdefer {
            const file: build_diagnostic.File = .{ .path = "a.test", .content = found.content };
            refusals.write(std.io.getStdErr().writer(), file) catch {};
        }
        try testing.expectEqual(@as(u32, 0), found.list.refusals.total);
        try testing.expectEqual(@as(u32, @intFromBool(case[0] != null)), refusals.total);
        const refusal = if (case[0] == null) continue else refusals.items.get(0);
        try testing.expectEqual(case[0].?, refusal.kind);
        try testing.expectEqualStrings(case[1], refusal.span.text(found.content));
        try testing.expect(std.mem.indexOf(u8, refusal.help, case[2]) != null);
    }
}

test "check: a list is held to the project where it is written" {
    var arena_instance = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_instance.deinit();

    const Kind = check_refusal.Kind;
    const Case = struct { ?Kind, []const u8, []const u8 };
    for ([_]Case{
        .{ .status_never, "sold", "they POST /lamps {}\n  -> make_lamp sold" },
        .{ .path_unknown, "/lamp", "they GET /lamp\n  -> get_lamp ok" },
        .{ .sql_refused, "stok", "expect SELECT stok FROM lamps WHERE id = $lamp\n  -> 1" },
        // Known from the first step on, as it is a whole value further down.
        .{ .value_inside_text, "a $lamp", "they POST /lamps {\"id\": \"a $lamp\"}\n" ++
            "  -> make_lamp ok\nthey GET /lamps/$lamp\n  -> get_lamp ok" },
        .{ .value_unknown, "$name", "expect SELECT $name\n  -> 1\nlet name = SELECT 1" },
        .{ .time_backwards, "at 2026-01-01 00:00", "at 2026-01-02 00:00\nat 2026-01-01 00:00" },
        .{ null, "", "at 2000-01-01 00:00" },
    }) |case| {
        _ = arena_instance.reset(.retain_capacity);
        const arena = arena_instance.allocator();
        var refusals: Refusals = .{};
        const text = try std.fmt.allocPrint(arena, "steps: a\n{s}", .{case[2]});
        const found = try test_check_list(arena, text, "after 1s", &refusals);
        try testing.expectEqual(@as(u32, 0), refusals.total);
        const total: u32 = @intFromBool(case[0] != null);
        try testing.expectEqual(total, found.list.refusals.total);
        const refusal = if (case[0] == null) continue else found.list.refusals.items.get(0);
        try testing.expectEqual(case[0].?, refusal.kind);
        try testing.expectEqualStrings(case[1], refusal.span.text(text));
    }
}

test "check: a list that sets the clock is held to where a test plays it" {
    var arena_instance = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_instance.deinit();

    const arena = arena_instance.allocator();
    const list = "steps: a\nat 2025-01-02 00:00\nafter 1h";
    for ([_]struct { []const u8, u32 }{
        .{ "ann plays make", 0 },
        .{ "ann plays make\nat 2025-01-02 01:00", 0 },
        .{ "ann plays make\nat 2025-01-02 00:59", 1 },
        .{ "after 1s\nann plays make", 1 },
        .{ "ann plays make\nann plays make", 1 },
    }) |case| {
        var refusals: Refusals = .{};
        _ = try test_check_list(arena, list, case[0], &refusals);
        try testing.expectEqual(case[1], refusals.total);
        if (case[1] > 0) try testing.expectEqual(.time_backwards, refusals.items.get(0).kind);
    }
}
