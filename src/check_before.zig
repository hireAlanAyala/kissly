//! What is refused of a written test before it runs, from what the build
//! knows of the project: a path no action has, an action the path does
//! not reach, a status it never answers, a worker or an ending it does
//! not have, SQL that does not prepare on its database, a `$name` with
//! no value (`docs/plans/action-tests.md`). Such a test could only fail,
//! or pass for a reason that is not the one it states.
//!
//! What a request's body holds is not checked: that is the application's
//! own answer.
//!
//! `BeforeType` takes the project: the server's own tables of it
//! (`app.zig`), so that what is let through is what the server does.

const std = @import("std");
const assert = std.debug.assert;
const authorizer = @import("framework/authorizer.zig");
const check_refusal = @import("check_refusal.zig");
const check_steps = @import("check_steps.zig");
const http = @import("framework/http.zig");
const parse = @import("framework/parse.zig");
const protocol = @import("framework/protocol.zig");
const project_shapes = @import("framework/project.zig");
const sqlite = @import("framework/sqlite.zig");
const stdx = @import("stdx");
const c = sqlite.c;

const Refusals = check_refusal.Refusals;
const Word = check_steps.Word;

/// The most paths a refused path is shown beside: enough to see the one
/// that was meant, those that begin as it does first.
const paths_shown_max = 12;

/// `Project` gives `Operation` (with `is_worker`), `routes`,
/// `operation_statuses`, `worker_failures`, `worker_operations` and
/// `request_body_max`, as `app.zig` does.
pub fn BeforeType(comptime Project: type) type {
    return struct {
        const Before = @This();
        const Operation = Project.Operation;

        arena: std.mem.Allocator,
        /// A database with the project's tables, whose rows are not read.
        db: *c.sqlite3,
        refusals: *Refusals,
        people: stdx.BoundedArrayType([]const u8, check_steps.people_max) = .{},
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
            written: *const check_steps.Test,
            refusals: *Refusals,
        ) Error!void {
            assert(written.steps.len > 0);
            assert(refusals.total == 0);
            var before: Before = .{ .arena = arena, .db = db, .refusals = refusals };
            for (written.steps, 0..) |*step, index| {
                switch (step.action) {
                    .request => |*request| try before.request_check(request),
                    .worker_end => |*end| try before.worker_end_check(end),
                    .expect => |*expect| try before.expect_check(expect),
                    .let => |*let| try before.let_check(let),
                    .at => |at| before.at_check(at, step.line, index == 0),
                    .after => |after| before.now_seconds += after.seconds(),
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

        // --- Requests ---

        fn request_check(
            before: *Before,
            request: *const check_steps.Request,
        ) Error!void {
            try before.person_note(request.who);
            // The path's names, then the body's: in the order written.
            var pos: usize = 0;
            while (check_steps.name_next(request.path.text, pos)) |name| {
                try before.name_note(request.path.part(name.start, name.end));
                pos = name.end;
            }
            if (request.body) |body| {
                try before.data_check(body);
                if (body.text.len > Project.request_body_max) {
                    try before.refuse(.limit, body, "{d} bytes", .{body.text.len}, "the " ++
                        "project's `body_max` is {d} bytes: the server answers a longer one " ++
                        "itself, before any handler", .{
                        Project.request_body_max,
                    });
                }
            }
            for (request.page) |*line| try before.page_line_check(line);

            const path = try before.path_with_ids(request.path.text);
            const reached = try before.operations_reached(request.method, path);
            if (reached.len == 0) return before.path_refuse(request);
            const expected = request.expected;
            for (reached) |operation| {
                if (!std.mem.eql(u8, expected.action.text, @tagName(operation))) continue;
                return before.status_check(operation, expected.status);
            }
            try before.refuse(
                .action_unreached,
                expected.action,
                "this path reaches `{s}`",
                .{try std.mem.join(before.arena, "` or `", try before.tags(reached))},
                "write `-> {s} <status>`, one of its statuses: {s}",
                .{ @tagName(reached[0]), try before.statuses_list(reached[0]) },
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
            const id = "0" ** 32;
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

        /// The actions a request may reach: every route of its method
        /// whose pattern the path matches and whose `:id` is an id, as
        /// the server matches them (`native_route` in `server.zig`). Two
        /// actions may share a path, and their `route` functions choose.
        fn operations_reached(
            before: *Before,
            method: http.Method,
            path: []const u8,
        ) Error![]const Operation {
            var reached: std.ArrayListUnmanaged(Operation) = .empty;
            @setEvalBranchQuota(project_shapes.branches_max);
            inline for (Project.routes) |route| {
                if (route.method == method) {
                    if (parse.match_route(path, route.pattern)) |params| {
                        if (parse.route_params_id(&params) != null) {
                            try reached.append(before.arena, route.operation);
                        }
                    }
                }
            }
            assert(reached.items.len <= Project.routes.len);
            return reached.items;
        }

        fn path_refuse(before: *Before, request: *const check_steps.Request) Error!void {
            var list: std.ArrayListUnmanaged(u8) = .empty;
            var shown: u32 = 0;
            const first = path_first(request.path.text);
            // Those that begin as it does, then the others.
            for ([_]bool{ true, false }) |alike| {
                for (Project.routes) |route| {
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
            if (Project.routes.len == 0) try list.appendSlice(before.arena, "none");
            const more = Project.routes.len - shown;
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
            const name = before.name_known_in(line.text) orelse return;
            try before.refuse(.value_in_page_text, line.source, "`${s}` is not looked up here", .{
                name,
            }, "write what the page says around it; what the app keeps is `expect " ++
                "SELECT ...`", .{});
        }

        fn status_check(before: *Before, operation: Operation, status: Word) Error!void {
            for (Project.operation_statuses[@intFromEnum(operation)]) |answered| {
                if (std.mem.eql(u8, @tagName(answered), status.text)) return;
            }
            try before.refuse(.status_never, status, "`{s}` does not answer `{s}`", .{
                @tagName(operation),
                status.text,
            }, "its statuses: {s}", .{try before.statuses_list(operation)});
        }

        fn statuses_list(before: *Before, operation: Operation) Error![]const u8 {
            return before.tags_list(Project.operation_statuses[@intFromEnum(operation)]);
        }

        /// `ok, not_found`, or `none`.
        fn tags_list(before: *Before, values: anytype) Error![]const u8 {
            if (values.len == 0) return "none";
            return std.mem.join(before.arena, ", ", try before.tags(values));
        }

        fn tags(before: *Before, values: anytype) Error![]const []const u8 {
            const names = try before.arena.alloc([]const u8, values.len);
            for (names, values) |*name, value| name.* = @tagName(value);
            return names;
        }

        // --- Workers ---

        fn worker_end_check(before: *Before, end: *const check_steps.WorkerEnd) Error!void {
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
            const operation = project_shapes.operation_from_name(Operation, end.worker.text);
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
            try before.ending_check(operation.?, end);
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
            @setEvalBranchQuota(project_shapes.branches_max);
            for (comptime std.enums.values(Operation)) |operation| {
                if (operation.is_worker()) try workers.append(before.arena, operation);
            }
            return before.tags_list(workers.items);
        }

        fn ending_check(
            before: *Before,
            worker: Operation,
            end: *const check_steps.WorkerEnd,
        ) Error!void {
            const failure: Operation = Project.worker_failures[@intFromEnum(worker)].?;
            const named = Project.worker_operations[@intFromEnum(worker)];
            switch (end.ending) {
                .named => |ending| {
                    for (named) |operation| {
                        if (!std.mem.eql(u8, @tagName(operation), ending.action.text)) continue;
                        return before.status_check(operation, end.status);
                    }
                    try before.refuse(.ending_never, ending.action, "`{s}` never names it", .{
                        @tagName(worker),
                    }, "the actions it names: {s}; or `ends threw`, `ends timed out`, `ends no " ++
                        "answer`, which run `{s}`", .{
                        try before.tags_list(named), @tagName(failure),
                    });
                },
                .threw, .timed_out, .no_answer => |action| {
                    if (std.mem.eql(u8, action.text, @tagName(failure))) {
                        return before.status_check(failure, end.status);
                    }
                    try before.refuse(.ending_never, action, "a failed run of `{s}` runs " ++
                        "`{s}`", .{ @tagName(worker), @tagName(failure) }, "write `-> {s} " ++
                        "<status>`, one of its statuses: {s}", .{
                        @tagName(failure), try before.statuses_list(failure),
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

        fn expect_check(before: *Before, expect: *const check_steps.Expect) Error!void {
            assert(expect.rows.len > 0);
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
            if (before.name_known(let.name.text)) {
                return before.refuse(.value_known, let.name, "`${s}` has a value already", .{
                    let.name.text,
                }, "give this one another name", .{});
            }
            if (before.names.full()) return before.refuse(
                .limit,
                let.name,
                "one `$name` too many",
                .{},
                "a test has at most {d}",
                .{check_steps.names_max},
            );
            before.names.push(let.name.text);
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

/// The parts of a statement that the checks read, by SQLite's rules for
/// where a text, a comment and a name end. Everything else is passed
/// over: whether it is SQL is SQLite's to say.
const SqlTokens = struct {
    sql: []const u8,
    pos: usize = 0,

    const Token = struct {
        kind: enum { open, close, word, name, quoted },
        start: usize,
        end: usize,
    };

    fn next(tokens: *SqlTokens) ?Token {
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
const SqliteStorageType = @import("framework/storage.zig").SqliteStorageType;

/// A project of each kind of action: two that share a path, one with an
/// id, and a worker with one action it names and one it fails to.
const TestProject = struct {
    const Operation = enum(u16) {
        list_lamps = 0,
        search_lamps = 1,
        get_lamp = 2,
        make_lamp = 3,
        ship_lamp = 4,
        lamp_shipped = 5,
        ship_failed = 6,

        fn is_worker(operation: Operation) bool {
            return operation == .ship_lamp;
        }
    };
    const Status = enum { ok, not_found, sold_out };
    const Route = struct { operation: Operation, method: http.Method, pattern: []const u8 };
    const routes: []const Route = &.{
        .{ .operation = .get_lamp, .method = .get, .pattern = "/lamps/:id" },
        .{ .operation = .list_lamps, .method = .get, .pattern = "/lamps" },
        .{ .operation = .search_lamps, .method = .get, .pattern = "/lamps" },
        .{ .operation = .make_lamp, .method = .post, .pattern = "/lamps" },
    };
    const operation_statuses = [_][]const Status{
        &.{.ok}, &.{.ok},               &.{ .ok, .not_found }, &.{ .ok, .sold_out },
        &.{},    &.{ .ok, .not_found }, &.{.ok},
    };
    const worker_failures = [_]?Operation{ null, null, null, null, .ship_failed, null, null };
    const worker_operations = [_][]const Operation{
        &.{}, &.{}, &.{}, &.{}, &.{.lamp_shipped}, &.{}, &.{},
    };
    const request_body_max = 64;
};

const test_tables = "CREATE TABLE lamps (id TEXT PRIMARY KEY, name TEXT NOT NULL, stock INTEGER)";

/// Check a test of these steps against the project above.
fn test_check(arena: std.mem.Allocator, steps: []const u8, refusals: *Refusals) ![]const u8 {
    const Storage = SqliteStorageType(null);
    var storage = try Storage.init(":memory:");
    defer storage.deinit();

    storage.script_execute(test_tables);
    const text = try std.fmt.allocPrint(arena, "test: a\n{s}", .{steps});
    const written = try check_steps.parse(arena, text, refusals) orelse {
        try refusals.write(std.io.getStdErr().writer(), .{ .path = "a.test", .content = text });
        return error.TestUnexpectedResult;
    };
    try BeforeType(TestProject).check(arena, storage.db, &written, refusals);
    return text;
}

const test_setup =
    \\ann POST /lamps {"id": "$lamp"}
    \\    -> make_lamp ok
    \\
;

test "check: a test of what the project has is let through" {
    var arena_instance = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_instance.deinit();

    const arena = arena_instance.allocator();
    for ([_][]const u8{
        "ann GET /lamps\n    -> list_lamps ok",
        "ann GET /lamps?q=red\n    -> search_lamps ok",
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
    }) |steps| {
        var refusals: Refusals = .{};
        const text = try test_check(arena, steps, &refusals);
        try refusals.write(std.io.getStdErr().writer(), .{ .path = "a.test", .content = text });
        try testing.expectEqual(@as(u32, 0), refusals.total);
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
        .{ .value_known, "lamp", "another name", "let lamp = SELECT 1" },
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
