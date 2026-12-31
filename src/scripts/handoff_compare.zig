//! The native code a TypeScript sidecar holds its slots with, at the head
//! against a base: `zig build scripts -- handoff-compare --base=<commit>`.
//!
//! Both are given the same calls, and must do the same to the byte. The
//! calls are `packages/ts/test/handoff_transcript.ts`'s (always the
//! head's file): from a seed, on one thread, it plays the server on two
//! regions and writes a line a step, of what the tree's code returned,
//! threw and stored. This builds the addon of each tree, runs the
//! transcript in both for each seed, and compares the two files.
//!
//! One thing may differ, by a rule: the order one process's waiting CALLs
//! are run in. Each side is held to its own (`Order`), at every step that
//! ran a poll or a take, and the rest of the line is compared.
//!
//! The transcript's section `differences` holds the calls where the C code
//! and the Zig core are known to differ, each a line that names its class
//! (`Class`). Such a line is held, on each side, to what that side must do
//! (`Rules`), and what the rule does not speak of is compared as every
//! other line is.
//!
//! `--base-tree=<path>` takes a tree that is built already in place of a
//! commit: how a difference planted in a copy is shown to be caught.
//!
//! It fails unless every seed is equal and every named line fits its rule.
//!
//! What it does not see:
//! - What changes no byte of a line: a system call, a yield of the
//!   processor, time. `one_processor_test.ts` counts the yields.
//! - What ends the process (the transcript's header lists those cases).
//! - Its own faults. Nothing tests this file or the transcript: with the
//!   lines compared only in part, or a field no longer written, it says
//!   "equal" for two trees that differ. Before trusting an "equal", plant
//!   a difference in a copy of the head and see it found (`--base-tree`).
//! - No gate runs it, and its base is a commit: `test-adapter` runs the
//!   transcript on the tree alone, which shows that every kind of step
//!   was seen and compares nothing.

const std = @import("std");
const builtin = @import("builtin");
const assert = std.debug.assert;

const stdx = @import("stdx");
const Shell = @import("../shell.zig");
const bridge_compare = @import("bridge_compare.zig");

pub const CLIArgs = struct {
    /// The commit to compare with, or the root of a tree already built.
    base: ?[]const u8 = null,
    base_tree: ?[]const u8 = null,
    /// Seeds 0 to this less one, each compared by itself.
    seeds: u32 = 8,
    /// Fewer than the default do not reach all that the transcript must
    /// have seen, and its run fails.
    steps: u32 = 20_000,
    base_order: Order = .cursor,
    head_order: Order = .cursor,
    base_rules: Rules = .core,
    head_rules: Rules = .core,
};

/// Which of the CALLs that wait for a process its poll, or its takes, run
/// first.
const Order = enum {
    /// From slot 0 up, each time.
    rising,
    /// From the slot after the one the process served last, and round.
    cursor,
};

/// Which code a side holds its slots with, for the classes of calls the
/// two are known to treat differently.
const Rules = enum { c, core };

/// The transcript's named differences, by its names.
const Class = enum {
    /// A poll whose handler's answer does not begin with its request's id.
    request_wrong_id,
    /// A worker's RESULT that does not.
    worker_finish_wrong_id,
    /// A worker's QUERY that does not, or that ends in its own id.
    worker_query_wrong_id,
    /// `held`, of any run but the newest the process took in the slot.
    held_not_newest,
};

const Section = enum { main, differences };

const transcript_path = "packages/ts/test/handoff_transcript.ts";
const addon_path = std.fmt.comptimePrint("packages/ts/native/dist/{s}-{s}/shm.node", .{
    @tagName(builtin.cpu.arch),
    @tagName(builtin.os.tag),
});

/// A transcript is 750 bytes a step: 15 MB for the default. This is where
/// a file is refused, not cut.
const transcript_size_max = 1 << 30;
/// Slots a region of the transcript may have (rule H's own most).
const slots_max = 32;

const Side = struct {
    name: []const u8,
    tree: []const u8,
    order: Order,
    rules: Rules,
};

pub fn main(shell: *Shell, gpa: std.mem.Allocator, cli_args: CLIArgs) !void {
    if (builtin.os.tag != .linux) return error.LinuxOnly;
    if (cli_args.seeds < 1) return error.SeedsOutOfRange;
    if ((cli_args.base == null) == (cli_args.base_tree == null)) {
        shell.echo("handoff-compare: give one of --base and --base-tree", .{});
        return error.BaseMissing;
    }

    const root = try shell.project_root.realpathAlloc(shell.arena.allocator(), ".");
    const base_tree = if (cli_args.base) |commit|
        try base_build(shell, root, commit)
    else
        try shell.cwd.realpathAlloc(shell.arena.allocator(), cli_args.base_tree.?);
    try addon_build(shell, root, root);

    const sides = [2]Side{
        .{
            .name = "base",
            .tree = base_tree,
            .order = cli_args.base_order,
            .rules = cli_args.base_rules,
        },
        .{
            .name = "head",
            .tree = root,
            .order = cli_args.head_order,
            .rules = cli_args.head_rules,
        },
    };
    for (sides) |side| {
        // Two sides of one hash are one program: equal by that alone.
        const path = try shell.fmt("{s}/{s}", .{ side.tree, addon_path });
        shell.echo("{s}: {s}, addon {x:0>64}, order {s}, rules {s}", .{
            side.name,            side.tree,            try shell.sha256sum(path),
            @tagName(side.order), @tagName(side.rules),
        });
    }

    const folder = try shell.create_tmp_dir();
    defer shell.cwd.deleteTree(folder) catch {};

    var seeds_differ: u32 = 0;
    var classes = std.EnumArray(Class, ClassSeen).initFill(.{});
    for (0..cli_args.seeds) |seed| {
        var equal = true;
        for (std.enums.values(Section)) |section| {
            const section_equal = try seed_compare(shell, gpa, &sides, folder, .{
                .seed = @intCast(seed),
                .steps = cli_args.steps,
                .section = section,
            }, &classes);
            equal = equal and section_equal;
        }
        seeds_differ += @intFromBool(!equal);
    }
    classes_show(shell, &sides, &classes);
    shell.echo("{d} seeds of {d} steps: {d} equal, {d} different", .{
        cli_args.seeds, cli_args.steps, cli_args.seeds - seeds_differ, seeds_differ,
    });
    if (seeds_differ > 0) return error.HandoffDiffers;
}

// ---------------------------------------------------------------------
// The two builds, and a run.
// ---------------------------------------------------------------------

/// The base's tree, checked out where `bridge-compare` does it, and built.
fn base_build(shell: *Shell, root: []const u8, commit: []const u8) ![]const u8 {
    const base = try shell.exec_stdout("git rev-parse --verify --quiet {name}^{commit}", .{
        .name = commit,
        .commit = "{commit}",
    });
    const dir = try shell.fmt("{s}/.zig-cache/compare/{s}", .{ root, base });
    try bridge_compare.base_checkout(shell, dir, base);
    try addon_build(shell, root, dir);
    return dir;
}

/// The addon alone, from the source of `tree`. Both trees build in the
/// head's cache, which goes by what the files hold.
fn addon_build(shell: *Shell, root: []const u8, tree: []const u8) !void {
    try shell.pushd(tree);
    defer shell.popd();

    const cache = try shell.fmt("{s}/.zig-cache", .{root});
    try shell.exec("./zig/zig build native-addon -j6 --cache-dir {cache}", .{ .cache = cache });
}

const Run = struct {
    /// It ended by itself, having seen all it must.
    whole: bool,
    says: []const u8,
};

const Options = struct { seed: u32, steps: u32, section: Section };

fn transcript_run(
    shell: *Shell,
    side: Side,
    options: Options,
    out: []const u8,
) !Run {
    // Its standard error goes to a file: the native code says there each
    // answer it refuses for its request id, which the section of named
    // differences makes thousands of. The file's end is what a run that
    // failed says.
    const says_path = try shell.fmt("{s}.says", .{out});
    const command = try shell.fmt(
        "exec node --import tsx {s} --tree={s} --seed={d} --steps={d} --section={s} " ++
            "--out={s} 2> {s}",
        .{
            transcript_path,           side.tree, options.seed, options.steps,
            @tagName(options.section), out,       says_path,
        },
    );
    const result = try shell.exec_raw("sh -c {command}", .{ .command = command });
    const says = try shell.cwd.readFileAlloc(shell.arena.allocator(), says_path, says_size_max);
    return .{
        .whole = result.term == .Exited and result.term.Exited == 0,
        .says = says[says.len -| says_shown_max..],
    };
}

/// A run's standard error: a line of 150 bytes for each refused answer.
const says_size_max = 64 * 1024 * 1024;
const says_shown_max = 4096;

// ---------------------------------------------------------------------
// One seed.
// ---------------------------------------------------------------------

/// Whether both sides wrote the same file, each in its own order and by
/// its own rules. Every way they differ is said.
fn seed_compare(
    shell: *Shell,
    gpa: std.mem.Allocator,
    sides: *const [2]Side,
    folder: []const u8,
    options: Options,
    classes: *std.EnumArray(Class, ClassSeen),
) !bool {
    const seed = options.seed;
    const section = @tagName(options.section);
    var texts: [2][]const u8 = .{ "", "" };
    defer for (texts) |text| gpa.free(text);

    var equal = true;
    for (sides, &texts) |side, *text| {
        const out = try shell.fmt("{s}/{s}", .{ folder, side.name });
        const run = try transcript_run(shell, side, options, out);
        // Said after its file is read: a process that ended itself wrote
        // every step before the one it died in.
        text.* = try shell.cwd.readFileAlloc(gpa, out, transcript_size_max);
        if (!run.whole) {
            equal = false;
            shell.echo("seed {d}, {s}: the {s}'s run failed after {d} steps:\n{s}", .{
                seed, section, side.name, std.mem.count(u8, text.*, "\n"), run.says,
            });
        }
    }

    // The rules first: a line that breaks one says more than how it differs
    // from the other side's, or than that the lines after it do.
    for (sides, texts, 0..) |side, text, index| {
        var lines = std.mem.splitScalar(u8, text, '\n');
        var number: usize = 1;
        while (lines.next()) |line| : (number += 1) {
            const class, const wrong = try class_check(gpa, side.rules, line) orelse continue;
            const seen = classes.getPtr(class);
            seen.lines[index] += 1;
            if (wrong == null) continue;
            equal = false;
            seen.wrong[index] += 1;
            if (seen.wrong[index] > 1) continue;
            shell.echo("seed {d}, {s}: line {d}: the {s}'s {s} breaks the rule {s}: {s}\n{s}", .{
                seed,                 section, number, side.name, @tagName(class),
                @tagName(side.rules), wrong.?, line,
            });
        }
    }

    if (first_difference(texts[0], texts[1])) |line| {
        equal = false;
        const byte = std.mem.indexOfDiff(u8, line.base orelse "", line.head orelse "") orelse 0;
        shell.echo("seed {d}, {s}: line {d} differs from byte {d}\nbase: {s}\nhead: {s}", .{
            seed,
            section,
            line.number,
            byte,
            line.base orelse "(the transcript ended)",
            line.head orelse "(the transcript ended)",
        });
    } else {
        shell.echo("seed {d}, {s}: {d} lines equal, slot by slot{s}", .{
            seed, section, std.mem.count(u8, texts[0], "\n"),
            switch (options.section) {
                .main => "",
                .differences => ", but for what the rules judge",
            },
        });
    }
    // One CALL waits at a time in the other section, and its endings run
    // what is left without a word of order.
    if (options.section != .main) return equal;
    for (sides, texts) |side, text| {
        const checked = try order_check(side.order, text);
        // Both kept by a run that ended: the transcript requires it.
        if (checked.wrong) |line| {
            equal = false;
            shell.echo("seed {d}: line {d}: the {s}'s order is not {s}\n{s}", .{
                seed, line.number, side.name, @tagName(side.order), line.text,
            });
        } else {
            shell.echo("seed {d}: the {s}'s order is {s} at {d} steps, {d} with several waiting", .{
                seed, side.name, @tagName(side.order), checked.steps, checked.several,
            });
        }
    }
    return equal;
}

const order_field = ",\"order\":[";
const judged_field = ",\"judged\":{";

const Difference = struct { number: usize, base: ?[]const u8, head: ?[]const u8 };

/// The first line where the two differ in anything but `order` and
/// `judged`, each the last field of a line that has it: `order_check` and
/// `class_check` hold a side to what may stand there.
fn first_difference(base: []const u8, head: []const u8) ?Difference {
    var base_lines = std.mem.splitScalar(u8, base, '\n');
    var head_lines = std.mem.splitScalar(u8, head, '\n');
    var number: usize = 1;
    while (true) : (number += 1) {
        const base_line = base_lines.next();
        const head_line = head_lines.next();
        if (base_line == null and head_line == null) return null;
        if (base_line != null and head_line != null) {
            if (std.mem.eql(u8, compared(base_line.?), compared(head_line.?))) continue;
        }
        return .{ .number = number, .base = base_line, .head = head_line };
    }
}

fn compared(line: []const u8) []const u8 {
    if (stdx.cut(line, order_field)) |parts| return parts[0];
    if (stdx.cut(line, judged_field)) |parts| return parts[0];
    return line;
}

const OrderChecked = struct {
    steps: u32 = 0,
    several: u32 = 0,
    wrong: ?struct { number: usize, text: []const u8 } = null,
};

/// Every line with an `order`: it is the slots of `waited`, in the
/// order `rule` gives.
fn order_check(rule: Order, text: []const u8) !OrderChecked {
    // The slot a cursor stands at, for each region and process, as the
    // line names them.
    const holders = [_][]const u8{
        "\"region\":\"requests\",\"by\":\"A\"", "\"region\":\"requests\",\"by\":\"B\"",
        "\"region\":\"workers\",\"by\":\"A\"",  "\"region\":\"workers\",\"by\":\"B\"",
    };
    var cursors: [holders.len]u32 = @splat(0);

    var checked: OrderChecked = .{};
    var lines = std.mem.splitScalar(u8, text, '\n');
    var number: usize = 1;
    while (lines.next()) |line| : (number += 1) {
        const before, const after = stdx.cut(line, order_field) orelse continue;
        const cursor = for (holders, &cursors) |holder, *cursor| {
            if (std.mem.indexOf(u8, before, holder) != null) break cursor;
        } else return error.TranscriptUnreadable;
        _, const fields = stdx.cut(before, "\"slot_count\":") orelse
            return error.TranscriptUnreadable;
        const slot_count_text, const waited_text = stdx.cut(fields, ",\"waited\":[") orelse
            return error.TranscriptUnreadable;
        const slot_count = try std.fmt.parseInt(u32, slot_count_text, 10);
        var waited_buf: [slots_max]u32 = undefined;
        var order_buf: [slots_max]u32 = undefined;
        const waited = try slots_parse(waited_text, &waited_buf);
        const order = try slots_parse(after, &order_buf);

        checked.steps += 1;
        checked.several += @intFromBool(waited.len > 1);
        order_expect(rule, waited, cursor.*, slot_count);
        if (!std.mem.eql(u32, waited, order)) {
            checked.wrong = .{ .number = number, .text = line };
            return checked;
        }
        if (order.len > 0) cursor.* = (order[order.len - 1] + 1) % slot_count;
    }
    return checked;
}

/// The numbers up to the list's end.
fn slots_parse(text: []const u8, slots: *[slots_max]u32) ![]u32 {
    const list, _ = stdx.cut(text, "]") orelse return error.TranscriptUnreadable;
    if (list.len == 0) return slots[0..0];
    var count: u32 = 0;
    var parts = std.mem.splitScalar(u8, list, ',');
    while (parts.next()) |part| : (count += 1) {
        if (count == slots_max) return error.TranscriptUnreadable;
        slots[count] = try std.fmt.parseInt(u32, part, 10);
    }
    return slots[0..count];
}

/// `waited`, put in the order the rule runs them in. A take from the
/// cursor, repeated until none is left, goes round once: each begins
/// after the slot the one before it served.
fn order_expect(rule: Order, waited: []u32, cursor: u32, slot_count: u32) void {
    assert(slot_count > 0);
    assert(cursor < slot_count);
    const Context = struct { first: u32, slot_count: u32 };
    std.mem.sort(u32, waited, Context{
        .first = switch (rule) {
            .rising => 0,
            .cursor => cursor,
        },
        .slot_count = slot_count,
    }, struct {
        fn less(context: Context, a: u32, b: u32) bool {
            const a_steps = (a + context.slot_count - context.first) % context.slot_count;
            const b_steps = (b + context.slot_count - context.first) % context.slot_count;
            return a_steps < b_steps;
        }
    }.less);
}

// ---------------------------------------------------------------------
// The named differences.
// ---------------------------------------------------------------------

const ClassSeen = struct {
    /// Each by side, base and head, over all seeds.
    lines: [2]u32 = .{ 0, 0 },
    wrong: [2]u32 = .{ 0, 0 },
};

fn classes_show(
    shell: *Shell,
    sides: *const [2]Side,
    classes: *const std.EnumArray(Class, ClassSeen),
) void {
    for (std.enums.values(Class)) |class| {
        const seen = classes.get(class);
        if (seen.wrong[0] == 0 and seen.wrong[1] == 0) {
            shell.echo("{s}: {d} and {d} lines, each side fits its rule ({s}, {s})", .{
                @tagName(class),          seen.lines[0],            seen.lines[1],
                @tagName(sides[0].rules), @tagName(sides[1].rules),
            });
        } else for (sides, seen.lines, seen.wrong) |side, lines, wrong| {
            shell.echo("{s}: {s}: {d} of {d} lines break the rule {s}", .{
                @tagName(class), side.name, wrong, lines, @tagName(side.rules),
            });
        }
    }
}

/// A line of the section `differences` that has a `class`, in the parts
/// the rules speak of.
const ClassLine = struct {
    class: Class,
    /// The slot the call was about, its words before and after the call.
    before: Words,
    judged: struct {
        returned: ?[]const u8,
        threw: ?[]const u8,
        assignment: []const u8,
        done: []const u8,
        turn: []const u8,
        response_len: u32,
        response_crc: u32,
        area: []const u8,
    },
    /// What the process handed over, and the answer area with it stored.
    given: ?struct { len: u32, crc: u32, area: []const u8 } = null,
    request_id: ?[]const u8 = null,
    /// What a worker's call was made with.
    assignment: ?[]const u8 = null,
    k: ?u64 = null,

    const Words = struct {
        turn: []const u8,
        response_len: u32,
        response_crc: u32,
        area: []const u8,
    };
};

/// The checksum of a frame of no bytes: what a slot finished with nothing
/// holds beside its length, 0.
const crc_nothing = std.hash.Crc32.hash(&[_]u8{ 0, 0, 0, 0 });

/// The line's class, and what in it is not as `rules` has it: null when
/// all is. Null for a line of no class.
fn class_check(
    gpa: std.mem.Allocator,
    rules: Rules,
    text: []const u8,
) !?struct { Class, ?[]const u8 } {
    if (std.mem.indexOf(u8, text, "\"class\":") == null) return null;
    const parsed = std.json.parseFromSlice(ClassLine, gpa, text, .{
        .ignore_unknown_fields = true,
    }) catch |err| switch (err) {
        error.OutOfMemory => return err,
        else => return error.TranscriptUnreadable,
    };
    defer parsed.deinit();

    const line = &parsed.value;
    return .{ line.class, switch (rules) {
        .c => try class_wrong_c(line),
        .core => try class_wrong_core(line),
    } };
}

/// The C code takes what it is given: it stores it, and the server refuses
/// it. `held` tells what the slot's word says, of any slot.
fn class_wrong_c(line: *const ClassLine) !?[]const u8 {
    const after = &line.judged;
    if (after.threw != null) return "it threw";
    const returned = after.returned orelse return "it returned nothing";
    switch (line.class) {
        .request_wrong_id, .worker_finish_wrong_id => {
            if (!std.mem.eql(u8, after.done, after.assignment)) return "`done` is not set";
            return stored_wrong(line);
        },
        .worker_query_wrong_id => {
            if (!std.mem.eql(u8, returned, "true")) return "it did not return true";
            const assignment = try std.fmt.parseInt(u64, after.assignment, 10);
            const turn = try std.fmt.parseInt(u64, after.turn, 10);
            const k = line.k orelse return error.TranscriptUnreadable;
            if (turn != assignment + k) return "`turn` is not the query's";
            return stored_wrong(line);
        },
        .held_not_newest => {
            const asked = line.assignment orelse return error.TranscriptUnreadable;
            const stands = std.mem.eql(u8, asked, after.assignment);
            if (!std.mem.eql(u8, returned, if (stands) "true" else "false")) {
                return "it did not return whether the slot's assignment is the one asked about";
            }
            return null;
        },
    }
}

fn stored_wrong(line: *const ClassLine) !?[]const u8 {
    const given = line.given orelse return error.TranscriptUnreadable;
    const after = &line.judged;
    if (after.response_len != given.len) return "`response_len` is not the length given";
    if (after.response_crc != given.crc) return "`response_crc` is not of the bytes given";
    if (!std.mem.eql(u8, after.area, given.area)) return "the area does not hold the bytes given";
    return null;
}

/// The core refuses each at the call, by name, and stores nothing of it.
fn class_wrong_core(line: *const ClassLine) !?[]const u8 {
    const after = &line.judged;
    const threw = after.threw orelse return "it did not throw";
    var message_buf: [256]u8 = undefined;
    switch (line.class) {
        .request_wrong_id => {
            const message = try std.fmt.bufPrint(&message_buf, "Error: pollRequests: a result " ++
                "that does not begin with the request id of its CALL ({s}): not written, and " ++
                "the CALL is finished with nothing", .{
                line.request_id orelse return error.TranscriptUnreadable,
            });
            if (!std.mem.eql(u8, threw, message)) return "it threw something else";
            return finished_with_nothing_wrong(line);
        },
        .worker_finish_wrong_id => {
            if (!std.mem.eql(u8, threw, "Error: workerFinish: a RESULT that does not begin with " ++
                "the request id of its run: not written, and the run is finished with nothing"))
            {
                return "it threw something else";
            }
            return finished_with_nothing_wrong(line);
        },
        .worker_query_wrong_id => {
            if (!std.mem.eql(u8, threw, "Error: workerQuery: a QUERY that does not begin with " ++
                "the request id of its run: nothing was stored"))
            {
                return "it threw something else";
            }
            const before = &line.before;
            if (!std.mem.eql(u8, after.turn, before.turn)) return "`turn` changed";
            if (after.response_len != before.response_len) return "`response_len` changed";
            if (after.response_crc != before.response_crc) return "`response_crc` changed";
            if (!std.mem.eql(u8, after.area, before.area)) return "the area changed";
            return null;
        },
        .held_not_newest => {
            if (std.mem.indexOf(u8, threw, "is not held under assignment") == null) {
                return "it threw something else";
            }
            return null;
        },
    }
}

fn finished_with_nothing_wrong(line: *const ClassLine) ?[]const u8 {
    const after = &line.judged;
    if (!std.mem.eql(u8, after.done, after.assignment)) return "`done` is not set";
    if (after.response_len != 0) return "`response_len` is not 0";
    if (after.response_crc != crc_nothing) return "`response_crc` is not of no bytes";
    if (!std.mem.eql(u8, after.area, line.before.area)) return "the area changed";
    return null;
}
