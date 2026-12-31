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
//! The section `wrong_id` (answers that name another request) is where the
//! C code and the Zig core are known to differ. Both sides' counts are
//! printed, for a reviewer to read, and nothing is decided by them.
//!
//! `--base-tree=<path>` takes a tree that is built already in place of a
//! commit: how a difference planted in a copy is shown to be caught.
//!
//! It fails unless every seed is equal.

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
    base_order: Order = .rising,
    head_order: Order = .rising,
};

/// Which of the CALLs that wait for a process its poll, or its takes, run
/// first.
const Order = enum {
    /// From slot 0 up, each time.
    rising,
    /// From the slot after the one the process served last, and round.
    cursor,
};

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
        .{ .name = "base", .tree = base_tree, .order = cli_args.base_order },
        .{ .name = "head", .tree = root, .order = cli_args.head_order },
    };
    for (sides) |side| {
        // Two sides of one hash are one program: equal by that alone.
        const path = try shell.fmt("{s}/{s}", .{ side.tree, addon_path });
        shell.echo("{s}: {s}, addon {x:0>64}, order {s}", .{
            side.name, side.tree, try shell.sha256sum(path), @tagName(side.order),
        });
    }

    const folder = try shell.create_tmp_dir();
    defer shell.cwd.deleteTree(folder) catch {};

    var seeds_differ: u32 = 0;
    for (0..cli_args.seeds) |seed| {
        const equal = try seed_compare(shell, gpa, &sides, folder, @intCast(seed), cli_args.steps);
        seeds_differ += @intFromBool(!equal);
    }
    try wrong_id_show(shell, &sides, folder, cli_args.steps);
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
    counts: []const u8,
    says: []const u8,
};

fn transcript_run(
    shell: *Shell,
    side: Side,
    options: struct { seed: u32, steps: u32, section: []const u8, out: []const u8 },
) !Run {
    const result = try shell.exec_raw(
        "node --import tsx {script} --tree={tree} --seed={seed} --steps={steps} " ++
            "--section={section} --out={out}",
        .{
            .script = transcript_path,
            .tree = side.tree,
            .seed = options.seed,
            .steps = options.steps,
            .section = options.section,
            .out = options.out,
        },
    );
    return .{
        .whole = result.term == .Exited and result.term.Exited == 0,
        .counts = result.stdout,
        .says = result.stderr,
    };
}

// ---------------------------------------------------------------------
// One seed.
// ---------------------------------------------------------------------

/// Whether both sides wrote the same file, each in its own order. Every
/// way they differ is said.
fn seed_compare(
    shell: *Shell,
    gpa: std.mem.Allocator,
    sides: *const [2]Side,
    folder: []const u8,
    seed: u32,
    steps: u32,
) !bool {
    var texts: [2][]const u8 = .{ "", "" };
    defer for (texts) |text| gpa.free(text);

    var equal = true;
    for (sides, &texts) |side, *text| {
        const out = try shell.fmt("{s}/{s}", .{ folder, side.name });
        const run = try transcript_run(shell, side, .{
            .seed = seed,
            .steps = steps,
            .section = "main",
            .out = out,
        });
        // Said after its file is read: a process that ended itself wrote
        // every step before the one it died in.
        text.* = try shell.cwd.readFileAlloc(gpa, out, transcript_size_max);
        if (!run.whole) {
            equal = false;
            shell.echo("seed {d}: the {s}'s run failed after {d} steps:\n{s}", .{
                seed, side.name, std.mem.count(u8, text.*, "\n"), run.says,
            });
        }
    }

    if (first_difference(texts[0], texts[1])) |line| {
        equal = false;
        const byte = std.mem.indexOfDiff(u8, line.base orelse "", line.head orelse "") orelse 0;
        shell.echo("seed {d}: line {d} differs from byte {d}\nbase: {s}\nhead: {s}", .{
            seed,
            line.number,
            byte,
            line.base orelse "(the transcript ended)",
            line.head orelse "(the transcript ended)",
        });
    } else {
        shell.echo("seed {d}: {d} lines equal, slot by slot", .{
            seed, std.mem.count(u8, texts[0], "\n"),
        });
    }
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

const Difference = struct { number: usize, base: ?[]const u8, head: ?[]const u8 };

/// The first line where the two differ in anything but `order`, the last
/// field of a line that has it.
fn first_difference(base: []const u8, head: []const u8) ?Difference {
    var base_lines = std.mem.splitScalar(u8, base, '\n');
    var head_lines = std.mem.splitScalar(u8, head, '\n');
    var number: usize = 1;
    while (true) : (number += 1) {
        const base_line = base_lines.next();
        const head_line = head_lines.next();
        if (base_line == null and head_line == null) return null;
        if (base_line != null and head_line != null) {
            if (std.mem.eql(u8, unordered(base_line.?), unordered(head_line.?))) continue;
        }
        return .{ .number = number, .base = base_line, .head = head_line };
    }
}

fn unordered(line: []const u8) []const u8 {
    const before, _ = stdx.cut(line, order_field) orelse return line;
    return before;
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
// The section that may differ.
// ---------------------------------------------------------------------

/// What each side did with answers that name another request, side by
/// side. A run that fails is said, and fails nothing.
fn wrong_id_show(shell: *Shell, sides: *const [2]Side, folder: []const u8, steps: u32) !void {
    var runs: [2]Run = undefined;
    for (sides, &runs) |side, *run| {
        run.* = try transcript_run(shell, side, .{
            .seed = 0,
            .steps = steps,
            .section = "wrong_id",
            .out = try shell.fmt("{s}/wrong_id", .{folder}),
        });
        if (!run.whole) {
            shell.echo("wrong_id: the {s}'s run failed:\n{s}", .{ side.name, run.says });
        }
    }
    shell.echo("wrong_id, seed 0: expected to differ, compared by the reviewer", .{});
    shell.echo("{s: >8} {s: >8}", .{ "base", "head" });
    for (runs, 0..) |run, index| {
        var lines = std.mem.splitScalar(u8, run.counts, '\n');
        while (lines.next()) |line| {
            const count, const what = count_parse(line) orelse continue;
            const other = count_find(runs[1 - index].counts, what);
            // The head's turn: only what the base never saw is left to say.
            if (index == 1 and other != null) continue;
            shell.echo("{s: >8} {s: >8}  {s}", .{
                if (index == 0) count else "0",
                if (index == 0) other orelse "0" else count,
                what,
            });
        }
    }
}

/// `count <n> <what>`, as the transcript prints what it saw.
fn count_parse(line: []const u8) ?struct { []const u8, []const u8 } {
    const label, const rest = stdx.cut(line, " ") orelse return null;
    if (!std.mem.eql(u8, label, "count")) return null;
    const count, const what = stdx.cut(rest, " ") orelse return null;
    return .{ count, what };
}

fn count_find(counts: []const u8, what: []const u8) ?[]const u8 {
    var lines = std.mem.splitScalar(u8, counts, '\n');
    while (lines.next()) |line| {
        const count, const found = count_parse(line) orelse continue;
        if (std.mem.eql(u8, found, what)) return count;
    }
    return null;
}
