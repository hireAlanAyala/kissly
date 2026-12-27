//! Written test fuzzer: a test printed and parsed is the same test, and
//! nothing read from outside crashes the parser (`check_steps.zig`).
//!
//! Two kinds of event:
//!
//! - A random test of every step, with names and texts of every length
//!   the limits allow, JSON and SQL, page texts of any character, and
//!   values of every type (reals by their bits). Printed, then parsed:
//!   the same test, which prints the same bytes. What a worker was given
//!   differs from itself in nothing.
//! - Such a text damaged (bytes changed, removed, repeated, lines
//!   exchanged): refused, each mistake within the file, and written; or
//!   parsed to a test that prints as a text that parses to itself.
//!
//! Follows TigerBeetle's fuzz pattern: library called by fuzz_tests.zig.

const std = @import("std");
const assert = std.debug.assert;
const check_refusal = @import("check_refusal.zig");
const check_steps = @import("check_steps.zig");
const http = @import("framework/http.zig");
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
        const written = try test_random(arena, &prng);
        const text = try print(arena, &written);
        if (prng.chance(PRNG.ratio(1, 2))) {
            try same_expect(arena, &written, text);
            stats.printed += 1;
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
        assert(stats.given > 0);
        assert(stats.given < stats.actions[@intFromEnum(check_steps.Action.worker_end)]);
    }
    log.info("check_steps_fuzz: {} events: {} printed and parsed, {} damaged and refused, {} " ++
        "damaged and taken", .{ events_max, stats.printed, stats.refused, stats.accepted });
}

const Stats = struct {
    printed: u32 = 0,
    refused: u32 = 0,
    accepted: u32 = 0,
    actions: [std.meta.fields(check_steps.Action).len]u32 =
        .{0} ** std.meta.fields(check_steps.Action).len,
    /// The workers' ends that say what the worker was given.
    given: u32 = 0,
};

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
    for (read.steps) |step| {
        if (step.action != .worker_end) continue;
        const given = step.action.worker_end.given orelse continue;
        assert(try check_steps.data_difference(arena, given.text, given.text) == null);
    }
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
            .at, .after => {},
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
        .action = try action_random(arena, prng),
    };
    return .{ .name = try line_random(arena, prng, "the ", 24), .steps = steps };
}

fn action_random(arena: std.mem.Allocator, prng: *PRNG) !check_steps.Action {
    return switch (prng.enum_uniform(std.meta.Tag(check_steps.Action))) {
        .request => request: {
            const method = prng.enum_uniform(http.Method);
            const page = try arena.alloc(check_steps.PageLine, prng.range_inclusive(u32, 0, 3));
            for (page) |*line| line.* = .{
                .kind = if (prng.boolean()) .shows else .hides,
                .text = try page_text_random(arena, prng),
                .source = .{ .text = "" },
            };
            break :request .{ .request = .{
                .who = try person_random(arena, prng),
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
        const field = try std.fmt.allocPrint(arena, "{d}{s}", .{ index, key });
        try std.json.stringify(field, .{}, writer);
        try writer.writeAll(if (prng.boolean()) ":" else ": ");
        switch (prng.range_inclusive(u32, 0, 4)) {
            0 => try writer.print("\"${s}\"", .{(try name_random(arena, prng)).text}),
            1 => try std.json.stringify(try page_text_random(arena, prng), .{}, writer),
            2 => try writer.print("{d}", .{@as(i64, @bitCast(prng.int(u64)))}),
            3 => try writer.writeAll("[{\"a\": [true, null]}, 1.5e3, 12345678901234567890]"),
            4 => try writer.writeAll("{}"),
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
