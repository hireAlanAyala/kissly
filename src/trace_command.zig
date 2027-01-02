//! `kissly trace <file>.json`, and the end of `kissly trace
//! --port=<n> --seconds=<n>`: reads a trace the tracer wrote
//! (`trace.zig`) and prints, as text, where the time went and what was slowest.
//!
//! One line each, in this order: the trace; each kind of span, most
//! total time first; the slowest single spans; what was not counted; the
//! bound; notes on how to read the numbers. Every line is whole by itself
//! and every time is in ms, so that `grep` and `sort` work on it
//! (docs/internal/decision-plain-text.md).
//!
//! The file is outside input, and only what our tracer writes is taken:
//! an event on a line, its fields in the tracer's order. So a line is
//! read with no JSON tree and no allocation, and the names that reach
//! the terminal hold letters, digits and `_` only. A file that is
//! anything else is refused whole, at the line, with nothing printed: a
//! total over the part that could be read would be a wrong total. The
//! exception is an end in the middle of an event (a full disk, a copy
//! made too early): what is before it is right, and the summary says it.
//!
//! Memory is bounded, whatever the file's size: the file is read once,
//! in pieces of `chunk_size`, and what is kept is a `Timing` for each
//! kind of span met (30 KB, at most `kinds_max` of them), a `Track` for
//! each thread id, and the slowest spans. Beside a running server of an
//! ordinary project that is a few hundred KB; of a project of the most
//! actions, each traced at five stages, 150 MB.

const std = @import("std");
const command_error = @import("command_error.zig");
const assert = std.debug.assert;
const stdx = @import("stdx");
const KiB = stdx.KiB;
const MiB = stdx.MiB;
const protocol = @import("dte/protocol.zig");
const trace = @import("trace.zig");
const trace_event = @import("trace_event.zig");

/// What the process ends with.
pub const Exit = enum(u8) {
    /// The trace was read. Also when it holds no span, or ends in the
    /// middle of an event: the text says so.
    read = 0,
    /// The file is not a trace, is damaged, or could not be read.
    refused = 1,
};

/// An operation's name in this build, null for a number it does not have.
pub const OperationName = *const fn (operation: u16) ?[]const u8;

/// Whether the trace stopped at its bound. The file does not say it: the
/// writer drops whole events (`dte/trace_writer.zig`), so a trace
/// that was cut ends as one stopped by hand does. The server says it to
/// the command that asked for the trace.
pub const Bound = union(enum) {
    unknown,
    /// The most bytes it was given.
    reached: u64,
    not_reached: u64,
};

/// The kinds of span printed, and the slowest single spans. With the
/// other lines (9 at most) the text is 26 lines or fewer: one screen.
/// The kinds after them are summed in a line.
const kinds_shown_max = 12;
const slowest_max = 5;

/// How much of the file is read at once: 64 KiB, some 600 events, for a
/// system call.
const chunk_size = 64 * KiB;

/// The longest line: what the tracer has room to write (`Tracer.buffer`).
const line_size_max = trace.trace_span_size_max;

/// The longest name of an event, stage or function that is read. The
/// longest there is has 22 letters (`route_prefetch_pending`); checked
/// below, so that a longer one is met here first.
const name_size_max = 32;

/// The thread ids read, from 0. The tracer's are the spans that can be
/// open at once (`EventTracing.stack_count`, checked below): four for
/// each pipeline slot and three more, so 131 in a build with the most
/// slots there are (32, `constants.pipeline_slots_max`).
const tracks_max = 256;

/// The kinds of span kept: an action's stages, for the most actions a
/// project may have and `root`, and 64 for the spans of no action (the
/// tick's, the log's, the calls'), of which there are some 20.
const kinds_max = (protocol.operations_max + 1) * operation_stages_max + 64;

/// The most stages an action has a span of: every one of the pipeline's,
/// though an action's request passes through five of them.
const operation_stages_max = @typeInfo(trace_event.Stage).@"enum".fields.len;

comptime {
    assert(trace_event.EventTracing.stack_count <= tracks_max);
    assert(chunk_size >= 2 * line_size_max);
    for (.{ trace.Event.Tag, trace_event.Stage, trace_event.CallFunction }) |Enum| {
        for (@typeInfo(Enum).@"enum".fields) |field| assert(field.name.len <= name_size_max);
    }
}

// =====================================================================
// What is kept
// =====================================================================

/// A name, zeros after it, so that two are compared as bytes.
const Name = [name_size_max]u8;

fn name_text(name: *const Name) []const u8 {
    return std.mem.sliceTo(name, 0);
}

/// What spans are counted together: all but the slot, as the tracer's own
/// timings are (`EventTiming`), and by operation too, which those are not.
const Kind = struct {
    category: Name = @splat(0),
    /// The stage or the function, empty when the event has neither.
    detail: Name = @splat(0),
    operation: ?u16 = null,

    /// `handle_pending create_product`: the stage and the operation. A
    /// stage's category is left out, being most of the file and saying
    /// nothing; any other is written, `sidecar_call render`.
    fn write(kind: *const Kind, out: anytype, operation_name: OperationName) !void {
        const category = name_text(&kind.category);
        const detail = name_text(&kind.detail);
        assert(category.len > 0);
        const stage = detail.len > 0 and std.mem.eql(u8, category, "pipeline_stage");
        if (!stage) try out.writeAll(category);
        if (!stage and detail.len > 0) try out.writeAll(" ");
        try out.writeAll(detail);
        if (kind.operation) |operation| {
            if (operation_name(operation)) |name| {
                try out.print(" {s}", .{name});
            } else {
                try out.print(" op {d}", .{operation});
            }
        }
    }
};

/// The durations of one kind of span: how many, their sum, the longest,
/// and how many fell in each of a fixed set of buckets.
///
/// Why buckets: an exact percentile needs every duration kept, and a
/// trace of gigabytes holds tens of millions. Buckets are counted in one
/// pass, in memory that does not grow with the file, and the same file
/// always gives the same text (a random sample would not). The error is
/// bounded for every file, not only on average: under 128 us each
/// duration has its own bucket and the answer is exact; above, a power of
/// two is divided in 64, and the bucket's upper end is said, less than
/// 1/64 (1.6 %) above the true duration and never below it.
const Timing = struct {
    count: u64,
    /// The sum of durations of 64 bits: it cannot overflow.
    total_us: u128,
    longest_us: u64,
    buckets: [bucket_count]u64,

    const divisions_log2 = 6;
    const divisions = 1 << divisions_log2;
    /// Every power of two from 2^6 to 2^63 divided, after the 64 values
    /// below them.
    const bucket_count = (64 - divisions_log2 + 1) * divisions;

    comptime {
        assert(bucket_index(0) == 0);
        assert(bucket_index(127) == 127);
        assert(bucket_index(128) == 128);
        assert(bucket_index(std.math.maxInt(u64)) == bucket_count - 1);
        assert(bucket_end(bucket_count - 1) == std.math.maxInt(u64));
    }

    fn init(timing: *Timing) void {
        timing.count = 0;
        timing.total_us = 0;
        timing.longest_us = 0;
        for (&timing.buckets) |*bucket| bucket.* = 0;
    }

    fn bucket_index(duration_us: u64) u32 {
        if (duration_us < 2 * divisions) return @intCast(duration_us);
        const shift: u6 = @intCast(63 - @clz(duration_us) - divisions_log2);
        assert(shift > 0);
        const index = @as(u32, shift) * divisions + @as(u32, @intCast(duration_us >> shift));
        assert(index < bucket_count);
        return index;
    }

    /// The longest duration a bucket holds.
    fn bucket_end(index: u32) u64 {
        assert(index < bucket_count);
        if (index < 2 * divisions) return index;
        const shift: u6 = @intCast(index / divisions - 1);
        const first = @as(u64, divisions + index % divisions) << shift;
        return first | ((@as(u64, 1) << shift) - 1);
    }

    fn add(timing: *Timing, duration_us: u64) void {
        timing.count += 1;
        timing.total_us += duration_us;
        timing.longest_us = @max(timing.longest_us, duration_us);
        timing.buckets[bucket_index(duration_us)] += 1;
    }

    /// The duration that `percent` of the spans are not longer than: the
    /// nearest rank, so always one that a span had (or its bucket's end).
    fn percentile(timing: *const Timing, percent: u8) u64 {
        assert(timing.count > 0);
        assert(percent > 0);
        assert(percent <= 100);
        const rank = std.math.divCeil(u64, timing.count * percent, 100) catch unreachable;
        assert(rank > 0);
        assert(rank <= timing.count);
        var seen: u64 = 0;
        for (&timing.buckets, 0..) |count, index| {
            seen += count;
            if (seen >= rank) return @min(bucket_end(@intCast(index)), timing.longest_us);
        }
        unreachable; // The buckets hold `count` spans.
    }
};

/// One thread id of the file: at most one span is open on it at a time
/// (the tracer asserts it).
const Track = union(enum) {
    /// No event yet.
    unseen,
    closed,
    open: struct { start_us: u64, kind: u32 },
};

const Span = struct {
    duration_us: u64,
    start_us: u64,
    kind: u32,
};

/// Why a file was refused, for stderr.
pub const Diagnostic = struct {
    buffer: [256]u8 = undefined,
    message: []const u8 = "",

    fn refuse(diagnostic: *Diagnostic, comptime format: []const u8, args: anytype) error{Refused} {
        assert(diagnostic.message.len == 0);
        diagnostic.message = std.fmt.bufPrint(&diagnostic.buffer, format, args) catch
            unreachable; // Every message is short, and no text of the file is in one.
        assert(diagnostic.message.len > 0);
        return error.Refused;
    }
};

pub const Summary = struct {
    /// Freed whole: nothing is freed before the command ends.
    arena: std.heap.ArenaAllocator,
    kinds: std.AutoArrayHashMapUnmanaged(Kind, *Timing) = .{},
    tracks: [tracks_max]Track = @splat(.unseen),
    slowest: [slowest_max]Span = undefined,
    slowest_count: u32 = 0,
    events: u64 = 0,
    first_us: u64 = 0,
    last_us: u64 = 0,
    /// Spans whose end is the first event of their thread id: they began
    /// before the trace did.
    begun_before: u64 = 0,
    size: u64 = 0,
    /// Where the event begins that the file ends in the middle of.
    cut_at: ?u64 = null,

    pub fn init(summary: *Summary, allocator: std.mem.Allocator) void {
        summary.* = .{ .arena = std.heap.ArenaAllocator.init(allocator) };
    }

    pub fn deinit(summary: *Summary) void {
        summary.arena.deinit();
        summary.* = undefined;
    }

    /// Take the event of line `line_number`.
    fn event_add(
        summary: *Summary,
        event: Event,
        line_number: u64,
        diagnostic: *Diagnostic,
    ) error{ Refused, OutOfMemory }!void {
        if (event.track >= tracks_max) {
            return diagnostic.refuse("line {d}: thread id {d}: a trace has fewer than {d}", .{
                line_number, event.track, tracks_max,
            });
        }
        if (summary.events > 0 and event.time_us < summary.last_us) {
            return diagnostic.refuse("line {d}: its time, {d} us, is before the line above's, " ++
                "{d} us", .{ line_number, event.time_us, summary.last_us });
        }
        if (summary.events == 0) summary.first_us = event.time_us;
        summary.last_us = event.time_us;
        summary.events += 1;

        const track = &summary.tracks[event.track];
        if (event.begins) |*kind| {
            if (track.* == .open) {
                return diagnostic.refuse("line {d}: a span begins on thread id {d} before the " ++
                    "one there ended", .{ line_number, event.track });
            }
            const index = try summary.kind_index(kind) orelse {
                return diagnostic.refuse("line {d}: more than {d} kinds of span", .{
                    line_number, kinds_max,
                });
            };
            track.* = .{ .open = .{ .start_us = event.time_us, .kind = index } };
            return;
        }
        switch (track.*) {
            .unseen => summary.begun_before += 1,
            .closed => return diagnostic.refuse("line {d}: a span ends on thread id {d} and " ++
                "none is open there", .{ line_number, event.track }),
            .open => |open| {
                assert(event.time_us >= open.start_us);
                const duration_us = event.time_us - open.start_us;
                summary.kinds.values()[open.kind].add(duration_us);
                summary.slowest_add(.{
                    .duration_us = duration_us,
                    .start_us = open.start_us,
                    .kind = open.kind,
                });
            },
        }
        track.* = .closed;
    }

    /// The kind's place, a new one's too; null when there is no room.
    fn kind_index(summary: *Summary, kind: *const Kind) error{OutOfMemory}!?u32 {
        if (summary.kinds.getIndex(kind.*)) |index| return @intCast(index);
        if (summary.kinds.count() == kinds_max) return null;
        assert(summary.kinds.count() < kinds_max);
        const allocator = summary.arena.allocator();
        const timing = try allocator.create(Timing);
        timing.init();
        try summary.kinds.put(allocator, kind.*, timing);
        return @intCast(summary.kinds.count() - 1);
    }

    /// Keep the span if it is one of the slowest: longest first, of equal
    /// ones the earliest to end.
    fn slowest_add(summary: *Summary, span: Span) void {
        assert(summary.slowest_count <= slowest_max);
        var place = summary.slowest_count;
        while (place > 0 and summary.slowest[place - 1].duration_us < span.duration_us) place -= 1;
        if (place == slowest_max) return;
        if (summary.slowest_count < slowest_max) summary.slowest_count += 1;
        var index = summary.slowest_count - 1;
        while (index > place) : (index -= 1) summary.slowest[index] = summary.slowest[index - 1];
        summary.slowest[place] = span;
    }

    /// The span still open that has been for longest, and how many are.
    fn open_spans(summary: *const Summary) struct { count: u32, longest: ?Span } {
        var count: u32 = 0;
        var longest: ?Span = null;
        for (&summary.tracks) |*track| {
            if (track.* != .open) continue;
            count += 1;
            const open = track.open;
            const duration_us = summary.last_us - open.start_us;
            if (longest) |span| if (span.duration_us >= duration_us) continue;
            longest = .{
                .duration_us = duration_us,
                .start_us = open.start_us,
                .kind = open.kind,
            };
        }
        assert((count == 0) == (longest == null));
        return .{ .count = count, .longest = longest };
    }
};

// =====================================================================
// Reading
// =====================================================================

const Event = struct {
    track: u64,
    time_us: u64,
    /// What a `"ph":"B"` begins; null for the `"ph":"E"` that ends it.
    begins: ?Kind,
};

/// The bytes every event begins with (`Tracer.start`, `write_stop`).
const event_prefix = "{\"pid\":0,\"tid\":";

/// Reads a line from left to right. Each step is false or null when the
/// line does not go on so.
const Cursor = struct {
    rest: []const u8,

    fn take(cursor: *Cursor, expected: []const u8) bool {
        if (!std.mem.startsWith(u8, cursor.rest, expected)) return false;
        cursor.rest = cursor.rest[expected.len..];
        return true;
    }

    fn number(cursor: *Cursor) ?u64 {
        var size: usize = 0;
        while (size < cursor.rest.len and std.ascii.isDigit(cursor.rest[size])) size += 1;
        const value = std.fmt.parseInt(u64, cursor.rest[0..size], 10) catch return null;
        cursor.rest = cursor.rest[size..];
        return value;
    }

    /// A name of the program's, and its closing quote.
    fn name(cursor: *Cursor) ?Name {
        var result: Name = @splat(0);
        const size = std.mem.indexOfScalar(u8, cursor.rest, '"') orelse return null;
        if (size == 0 or size > name_size_max) return null;
        for (cursor.rest[0..size], result[0..size]) |char, *target| {
            if (!std.ascii.isAlphanumeric(char) and char != '_') return null;
            target.* = char;
        }
        cursor.rest = cursor.rest[size + 1 ..];
        return result;
    }

    /// The event's own values: `""`, or an object of names, numbers and
    /// null. The stage or function and the operation are kept.
    fn arguments(cursor: *Cursor, kind: *Kind) bool {
        if (cursor.take("\"\"")) return true;
        if (!cursor.take("{")) return false;
        while (cursor.rest.len > 0) {
            if (!cursor.take("\"")) return false;
            const key_name = cursor.name() orelse return false;
            const key = name_text(&key_name);
            if (!cursor.take(":")) return false;
            const detail = std.mem.eql(u8, key, "stage") or std.mem.eql(u8, key, "function");
            if (detail) {
                if (!cursor.take("\"")) return false;
                kind.detail = cursor.name() orelse return false;
            } else if (!cursor.take("null")) {
                const value = cursor.number() orelse return false;
                if (std.mem.eql(u8, key, "op")) {
                    kind.operation = std.math.cast(u16, value) orelse return false;
                }
            }
            if (cursor.take("}")) return true;
            if (!cursor.take(",")) return false;
        }
        return false;
    }
};

/// The event a line holds, without its line break; null when it is not
/// one that the tracer writes.
fn event_parse(line: []const u8) ?Event {
    var cursor: Cursor = .{ .rest = line };
    if (!cursor.take(event_prefix)) return null;
    const track = cursor.number() orelse return null;
    if (!cursor.take(",\"ph\":\"")) return null;
    const begins = cursor.take("B");
    if (!begins and !cursor.take("E")) return null;
    if (!cursor.take("\",\"ts\":")) return null;
    const time_us = cursor.number() orelse return null;
    var event: Event = .{ .track = track, .time_us = time_us, .begins = null };
    if (begins) {
        var kind: Kind = .{};
        if (!cursor.take(",\"cat\":\"")) return null;
        kind.category = cursor.name() orelse return null;
        // The category and the values again, for a trace viewer's label.
        if (!cursor.take(",\"name\":\"")) return null;
        const label_size = std.mem.indexOfScalar(u8, cursor.rest, '"') orelse return null;
        cursor.rest = cursor.rest[label_size..];
        if (!cursor.take("\",\"args\":")) return null;
        if (!cursor.arguments(&kind)) return null;
        event.begins = kind;
    }
    if (!cursor.take("},")) return null;
    if (cursor.rest.len > 0) return null;
    return event;
}

/// Read a trace of `size` bytes into `summary`. A trace still being
/// written is read up to the size it had: the loop has an end.
pub fn read(
    summary: *Summary,
    reader: std.io.AnyReader,
    size: u64,
    diagnostic: *Diagnostic,
) !void {
    assert(summary.events == 0);
    assert(summary.size == 0);
    if (size == 0) return diagnostic.refuse("the file is empty: not a trace", .{});
    const chunk = try summary.arena.allocator().alloc(u8, chunk_size);
    var limited = std.io.limitedReader(reader, size);
    var kept: usize = 0; // Bytes at the chunk's start: a line's beginning.
    var line_number: u64 = 0;
    while (true) {
        assert(kept <= line_size_max);
        const count = try limited.reader().readAll(chunk[kept..]);
        summary.size += count;
        const bytes = chunk[0 .. kept + count];
        var start: usize = 0;
        while (std.mem.indexOfScalarPos(u8, bytes, start, '\n')) |end| {
            line_number += 1;
            try line_add(summary, bytes[start..end], line_number, diagnostic);
            start = end + 1;
        }
        const rest = bytes[start..];
        if (rest.len > line_size_max) return line_refuse(line_number + 1, diagnostic);
        if (bytes.len < chunk.len) { // The file's end.
            if (rest.len > 0) try rest_add(summary, rest, line_number + 1, diagnostic);
            break;
        }
        stdx.copy_left(.inexact, u8, chunk, rest);
        kept = rest.len;
    }
    assert(summary.size <= size);
}

fn line_refuse(line_number: u64, diagnostic: *Diagnostic) error{Refused} {
    assert(line_number > 0);
    if (line_number == 1) {
        return diagnostic.refuse("not a trace: it does not begin with a line of `[`", .{});
    }
    return diagnostic.refuse("line {d}: not an event as kissly writes it: the file is " ++
        "damaged, or another program's", .{line_number});
}

fn line_add(
    summary: *Summary,
    line: []const u8,
    line_number: u64,
    diagnostic: *Diagnostic,
) error{ Refused, OutOfMemory }!void {
    assert(line_number > 0);
    if (line_number == 1) {
        if (!std.mem.eql(u8, line, "[")) return line_refuse(line_number, diagnostic);
        return;
    }
    if (line.len >= line_size_max) return line_refuse(line_number, diagnostic);
    const event = event_parse(line) orelse return line_refuse(line_number, diagnostic);
    try summary.event_add(event, line_number, diagnostic);
}

/// What follows the last line break: the beginning of an event.
fn rest_add(
    summary: *Summary,
    rest: []const u8,
    line_number: u64,
    diagnostic: *Diagnostic,
) error{Refused}!void {
    assert(rest.len > 0);
    const size = @min(rest.len, event_prefix.len);
    const event = std.mem.eql(u8, rest[0..size], event_prefix[0..size]);
    if (line_number == 1 or !event) return line_refuse(line_number, diagnostic);
    summary.cut_at = summary.size - rest.len;
}

// =====================================================================
// The text
// =====================================================================

/// Microseconds, the tracer's unit, as ms with all their digits.
fn milliseconds_write(out: anytype, width: u8, time_us: u128) !void {
    var buffer: [48]u8 = undefined;
    const text = std.fmt.bufPrint(&buffer, "{d}.{d:0>3}", .{
        time_us / 1000,
        @as(u16, @intCast(time_us % 1000)),
    }) catch unreachable; // 128 bits are 39 digits.
    try out.writeByteNTimes(' ', width -| text.len);
    try out.print("{s} ms", .{text});
}

/// The whole text, for the trace at `path`.
pub fn write(
    summary: *Summary,
    out: anytype,
    path: []const u8,
    operation_name: OperationName,
    bound: Bound,
) !void {
    try out.print("trace    {s}: {d} events in {d} bytes, over ", .{
        path, summary.events, summary.size,
    });
    try milliseconds_write(out, 0, summary.last_us - summary.first_us);
    try out.writeAll("\n");
    try kinds_write(summary, out, operation_name);
    try slowest_write(summary, out, operation_name);
    try uncounted_write(summary, out, operation_name);
    try bound_write(summary, out, bound);
    if (summary.slowest_count == 0) return;
    try out.writeAll(
        \\note     totals overlap: requests are served side by side, and a span inside another counts in both
        \\note     median and p99 are exact below 0.128 ms, and at most 1.6 % too long above it
        \\note     start is the span's "ts" in the file. The file numbers the actions; this build names them
        \\
    );
}

/// A kind as text, and its timing: what the order and the lines need.
const KindLine = struct {
    name: []const u8,
    timing: *const Timing,

    /// Most total first, ties by name.
    fn before(_: void, a: KindLine, b: KindLine) bool {
        if (a.timing.total_us != b.timing.total_us) return a.timing.total_us > b.timing.total_us;
        return std.mem.lessThan(u8, a.name, b.name);
    }
};

fn kinds_write(summary: *Summary, out: anytype, operation_name: OperationName) !void {
    const allocator = summary.arena.allocator();
    const lines_all = try allocator.alloc(KindLine, summary.kinds.count());
    var count: u32 = 0;
    for (summary.kinds.keys(), summary.kinds.values()) |*kind, timing| {
        // Begun and never ended: `uncounted_write` says it.
        if (timing.count == 0) continue;
        var name = std.ArrayList(u8).init(allocator);
        try kind.write(name.writer(), operation_name);
        lines_all[count] = .{ .name = name.items, .timing = timing };
        count += 1;
    }
    const lines = lines_all[0..count];
    std.mem.sort(KindLine, lines, {}, KindLine.before);

    const shown = lines[0..@min(lines.len, kinds_shown_max)];
    var name_width: usize = 0;
    for (shown) |line| name_width = @max(name_width, line.name.len);
    for (shown) |line| {
        try out.print("kind     {s}", .{line.name});
        try out.writeByteNTimes(' ', name_width - line.name.len);
        try out.print("  count {d: >7}  total ", .{line.timing.count});
        try milliseconds_write(out, 10, line.timing.total_us);
        try out.writeAll("  median ");
        try milliseconds_write(out, 7, line.timing.percentile(50));
        try out.writeAll("  p99 ");
        try milliseconds_write(out, 7, line.timing.percentile(99));
        try out.writeAll("  longest ");
        try milliseconds_write(out, 7, line.timing.longest_us);
        try out.writeAll("\n");
    }
    if (shown.len == lines.len) return;
    var rest_count: u64 = 0;
    var rest_total_us: u128 = 0;
    for (lines[shown.len..]) |line| {
        rest_count += line.timing.count;
        rest_total_us += line.timing.total_us;
    }
    try out.print("kinds    {d} more, each with less total: count {d}  total ", .{
        lines.len - shown.len, rest_count,
    });
    try milliseconds_write(out, 0, rest_total_us);
    try out.writeAll("\n");
}

fn slowest_write(summary: *const Summary, out: anytype, operation_name: OperationName) !void {
    for (summary.slowest[0..summary.slowest_count]) |span| {
        try out.writeAll("slowest  ");
        try milliseconds_write(out, 7, span.duration_us);
        try out.print("  start {d} us  ", .{span.start_us});
        try summary.kinds.keys()[span.kind].write(out, operation_name);
        try out.writeAll("\n");
    }
    if (summary.slowest_count == 0) {
        try out.writeAll("none     no span both began and ended in the trace\n");
    }
}

/// What the numbers leave out, a line for each that there is.
fn uncounted_write(summary: *const Summary, out: anytype, operation_name: OperationName) !void {
    if (summary.begun_before > 0) {
        try out.print("before   {d} began before the trace: not counted\n", .{
            summary.begun_before,
        });
    }
    const open = summary.open_spans();
    if (open.longest) |span| {
        try out.print("open     {d} not ended when the trace did: not counted. The longest, ", .{
            open.count,
        });
        try milliseconds_write(out, 0, span.duration_us);
        try out.print(" by then: start {d} us  ", .{span.start_us});
        try summary.kinds.keys()[span.kind].write(out, operation_name);
        try out.writeAll("\n");
    }
}

fn bound_write(summary: *const Summary, out: anytype, bound: Bound) !void {
    if (summary.cut_at) |offset| {
        try out.print("cut      the file ends in the middle of an event, at byte {d}: the event " ++
            "is not counted, and what came after is missing\n", .{offset});
    }
    switch (bound) {
        .reached => |max| try out.print("bound    reached: the trace stopped at --file-max, {d} " ++
            "bytes. What came after is not in it\n", .{max}),
        .not_reached => |max| {
            try out.print("bound    not reached: --file-max was {d} bytes\n", .{max});
        },
        .unknown => if (bound_likely(summary.size)) |mebibytes| {
            try out.print("bound    likely reached: the file is less than one event short of " ++
                "--file-max={d}mb. What came after is then not in it\n", .{mebibytes});
        } else {
            try out.writeAll("bound    not known: the file does not say whether the trace " ++
                "stopped at --file-max. The command that made it did\n");
        },
    }
}

/// The whole MiB that a file of `size` is less than one event short of. A
/// trace stops at the first event that does not fit, so one that reached
/// a bound of whole MiB, as `--file-max=50mb` is, always is; any other is by
/// chance, one in 1024.
fn bound_likely(size: u64) ?u64 {
    const mebibytes = std.math.divCeil(u64, size, MiB) catch unreachable;
    const short = mebibytes * MiB - size;
    if (mebibytes == 0 or short >= line_size_max) return null;
    return mebibytes;
}

/// Read the trace at `path` and print its summary: the whole command
/// (`main.zig`, `cmd_trace`).
pub fn run(
    allocator: std.mem.Allocator,
    path: []const u8,
    operation_name: OperationName,
    bound: Bound,
) !Exit {
    const stderr = std.io.getStdErr().writer();
    const file = std.fs.cwd().openFile(path, .{}) catch |err| {
        try command_error.write(stderr, .trace_unread, "{s} cannot be read\n" ++
            "  = cause: {s}\n" ++
            "  = help: name a file that `kissly trace --port=<n> --seconds=<n>` made, as it " ++
            "made it\n", .{ path, switch (err) {
            error.FileNotFound => "there is no such file",
            else => @errorName(err),
        } });
        return .refused;
    };
    defer file.close();

    const stat = try file.stat();
    if (stat.kind != .file) {
        try command_error.write(stderr, .trace_unread, "{s} is not a file\n" ++
            "  = help: name a file that `kissly trace --port=<n> --seconds=<n>` made, as it " ++
            "made it\n", .{path});
        return .refused;
    }
    const summary = try allocator.create(Summary);
    defer allocator.destroy(summary);

    summary.init(allocator);
    defer summary.deinit();

    var diagnostic: Diagnostic = .{};
    read(summary, file.reader().any(), stat.size, &diagnostic) catch |err| {
        const said = switch (err) {
            error.Refused => diagnostic.message,
            else => @errorName(err),
        };
        try command_error.write(stderr, .trace_unread, "{s} is not a trace that can be read\n" ++
            "  = cause: {s}\n" ++
            "  = help: name a file that `kissly trace --port=<n> --seconds=<n>` made, as it " ++
            "made it\n", .{
            path, said,
        });
        return .refused;
    };
    var stdout = std.io.bufferedWriter(std.io.getStdOut().writer());
    try write(summary, stdout.writer(), path, operation_name, bound);
    try stdout.flush();
    return .read;
}

// =====================================================================
// Tests
// =====================================================================

const testing = std.testing;
const PRNG = stdx.PRNG;
const time_module = @import("dte/time.zig");
const ops = @import("project_names.zig").ops;

fn operation_name_test(operation: u16) ?[]const u8 {
    return switch (operation) {
        1 => "create_product",
        2 => "get_product",
        else => null,
    };
}

/// `text` read as a file is. The caller frees the summary.
fn read_test(summary: *Summary, text: []const u8, diagnostic: *Diagnostic) !void {
    summary.init(testing.allocator);
    errdefer summary.deinit();

    var stream = std.io.fixedBufferStream(text);
    try read(summary, stream.reader().any(), text.len, diagnostic);
}

fn summary_expect(text: []const u8, bound: Bound, expected: []const u8) !void {
    var summary: Summary = undefined;
    var diagnostic: Diagnostic = .{};
    try read_test(&summary, text, &diagnostic);
    defer summary.deinit();

    var out = std.ArrayList(u8).init(testing.allocator);
    defer out.deinit();

    try write(&summary, out.writer(), "t.json", &operation_name_test, bound);
    try testing.expectEqualStrings(expected, out.items);
}

fn refused_expect(text: []const u8, said: []const u8) !void {
    var summary: Summary = undefined;
    var diagnostic: Diagnostic = .{};
    try testing.expectError(error.Refused, read_test(&summary, text, &diagnostic));
    errdefer std.debug.print("said: {s}\n", .{diagnostic.message});
    try testing.expect(std.mem.indexOf(u8, diagnostic.message, said) != null);
}

/// A tracer whose clock a test moves, writing into `text`.
const TracerTest = struct {
    sim: time_module.TimeSim,
    text: std.ArrayList(u8),
    /// Kept here: the tracer's writer points to it.
    text_writer: std.ArrayList(u8).Writer,
    tracer: trace.Tracer,

    fn init(self: *TracerTest) !void {
        self.sim = time_module.init_time(.{ .resolution = std.time.ns_per_us });
        self.text = std.ArrayList(u8).init(testing.allocator);
        errdefer self.text.deinit();
        self.tracer = try trace.Tracer.init(testing.allocator, self.sim.time(), .{});
    }

    fn deinit(self: *TracerTest) void {
        self.tracer.deinit(testing.allocator);
        self.text.deinit();
    }

    /// As `main.trace_start` begins one on a running server.
    fn begin(self: *TracerTest) !void {
        try self.text.appendSlice("[\n");
        self.text_writer = self.text.writer();
        self.tracer.options.writer = self.text_writer.any();
    }

    fn span(self: *TracerTest, event: trace.Event, duration_us: u32) void {
        self.tracer.start(event);
        self.pass(duration_us);
        self.tracer.stop(event);
    }

    fn pass(self: *TracerTest, duration_us: u32) void {
        for (0..duration_us) |_| self.sim.time().tick();
    }
};

fn stage_event(comptime name: trace_event.Stage, slot: u8, op: ?u16) trace.Event {
    return .{ .pipeline_stage = .{ .stage = name, .slot = slot, .op = op } };
}

test "trace: what our tracer wrote is read back, every number known" {
    var traced: TracerTest = undefined;
    try traced.init();
    defer traced.deinit();

    // Begun before the trace.
    traced.tracer.start(stage_event(.render, 1, 2));
    traced.pass(5);
    try traced.begin();
    traced.tracer.stop(stage_event(.render, 1, 2));

    for ([_]u32{ 10, 30, 20, 1500 }) |duration_us| {
        traced.span(stage_event(.handle_pending, 0, 1), duration_us);
    }
    traced.span(stage_event(.route_prefetch_pending, 0, null), 100);
    // As much in all as the one above: the name decides.
    traced.span(stage_event(.execute_writes, 0, 7), 100);
    // One inside another, on a thread id of its own; then a cancelled one.
    traced.tracer.start(.{ .sidecar_call = .{ .function = .render, .slot = 0, .request_id = 9 } });
    traced.span(.{ .storage_op = .{ .slot = 0 } }, 3);
    traced.tracer.cancel(.sidecar_call);
    // The tick is not in the file: only the tracer's own sums have it.
    traced.span(.tick, 50);
    traced.span(.metrics_emit, 1);
    // Not ended when the trace does.
    traced.tracer.start(stage_event(.handle_pending, 2, 2));
    traced.pass(4);
    traced.tracer.start(stage_event(.prefetch, 3, 2));
    traced.pass(40);
    traced.span(.wal_append, 2);

    try summary_expect(
        traced.text.items,
        .{ .not_reached = 4096 },
        "trace    t.json: 23 events in 2161 bytes, over 1.860 ms\n" ++
            "kind     handle_pending create_product  count       4  total      1.560 ms  " ++
            "median   0.020 ms  p99   1.500 ms  longest   1.500 ms\n" ++
            "kind     execute_writes op 7            count       1  total      0.100 ms  " ++
            "median   0.100 ms  p99   0.100 ms  longest   0.100 ms\n" ++
            "kind     route_prefetch_pending         count       1  total      0.100 ms  " ++
            "median   0.100 ms  p99   0.100 ms  longest   0.100 ms\n" ++
            "kind     sidecar_call render            count       1  total      0.003 ms  " ++
            "median   0.003 ms  p99   0.003 ms  longest   0.003 ms\n" ++
            "kind     storage_op                     count       1  total      0.003 ms  " ++
            "median   0.003 ms  p99   0.003 ms  longest   0.003 ms\n" ++
            "kind     wal_append                     count       1  total      0.002 ms  " ++
            "median   0.002 ms  p99   0.002 ms  longest   0.002 ms\n" ++
            "kind     metrics_emit                   count       1  total      0.001 ms  " ++
            "median   0.001 ms  p99   0.001 ms  longest   0.001 ms\n" ++
            "slowest    1.500 ms  start 65 us  handle_pending create_product\n" ++
            "slowest    0.100 ms  start 1565 us  route_prefetch_pending\n" ++
            "slowest    0.100 ms  start 1665 us  execute_writes op 7\n" ++
            "slowest    0.030 ms  start 15 us  handle_pending create_product\n" ++
            "slowest    0.020 ms  start 45 us  handle_pending create_product\n" ++
            "before   1 began before the trace: not counted\n" ++
            "open     2 not ended when the trace did: not counted. The longest, 0.046 ms " ++
            "by then: start 1819 us  handle_pending get_product\n" ++
            "bound    not reached: --file-max was 4096 bytes\n" ++
            "note     totals overlap: requests are served side by side, and a span inside " ++
            "another counts in both\n" ++
            "note     median and p99 are exact below 0.128 ms, and at most 1.6 % too long " ++
            "above it\n" ++
            "note     start is the span's \"ts\" in the file. The file numbers the actions; " ++
            "this build names them\n",
    );
}

// The shop's own server never had these lines in a trace: only a page an
// action's program made is timed by them (`server.zig`).
test "trace: a request answered while it is written leaves no line of the benchmark's" {
    var traced: TracerTest = undefined;
    try traced.init();
    defer traced.deinit();

    try traced.begin();
    try testing.expect(!traced.tracer.options.requests_only);
    traced.tracer.request_start(0);
    traced.tracer.request_queries_start(0);
    traced.span(stage_event(.execute_writes, 0, 1), 5);
    traced.tracer.request_queries_stop(0);
    traced.span(stage_event(.render, 0, 1), 3);
    traced.tracer.request_stop(0, ops.create_product, .ok, 7, 100);
    try testing.expectEqual(null, std.mem.indexOf(u8, traced.text.items, "request "));

    var summary: Summary = undefined;
    var diagnostic: Diagnostic = .{};
    errdefer std.debug.print("said: {s}\n", .{diagnostic.message});
    try read_test(&summary, traced.text.items, &diagnostic);
    defer summary.deinit();

    try testing.expectEqual(2, summary.kinds.count());
}

test "trace: every event and value the tracer can write is read" {
    var traced: TracerTest = undefined;
    try traced.init();
    defer traced.deinit();

    try traced.begin();
    const slot = trace_event.EventTracing.slots_max - 1;
    for (std.enums.values(trace_event.Stage)) |value| {
        const op = std.math.maxInt(u16);
        traced.span(.{ .pipeline_stage = .{ .stage = value, .slot = slot, .op = op } }, 1);
    }
    for (std.enums.values(trace_event.CallFunction)) |value| {
        const request_id = std.math.maxInt(u32);
        traced.span(.{
            .sidecar_call = .{ .function = value, .slot = slot, .request_id = request_id },
        }, 1);
    }
    traced.span(.{ .handle_lock_wait = .{ .slot = slot } }, 1);
    var summary: Summary = undefined;
    var diagnostic: Diagnostic = .{};
    try read_test(&summary, traced.text.items, &diagnostic);
    defer summary.deinit();

    const kinds = std.enums.values(trace_event.Stage).len +
        std.enums.values(trace_event.CallFunction).len + 1;
    try testing.expectEqual(kinds, summary.kinds.count());
    for (summary.kinds.values()) |timing| try testing.expectEqual(1, timing.count);
}

const event_begin = "{\"pid\":0,\"tid\":1,\"ph\":\"B\",\"ts\":10,\"cat\":\"pipeline_stage\"," ++
    "\"name\":\"pipeline_stage slot=0 stage=render\"," ++
    "\"args\":{\"stage\":\"render\",\"slot\":0,\"op\":1}},\n";
const event_end = "{\"pid\":0,\"tid\":1,\"ph\":\"E\",\"ts\":25},\n";
const trace_whole = "[\n" ++ event_begin ++ event_end;

test "trace: a trace with no span says so" {
    try summary_expect(
        "[\n",
        .unknown,
        "trace    t.json: 0 events in 2 bytes, over 0.000 ms\n" ++
            "none     no span both began and ended in the trace\n" ++
            "bound    not known: the file does not say whether the trace stopped at --file-max. " ++
            "The command that made it did\n",
    );
}

test "trace: a file cut anywhere is read up to its last whole event" {
    for (0..trace_whole.len + 1) |size| {
        const text = trace_whole[0..size];
        if (size < 2) {
            try refused_expect(text, if (size == 0) "empty" else "not a trace");
            continue;
        }
        var summary: Summary = undefined;
        var diagnostic: Diagnostic = .{};
        try read_test(&summary, text, &diagnostic);
        defer summary.deinit();

        const line_breaks = std.mem.count(u8, text, "\n");
        try testing.expectEqual(line_breaks - 1, summary.events);
        try testing.expectEqual(@as(u32, @intFromBool(line_breaks == 3)), summary.slowest_count);
        const cut = text[text.len - 1] != '\n';
        try testing.expectEqual(cut, summary.cut_at != null);
        if (cut) {
            const line_start = std.mem.lastIndexOfScalar(u8, text, '\n').? + 1;
            try testing.expectEqual(line_start, summary.cut_at.?);
        }
    }
    try summary_expect(
        trace_whole[0 .. trace_whole.len - 3],
        .{ .reached = 1024 },
        "trace    t.json: 1 events in 180 bytes, over 0.000 ms\n" ++
            "none     no span both began and ended in the trace\n" ++
            "open     1 not ended when the trace did: not counted. The longest, 0.000 ms " ++
            "by then: start 10 us  render create_product\n" ++
            "cut      the file ends in the middle of an event, at byte 147: the event is " ++
            "not counted, and what came after is missing\n" ++
            "bound    reached: the trace stopped at --file-max, 1024 bytes. What came after is " ++
            "not in it\n",
    );
}

test "trace: what our tracer does not write is refused, at its line" {
    const not_event = "not an event as kissly writes it";
    try refused_expect("", "the file is empty");
    try refused_expect("{\"traceEvents\":[]}\n", "not a trace");
    try refused_expect("[" ++ event_begin, "not a trace");
    try refused_expect(event_begin[0 .. event_begin.len - 1], "not a trace");
    try refused_expect("\x00" ** (3 * chunk_size), "not a trace");
    try refused_expect("[\nhello", "line 2: " ++ not_event);
    try refused_expect("[\n\n", "line 2: " ++ not_event);
    try refused_expect(trace_whole ++ "]\n", "line 4: " ++ not_event);
    try refused_expect(trace_whole ++ "x" ** (2 * chunk_size), "line 4: " ++ not_event);
    // Our own event in every way but its length.
    const label_long = "{\"pid\":0,\"tid\":1,\"ph\":\"B\",\"ts\":10,\"cat\":\"metrics_emit\"," ++
        "\"name\":\"" ++ "x" ** line_size_max ++ "\",\"args\":\"\"},\n";
    try refused_expect("[\n" ++ label_long, "line 2: " ++ not_event);

    const Case = struct { from: []const u8, to: []const u8, said: []const u8 };
    const cases = [_]Case{
        .{ .from = "\"pid\":0", .to = "\"pid\":1", .said = "line 2: " ++ not_event },
        .{ .from = "\"ph\":\"B\"", .to = "\"ph\":\"X\"", .said = "line 2: " ++ not_event },
        .{ .from = "\"ts\":10", .to = "\"ts\":-1", .said = "line 2: " ++ not_event },
        .{ .from = "\"ts\":10", .to = "\"ts\":18446744073709551616", .said = "line 2: " },
        .{ .from = "\"op\":1}", .to = "\"op\":65536}", .said = "line 2: " ++ not_event },
        .{ .from = "\"op\":1}", .to = "\"op\":1", .said = "line 2: " ++ not_event },
        .{ .from = "\"op\":1}}", .to = "\"op\":1}} ", .said = "line 2: " ++ not_event },
        // Nothing of the file reaches the terminal but plain names.
        .{ .from = "\"cat\":\"", .to = "\"cat\":\"\x1b[31m", .said = "line 2: " ++ not_event },
        .{ .from = "\"cat\":\"", .to = "\"cat\":\"" ++ "x" ** 32, .said = "line 2: " },
        .{ .from = "\"cat\":\"pipeline_stage\"", .to = "\"cat\":\"\"", .said = "line 2: " },
        .{ .from = "\"tid\":1", .to = "\"tid\":256", .said = "line 2: thread id 256" },
        // The end's line: ends what is not open, or before it began.
        .{ .from = "\"ts\":25", .to = "\"ts\":9", .said = "line 3: its time, 9 us, is before" },
        .{ .from = event_end, .to = event_begin, .said = "line 3: a span begins on thread id 1" },
        .{ .from = event_end, .to = event_end ** 2, .said = "line 4: a span ends on thread id 1" },
        .{ .from = "},\n", .to = "}\n", .said = "line 2: " ++ not_event },
        .{ .from = "},\n", .to = "}, \n", .said = "line 2: " ++ not_event },
    };
    for (cases) |case| {
        errdefer std.debug.print("{s} -> {s}\n", .{ case.from, case.to });
        try testing.expect(std.mem.indexOf(u8, trace_whole, case.from) != null);
        const text = try std.mem.replaceOwned(
            u8,
            testing.allocator,
            trace_whole,
            case.from,
            case.to,
        );
        defer testing.allocator.free(text);

        try refused_expect(text, case.said);
    }
}

test "trace: any damage is refused or read, and what is read is consistent" {
    var prng = PRNG.from_seed_testing();
    var text: [trace_whole.len * 8]u8 = undefined;
    for (0..20_000) |_| {
        // Whole lines and a damaged byte or two.
        var size: usize = 0;
        stdx.copy_disjoint(.inexact, u8, &text, "[\n");
        size += 2;
        for (0..prng.range_inclusive(u32, 1, 6)) |index| {
            const line: []const u8 = if (index % 2 == 0) event_begin else event_end;
            stdx.copy_disjoint(.inexact, u8, text[size..], line);
            size += line.len;
        }
        for (0..prng.range_inclusive(u32, 0, 2)) |_| {
            text[prng.index(text[0..size])] = prng.int(u8);
        }
        var summary: Summary = undefined;
        var diagnostic: Diagnostic = .{};
        read_test(&summary, text[0..size], &diagnostic) catch |err| {
            try testing.expectEqual(error.Refused, err);
            try testing.expect(diagnostic.message.len > 0);
            continue;
        };
        defer summary.deinit();

        // Every event is an end not counted, or a begin: closed or open.
        var count: u64 = 0;
        for (summary.kinds.values()) |timing| count += timing.count;
        const open = summary.open_spans().count;
        try testing.expectEqual(summary.events, 2 * count + summary.begun_before + open);
        try testing.expectEqual(size, summary.size);
        try write(&summary, std.io.null_writer, "t.json", &operation_name_test, .unknown);
    }
}

test "trace: events that lie across the reads are each counted" {
    var traced: TracerTest = undefined;
    try traced.init();
    defer traced.deinit();

    try traced.begin();
    // Lines of several lengths, over ten reads.
    var spans: u32 = 0;
    while (traced.text.items.len < 10 * chunk_size) : (spans += 1) {
        const op: ?u16 = if (spans % 3 == 0) null else @intCast(1 + spans % 1000);
        traced.span(stage_event(.render, @intCast(spans % 2), op), 2);
    }
    var summary: Summary = undefined;
    var diagnostic: Diagnostic = .{};
    try read_test(&summary, traced.text.items, &diagnostic);
    defer summary.deinit();

    try testing.expectEqual(2 * spans, summary.events);
    try testing.expectEqual(traced.text.items.len, summary.size);
    var total_us: u128 = 0;
    for (summary.kinds.values()) |timing| total_us += timing.total_us;
    try testing.expectEqual(2 * spans, total_us);
}

test "trace: a percentile is never too short, and under 1/64 too long" {
    var prng = PRNG.from_seed_testing();
    const timing = try testing.allocator.create(Timing);
    defer testing.allocator.destroy(timing);

    var durations: [500]u64 = undefined;
    for (0..500) |_| {
        timing.init();
        const count = prng.range_inclusive(u32, 1, durations.len);
        // Of every size: a random number of bits, then random bits.
        const bits_max = prng.range_inclusive(u8, 1, 63);
        var total_us: u128 = 0;
        for (durations[0..count]) |*duration_us| {
            const shift: u6 = @intCast(64 - prng.range_inclusive(u8, 1, bits_max));
            duration_us.* = prng.int(u64) >> shift;
            timing.add(duration_us.*);
            total_us += duration_us.*;
        }
        std.mem.sort(u64, durations[0..count], {}, std.sort.asc(u64));
        try testing.expectEqual(total_us, timing.total_us);
        try testing.expectEqual(durations[count - 1], timing.longest_us);
        for ([_]u8{ 1, 50, 99, 100 }) |percent| {
            // The shortest that `percent` of them are not longer than.
            const exact = for (durations[0..count], 1..) |duration_us, rank| {
                if (rank * 100 >= @as(usize, count) * percent) break duration_us;
            } else unreachable;
            const said = timing.percentile(percent);
            try testing.expect(said >= exact);
            try testing.expect(said - exact <= exact / 64);
            if (exact < 128) try testing.expectEqual(exact, said);
        }
    }
}

test "trace: the kinds past the first 12 are summed in a line" {
    var traced: TracerTest = undefined;
    try traced.init();
    defer traced.deinit();

    try traced.begin();
    for (0..15) |op| traced.span(stage_event(.render, 0, @intCast(100 + op)), @intCast(20 - op));
    var summary: Summary = undefined;
    var diagnostic: Diagnostic = .{};
    try read_test(&summary, traced.text.items, &diagnostic);
    defer summary.deinit();

    var out = std.ArrayList(u8).init(testing.allocator);
    defer out.deinit();

    try write(&summary, out.writer(), "t.json", &operation_name_test, .unknown);
    try testing.expectEqual(12, std.mem.count(u8, out.items, "\nkind     "));
    try testing.expect(std.mem.indexOf(u8, out.items, "render op 111 ") != null);
    try testing.expect(std.mem.indexOf(u8, out.items, "render op 112 ") == null);
    const rest = "\nkinds    3 more, each with less total: count 3  total 0.021 ms\n";
    try testing.expect(std.mem.indexOf(u8, out.items, rest) != null);
    // A terminal's height, with every line that can be there.
    const absent = 3; // `before`, `open`, `cut`.
    try testing.expect(std.mem.count(u8, out.items, "\n") + absent <= 26);
}

test "trace: more kinds of span than there is room for are refused" {
    var text = std.ArrayList(u8).init(testing.allocator);
    defer text.deinit();

    try text.appendSlice("[\n");
    for (0..kinds_max + 1) |op| {
        try text.writer().print("{{\"pid\":0,\"tid\":1,\"ph\":\"B\",\"ts\":0,\"cat\":\"a\"," ++
            "\"name\":\"a\",\"args\":{{\"op\":{d}}}}},\n", .{op});
        try text.appendSlice("{\"pid\":0,\"tid\":1,\"ph\":\"E\",\"ts\":0},\n");
        if (op + 1 != kinds_max) continue;
        var summary: Summary = undefined;
        var diagnostic: Diagnostic = .{};
        try read_test(&summary, text.items, &diagnostic);
        defer summary.deinit();

        try testing.expectEqual(kinds_max, summary.kinds.count());
    }
    try refused_expect(text.items, std.fmt.comptimePrint(
        "line {d}: more than {d} kinds of span",
        .{ 2 * kinds_max + 2, kinds_max },
    ));
}

test "trace: a file less than one event short of whole MiB likely reached its bound" {
    try testing.expectEqual(null, bound_likely(0));
    try testing.expectEqual(null, bound_likely(MiB - line_size_max));
    try testing.expectEqual(1, bound_likely(MiB - line_size_max + 1));
    try testing.expectEqual(1, bound_likely(MiB));
    try testing.expectEqual(null, bound_likely(MiB + 1));
    try testing.expectEqual(50, bound_likely(50 * MiB - 100));
}
