//! Lists of steps (`tests/*.steps`), and the tests that play them.
//!
//!     steps: ask for a code by email, and give it back
//!
//!     they POST /login/request {"email": "$email"}
//!         -> request_login_code ok
//!     let code = SELECT code FROM login_codes WHERE email = $email
//!     they POST /login/verify {"email": "$email", "code": "$code"}
//!         -> verify_login_code ok
//!
//! `ann plays sign_in {"email": "ann@example.com"}` is these steps, done
//! by Ann. `expand` puts them in the place of the line, once the test and
//! its lists were found right (`check_before.zig`): `they` is made the
//! person, each value the call gives is written where the list has its
//! name, and what a `let` of the list names is given a name no other step
//! has. What comes out is a test like any other. So whatever plays it,
//! counts it or learns from it treats a list's steps as it treats the
//! same steps written out, and none of it knows of lists.
//!
//! Only a step's places tell: they are in the list's file, and `played`
//! holds that file and the line that played it, for a failure to show.
//!
//! A `$name` of a list is given by the call or by a `let` of the list, and
//! is refused otherwise. In a test, one first seen in a request is a new
//! id; in a list that would make a value the call forgot into an id.

const std = @import("std");
const assert = std.debug.assert;
const check_before = @import("check_before.zig");
const check_refusal = @import("check_refusal.zig");
const check_steps = @import("check_steps.zig");
const protocol = @import("framework/protocol.zig");

const Allocator = std.mem.Allocator;
const Plays = check_steps.Plays;
const Refusals = check_refusal.Refusals;
const Step = check_steps.Step;
const Test = check_steps.Test;
const Word = check_steps.Word;

/// A list's file, read.
pub const List = struct {
    /// What a test plays it by: the file's name without its `.steps`.
    name: []const u8,
    path: []const u8,
    content: []const u8,
    /// None when its text was refused.
    written: ?Test,
    /// The values a call gives, in the order the list first uses them.
    values: []const ValueUsed,
    refusals: Refusals,

    pub fn value_used(list: *const List, name: []const u8) ?*const ValueUsed {
        for (list.values) |*value| if (std.mem.eql(u8, value.name, name)) return value;
        return null;
    }

    /// Whether a `let` of the list gives the name.
    pub fn value_own(list: *const List, name: []const u8) bool {
        for (list.written.?.steps) |*step| {
            const given = step.action.name_given() orelse continue;
            if (std.mem.eql(u8, given.text, name)) return true;
        }
        return false;
    }
};

/// A `$name` of a list that the call gives.
pub const ValueUsed = struct {
    name: []const u8,
    /// Its first use is in a request, or in what a worker comes back
    /// with: one new to the test is a new id there.
    makes_id: bool,
    /// It names the run of a worker: a `$name` and no text.
    of_worker: bool = false,
};

pub fn find(lists: []const List, name: []const u8) ?*const List {
    for (lists) |*list| if (std.mem.eql(u8, list.name, name)) return list;
    return null;
}

/// The list whose name is the fewest letters from `name`; null when there
/// is none at all.
pub fn nearest(lists: []const List, name: []const u8) ?*const List {
    var near: ?*const List = null;
    var near_distance: u32 = std.math.maxInt(u32);
    for (lists) |*list| {
        const distance = letters_between(list.name, name);
        if (distance >= near_distance) continue;
        near = list;
        near_distance = distance;
    }
    return near;
}

/// Letters to add, take out or change to make one name the other
/// (Levenshtein's distance), a row of its table at a time.
fn letters_between(a: []const u8, b: []const u8) u32 {
    assert(a.len <= check_steps.name_size_max);
    assert(b.len <= check_steps.name_size_max);
    var row: [check_steps.name_size_max + 1]u32 = undefined;
    for (row[0 .. b.len + 1], 0..) |*cell, index| cell.* = @intCast(index);
    for (a, 0..) |byte_a, index_a| {
        var diagonal = row[0];
        row[0] = @intCast(index_a + 1);
        for (b, 0..) |byte_b, index_b| {
            const above = row[index_b + 1];
            const changed = diagonal + @intFromBool(byte_a != byte_b);
            row[index_b + 1] = @min(changed, @min(above, row[index_b]) + 1);
            diagonal = above;
        }
    }
    return row[b.len];
}

// =====================================================================
// What a list uses
// =====================================================================

/// The values the steps of a list use and give themselves no value: the
/// call gives them.
pub fn values_used(arena: Allocator, steps: []const Step) ![]const ValueUsed {
    var values: std.StringArrayHashMapUnmanaged(ValueUsed) = .empty;
    for (steps) |*step| switch (step.action) {
        .request => |*request| {
            try path_values_add(arena, &values, request.path.text);
            if (request.body) |body| try data_values_add(arena, &values, body.text, true);
        },
        .worker_end => |*end| {
            const entry = try values.getOrPut(arena, end.id.text);
            if (!entry.found_existing) entry.value_ptr.* = .{
                .name = end.id.text,
                .makes_id = false,
            };
            entry.value_ptr.of_worker = true;
            // In the order `check_before.zig` reads them.
            if (end.given) |given| try data_values_add(arena, &values, given.text, false);
            if (end.ending == .named) if (end.ending.named.data) |data| {
                try data_values_add(arena, &values, data.text, true);
            };
        },
        .expect => |*expect| try sql_values_add(arena, &values, expect.sql.text),
        .let => |*let| try sql_values_add(arena, &values, let.sql.text),
        .at, .after, .packs, .runs_late => {},
        // Refused by the parser.
        .plays, .page => unreachable,
    };
    for (steps) |*step| {
        if (step.action.name_given()) |given| _ = values.orderedRemove(given.text);
    }
    return values.values();
}

const Values = std.StringArrayHashMapUnmanaged(ValueUsed);

fn value_add(arena: Allocator, values: *Values, name: []const u8, makes_id: bool) !void {
    assert(check_steps.name_valid(name));
    const entry = try values.getOrPut(arena, name);
    if (entry.found_existing) return;
    entry.value_ptr.* = .{ .name = name, .makes_id = makes_id };
}

fn path_values_add(arena: Allocator, values: *Values, path: []const u8) !void {
    var pos: usize = 0;
    while (check_steps.name_next(path, pos)) |found| {
        pos = found.end;
        try value_add(arena, values, path[found.start + 1 .. found.end], true);
    }
}

fn data_values_add(arena: Allocator, values: *Values, data: []const u8, makes_id: bool) !void {
    var texts: check_steps.DataTexts = .{ .data = data };
    while (texts.next()) |found| {
        if (found.name()) |name| try value_add(arena, values, name, makes_id);
    }
}

fn sql_values_add(arena: Allocator, values: *Values, sql: []const u8) !void {
    var tokens: check_before.SqlTokens = .{ .sql = sql };
    while (tokens.next()) |token| {
        if (token.kind != .name) continue;
        try value_add(arena, values, sql[token.start + 1 .. token.end], false);
    }
}

// =====================================================================
// A test with the steps of its lists
// =====================================================================

/// `written` with the steps of each list in the place of the line that
/// plays it; as it is when none does. `check_before.zig` found the test
/// and its lists right: only a limit can refuse it here, and it is then
/// null.
pub fn expand(
    arena: Allocator,
    lists: []const List,
    written: *const Test,
    refusals: *Refusals,
) error{OutOfMemory}!?Test {
    assert(refusals.total == 0);
    const plays_any = for (written.steps) |*step| {
        if (step.action == .plays) break true;
    } else false;
    if (!plays_any) return written.*;

    var expander: Expander = .{ .arena = arena };
    try expander.names_take(written.steps);
    var steps: std.ArrayListUnmanaged(Step) = .empty;
    for (written.steps) |*step| {
        if (step.action == .plays) {
            const plays = &step.action.plays;
            const list = find(lists, plays.list.text).?;
            try expander.play(&steps, list, plays, step.line);
        } else {
            try steps.append(arena, step.*);
        }
        const over: []const u8 = if (expander.over) |over|
            over
        else if (steps.items.len > check_steps.steps_max)
            std.fmt.comptimePrint("{d} steps", .{check_steps.steps_max})
        else if (expander.names.count() > check_steps.names_max)
            std.fmt.comptimePrint("{d} `$names`", .{check_steps.names_max})
        else if (expander.filled_size > check_steps.file_size_max)
            std.fmt.comptimePrint("{d} bytes", .{check_steps.file_size_max})
        else
            continue;
        const why = try std.fmt.allocPrint(arena, "a test, with the steps of its lists and " ++
            "their values in it, has at most {s}", .{over});
        refusals.add(.limit, step.line, "too much from here on", why);
        return null;
    }
    for (steps.items) |*step| assert(step.action != .plays);
    return .{ .name = written.name, .from = written.from, .steps = steps.items };
}

const Expander = struct {
    arena: Allocator,
    /// The test's own `$names`, wherever they stand in it, and those
    /// that the lists' own steps gave.
    names: std.StringHashMapUnmanaged(void) = .empty,
    /// The bytes of the lists' texts with their values in them so far.
    /// Past a file's size nothing more is written: `expand` refuses it.
    filled_size: usize = 0,
    /// The limit of one step that a list's value took it over.
    over: ?[]const u8 = null,

    /// What each `$name` of the list being played is.
    const Given = std.StringHashMapUnmanaged(Plays.ListValue);

    fn names_take(expander: *Expander, steps: []const Step) !void {
        for (steps) |*step| {
            if (step.action == .let) {
                try expander.names.put(expander.arena, step.action.let.name.text, {});
            }
            if (step.action == .worker_end) {
                try expander.names.put(expander.arena, step.action.worker_end.id.text, {});
            }
            // Its line holds them all: what is under it uses no new one.
            const line = step.line.text;
            var pos: usize = 0;
            while (check_steps.name_next(line, pos)) |found| {
                pos = found.end;
                try expander.names.put(expander.arena, line[found.start + 1 .. found.end], {});
            }
        }
    }

    fn play(
        expander: *Expander,
        steps: *std.ArrayListUnmanaged(Step),
        list: *const List,
        plays: *const Plays,
        line: Word,
    ) !void {
        const arena = expander.arena;
        const played = try arena.create(check_steps.Played);
        played.* = .{
            .path = list.path,
            .content = list.content,
            .line = line,
            .values = plays.values,
        };
        var values: Given = .empty;
        for (plays.values) |*field| try values.put(arena, field.name.text, field.value);
        assert(values.count() == list.values.len);
        for (list.written.?.steps) |*step| {
            const name = (step.action.name_given() orelse continue).text;
            assert(!values.contains(name));
            try values.put(arena, name, .{ .name = try expander.name_new(name) });
        }
        // Not past the first step too many: `expand` counts them.
        const room = check_steps.steps_max + 1 -| steps.items.len;
        const list_steps = list.written.?.steps;
        for (list_steps[0..@min(room, list_steps.len)]) |*step| {
            if (expander.filled_size > check_steps.file_size_max) return;
            try steps.append(arena, .{
                .line = step.line,
                .action = try expander.action_filled(&step.action, plays.who.text, &values),
                .played = played,
            });
        }
    }

    /// `name`, or when the test has one, `name_2` and on: the first that
    /// is free.
    fn name_new(expander: *Expander, name: []const u8) ![]const u8 {
        const arena = expander.arena;
        var own = name;
        // Bounded: each number tried but the last is a name there is.
        var number: u32 = 2;
        while (expander.names.contains(own)) : (number += 1) {
            assert(number <= expander.names.count() + 2);
            // With room for its number: names are at most hundreds.
            const base = name[0..@min(name.len, check_steps.name_size_max - "_1000".len)];
            own = try std.fmt.allocPrint(arena, "{s}_{d}", .{ base, number });
        }
        assert(check_steps.name_valid(own));
        try expander.names.put(arena, own, {});
        return own;
    }

    fn action_filled(
        expander: *Expander,
        action: *const check_steps.Action,
        who: []const u8,
        values: *const Given,
    ) !check_steps.Action {
        switch (action.*) {
            .request => |*request| {
                assert(std.mem.eql(u8, request.who.text, check_steps.they));
                var filled = request.*;
                filled.who = word_with(request.who, who);
                filled.path = try expander.path_filled(request.path, values);
                if (request.body) |body| filled.body = try expander.data_filled(body, values);
                return .{ .request = filled };
            },
            .worker_end => |*end| {
                var filled = end.*;
                filled.id = word_with(end.id, values.get(end.id.text).?.name);
                if (end.given) |given| {
                    filled.given = try expander.data_filled(given, values);
                    if (filled.given.?.text.len > check_steps.given_size_max) {
                        expander.over = std.fmt.comptimePrint("{d} bytes in one `given`", .{
                            check_steps.given_size_max,
                        });
                    }
                }
                if (end.ending == .named) if (end.ending.named.data) |data| {
                    filled.ending.named.data = try expander.data_filled(data, values);
                };
                return .{ .worker_end = filled };
            },
            .expect => |*expect| return .{ .expect = .{
                .sql = try expander.sql_filled(expect.sql, values),
                .rows = expect.rows,
            } },
            .let => |*let| return .{ .let = .{
                .name = word_with(let.name, values.get(let.name.text).?.name),
                .sql = try expander.sql_filled(let.sql, values),
                .shown = let.name.text,
            } },
            .packs => |*packs| {
                assert(std.mem.eql(u8, packs.who.text, check_steps.they));
                var filled = packs.*;
                filled.who = word_with(packs.who, who);
                filled.name = word_with(packs.name, values.get(packs.name.text).?.name);
                filled.shown = packs.name.text;
                return .{ .packs = filled };
            },
            .at, .after, .runs_late => return action.*,
            .plays, .page => unreachable,
        }
    }

    /// `text` in the place of a word of the file.
    fn word_with(word: Word, text: []const u8) Word {
        assert(word.size == null);
        return .{ .text = text, .at = word.at, .size = @intCast(word.text.len) };
    }

    fn word_filled(expander: *Expander, word: Word, text: []const u8) Word {
        expander.filled_size += text.len;
        return word_with(word, text);
    }

    /// A value in a path is written as a path holds any text.
    fn path_filled(expander: *Expander, path: Word, values: *const Given) !Word {
        var filled: std.ArrayListUnmanaged(u8) = .empty;
        const writer = filled.writer(expander.arena);
        var pos: usize = 0;
        while (check_steps.name_next(path.text, pos)) |found| {
            if (filled.items.len > check_steps.file_size_max) break;
            try writer.writeAll(path.text[pos..found.start]);
            pos = found.end;
            switch (values.get(path.text[found.start + 1 .. found.end]).?) {
                .name => |name| try writer.print("${s}", .{name}),
                .text, .number => |text| for (text) |byte| switch (byte) {
                    'a'...'z', 'A'...'Z', '0'...'9', '-', '.', '_', '~' => {
                        try writer.writeByte(byte);
                    },
                    else => try writer.print("%{X:0>2}", .{byte}),
                },
            }
        }
        try writer.writeAll(path.text[pos..]);
        return expander.word_filled(path, filled.items);
    }

    /// A text of a JSON object that is a `$name` is made its value, a
    /// number as a number.
    fn data_filled(expander: *Expander, data: Word, values: *const Given) !Word {
        var filled: std.ArrayListUnmanaged(u8) = .empty;
        const writer = filled.writer(expander.arena);
        var texts: check_steps.DataTexts = .{ .data = data.text };
        var pos: usize = 0;
        while (texts.next()) |found| {
            const name = found.name() orelse continue;
            if (filled.items.len > check_steps.file_size_max) break;
            try writer.writeAll(data.text[pos..found.start]);
            pos = found.end;
            switch (values.get(name).?) {
                .name => |other| try writer.print("\"${s}\"", .{other}),
                .number => |number| try writer.writeAll(number),
                .text => |text| {
                    // One that would read as a `$name` has its `$` escaped:
                    // the call wrote it so, and meant the text.
                    const dollar = text.len > 1 and text[0] == '$' and
                        check_steps.name_valid(text[1..]);
                    if (dollar) {
                        try writer.print("\"\\u0024{s}\"", .{text[1..]});
                    } else {
                        try std.json.stringify(text, .{}, writer);
                    }
                },
            }
        }
        try writer.writeAll(data.text[pos..]);
        return expander.word_filled(data, filled.items);
    }

    /// A text as SQL holds it, on one line: a step is a line, wherever it
    /// is printed.
    fn sql_text_write(writer: anytype, text: []const u8) !void {
        const plain = for (text) |byte| {
            if (byte < ' ') break false;
        } else true;
        try writer.writeAll(if (plain) "'" else "('");
        for (text) |byte| switch (byte) {
            0...' ' - 1 => try writer.print("'||char({d})||'", .{byte}),
            '\'' => try writer.writeAll("''"),
            else => try writer.writeByte(byte),
        };
        try writer.writeAll(if (plain) "'" else "')");
    }

    /// A value in SQL is written as SQL holds it.
    fn sql_filled(expander: *Expander, sql: Word, values: *const Given) !Word {
        var filled: std.ArrayListUnmanaged(u8) = .empty;
        const writer = filled.writer(expander.arena);
        var tokens: check_before.SqlTokens = .{ .sql = sql.text };
        var pos: usize = 0;
        while (tokens.next()) |token| {
            if (token.kind != .name) continue;
            if (filled.items.len > check_steps.file_size_max) break;
            try writer.writeAll(sql.text[pos..token.start]);
            pos = token.end;
            switch (values.get(sql.text[token.start + 1 .. token.end]).?) {
                .name => |name| try writer.print("${s}", .{name}),
                // `a -$n` with a number below zero would begin a comment.
                .number => |number| try writer.print("({s})", .{number}),
                .text => |text| try sql_text_write(writer, text),
            }
        }
        try writer.writeAll(sql.text[pos..]);
        if (filled.items.len > protocol.sql_max) {
            expander.over = std.fmt.comptimePrint("{d} bytes in one query", .{protocol.sql_max});
        }
        return expander.word_filled(sql, filled.items);
    }
};

// =====================================================================
// Tests
// =====================================================================

const testing = std.testing;

/// A list of these steps, as it is read from a project.
pub fn test_list(arena: Allocator, name: []const u8, content: []const u8) !List {
    var refusals: Refusals = .{};
    const written = try check_steps.parse_list(arena, content, &refusals);
    try refusals.write(std.io.getStdErr().writer(), .{ .path = name, .content = content });
    return .{
        .name = name,
        .path = try std.fmt.allocPrint(arena, "tests/{s}.steps", .{name}),
        .content = content,
        .written = written.?,
        .values = try values_used(arena, written.?.steps),
        .refusals = .{},
    };
}

fn test_expand(arena: Allocator, lists: []const List, text: []const u8) !?Test {
    var refusals: Refusals = .{};
    const written = (try check_steps.parse(arena, text, &refusals)).?;
    const expanded = try expand(arena, lists, &written, &refusals);
    try testing.expectEqual(expanded == null, refusals.total == 1);
    if (expanded == null) try testing.expectEqual(.limit, refusals.items.get(0).kind);
    return expanded;
}

const sign_in =
    \\steps: ask for a code by email, and give it back
    \\
    \\they POST /login/request?for=$email {"email": "$email", "tries": "$tries"}
    \\    -> request_login_code ok
    \\send_mail $ask ends mail_sent {"to": "$email"}
    \\    given {"to": "$email", "n": "$tries"}
    \\    -> ok
    \\let code = SELECT code FROM login_codes WHERE email = $email AND n = 1 -$tries
    \\they POST /login/verify {"email": "$email", "code": "$code"}
    \\    -> verify_login_code ok
    \\    shows "Signed in"
    \\expect SELECT $code, '$code' FROM users
    \\    -> 1, 2
;

test "expand: played twice, a list is its steps written out twice, and nothing leaks" {
    var arena_instance = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_instance.deinit();

    const arena = arena_instance.allocator();
    const lists = [_]List{try test_list(arena, "sign_in", sign_in)};
    const expanded = (try test_expand(arena, &lists,
        \\test: two people
        \\let bob_ask = SELECT 1
        \\ann plays sign_in {"email": "ann o'hara@b.c", "tries": -5, "ask": "$ask"}
        \\bob plays sign_in {"email": "$mail", "tries": "3", "ask": "$bob_ask"}
        \\let code = SELECT 7
        \\ann GET /$code
        \\    -> home ok
    )).?;
    var text: std.ArrayListUnmanaged(u8) = .empty;
    try check_steps.write(text.writer(arena), &expanded);
    try testing.expectEqualStrings(
        \\test: two people
        \\
        \\let bob_ask = SELECT 1
        \\ann POST /login/request?for=ann%20o%27hara%40b.c {"email": "ann o'hara@b.c", "tries": -5}
        \\    -> request_login_code ok
        \\send_mail $ask ends mail_sent {"to": "ann o'hara@b.c"}
        \\    given {"to": "ann o'hara@b.c", "n": -5}
        \\    -> ok
        \\let code_2 = SELECT code FROM login_codes WHERE email = 'ann o''hara@b.c' AND n = 1 -(-5)
        \\ann POST /login/verify {"email": "ann o'hara@b.c", "code": "$code_2"}
        \\    -> verify_login_code ok
        \\    shows "Signed in"
        \\expect SELECT $code_2, '$code' FROM users
        \\    -> 1, 2
        \\bob POST /login/request?for=$mail {"email": "$mail", "tries": "3"}
        \\    -> request_login_code ok
        \\send_mail $bob_ask ends mail_sent {"to": "$mail"}
        \\    given {"to": "$mail", "n": "3"}
        \\    -> ok
        \\let code_3 = SELECT code FROM login_codes WHERE email = $mail AND n = 1 -'3'
        \\bob POST /login/verify {"email": "$mail", "code": "$code_3"}
        \\    -> verify_login_code ok
        \\    shows "Signed in"
        \\expect SELECT $code_3, '$code' FROM users
        \\    -> 1, 2
        \\let code = SELECT 7
        \\ann GET /$code
        \\    -> home ok
        \\
    , text.items);

    // Each place is in the file it was read from, whole.
    const second = &expanded.steps[8];
    try testing.expectEqualStrings("tests/sign_in.steps", second.played.?.path);
    try testing.expect(std.mem.startsWith(u8, second.played.?.line.text, "bob plays"));
    const word = second.action.let.name;
    try testing.expectEqualStrings("code_3", word.text);
    try testing.expectEqualStrings("code", sign_in[word.at..word.end()]);
    try testing.expectEqualStrings("code", second.action.let.shown.?);
    const body = second_body: {
        const request = &expanded.steps[4].action.request;
        break :second_body request.body.?.part(3, 5);
    };
    const whole = "{\"email\": \"$email\", \"code\": \"$code\"}";
    try testing.expectEqualStrings(whole, sign_in[body.at..body.end()]);
    try testing.expect(expanded.steps[0].played == null);
}

test "expand: a text that reads as a `$name` stays a text" {
    var arena_instance = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_instance.deinit();

    const arena = arena_instance.allocator();
    const content = "steps: a\nthey POST /$a {\"a\": \"$a\"}\n    -> b ok";
    const lists = [_]List{try test_list(arena, "a", content)};
    for ([_][2][]const u8{
        .{ "\"\\u0024lamp\"", "/%24lamp {\"a\": \"\\u0024lamp\"}" },
        .{ "\"$5\"", "/%245 {\"a\": \"$5\"}" },
        .{ "\"\"", "/ {\"a\": \"\"}" },
        .{ "1.50", "/1.50 {\"a\": 1.50}" },
        .{ "1e+3", "/1e%2B3 {\"a\": 1e+3}" },
    }) |case| {
        const format = "test: a\nann plays a {{\"a\": {s}}}";
        const text = try std.fmt.allocPrint(arena, format, .{case[0]});
        const expanded = (try test_expand(arena, &lists, text)).?;
        const request = &expanded.steps[0].action.request;
        const sent = try std.fmt.allocPrint(arena, "{s} {s}", .{
            request.path.text, request.body.?.text,
        });
        try testing.expectEqualStrings(case[1], sent);
    }
}

test "expand: at a limit of a test, and one over it" {
    var arena_instance = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_instance.deinit();

    const arena = arena_instance.allocator();
    const steps_max = check_steps.steps_max;
    const lists = [_]List{
        try test_list(arena, "waits", "steps: a\n" ++ "after 1s\n" ** (steps_max / 2)),
        try test_list(arena, "reads", "steps: a\nlet a = SELECT 1"),
        try test_list(arena, "sends", "steps: a\n" ++ "they GET /$a\n  -> b ok\n" ** 500),
    };
    const waits = "test: a\nann plays waits\nann plays waits\n";
    const full = (try test_expand(arena, &lists, waits)).?;
    try testing.expectEqual(@as(usize, steps_max), full.steps.len);
    try testing.expect(try test_expand(arena, &lists, waits ++ "after 1s") == null);
    try testing.expect(try test_expand(arena, &lists, waits ++ "ann plays waits") == null);

    const names_max = check_steps.names_max;
    const reads = "test: a\n" ++ "ann plays reads\n" ** names_max;
    const named = (try test_expand(arena, &lists, reads)).?;
    try testing.expectEqual(@as(usize, names_max), named.steps.len);
    try testing.expect(try test_expand(arena, &lists, reads ++ "ann plays reads") == null);

    const long = "{\"a\": \"" ++ "x" ** 2_000 ++ "\"}";
    const sends = "test: a\nann plays sends " ++ long;
    _ = (try test_expand(arena, &lists, sends)).?;
    const longer = "{\"a\": \"" ++ "x" ** 4_000 ++ "\"}";
    const long_too = "test: a\nann plays sends " ++ longer;
    try testing.expect(try test_expand(arena, &lists, long_too) == null);

    // One query, and what one worker was given.
    const copies = protocol.sql_max / 4_000 + 1;
    const wide = [_]List{
        try test_list(arena, "asks", "steps: a\nlet b = SELECT 1" ++ ", $a" ** copies),
        try test_list(arena, "told", "steps: a\npay $b ends paid\n  given {\"a\": [1" ++
            ", \"$a\"" ** (check_steps.given_size_max / 4_000 + 1) ++ "]}\n  -> ok"),
    };
    try testing.expect(try test_expand(arena, &wide, "test: a\nann plays asks " ++ longer) == null);
    _ = (try test_expand(arena, &wide, "test: a\nann plays asks {\"a\": 1}")).?;
    const told = "test: a\nann plays told {\"b\": \"$b\", ";
    try testing.expect(try test_expand(arena, &wide, told ++ longer[1..]) == null);
    _ = (try test_expand(arena, &wide, told ++ "\"a\": 1}")).?;
}

test "expand: a text of several lines is one line of SQL" {
    var arena_instance = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_instance.deinit();

    const arena = arena_instance.allocator();
    const lists = [_]List{try test_list(arena, "a", "steps: a\nlet b = SELECT $a")};
    const text = "test: a\nann plays a {\"a\": \"it's\\ntwo\"}";
    const expanded = (try test_expand(arena, &lists, text)).?;
    const sql = expanded.steps[0].action.let.sql.text;
    try testing.expectEqualStrings("SELECT ('it''s'||char(10)||'two')", sql);
}

test "nearest: the fewest letters away" {
    var arena_instance = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_instance.deinit();

    const arena = arena_instance.allocator();
    const lists = [_]List{
        try test_list(arena, "book_room", "steps: a\nafter 1s"),
        try test_list(arena, "sign_in", "steps: a\nafter 1s"),
    };
    try testing.expectEqualStrings("sign_in", nearest(&lists, "singin").?.name);
    try testing.expectEqualStrings("book_room", nearest(&lists, "book_a_room").?.name);
    try testing.expect(nearest(&.{}, "sign_in") == null);
    try testing.expectEqual(@as(u32, 3), letters_between("kitten", "sitting"));
    try testing.expectEqual(@as(u32, 4), letters_between("", "four"));
}
