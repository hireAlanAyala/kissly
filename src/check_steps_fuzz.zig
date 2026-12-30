//! Written test fuzzer: a test printed and parsed is the same test, and
//! nothing read from outside crashes the parser (`check_steps.zig`).
//!
//! Three kinds of event:
//!
//! - A random test of every step, with names and texts of every length
//!   the limits allow, JSON and SQL, page texts of any character, and
//!   values of every type (reals by their bits). Printed, then parsed:
//!   the same test, which prints the same bytes. What a worker was given
//!   differs from itself in nothing, and the line `check` shows for it
//!   (`check_failure.given_text`) is read as a `given` that holds. The
//!   texts its lines show (`check_shown.zig`) are those of its steps.
//! - A list of steps and a test that plays it, several times and with
//!   values of each kind (`check_lists.zig`): the list is read as it was
//!   printed, and the test with the list's steps in it is a test like any
//!   other, which prints as a text that parses to itself. Every place of
//!   it is within its own file.
//! - Such a text damaged (bytes changed, removed, repeated, lines
//!   exchanged): refused, each mistake within the file, and written; or
//!   parsed to a test that prints as a text that parses to itself.
//!
//! Follows TigerBeetle's fuzz pattern: library called by fuzz_tests.zig.

const std = @import("std");
const assert = std.debug.assert;
const check_failure = @import("check_failure.zig");
const check_has = @import("check_has.zig");
const check_lists = @import("check_lists.zig");
const check_page = @import("check_page.zig");
const check_refusal = @import("check_refusal.zig");
const check_shown = @import("check_shown.zig");
const check_steps = @import("check_steps.zig");
const http = @import("dte/http.zig");
const pack_name = @import("dte/pack_name.zig");
const pack_store = @import("dte/pack_store.zig");
const FuzzArgs = @import("fuzz_lib.zig").FuzzArgs;
const stdx = @import("stdx");
const PRNG = stdx.PRNG;

const log = std.log.scoped(.fuzz);

const Word = check_steps.Word;
const Text = std.ArrayListUnmanaged(u8);

/// The steps of a generated test: more than a person's, and few enough
/// that an event takes well under a millisecond.
const steps_max = 24;

pub fn main(allocator: std.mem.Allocator, args: FuzzArgs) !void {
    const events_max = args.events_max orelse 10_000;
    var prng = PRNG.from_seed(args.seed);
    var arena_instance = std.heap.ArenaAllocator.init(allocator);
    defer arena_instance.deinit();

    var stats: Stats = .{};
    for (0..events_max) |_| {
        _ = arena_instance.reset(.retain_capacity);
        const arena = arena_instance.allocator();
        if (prng.chance(PRNG.ratio(1, 4))) {
            try list_event(arena, &prng, &stats);
            continue;
        }
        const written = try test_random(arena, &prng);
        const text = try print(arena, &written);
        if (prng.chance(PRNG.ratio(1, 2))) {
            try same_expect(arena, &written, text);
            stats.printed += 1;
            if (written.from != null) stats.from += 1;
            for (written.steps) |step| {
                stats.actions[@intFromEnum(std.meta.activeTag(step.action))] += 1;
                if (step.action != .worker_end) continue;
                if (step.action.worker_end.given != null) stats.given += 1;
            }
        } else {
            const damaged = try damage(arena, &prng, text);
            if (try damaged_read(arena, damaged)) stats.accepted += 1 else stats.refused += 1;
        }
    }

    // The least a run of the smoke size reaches by a wide margin.
    if (events_max >= 1_000) {
        assert(stats.printed > 0);
        assert(stats.accepted > 0);
        assert(stats.refused > 0);
        for (stats.actions) |count| assert(count > 0);
        assert(stats.lists_played > 0);
        assert(stats.lists_over_limit < stats.lists_played);
        assert(stats.lists_refused > 0);
        assert(stats.given > 0);
        assert(stats.given < stats.actions[@intFromEnum(check_steps.Action.worker_end)]);
        assert(stats.from > 0);
        assert(stats.from < stats.printed);
    }
    log.info("check_steps_fuzz: {} events: {} printed and parsed, {} damaged and refused, {} " ++
        "damaged and taken, {} with a list played", .{
        events_max,     stats.printed,      stats.refused,
        stats.accepted, stats.lists_played,
    });
}

const Stats = struct {
    printed: u32 = 0,
    refused: u32 = 0,
    accepted: u32 = 0,
    actions: [std.meta.fields(check_steps.Action).len]u32 =
        .{0} ** std.meta.fields(check_steps.Action).len,
    /// The workers' ends that say what the worker was given.
    given: u32 = 0,
    /// The tests printed that begin from kept rows.
    from: u32 = 0,
    /// The tests with a list in them, those of them that went over a limit
    /// with it, and the lists damaged and refused.
    lists_played: u32 = 0,
    lists_over_limit: u32 = 0,
    lists_refused: u32 = 0,
};

fn list_event(arena: std.mem.Allocator, prng: *PRNG, stats: *Stats) !void {
    const list = try list_random(arena, prng);
    if (prng.chance(PRNG.ratio(1, 4))) {
        const damaged = try damage(arena, prng, list.content);
        var refusals: check_refusal.Refusals = .{};
        if (try check_steps.parse_list(arena, damaged, &refusals)) |read| {
            assert(refusals.total == 0);
            for (try check_lists.values_used(arena, read.steps)) |value| {
                assert(check_steps.name_valid(value.name));
            }
            return;
        }
        assert(refusals.total > 0);
        for (refusals.items.const_slice()) |refusal| assert(refusal.span.end <= damaged.len);
        stats.lists_refused += 1;
        return;
    }
    const steps = try arena.alloc(check_steps.Step, prng.range_inclusive(u32, 1, 6));
    var plays: u32 = 0;
    for (steps, 0..) |*step, index| {
        const play = index == 0 or prng.boolean();
        plays += @intFromBool(play);
        step.* = .{ .line = .{ .text = "" }, .action = if (play)
            .{ .plays = try plays_random(arena, prng, &list) }
        else
            try action_random(arena, prng, .written) };
        if (play or step.action != .plays) continue;
        // Another list's line, and there is none here.
        step.action = .{ .after = .{ .count = 1, .unit = .s } };
    }
    const written: check_steps.Test = .{ .name = .{ .text = "plays" }, .steps = steps };
    const text = try print(arena, &written);
    try same_expect(arena, &written, text);

    var refusals: check_refusal.Refusals = .{};
    const read = (try check_steps.parse(arena, text, &refusals)).?;
    stats.lists_played += 1;
    const expanded = try check_lists.expand(arena, &.{list}, &read, &refusals) orelse {
        // Its values are written many times over.
        assert(refusals.total == 1);
        assert(refusals.items.get(0).kind == .limit);
        stats.lists_over_limit += 1;
        return;
    };
    assert(refusals.total == 0);
    assert(expanded.steps.len == read.steps.len - plays + plays * list.written.?.steps.len);
    for (expanded.steps) |*step| {
        assert(step.action != .plays);
        const played = step.played orelse continue;
        assert(std.mem.eql(u8, played.content, list.content));
        assert(played.line.end() <= text.len);
        assert(step.line.end() <= list.content.len);
        if (step.action == .request) assert(step.action.request.path.end() <= list.content.len);
        if (step.action == .let) assert(step.action.let.sql.end() <= list.content.len);
    }
    try same_expect(arena, &expanded, try print(arena, &expanded));
}

/// A list as a project's is read, whose steps each give a name of their
/// own a value: another is refused before it is played.
fn list_random(arena: std.mem.Allocator, prng: *PRNG) !check_lists.List {
    const steps = try arena.alloc(check_steps.Step, prng.range_inclusive(u32, 1, 8));
    var own: std.StringHashMapUnmanaged(void) = .empty;
    for (steps) |*step| {
        step.* = .{ .line = .{ .text = "" }, .action = try action_random(arena, prng, .list) };
        const name = step.action.name_given() orelse continue;
        const entry = try own.getOrPut(arena, name.text);
        if (entry.found_existing) step.action = .{ .after = .{ .count = 1, .unit = .s } };
    }
    const list: check_steps.Test = .{ .name = .{ .text = "a list" }, .steps = steps };
    var content: Text = .empty;
    try check_steps.write_list(content.writer(arena), &list);
    var refusals: check_refusal.Refusals = .{};
    const read = try check_steps.parse_list(arena, content.items, &refusals) orelse {
        const stderr = std.io.getStdErr().writer();
        try refusals.write(stderr, .{ .path = "printed", .content = content.items });
        std.debug.panic("check_steps_fuzz: a printed list is refused:\n{s}", .{content.items});
    };
    assert(check_steps.equal(&list, &read));
    return .{
        .name = "played",
        .path = "tests/played.steps",
        .content = content.items,
        .written = read,
        .values = try check_lists.values_used(arena, read.steps),
        .refusals = .{},
    };
}

/// A line that plays a list, which need not be there.
fn plays_any_random(arena: std.mem.Allocator, prng: *PRNG) !check_steps.Plays {
    return .{
        .who = try person_random(arena, prng),
        .list = try name_random(arena, prng),
        .data = if (prng.boolean()) .{ .text = "{\"a\": \"$b\", \"c\" : -5}" } else null,
        .values = &.{},
    };
}

/// A line that plays `list`, with a value for each it uses.
fn plays_random(
    arena: std.mem.Allocator,
    prng: *PRNG,
    list: *const check_lists.List,
) !check_steps.Plays {
    var data: Text = .empty;
    const writer = data.writer(arena);
    try writer.writeAll("{");
    for (list.values, 0..) |*value, index| {
        try writer.print("{s}\"{s}\": ", .{ if (index > 0) ", " else "", value.name });
        const kind = if (value.of_worker) 0 else prng.range_inclusive(u32, 0, 3);
        switch (kind) {
            0 => try writer.print("\"${s}\"", .{(try name_random(arena, prng)).text}),
            1 => try std.json.stringify(try page_text_random(arena, prng), .{}, writer),
            2 => try writer.print("{d}", .{@as(i64, @bitCast(prng.int(u64)))}),
            3 => try writer.writeAll("-1.5e+3"),
            else => unreachable,
        }
    }
    try writer.writeAll("}");
    return .{
        .who = try person_random(arena, prng),
        .list = .{ .text = list.name },
        .data = .{ .text = data.items },
        // Not printed: read from the data.
        .values = &.{},
    };
}

fn print(arena: std.mem.Allocator, written: *const check_steps.Test) ![]const u8 {
    var text: Text = .empty;
    try check_steps.write(text.writer(arena), written);
    return text.items;
}

/// `text`, printed from `written`, is read as it, and printed again as
/// itself.
fn same_expect(
    arena: std.mem.Allocator,
    written: *const check_steps.Test,
    text: []const u8,
) !void {
    var refusals: check_refusal.Refusals = .{};
    const read = try check_steps.parse(arena, text, &refusals) orelse {
        const stderr = std.io.getStdErr().writer();
        try refusals.write(stderr, .{ .path = "printed", .content = text });
        std.debug.panic("check_steps_fuzz: a printed test is refused:\n{s}", .{text});
    };
    if (!check_steps.equal(written, &read)) {
        std.debug.panic("check_steps_fuzz: a printed test is read as another:\n{s}", .{text});
    }
    const again = try print(arena, &read);
    if (!std.mem.eql(u8, text, again)) {
        std.debug.panic("check_steps_fuzz: printed twice:\n{s}\n{s}", .{ text, again });
    }
    places_verify(&read, text);
    try shown_verify(arena, &read, text);
    for (read.steps) |step| {
        if (step.action != .worker_end) continue;
        const given = step.action.worker_end.given orelse continue;
        assert(try check_steps.data_difference(arena, given.text, given.text) == null);
        try given_verify(arena, given.text);
    }
}

/// An id an application tells a worker, which the test names `$known`.
const id_known = "0123456789abcdef0123456789abcdef";

/// `data`, taken as an application's own: the line shown for it is read as
/// a step's `given`, holds no name but the one of the id, and with its
/// value differs from the data in nothing.
fn given_verify(arena: std.mem.Allocator, data: []const u8) !void {
    const names = [_]check_failure.Name{
        .{ .name = "known", .shown = "known", .value = .{ .text = id_known } },
    };
    const shown = try check_failure.given_text(arena, data, &names);
    const text = try std.fmt.allocPrint(
        arena,
        "test: a\nw $a ends threw\n    given {s}\n    -> f ok\n",
        .{shown},
    );
    var refusals: check_refusal.Refusals = .{};
    const read = try check_steps.parse(arena, text, &refusals) orelse {
        const stderr = std.io.getStdErr().writer();
        try refusals.write(stderr, .{ .path = "shown", .content = text });
        std.debug.panic("check_steps_fuzz: a `given` shown is refused:\n{s}", .{text});
    };
    const given = read.steps[0].action.worker_end.given.?.text;
    var filled: Text = .empty;
    var texts: check_steps.DataTexts = .{ .data = given };
    var pos: usize = 0;
    while (texts.next()) |found| {
        const name = found.name() orelse continue;
        assert(std.mem.eql(u8, name, "known"));
        try filled.appendSlice(arena, given[pos..found.start]);
        try filled.appendSlice(arena, "\"" ++ id_known ++ "\"");
        pos = found.end;
    }
    try filled.appendSlice(arena, given[pos..]);
    if (try check_steps.data_difference(arena, filled.items, data) == null) return;
    std.debug.panic("check_steps_fuzz: a `given` shown is another:\n{s}\n{s}", .{ data, shown });
}

/// The lines of the text show what its steps do: no text more, none less.
fn shown_verify(
    arena: std.mem.Allocator,
    read: *const check_steps.Test,
    text: []const u8,
) !void {
    var shown: check_shown.Shown = .{ .arena = arena };
    try shown.test_add(text);
    var texts: std.StringHashMapUnmanaged(void) = .empty;
    var selectors: std.StringHashMapUnmanaged(void) = .empty;
    for (read.steps) |*step| {
        if (step.action == .plays) assert(shown.played.contains(step.action.plays.list.text));
        const page = switch (step.action) {
            .request => |*request| request.page,
            .page => |*on_page| on_page.page,
            else => continue,
        };
        for (page) |*line| {
            if (line.kind != .shows) continue;
            if (line.has) |has| {
                // An element: its selector is shown, and no text alone.
                const selector = try check_has.same(arena, has.selector.text);
                assert(shown.elements.contains(selector));
                try selectors.put(arena, selector, {});
                if (line.text.len == 0) continue;
            }
            const words = try check_page.spaces_one(arena, line.text);
            assert(shown.seen.contains(words));
            try texts.put(arena, words, {});
        }
    }
    assert(shown.seen.count() == texts.count());
    assert(shown.elements.count() == selectors.count());
}

/// Read any bytes: whether they are a test.
fn damaged_read(arena: std.mem.Allocator, text: []const u8) !bool {
    var refusals: check_refusal.Refusals = .{};
    const read = try check_steps.parse(arena, text, &refusals) orelse {
        assert(refusals.total > 0);
        assert(!refusals.items.empty());
        for (refusals.items.const_slice()) |refusal| assert(refusal.span.end <= text.len);
        // A file over the limit is refused by its size; the refusal is
        // written with its first line.
        try refusals.write(std.io.null_writer, .{ .path = "damaged", .content = text });
        return false;
    };
    assert(refusals.total == 0);
    places_verify(&read, text);
    const printed = try print(arena, &read);
    try same_expect(arena, &read, printed);
    return true;
}

/// Every step's line is where it says it is: a failure is shown there.
fn places_verify(read: *const check_steps.Test, text: []const u8) void {
    place_verify(read.name, text);
    if (read.from) |from| {
        place_verify(from, text);
        assert(check_steps.kept_valid(from.text));
        assert(from.at > read.name.at);
        // Its `at` is the first step, on a later line, with nothing but
        // blanks between them: any text may have some (`damaged_read`).
        assert(read.steps[0].action == .at);
        const between = text[from.end()..read.steps[0].line.at];
        assert(std.mem.indexOfScalar(u8, between, '\n') != null);
        assert(std.mem.indexOfNone(u8, between, " \t\r\n") == null);
    }
    var before: u32 = 0;
    for (read.steps) |step| {
        place_verify(step.line, text);
        assert(step.line.at > before);
        before = step.line.at;
        switch (step.action) {
            .request => |request| {
                place_verify(request.path, text);
                place_verify(request.expected.status, text);
                if (request.body) |body| place_verify(body, text);
                for (request.page) |line| place_verify(line.source, text);
            },
            .worker_end => |end| {
                place_verify(end.id, text);
                place_verify(end.status, text);
                if (end.given) |given| place_verify(given, text);
            },
            .expect => |expect| {
                place_verify(expect.sql, text);
                for (expect.rows) |row| place_verify(row.source, text);
            },
            .let => |let| {
                place_verify(let.name, text);
                place_verify(let.sql, text);
            },
            .packs => |packs| {
                place_verify(packs.who, text);
                place_verify(packs.name, text);
            },
            .at, .after => {},
            .runs_late => |late| {
                place_verify(late.cron, text);
                place_verify(late.time, text);
            },
            .page => |page| {
                place_verify(page.who, text);
                if (page.in) |in| place_verify(in, text);
                switch (page.act) {
                    .clicks => |pressed| place_verify(pressed.source, text),
                    .types => |types| {
                        place_verify(types.text.source, text);
                        place_verify(types.control.source, text);
                    },
                    .sees => {},
                }
                for (page.expected) |answer| {
                    place_verify(answer.action, text);
                    place_verify(answer.status, text);
                }
                if (page.nothing) |nothing| place_verify(nothing, text);
                for (page.page) |line| place_verify(line.source, text);
            },
            .plays => |plays| {
                place_verify(plays.who, text);
                place_verify(plays.list, text);
                for (plays.values) |field| {
                    place_verify(field.name, text);
                    place_verify(field.source, text);
                }
            },
        }
    }
}

fn place_verify(word: Word, text: []const u8) void {
    assert(std.mem.eql(u8, text[word.at..][0..word.text.len], word.text));
}

// =====================================================================
// Random tests
// =====================================================================

fn test_random(arena: std.mem.Allocator, prng: *PRNG) !check_steps.Test {
    const steps = try arena.alloc(check_steps.Step, prng.range_inclusive(u32, 1, steps_max));
    for (steps) |*step| step.* = .{
        // Not printed.
        .line = .{ .text = "" },
        .action = try action_random(arena, prng, .written),
    };
    // One in four begins from kept rows, and so with an `at`.
    const from: ?Word = if (prng.chance(PRNG.ratio(1, 4))) try kept_random(arena, prng) else null;
    if (from != null) steps[0].action = .{ .at = .{ .minutes = prng.range_inclusive(
        u32,
        check_steps.minutes_min,
        check_steps.minutes_max,
    ) } };
    return .{ .name = try line_random(arena, prng, "the ", 24), .from = from, .steps = steps };
}

/// A file of kept rows as a test names it, of every length a name has.
fn kept_random(arena: std.mem.Allocator, prng: *PRNG) !Word {
    var text: Text = .empty;
    try text.writer(arena).print("{s}{d:0>4}_", .{
        check_steps.kept_folder,
        prng.range_inclusive(u32, 1, 9999),
    });
    const label_size = if (prng.chance(PRNG.ratio(1, 8)))
        check_steps.kept_label_size_max
    else
        prng.range_inclusive(u32, 1, check_steps.kept_label_size_max);
    for (0..label_size) |_| {
        const letters = "abcdefghijklmnopqrstuvwxyz0123456789_";
        try text.append(arena, letters[prng.index(letters)]);
    }
    try text.appendSlice(arena, ".sql");
    assert(check_steps.kept_valid(text.items));
    return .{ .text = text.items };
}

fn action_random(
    arena: std.mem.Allocator,
    prng: *PRNG,
    file: enum { written, list },
) !check_steps.Action {
    return switch (prng.enum_uniform(std.meta.Tag(check_steps.Action))) {
        .request => request: {
            const opens = prng.boolean();
            const method = if (opens) .get else prng.enum_uniform(http.Method);
            const page = try page_lines_random(arena, prng);
            break :request .{ .request = .{
                .opens = opens,
                .who = if (file == .list)
                    .{ .text = check_steps.they }
                else
                    try person_random(arena, prng),
                .method = method,
                .path = try path_random(arena, prng),
                .body = if (method != .get and prng.boolean())
                    try object_random(arena, prng)
                else
                    null,
                .expected = .{
                    .action = try name_random(arena, prng),
                    .status = try name_random(arena, prng),
                },
                .page = page,
            } };
        },
        .worker_end => .{ .worker_end = .{
            .worker = try name_random(arena, prng),
            .id = try name_random(arena, prng),
            .ending = switch (prng.enum_uniform(std.meta.Tag(check_steps.Ending))) {
                .named => .{ .named = .{
                    .action = try action_name_random(arena, prng),
                    .data = if (prng.boolean()) try object_random(arena, prng) else null,
                } },
                .threw => .{ .threw = try name_random(arena, prng) },
                .timed_out => .{ .timed_out = try name_random(arena, prng) },
                .no_answer => .{ .no_answer = try name_random(arena, prng) },
            },
            .given = if (prng.boolean()) try given_random(arena, prng) else null,
            .status = try name_random(arena, prng),
        } },
        .expect => expect: {
            const rows = try arena.alloc(check_steps.Row, prng.range_inclusive(u32, 1, 4));
            for (rows) |*row| {
                const values = try arena.alloc(check_steps.Value, prng.range_inclusive(u32, 1, 5));
                for (values) |*value| value.* = try value_random(arena, prng);
                row.* = .{ .source = .{ .text = "" }, .values = values };
            }
            break :expect .{ .expect = .{ .sql = try sql_random(arena, prng), .rows = rows } };
        },
        .let => .{ .let = .{
            .name = try name_random(arena, prng),
            .sql = try sql_random(arena, prng),
        } },
        .at => .{ .at = .{ .minutes = prng.range_inclusive(
            u32,
            check_steps.minutes_min,
            check_steps.minutes_max,
        ) } },
        .after => after: {
            const unit = prng.enum_uniform(check_steps.After.Unit);
            const most = check_steps.after_seconds_max / unit.seconds();
            const count = prng.range_inclusive(u32, 1, if (prng.boolean()) 100 else most);
            break :after .{ .after = .{ .count = count, .unit = unit } };
        },
        .packs => .{ .packs = .{
            .who = if (file == .list)
                .{ .text = check_steps.they }
            else
                try person_random(arena, prng),
            .name = try name_random(arena, prng),
            .extension = prng.enum_uniform(pack_name.Extension),
            .size = prng.range_inclusive(
                u32,
                0,
                if (prng.boolean()) 100 else pack_store.size_max,
            ),
            .access = prng.enum_uniform(pack_name.Kind),
        } },
        .runs_late => late: {
            const unit = prng.enum_uniform(check_steps.After.Unit);
            const most = check_steps.late_seconds_max / unit.seconds();
            const count = prng.range_inclusive(u32, 1, if (prng.boolean()) 100 else most);
            break :late .{ .runs_late = .{
                .cron = try name_random(arena, prng),
                .time = .{ .text = "" },
                .late = .{ .count = @min(count, most), .unit = unit },
            } };
        },
        // A list has none.
        .page => if (file == .list)
            .{ .after = .{ .count = 2, .unit = .m } }
        else
            .{ .page = try page_step_random(arena, prng) },
        // A list plays none.
        .plays => if (file == .list)
            .{ .after = .{ .count = 1, .unit = .m } }
        else
            .{ .plays = try plays_any_random(arena, prng) },
    };
}

fn page_lines_random(arena: std.mem.Allocator, prng: *PRNG) ![]const check_steps.PageLine {
    const page = try arena.alloc(check_steps.PageLine, prng.range_inclusive(u32, 0, 3));
    for (page) |*line| {
        line.* = .{
            .kind = if (prng.boolean()) .shows else .hides,
            .text = try page_text_random(arena, prng),
            .source = .{ .text = "" },
        };
        // One in three looks for an element (`check_has.zig`).
        if (prng.range_inclusive(u32, 0, 2) > 0) continue;
        const selector = selectors_any[prng.index(&selectors_any)];
        line.has = .{ .selector = .{ .text = selector } };
        if (prng.boolean()) line.text = "";
        // A count is said of what a page has, never of what it has not.
        if (line.kind == .shows and prng.boolean()) {
            line.has.?.count = prng.range_inclusive(u32, 1, check_has.count_max);
        }
    }
    return page;
}

/// Selectors as a test writes them: with quotes, spaces, brackets and a
/// backslash of their own, none of which ends one. A list's has no
/// `$name`, and a file of either kind is made of these.
const selectors_any = [_][]const u8{
    "#cancel",
    "button:disabled",
    "#rooms li",
    "#rooms > li:nth-child(2n + 1)",
    "a[href=\"/bookings/7/receipt\"]",
    "a[title=\"say \\\"hi\\\" (now) ]\"]",
    "li:not([data-a='x \"y\"'], .b)",
    "#email[aria-invalid=\"true\"]",
    "#a\\\"b",
    "input:checked, select",
    "a[href$=\"/receipt\"]",
};

/// A press, a text typed or a look, with what each may have under it.
fn page_step_random(arena: std.mem.Allocator, prng: *PRNG) !check_steps.PageStep {
    const Text_ = check_steps.PageStep.Text;
    const quoted = struct {
        fn random(memory: std.mem.Allocator, random_source: *PRNG) !Text_ {
            const text = try page_text_random(memory, random_source);
            return .{ .text = text, .source = .{ .text = "" } };
        }
    }.random;
    const act: check_steps.PageStep.Act = switch (prng.range_inclusive(u32, 0, 2)) {
        0 => .{ .clicks = try quoted(arena, prng) },
        1 => .{
            .types = .{
                // A field may be emptied, or given a value by its name.
                .text = switch (prng.range_inclusive(u32, 0, 3)) {
                    0 => .{ .text = "", .source = .{ .text = "" } },
                    1 => .{ .text = "$code", .source = .{ .text = "" } },
                    else => try quoted(arena, prng),
                },
                .control = try quoted(arena, prng),
            },
        },
        2 => .sees,
        else => unreachable,
    };
    const nothing = act != .sees and prng.boolean();
    const answers = try arena.alloc(check_steps.PageStep.Answer, if (act == .sees or nothing)
        0
    else
        prng.range_inclusive(u32, @intFromBool(act == .clicks), check_steps.page_answers_max));
    for (answers) |*answer| answer.* = .{
        .action = try action_name_random(arena, prng),
        .status = try name_random(arena, prng),
    };
    return .{
        .who = try person_random(arena, prng),
        .act = act,
        .in = if (act != .sees and prng.boolean()) .{ .text = try std.fmt.allocPrint(
            arena,
            "row-${s}",
            .{(try name_random(arena, prng)).text},
        ) } else null,
        .expected = answers,
        .nothing = if (nothing) .{ .text = "nothing" } else null,
        .page = try page_lines_random(arena, prng),
    };
}

fn name_random(arena: std.mem.Allocator, prng: *PRNG) !Word {
    const size_max: u32 = if (prng.chance(PRNG.ratio(1, 20))) check_steps.name_size_max else 8;
    const name = try arena.alloc(u8, prng.range_inclusive(u32, 1, size_max));
    const letters = "abcxyz_";
    const all = letters ++ "0189";
    for (name) |*byte| byte.* = all[prng.index(all)];
    name[0] = letters[prng.index(letters)];
    assert(check_steps.name_valid(name));
    return .{ .text = name };
}

/// A name that is not one of the format's words.
fn person_random(arena: std.mem.Allocator, prng: *PRNG) !Word {
    const name = try name_random(arena, prng);
    return if (check_steps.person_valid(name.text)) name else .{ .text = "ann" };
}

/// An action a worker names, which these words cannot be: `ends threw`.
fn action_name_random(arena: std.mem.Allocator, prng: *PRNG) !Word {
    const name = try name_random(arena, prng);
    return if (std.mem.eql(u8, name.text, "threw")) .{ .text = "thrown" } else name;
}

fn path_random(arena: std.mem.Allocator, prng: *PRNG) !Word {
    var path: Text = .empty;
    try path.append(arena, '/');
    for (0..prng.range_inclusive(u32, 0, 6)) |_| {
        try path.appendSlice(arena, switch (prng.range_inclusive(u32, 0, 5)) {
            0 => "orders",
            1 => "/",
            2 => "%20",
            3 => "?q=a+b&page=2",
            4 => "a-b.c~d,e;f:g@h!(i)*'",
            5 => try std.fmt.allocPrint(arena, "${s}/", .{(try name_random(arena, prng)).text}),
            else => unreachable,
        });
    }
    return .{ .text = path.items };
}

/// A JSON object of a few members, its spaces as a person types them.
fn object_random(arena: std.mem.Allocator, prng: *PRNG) !Word {
    var object: Text = .empty;
    const writer = object.writer(arena);
    try writer.writeAll("{");
    for (0..prng.range_inclusive(u32, 0, 4)) |index| {
        if (index > 0) try writer.writeAll(if (prng.boolean()) "," else ", ");
        try std.json.stringify(try page_text_random(arena, prng), .{}, writer);
        try writer.writeAll(if (prng.boolean()) ":" else ": ");
        switch (prng.range_inclusive(u32, 0, 4)) {
            0 => try writer.print("\"${s}\"", .{(try name_random(arena, prng)).text}),
            1 => try std.json.stringify(try page_text_random(arena, prng), .{}, writer),
            2 => try writer.print("{d}", .{@as(i32, @bitCast(prng.int(u32)))}),
            3 => try writer.writeAll("[{\"a\": [true, null]}, 1.5e3]"),
            4 => try writer.writeAll("{}"),
            else => unreachable,
        }
    }
    try writer.writeAll("}");
    return .{ .text = object.items };
}

/// The data a worker was given: no field twice, which is refused.
fn given_random(arena: std.mem.Allocator, prng: *PRNG) !Word {
    var given: Text = .empty;
    const writer = given.writer(arena);
    try writer.writeAll("{");
    for (0..prng.range_inclusive(u32, 0, 4)) |index| {
        if (index > 0) try writer.writeAll(if (prng.boolean()) "," else ", ");
        // Its number makes it another than those before it.
        const key = try page_text_random(arena, prng);
        const field = if (index == 0 and prng.chance(PRNG.ratio(1, 8)))
            id_known
        else
            try std.fmt.allocPrint(arena, "{d}{s}", .{ index, key });
        try std.json.stringify(field, .{}, writer);
        try writer.writeAll(if (prng.boolean()) ":" else ": ");
        switch (prng.range_inclusive(u32, 0, 5)) {
            0 => try writer.print("\"${s}\"", .{(try name_random(arena, prng)).text}),
            1 => try std.json.stringify(try page_text_random(arena, prng), .{}, writer),
            2 => try writer.print("{d}", .{@as(i64, @bitCast(prng.int(u64)))}),
            3 => try writer.writeAll("[{\"a\": [true, null]}, 1.5e3, 12345678901234567890]"),
            4 => try writer.writeAll("{}"),
            5 => try writer.writeAll("\"" ++ id_known ++ "\""),
            else => unreachable,
        }
    }
    try writer.writeAll("}");
    return .{ .text = given.items };
}

fn sql_random(arena: std.mem.Allocator, prng: *PRNG) !Word {
    const select = if (prng.boolean()) "SELECT " else "select\t";
    return line_random(arena, prng, select, 60);
}

/// A line that begins with `prefix` and does not end in a space: any
/// characters a file holds.
fn line_random(
    arena: std.mem.Allocator,
    prng: *PRNG,
    prefix: []const u8,
    count_max: u32,
) !Word {
    var line: Text = .empty;
    try line.appendSlice(arena, prefix);
    for (0..prng.range_inclusive(u32, 0, count_max)) |_| {
        try character_append(arena, prng, &line, false);
    }
    try line.append(arena, 'x');
    return .{ .text = line.items };
}

/// What a page may say: any characters, and at least one shown.
fn page_text_random(arena: std.mem.Allocator, prng: *PRNG) ![]const u8 {
    var text: Text = .empty;
    for (0..prng.range_inclusive(u32, 0, 12)) |_| {
        try character_append(arena, prng, &text, true);
    }
    try text.insert(arena, prng.range_inclusive(usize, 0, 1) * text.items.len, 'p');
    return text.items;
}

/// One character: mostly the format's own, then others of every size.
/// `control`: also those that only JSON's escapes write.
fn character_append(arena: std.mem.Allocator, prng: *PRNG, text: *Text, control: bool) !void {
    const own = "\"\\'$->,:{}[]()= test shows null 0.5e9%;#/*";
    switch (prng.range_inclusive(u32, 0, 9)) {
        0...6 => try text.append(arena, own[prng.index(own)]),
        7 => try text.append(arena, prng.range_inclusive(u8, ' ', 0x7f)),
        8 => {
            const others = [_][]const u8{ "\u{e9}", "\u{20ac}", "\u{1f600}", "\u{85}", "\u{2028}" };
            try text.appendSlice(arena, others[prng.index(others)]);
        },
        9 => try text.append(arena, if (control) prng.range_inclusive(u8, 0, 0x1f) else '\t'),
        else => unreachable,
    }
}

fn value_random(arena: std.mem.Allocator, prng: *PRNG) !check_steps.Value {
    return switch (prng.enum_uniform(std.meta.Tag(check_steps.Value))) {
        .null => .null,
        .integer => .{ .integer = if (prng.boolean())
            @as(i64, @bitCast(prng.int(u64)))
        else
            prng.range_inclusive(u32, 0, 100) },
        .real => real: {
            const real: f64 = if (prng.boolean())
                @bitCast(prng.int(u64))
            else
                @as(f64, @floatFromInt(prng.range_inclusive(u32, 0, 400))) / 4;
            break :real .{ .real = if (std.math.isFinite(real)) real else -0.0 };
        },
        .text => .{ .text = switch (prng.range_inclusive(u32, 0, 4)) {
            0 => "",
            1 => "null",
            2 => (try name_random(arena, prng)).text,
            3 => "ch_1 paid at 10:00",
            4 => try page_text_random(arena, prng),
            else => unreachable,
        } },
    };
}

// =====================================================================
// Damage
// =====================================================================

fn damage(arena: std.mem.Allocator, prng: *PRNG, text: []const u8) ![]const u8 {
    var damaged: Text = .empty;
    try damaged.appendSlice(arena, text);
    for (0..prng.range_inclusive(u32, 1, 3)) |_| {
        if (damaged.items.len == 0) break;
        const at = prng.index(damaged.items);
        const size = @min(prng.range_inclusive(u32, 1, 12), damaged.items.len - at);
        switch (prng.range_inclusive(u32, 0, 5)) {
            0 => {
                const own = " \n\t\r\"\\$->,:{}[]=1a%'";
                damaged.items[at] = own[prng.index(own)];
            },
            1 => damaged.items[at] = prng.int(u8),
            2 => try damaged.replaceRange(arena, at, size, ""),
            3 => {
                const repeated = try arena.dupe(u8, damaged.items[at..][0..size]);
                try damaged.insertSlice(arena, at, repeated);
            },
            4 => damaged.shrinkRetainingCapacity(at),
            5 => {
                // A line, whole, again somewhere else.
                const start = if (std.mem.lastIndexOfScalar(u8, damaged.items[0..at], '\n')) |end|
                    end + 1
                else
                    0;
                const end = std.mem.indexOfScalarPos(u8, damaged.items, at, '\n') orelse
                    damaged.items.len;
                const line = try std.fmt.allocPrint(arena, "{s}\n", .{damaged.items[start..end]});
                const place = std.mem.indexOfScalar(u8, damaged.items, '\n') orelse 0;
                try damaged.insertSlice(arena, place, line);
            },
            else => unreachable,
        }
    }
    return damaged.items;
}
