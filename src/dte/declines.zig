//! The log lines of requests that an action's `route` turned away, of
//! which any visitor can send as many as they like: a route that returns
//! null has refused what the request holds, and an id that is none is what
//! the visitor wrote in the address or the body.
//!
//! In a minute, the first request that an action turned away in one way
//! has its own line, and the rest are counted and said in one line at the
//! minute's end. An address no route takes is counted as the root's,
//! whoever finds that it is none: the server's table or a handlers'
//! process; one that is an action's but for its `:id` is that action's. A
//! minute begins at a request turned away: one that comes after a quiet
//! time is said at once.
//!
//! A route that returned nothing is not here: it is a mistake in the
//! route, with a line and a record each time, as a handler's that throws.

const std = @import("std");
const assert = std.debug.assert;
const marks = @import("marks.zig");
const constants = @import("constants.zig");
const failure_record = @import("failure_record.zig");
const failure_page = @import("failure_page.zig");
const project_shapes = @import("project.zig");
const protocol = @import("protocol.zig");
const Declined = failure_page.Declined;
// The server's scope: these lines are the server's, wherever they are.
const log = marks.wrap_log(std.log.scoped(.server));

/// How long the requests after a first are counted before their line.
/// It bounds the log: two lines for each action and way, so six an
/// action, about 1.5 KiB, or 2 MiB a day of an action asked wrongly
/// without a pause. Under a second or so the log could still be filled;
/// an hour would hide for an hour that a page sends the wrong shape to
/// everyone and not to one visitor. A minute is what someone who looks
/// at the log after a change waits for.
pub const window_ms = std.time.ms_per_min;
pub const window_ticks: u32 = @divExact(window_ms, constants.tick_ms);

comptime {
    assert(window_ticks > 0);
    // The line says so (`line_write`).
    assert(window_ms == std.time.ms_per_min);
    // Tick counters are compared by their wrapped difference.
    assert(window_ticks < std.math.maxInt(u32) / 2);
}

/// Whether a visitor can cause it at will and it may be no mistake of
/// the route's: every way but a route that returned nothing.
pub fn visitors(decline: protocol.RouteDecline) bool {
    const cause = failure_record.Cause.of_decline(decline) orelse return true;
    return cause.of_visitor();
}

/// One more than the highest value of an action.
fn operation_values(comptime Operation: type) comptime_int {
    comptime {
        @setEvalBranchQuota(project_shapes.branches_max);
        var highest = 0;
        for (@typeInfo(Operation).@"enum".fields) |field| highest = @max(highest, field.value);
        assert(highest <= protocol.operations_max);
        return highest + 1;
    }
}

pub fn DeclinesType(comptime Operation: type) type {
    return struct {
        const Declines = @This();
        const Counts = std.EnumArray(Declined, u32);

        /// The tick the window began in, or null: nothing is counted.
        window_start: ?u32 = null,
        /// The requests turned away in the window, by the action's value,
        /// as the project's tables are.
        counts: [operation_values(Operation)]Counts = @splat(.initFill(0)),

        /// A request was turned away: whether it has a line of its own.
        pub fn line_wanted(
            declines: *Declines,
            operation: Operation,
            declined: Declined,
            tick_now: u32,
        ) bool {
            // The one way that is not a visitor's to cause (`visitors`).
            assert(declined != .returned_nothing);
            assert((operation == .root) == (declined == .no_match));
            if (declines.window_start == null) declines.window_start = tick_now;
            const count = declines.counts[@intFromEnum(operation)].getPtr(declined);
            count.* +|= 1;
            return count.* == 1;
        }

        /// The tick's end: at the window's, a line for each action and
        /// way that turned away more than its first.
        pub fn tick(declines: *Declines, tick_now: u32) void {
            const start = declines.window_start orelse return;
            if (tick_now -% start < window_ticks) return;

            for (&declines.counts, 0..) |*counts, value| {
                for (std.enums.values(Declined)) |declined| {
                    const count = counts.get(declined);
                    if (count > 1) line_write(@enumFromInt(value), declined, count - 1);
                }
                counts.* = .initFill(0);
            }
            declines.window_start = null;
        }

        fn line_write(operation: Operation, declined: Declined, more: u32) void {
            assert(more > 0);
            // The words of an id that is none end where the id follows.
            const words = std.mem.trimRight(u8, failure_page.declined_words(declined), ": ");
            if (operation == .root) {
                log.mark.warn("turned away {d} more in a minute: {s}", .{ more, words });
            } else log.mark.warn(".{s}: turned away {d} more in a minute: {s}", .{
                @tagName(operation), more, words,
            });
        }
    };
}

// =====================================================================
// Tests
// =====================================================================

const testing = std.testing;
const TestOperation = enum(u16) { root = 0, keep_item = 7, get_item = 9 };

test "declines: the first of each action and way has a line, the rest are counted" {
    // Near the counter's wrap, which a window goes over.
    const start: u32 = std.math.maxInt(u32) - 10;
    var declines: DeclinesType(TestOperation) = .{};
    declines.tick(start);
    try testing.expect(declines.line_wanted(.keep_item, .returned_null, start));
    try testing.expect(!declines.line_wanted(.keep_item, .returned_null, start));
    try testing.expect(!declines.line_wanted(.keep_item, .returned_null, start +% 11));
    // Another way, another action and no action's are not hidden by it.
    try testing.expect(declines.line_wanted(.keep_item, .id_malformed, start));
    try testing.expect(declines.line_wanted(.get_item, .returned_null, start));
    try testing.expect(declines.line_wanted(.get_item, .address_id_malformed, start));
    try testing.expect(declines.line_wanted(.root, .no_match, start));

    const quiet = marks.check("turned away");
    declines.tick(start +% (window_ticks - 1));
    try quiet.expect_not_hit();
    const mark = marks.check("turned away");
    declines.tick(start +% window_ticks);
    try testing.expectStringStartsWith(
        mark.message(),
        ".keep_item: turned away 2 more in a minute: its route returned null",
    );
    try mark.expect_hit();

    // The next is a first again, and one alone has no second line.
    try testing.expectEqual(null, declines.window_start);
    try testing.expect(declines.line_wanted(.keep_item, .returned_null, start));
    const alone = marks.check("turned away");
    declines.tick(start +% window_ticks);
    try alone.expect_not_hit();
}
