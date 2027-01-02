//! Log IO/CPU event spans for analysis/visualization.
//!
//! Example:
//!
//!     $ ./tigerbeetle start --experimental --trace=trace.json
//!
//! or:
//!
//!     $ ./tigerbeetle benchmark --trace=trace.json
//!
//! The trace JSON output is compatible with:
//! - https://ui.perfetto.dev/
//! - https://gravitymoth.com/spall/spall.html
//! - chrome://tracing/
//!
//! Example integrations:
//!
//!     // Trace a synchronous event.
//!     // The second argument is a `anytype` struct, corresponding to the struct argument to
//!     // `log.debug()`.
//!     tree.grid.trace.start(.{ .compact_mutable = .{ .tree = tree.config.name } });
//!     defer tree.grid.trace.stop(.{ .compact_mutable = .{ .tree = tree.config.name } });
//!
//! Note that only one of each Event can be running at a time:
//!
//!     // good
//!     trace.start(.{.foo = .{}});
//!     trace.stop(.{ .foo = .{} });
//!     trace.start(.{ .bar = .{} });
//!     trace.stop(.{ .bar = .{} });
//!
//!     // good
//!     trace.start(.{ .foo = .{} });
//!     trace.start(.{ .bar = .{} });
//!     trace.stop(.{ .foo = .{} });
//!     trace.stop(.{ .bar = .{} });
//!
//!     // bad
//!     trace.start(.{ .foo = .{} });
//!     trace.start(.{ .foo = .{} });
//!
//!     // bad
//!     trace.stop(.{ .foo = .{} });
//!     trace.start(.{ .foo = .{} });
//!
//! If an event is is cancelled rather than properly stopped, use .reset():
//! - Reset is safe to call regardless of whether the event is currently started.
//! - For events with multiple instances (e.g. IO reads and writes), .reset() will
//!   cancel all running traces of the same event.
//!
//!     // good
//!     trace.start(.{ .foo = .{} });
//!     trace.cancel(.foo);
//!     trace.start(.{ .foo = .{} });
//!     trace.stop(.{ .foo = .{} });
//!
//! Notes:
//! - When enabled, traces are written to stdout (as opposed to logs, which are written to stderr).
//! - The JSON output is a "[" followed by a comma-separated list of JSON objects. The JSON array is
//!   never closed with a "]", but Chrome, Spall, and Perfetto all handle this.
//! - Event pairing (start/stop) is asserted at runtime.
//! - `trace.start()/.stop()/.reset()` will `log.debug()` regardless of whether tracing is enabled.
//!
//! The JSON output looks like:
//!
//!     {
//!         // Process id:
//!         // The replica index is encoded as the "process id" of trace events, so events from
//!         // multiple replicas of a cluster can be unified to visualize them on the same timeline.
//!         "pid": 0,
//!
//!         // Thread id:
//!         "tid": 0,
//!
//!         // Category.
//!         "cat": "replica_commit",
//!
//!         // Phase.
//!         "ph": "B",
//!
//!         // Timestamp:
//!         // Microseconds since program start.
//!         "ts": 934327,
//!
//!         // Event name:
//!         // Includes the event name and a *low cardinality subset* of the second argument to
//!         // `trace.start()`. (Low-cardinality part so that tools like Perfetto can distinguish
//!         // events usefully.)
//!         "name": "replica_commit stage='next_pipeline'",
//!
//!         // Extra event arguments. (Encoded from the second argument to `trace.start()`).
//!         "args": {
//!             "stage": "next_pipeline",
//!             "op": 1
//!         },
//!     },
//!
const std = @import("std");
const assert = std.debug.assert;
const log = std.log.scoped(.trace);

const stdx = @import("stdx");
const KiB = stdx.KiB;
const Duration = stdx.Duration;
const Time = @import("dte/time.zig").Time;
pub const Event = @import("trace_event.zig").Event;
pub const EventMetric = @import("trace_event.zig").EventMetric;
pub const EventTracing = @import("trace_event.zig").EventTracing;
pub const EventTiming = @import("trace_event.zig").EventTiming;
pub const EventTimingAggregate = @import("trace_event.zig").EventTimingAggregate;
pub const EventMetricAggregate = @import("trace_event.zig").EventMetricAggregate;
const Operation = @import("trace_event.zig").Operation;
const Status = @import("trace_event.zig").Status;
const App = @import("app.zig");
const protocol = @import("dte/protocol.zig");

// Ours: pub, so that `main.zig` holds a trace file's bound to at least
// one event of the largest size (`trace_size_min`).
pub const trace_span_size_max = 1 * KiB;

pub const Tracer = @This();

time: Time,
options: Options,
buffer: []u8,

events_started: [EventTracing.stack_count]?stdx.Instant = @splat(null),
events_metric: [EventMetric.slot_count]?EventMetricAggregate =
    @as([EventMetric.slot_count]?EventMetricAggregate, @splat(null)),
events_timing: [EventTiming.slot_count]?EventTimingAggregate =
    @as([EventTiming.slot_count]?EventTimingAggregate, @splat(null)),

time_start: stdx.Instant,

log_trace: bool,

/// Ours (TigerBeetle times no request as a whole): the requests being
/// timed for `kissly benchmark`, by the slot each holds
/// (`request_start`). All null on a server that writes no trace.
requests: [EventTracing.slots_max]?Request = @splat(null),

/// Ours: the answers the server wrote, by action and status: how many,
/// and their bytes together (`answer_count`). `kissly benchmark` holds
/// what its sender was answered against what the developer's program
/// was (`answers_write`, the admin socket's `answers_counted`). One
/// place for each action and status, by their values, the action's first
/// (`answers_statuses` of them to an action).
answers: []Answers,
/// The places of one action: one past the highest value of a status.
answers_statuses: u32,

/// One action's answers of one status.
pub const Answers = struct {
    count: u64 = 0,
    /// The responses' bytes, headers and all.
    bytes: u64 = 0,
};

/// How an action is reached, as the routes say: `kissly benchmark` plays
/// the GETs as reads. `none`: no route names it (a worker's action, a
/// cron's).
pub const AnswersMethod = enum { none, get, other, both };

/// By an action's value: a place for each that any project may have.
pub const AnswersMethods = [protocol.operations_max + 1]AnswersMethod;

/// A request that is being timed.
const Request = struct {
    started: stdx.Instant,
    /// The time its statements took so far, and when the ones that run
    /// now began.
    queries_ns: u64 = 0,
    queries_started: ?stdx.Instant = null,
};

pub const Options = struct {
    /// The tracer still validates start/stop state even when writer=null.
    writer: ?std.io.AnyWriter = null,
    log_trace: bool = false,
    /// Ours: the writer is given the requests' lines alone
    /// (`request_stop`), and no span. Read only where there is a writer.
    requests_only: bool = false,
};

pub fn init(
    allocator: std.mem.Allocator,
    time: Time,
    options: Options,
) !Tracer {
    if (options.writer) |writer| {
        try writer.writeAll("[\n");
    }

    const buffer = try allocator.alloc(u8, trace_span_size_max);
    errdefer allocator.free(buffer);

    const operations_end: usize = App.operation_values_end();
    const statuses_end: u32 = App.status_values_end();
    assert(operations_end <= protocol.operations_max + 1);
    assert(statuses_end <= protocol.statuses_max + 1);
    // Ours. 16 bytes for each action and status: 19 KiB for the example,
    // and 16 MiB for a project at both limits, so it is made for what the
    // project has. All of it is written here
    // once, at the start; a request then writes the one place of its
    // action and status (`answer_count`).
    const answers = try allocator.alloc(Answers, operations_end * statuses_end);
    errdefer allocator.free(answers);
    @memset(answers, .{});

    return .{
        .time = time,
        .options = options,
        .buffer = buffer,
        .answers = answers,
        .answers_statuses = statuses_end,
        .time_start = time.monotonic(),
        .log_trace = options.log_trace,
    };
}

pub fn deinit(tracer: *Tracer, allocator: std.mem.Allocator) void {
    allocator.free(tracer.answers);
    allocator.free(tracer.buffer);
    tracer.* = undefined;
}

/// Gauges work on a last-set wins. Multiple calls to .gauge() followed by an emit will
/// result in only the last value being submitted.
// Takes an i65 to keep calling code simple: lots of places want to call this with a u64, and
// requiring an @intCast and checks at every call site is cumbersome.
pub fn gauge(tracer: *Tracer, event: EventMetric, value: i65) void {
    const timing_slot = event.slot();
    tracer.events_metric[timing_slot] = .{
        .event = event,
        .value = value,
    };
}

/// Counters are cumulative values that only increase.
pub fn count(tracer: *Tracer, event: EventMetric, value: u64) void {
    const timing_slot = event.slot();
    if (tracer.events_metric[timing_slot]) |*metric| {
        metric.value +|= value;
    } else {
        tracer.events_metric[timing_slot] = .{
            .event = event,
            .value = value,
        };
    }
}

pub fn start(tracer: *Tracer, event: Event) void {
    const event_tracing = event.as(EventTracing);
    const event_timing = event.as(EventTiming);
    const stack = event_tracing.stack();

    const time_now = tracer.time.monotonic();

    assert(tracer.events_started[stack] == null);
    tracer.events_started[stack] = time_now;

    if (event_tracing.aggregate_only()) {
        return;
    }

    if (tracer.log_trace) {
        log.debug("{s}({}): start: {}", .{ @tagName(event), event_tracing, event_timing });
    }

    const writer = tracer.options.writer orelse return;
    if (tracer.options.requests_only) return;
    const time_elapsed = time_now.duration_since(tracer.time_start);

    var buffer_stream = std.io.fixedBufferStream(tracer.buffer);

    buffer_stream.writer().print("{{" ++
        "\"pid\":0," ++
        "\"tid\":{[thread_id]}," ++
        "\"ph\":\"{[event]c}\"," ++
        "\"ts\":{[timestamp]}," ++
        "\"cat\":\"{[category]s}\"," ++
        "\"name\":\"{[category]s} {[event_tracing]} {[event_timing]}\"," ++
        "\"args\":{[args]s}" ++
        "}},\n", .{
        .thread_id = event_tracing.stack(),
        .category = @tagName(event),
        .event = 'B',
        .timestamp = time_elapsed.to_us(),
        .event_tracing = event_tracing,
        .event_timing = event_timing,
        .args = std.json.Formatter(Event){ .value = event, .options = .{} },
    }) catch {
        log.err("{s}({}): event too large: {}", .{
            @tagName(event),
            event_tracing,
            event_timing,
        });
        return;
    };

    writer.writeAll(buffer_stream.getWritten()) catch |err| {
        std.debug.panic("Tracer.start: {}\n", .{err});
    };
}

pub fn stop(tracer: *Tracer, event: Event) void {
    const us_log_threshold_ns = 5 * std.time.ns_per_ms;

    const event_tracing = event.as(EventTracing);
    const event_timing = event.as(EventTiming);
    const stack = event_tracing.stack();

    const event_start = tracer.events_started[stack].?;
    const event_end = tracer.time.monotonic();
    const event_duration = event_end.duration_since(event_start);

    assert(tracer.events_started[stack] != null);
    tracer.events_started[stack] = null;

    tracer.timing(event_timing, event_duration);

    if (event_tracing.aggregate_only()) {
        return;
    }

    if (tracer.log_trace) {
        log.debug("{s}({}): stop:  {} (duration={}{s})", .{
            @tagName(event),
            event_tracing,
            event_timing,
            if (event_duration.ns < us_log_threshold_ns)
                event_duration.to_us()
            else
                event_duration.to_ms(),
            if (event_duration.ns < us_log_threshold_ns) "us" else "ms",
        });
    }

    tracer.write_stop(stack, event_end.duration_since(tracer.time_start));
}

pub fn cancel(tracer: *Tracer, event_tag: Event.Tag) void {
    const stack_base = EventTracing.stack_bases.get(event_tag);
    const cardinality = EventTracing.stack_limits.get(event_tag);
    const event_end = tracer.time.monotonic();
    for (stack_base..stack_base + cardinality) |stack| {
        if (tracer.events_started[stack]) |_| {
            if (tracer.log_trace) {
                log.debug("{s}: cancel", .{@tagName(event_tag)});
            }

            const event_duration = event_end.duration_since(tracer.time_start);

            tracer.events_started[stack] = null;
            tracer.write_stop(@intCast(stack), event_duration);
        }
    }
}

/// Cancel all open spans for a specific pipeline slot.
/// Iterates all event types, cancels only the target slot's stack.
/// Required for concurrent dispatch — per-type cancel would kill
/// other slots' spans.
pub fn cancel_slot(tracer: *Tracer, slot_idx: u8) void {
    const event_end = tracer.time.monotonic();
    inline for (std.meta.fields(Event.Tag)) |field| {
        const event_tag: Event.Tag = @enumFromInt(field.value);
        const stack_base = EventTracing.stack_bases.get(event_tag);
        const cardinality = EventTracing.stack_limits.get(event_tag);
        if (slot_idx < cardinality) {
            const stack = stack_base + @as(u32, slot_idx);
            if (tracer.events_started[stack]) |_| {
                if (tracer.log_trace) {
                    log.debug("{s}[{d}]: cancel_slot", .{ field.name, slot_idx });
                }
                tracer.events_started[stack] = null;
                tracer.write_stop(@intCast(stack), event_end.duration_since(tracer.time_start));
            }
        }
    }
    // Ours: a request that was given up on, or gave its slot back to
    // wait, has no line (`request_stop`).
    tracer.requests[slot_idx] = null;
}

// Ours, to the next `fn write_stop`: a whole request's time, for
// `kissly benchmark`. The spans above time a stage and name no request
// as a whole, and a one-trip request's queries run before its first
// stage. Each of these four begins by asking whether a trace is being
// written, and does nothing more on a server that writes none: that
// question is all a site's request pays, four to eight times, and no
// clock is read for it (`docs/internal/decision-user-benchmark.md`,
// "What a site pays").

/// Ours: an answer of `bytes` was written for a request of `operation`,
/// which ended with `status_answered`. All a site's request pays for the
/// counts: one place of the table, added to.
pub fn answer_count(
    tracer: *Tracer,
    operation: Operation,
    status_answered: Status,
    bytes: u32,
) void {
    assert(@intFromEnum(status_answered) < tracer.answers_statuses);
    const index = @as(usize, @intFromEnum(operation)) * tracer.answers_statuses +
        @intFromEnum(status_answered);
    const answers = &tracer.answers[index];
    answers.count += 1;
    answers.bytes += bytes;
}

/// Ours: every action and status that was answered since the server
/// started or `answers_clear`, a line each, in the order of the actions
/// and of the statuses:
///
///     answers <action> <status> <get | other | both | none> <count> <bytes>
///
/// `methods` says how each action is reached, by its value.
pub fn answers_write(
    tracer: *const Tracer,
    writer: anytype,
    methods: *const AnswersMethods,
) !void {
    assert(tracer.answers.len % tracer.answers_statuses == 0);
    // Bounded: 1,000 actions by 1,000 statuses at the most.
    var operations = App.operations();
    while (operations.next()) |operation| {
        const first = @as(usize, @intFromEnum(operation)) * tracer.answers_statuses;
        var statuses = App.statuses();
        while (statuses.next()) |status| {
            const answers = tracer.answers[first + @intFromEnum(status)];
            if (answers.count == 0) {
                assert(answers.bytes == 0);
                continue;
            }
            try writer.print("answers {s} {s} {s} {d} {d}\n", .{
                App.operation_name(operation),
                App.status_name(status),
                @tagName(methods[@intFromEnum(operation)]),
                answers.count,
                answers.bytes,
            });
        }
    }
}

/// Ours: how each action is reached, from the project's routes: the
/// table `answers_write` takes.
pub fn answers_methods(routes: anytype) AnswersMethods {
    var methods: AnswersMethods = @splat(.none);
    for (routes) |route| {
        const method = &methods[@intFromEnum(route.operation)];
        const reached: AnswersMethod = if (route.method == .get) .get else .other;
        method.* = if (method.* == .none or method.* == reached) reached else .both;
    }
    return methods;
}

pub fn answers_clear(tracer: *Tracer) void {
    assert(tracer.answers.len % tracer.answers_statuses == 0);
    @memset(tracer.answers, .{});
}

/// Ours: whether the file being written is the one of the requests'
/// lines, which only `kissly benchmark` asks for and reads. A trace
/// (`kissly trace`) is a file of spans and nothing else: a line of
/// another shape makes it one that neither our reader nor a browser's
/// opens, and the line has the visitor's number in it.
fn requests_timed(tracer: *const Tracer) bool {
    return tracer.options.writer != null and tracer.options.requests_only;
}

/// A request took the slot: its time begins. From here to
/// `request_stop` is what `kissly benchmark` calls the request's time:
/// the wait for a slot before it is not in it.
pub fn request_start(tracer: *Tracer, slot: u8) void {
    if (!tracer.requests_timed()) return;
    assert(slot < EventTracing.slots_max);
    // One that was begun and never stopped (a stream's first page, a
    // slot given back) is written over.
    tracer.requests[slot] = .{ .started = tracer.time.monotonic() };
}

/// The request's statements begin to run: its queries, or its writes
/// with their commit.
pub fn request_queries_start(tracer: *Tracer, slot: u8) void {
    if (!tracer.requests_timed()) return;
    assert(slot < EventTracing.slots_max);
    // Null: the trace began after the request did, or the slot runs a
    // cron or a worker's operation, which is no request.
    const request = if (tracer.requests[slot]) |*request| request else return;
    assert(request.queries_started == null);
    request.queries_started = tracer.time.monotonic();
}

pub fn request_queries_stop(tracer: *Tracer, slot: u8) void {
    if (!tracer.requests_timed()) return;
    assert(slot < EventTracing.slots_max);
    const request = if (tracer.requests[slot]) |*request| request else return;
    // Null: the trace began between the start and here.
    const started = request.queries_started orelse return;
    request.queries_started = null;
    request.queries_ns +|= tracer.time.monotonic().duration_since(started).ns;
}

/// The request's answer is written, in `bytes`: it is counted
/// (`answer_count`), and where the requests are timed
/// (`requests_timed`) it is one line of the file, whole.
///
///     request <start> <duration> <queries> <visitor> <action> <status>
///
/// The three times in microseconds, the start since the server's own;
/// `visitor` is a number that two requests of one visitor share. The
/// line is written with one write, from the tracer's one buffer
/// (`trace_span_size_max`, 1 KiB): the numbers take at most 84 bytes of
/// it and an action's name 255 (`protocol.operation_name_max`). A
/// status's name has no bound of its own, and a line that does not fit
/// is not written and is said in the log.
pub fn request_stop(
    tracer: *Tracer,
    slot: u8,
    operation: Operation,
    status_answered: Status,
    visitor: u64,
    bytes: u32,
) void {
    tracer.answer_count(operation, status_answered, bytes);
    if (!tracer.requests_timed()) return;
    const writer = tracer.options.writer.?;
    assert(slot < EventTracing.slots_max);
    // The names are looked up here, after the question: a site's request
    // does not pay for them.
    const action = App.operation_name(operation);
    const status = App.status_name(status_answered);
    assert(action.len > 0);
    assert(status.len > 0);
    const request = tracer.requests[slot] orelse return;
    tracer.requests[slot] = null;
    // Pair: the server runs a request's statements in one go.
    assert(request.queries_started == null);

    const time_now = tracer.time.monotonic();
    const duration = time_now.duration_since(request.started);
    assert(request.queries_ns <= duration.ns);
    var buffer_stream = std.io.fixedBufferStream(tracer.buffer);
    buffer_stream.writer().print("request {d} {d} {d} {d} {s} {s}\n", .{
        request.started.duration_since(tracer.time_start).to_us(),
        duration.to_us(),
        request.queries_ns / std.time.ns_per_us,
        visitor,
        action,
        status,
    }) catch {
        log.err("request: line too large: {s} {s}", .{ action, status });
        return;
    };
    writer.writeAll(buffer_stream.getWritten()) catch |err| {
        std.debug.panic("Tracer.request_stop: {}\n", .{err});
    };
}

/// A trace begins or ends (`main.zig`): no request that was being timed
/// for the one before is timed for the next.
pub fn requests_forget(tracer: *Tracer) void {
    tracer.requests = @splat(null);
}

fn write_stop(tracer: *Tracer, stack: u32, time_elapsed: stdx.Duration) void {
    const writer = tracer.options.writer orelse return;
    if (tracer.options.requests_only) return;
    var buffer_stream = std.io.fixedBufferStream(tracer.buffer);

    buffer_stream.writer().print(
        "{{" ++
            "\"pid\":0," ++
            "\"tid\":{[thread_id]}," ++
            "\"ph\":\"{[event]c}\"," ++
            "\"ts\":{[timestamp]}" ++
            "}},\n",
        .{
            .thread_id = stack,
            .event = 'E',
            .timestamp = time_elapsed.to_us(),
        },
    ) catch unreachable;

    writer.writeAll(buffer_stream.getWritten()) catch |err| {
        std.debug.panic("Tracer.stop: {}\n", .{err});
    };
}

/// Emit timing and metric values via log and reset. Called periodically.
/// Self-traces the emission call (TB pattern).
pub fn emit_metrics(tracer: *Tracer) void {
    tracer.start(.metrics_emit);
    defer tracer.stop(.metrics_emit);

    for (&tracer.events_metric) |*metric_opt| {
        const m = metric_opt.* orelse continue;
        var line_buf: [metric_line_max]u8 = undefined;
        log.info("{s}", .{metric_line(m, &line_buf)});
    }

    for (&tracer.events_timing) |*timing_opt| {
        const t = timing_opt.* orelse continue;
        log.info("timing: {s} count={d} min={d}us max={d}us avg={d}us", .{
            @tagName(t.event),
            t.values.count,
            t.values.duration_min.to_us(),
            t.values.duration_max.to_us(),
            if (t.values.count > 0) t.values.duration_sum.to_us() / t.values.count else 0,
        });
    }

    @memset(&tracer.events_metric, null);
    @memset(&tracer.events_timing, null);
}

/// The longest line `metric_line` writes: "metric: ", the longest event
/// name and its data (an enum field's name and its longest value's,
/// 128 at most, as the buffer for them was before), " value=" and an
/// i65 (20 digits and a sign). An excess is cut, not a crash.
const metric_line_max = 256;

/// Ours: the line `emit_metrics` logs for a metric, written apart so
/// that a test can read it. Domain enum names through `format_data`
/// (TB pattern): "metric: requests_by_operation operation=create_product
/// value=5", "metric: connections_active value=3".
fn metric_line(metric: EventMetricAggregate, buf: *[metric_line_max]u8) []const u8 {
    var stream = std.io.fixedBufferStream(buf);
    const writer = stream.writer();
    switch (metric.event) {
        inline else => |data| {
            writer.print("metric: {s}", .{@tagName(metric.event)}) catch {};
            if (@TypeOf(data) != void) {
                writer.writeByte(' ') catch {};
                @import("trace_event.zig").format_data(data, writer) catch {};
            }
            writer.print(" value={d}", .{metric.value}) catch {};
        },
    }
    return stream.getWritten();
}

// Timing works by storing the min, max, sum and count of each value provided. The avg is calculated
// from sum and count at emit time.
//
// When these are emitted upstream (via statsd, currently), upstream must apply different
// aggregations:
// * min/max/avg are considered gauges for aggregation: last value wins.
// * sum/count are considered counters for aggregation: they are added to the existing values.
//
// This matches the default behavior of the `g` and `c` statsd types respectively.
pub fn timing(tracer: *Tracer, event_timing: EventTiming, duration: Duration) void {
    const timing_slot = event_timing.slot();

    if (tracer.events_timing[timing_slot]) |*event_timing_existing| {
        assert(std.meta.eql(event_timing_existing.event, event_timing));

        const timing_existing = event_timing_existing.values;
        event_timing_existing.values = .{
            .duration_min = timing_existing.duration_min.min(duration),
            .duration_max = timing_existing.duration_max.max(duration),
            .duration_sum = .{ .ns = timing_existing.duration_sum.ns +| duration.ns },
            .count = timing_existing.count +| 1,
        };
    } else {
        tracer.events_timing[timing_slot] = .{
            .event = event_timing,
            .values = .{
                .duration_min = duration,
                .duration_max = duration,
                .duration_sum = duration,
                .count = 1,
            },
        };
    }
}

const project_names = @import("project_names.zig");
const ops = project_names.ops;
const time_mod = @import("dte/time.zig");
const init_time = time_mod.init_time;

test "start/stop produces valid timing" {
    var sim = init_time(.{ .resolution = 1000 });
    const time = sim.time();

    var tracer = try Tracer.init(std.testing.allocator, time, .{});
    defer tracer.deinit(std.testing.allocator);

    tracer.start(.{ .pipeline_stage = .{ .stage = .prefetch, .slot = 0 } });
    time.tick();
    time.tick();
    tracer.stop(.{ .pipeline_stage = .{ .stage = .prefetch, .slot = 0 } });

    const slot = (EventTiming{ .pipeline_stage = .{ .stage = .prefetch } }).slot();
    const t = tracer.events_timing[slot].?;
    try std.testing.expectEqual(@as(u64, 1), t.values.count);
    try std.testing.expectEqual(@as(u64, 2), t.values.duration_min.to_us());
}

test "cancel does not record timing" {
    var sim = init_time(.{ .resolution = 1000 });
    const time = sim.time();

    var tracer = try Tracer.init(std.testing.allocator, time, .{});
    defer tracer.deinit(std.testing.allocator);

    tracer.start(.{ .sidecar_call = .{ .function = .route, .slot = 0 } });
    time.tick();
    tracer.cancel(.sidecar_call);

    const slot = (EventTiming{ .sidecar_call = .{ .function = .route } }).slot();
    try std.testing.expect(tracer.events_timing[slot] == null);
}

test "cancel_slot cancels only target slot" {
    var sim = init_time(.{ .resolution = 1000 });
    const time = sim.time();

    var tracer = try Tracer.init(std.testing.allocator, time, .{});
    defer tracer.deinit(std.testing.allocator);

    tracer.start(.{ .pipeline_stage = .{ .stage = .prefetch, .slot = 0 } });
    tracer.cancel_slot(0);

    const stack = (EventTracing{ .pipeline_stage = .{ .slot = 0 } }).stack();
    try std.testing.expect(tracer.events_started[stack] == null);
}

test "aggregate_only: tick timing captured but no JSON" {
    var trace_buf = std.ArrayList(u8).init(std.testing.allocator);
    defer trace_buf.deinit();

    var sim = init_time(.{ .resolution = 1000 });
    const time = sim.time();

    var tracer = try Tracer.init(std.testing.allocator, time, .{
        .writer = trace_buf.writer().any(),
    });
    defer tracer.deinit(std.testing.allocator);

    const initial_len = trace_buf.items.len;

    tracer.start(.tick);
    time.tick();
    tracer.stop(.tick);

    try std.testing.expectEqual(initial_len, trace_buf.items.len);

    const slot = (EventTiming{ .tick = {} }).slot();
    const t = tracer.events_timing[slot].?;
    try std.testing.expectEqual(@as(u64, 1), t.values.count);
}

test "Chrome Tracing JSON format" {
    var trace_buf = std.ArrayList(u8).init(std.testing.allocator);
    defer trace_buf.deinit();

    var sim = init_time(.{ .resolution = 1000 });
    const time = sim.time();

    var tracer = try Tracer.init(std.testing.allocator, time, .{
        .writer = trace_buf.writer().any(),
    });
    defer tracer.deinit(std.testing.allocator);

    tracer.start(.{ .pipeline_stage = .{ .stage = .prefetch, .slot = 0, .op = 5 } });
    time.tick();
    tracer.stop(.{ .pipeline_stage = .{ .stage = .prefetch, .slot = 0, .op = 5 } });

    const output = trace_buf.items;
    try std.testing.expect(std.mem.indexOf(u8, output, "\"ph\":\"B\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, output, "\"ph\":\"E\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, output, "\"cat\":\"pipeline_stage\"") != null);
}

test "span duration > 0 in sim (time.tick integration)" {
    var sim = init_time(.{ .resolution = 1000 });
    const time = sim.time();

    var tracer = try Tracer.init(std.testing.allocator, time, .{});
    defer tracer.deinit(std.testing.allocator);

    tracer.start(.{ .storage_op = .{ .slot = 0 } });
    time.tick();
    tracer.stop(.{ .storage_op = .{ .slot = 0 } });

    const slot = (EventTiming{ .storage_op = {} }).slot();
    const t = tracer.events_timing[slot].?;
    try std.testing.expect(t.values.duration_min.ns > 0);
}

test "timing overflow saturates" {
    var sim = init_time(.{ .resolution = 1000 });
    const time = sim.time();

    var tracer = try Tracer.init(std.testing.allocator, time, .{});
    defer tracer.deinit(std.testing.allocator);

    const event_timing: EventTiming = .{ .pipeline_stage = .{ .stage = .handle } };
    const value: Duration = .{ .ns = std.math.maxInt(u64) - 1 };
    tracer.timing(event_timing, value);
    tracer.timing(event_timing, value);

    const aggregate = tracer.events_timing[event_timing.slot()].?;

    try std.testing.expectEqual(@as(u64, 2), aggregate.values.count);
    try std.testing.expectEqual(value.ns, aggregate.values.duration_min.ns);
    try std.testing.expectEqual(value.ns, aggregate.values.duration_max.ns);
    try std.testing.expectEqual(std.math.maxInt(u64), aggregate.values.duration_sum.ns);
}

test "gauge sets last value, count accumulates" {
    var sim = init_time(.{ .resolution = 1000 });
    const time = sim.time();

    var tracer = try Tracer.init(std.testing.allocator, time, .{});
    defer tracer.deinit(std.testing.allocator);

    // Gauge: last-set wins.
    tracer.gauge(.connections_active, 5);
    tracer.gauge(.connections_active, 10);
    const gauge_slot = (EventMetric{ .connections_active = {} }).slot();
    try std.testing.expectEqual(
        @as(EventMetricAggregate.ValueType, 10),
        tracer.events_metric[gauge_slot].?.value,
    );

    // Count: cumulative. Per-operation counter uses domain type directly.
    tracer.count(.{ .requests_by_operation = .{ .operation = ops.create_product } }, 3);
    tracer.count(.{ .requests_by_operation = .{ .operation = ops.create_product } }, 7);
    const count_slot = (EventMetric{
        .requests_by_operation = .{ .operation = ops.create_product },
    }).slot();
    try std.testing.expectEqual(
        @as(EventMetricAggregate.ValueType, 10),
        tracer.events_metric[count_slot].?.value,
    );

    // Different operation → different slot.
    tracer.count(.{ .requests_by_operation = .{ .operation = ops.list_products } }, 1);
    const other_slot = (EventMetric{
        .requests_by_operation = .{ .operation = ops.list_products },
    }).slot();
    try std.testing.expect(count_slot != other_slot);
    try std.testing.expectEqual(
        @as(EventMetricAggregate.ValueType, 1),
        tracer.events_metric[other_slot].?.value,
    );
}

test "emit_metrics resets gauges and counters" {
    var sim = init_time(.{ .resolution = 1000 });
    const time = sim.time();

    var tracer = try Tracer.init(std.testing.allocator, time, .{});
    defer tracer.deinit(std.testing.allocator);

    tracer.gauge(.connections_active, 5);
    tracer.count(.{ .requests_by_operation = .{ .operation = ops.create_product } }, 1);
    tracer.emit_metrics();

    const gauge_slot = (EventMetric{ .connections_active = {} }).slot();
    const count_slot = (EventMetric{
        .requests_by_operation = .{ .operation = ops.create_product },
    }).slot();
    try std.testing.expect(tracer.events_metric[gauge_slot] == null);
    try std.testing.expect(tracer.events_metric[count_slot] == null);
}

// Ours: the failure counters (`trace_event.zig`, `requests_by_failure`).
test "failure counters: one slot per counter and outcome, named in the metric line" {
    var sim = init_time(.{ .resolution = 1000 });
    const time = sim.time();

    var tracer = try Tracer.init(std.testing.allocator, time, .{});
    defer tracer.deinit(std.testing.allocator);

    tracer.count(.{ .requests_by_failure = .{ .outcome = .no_room } }, 1);
    tracer.count(.{ .requests_by_failure = .{ .outcome = .no_room } }, 1);
    tracer.count(.{ .submitted_by_failure = .{ .outcome = .failed } }, 1);
    tracer.count(.{ .cron_runs_by_failure = .{ .outcome = .violation } }, 1);

    const requests: EventMetric = .{ .requests_by_failure = .{ .outcome = .no_room } };
    const completions: EventMetric = .{ .submitted_by_failure = .{ .outcome = .failed } };
    const crons: EventMetric = .{ .cron_runs_by_failure = .{ .outcome = .violation } };
    const other: EventMetric = .{ .requests_by_failure = .{ .outcome = .failed } };
    try std.testing.expect(requests.slot() != completions.slot());
    try std.testing.expect(completions.slot() != crons.slot());
    try std.testing.expect(requests.slot() != other.slot());
    try std.testing.expect(tracer.events_metric[other.slot()] == null);

    var line_buf: [metric_line_max]u8 = undefined;
    try std.testing.expectEqualStrings(
        "metric: requests_by_failure outcome=no_room value=2",
        metric_line(tracer.events_metric[requests.slot()].?, &line_buf),
    );
    try std.testing.expectEqualStrings(
        "metric: submitted_by_failure outcome=failed value=1",
        metric_line(tracer.events_metric[completions.slot()].?, &line_buf),
    );
    try std.testing.expectEqualStrings(
        "metric: cron_runs_by_failure outcome=violation value=1",
        metric_line(tracer.events_metric[crons.slot()].?, &line_buf),
    );
    // The lines of the metrics there were before, unchanged.
    tracer.gauge(.connections_active, 3);
    const gauge_slot = (EventMetric{ .connections_active = {} }).slot();
    try std.testing.expectEqualStrings(
        "metric: connections_active value=3",
        metric_line(tracer.events_metric[gauge_slot].?, &line_buf),
    );

    tracer.emit_metrics();
    try std.testing.expect(tracer.events_metric[requests.slot()] == null);
}

test "a request's line: its time, its queries' time, its visitor, action and status" {
    // The least slots a project's server has is two.
    comptime assert(EventTracing.slots_max >= 2);
    var sim = init_time(.{ .resolution = 1000 });
    const time = sim.time();

    var written = std.ArrayList(u8).init(std.testing.allocator);
    defer written.deinit();

    var tracer = try Tracer.init(std.testing.allocator, time, .{});
    defer tracer.deinit(std.testing.allocator);

    // No trace is written: nothing is kept, and nothing is said.
    tracer.request_start(1);
    try std.testing.expectEqual(null, tracer.requests[1]);
    tracer.request_queries_start(1);
    tracer.request_queries_stop(1);
    tracer.request_stop(1, ops.create_product, .ok, 7, 100);

    tracer.options.writer = written.writer().any();
    tracer.options.requests_only = true;
    // One that began before the trace did has no line.
    tracer.request_queries_start(1);
    tracer.request_queries_stop(1);
    tracer.request_stop(1, ops.create_product, .ok, 7, 100);
    try std.testing.expectEqualStrings("", written.items);

    time.tick();
    tracer.request_start(1);
    time.tick();
    tracer.request_queries_start(1);
    time.tick();
    time.tick();
    tracer.request_queries_stop(1);
    // A span is not written beside it.
    tracer.start(.{ .pipeline_stage = .{ .stage = .render, .slot = 1 } });
    time.tick();
    tracer.stop(.{ .pipeline_stage = .{ .stage = .render, .slot = 1 } });
    tracer.request_queries_start(1);
    time.tick();
    tracer.request_queries_stop(1);
    tracer.request_stop(1, ops.create_product, .ok, 7, 100);
    try std.testing.expectEqualStrings("request 1 5 3 7 create_product ok\n", written.items);
    try std.testing.expectEqual(null, tracer.requests[1]);

    // A slot that is given up has none, and neither has the next trace
    // one of a request begun under this one.
    written.clearRetainingCapacity();
    tracer.request_start(1);
    tracer.cancel_slot(1);
    tracer.request_stop(1, ops.create_product, .ok, 7, 100);
    tracer.request_start(0);
    tracer.requests_forget();
    tracer.request_stop(0, ops.create_product, .ok, 7, 100);
    try std.testing.expectEqualStrings("", written.items);
}

// Ours: the answers' counts (`answer_count`), for `kissly benchmark`.
test "answers counted: by action and status, their bytes, how each is reached, and cleared" {
    var sim = init_time(.{ .resolution = 1000 });
    var tracer = try Tracer.init(std.testing.allocator, sim.time(), .{});
    defer tracer.deinit(std.testing.allocator);

    var written = std.ArrayList(u8).init(std.testing.allocator);
    defer written.deinit();

    const Route = struct { operation: Operation, method: enum { get, post, put } };
    const methods = comptime answers_methods(&[_]Route{
        .{ .operation = ops.create_product, .method = .post },
        .{ .operation = ops.list_products, .method = .get },
        .{ .operation = ops.get_product, .method = .get },
        .{ .operation = ops.get_product, .method = .put },
    });
    try std.testing.expectEqual(AnswersMethod.both, methods[@intFromEnum(ops.get_product)]);
    try std.testing.expectEqual(AnswersMethod.none, methods[@intFromEnum(Operation.root)]);

    try tracer.answers_write(written.writer(), &methods);
    try std.testing.expectEqualStrings("", written.items);

    tracer.answer_count(ops.list_products, .ok, 300);
    tracer.answer_count(ops.create_product, .ok, 100);
    tracer.answer_count(ops.create_product, .ok, 150);
    tracer.answer_count(ops.create_product, project_names.statuses.not_found, 80);
    // A request's line counts its answer, with or without a trace.
    tracer.request_stop(1, ops.get_product, .ok, 7, 4000);
    try tracer.answers_write(written.writer(), &methods);
    try std.testing.expectEqualStrings(
        "answers create_product ok other 2 250\n" ++
            "answers create_product not_found other 1 80\n" ++
            "answers get_product ok both 1 4000\n" ++
            "answers list_products ok get 1 300\n",
        written.items,
    );

    tracer.answers_clear();
    written.clearRetainingCapacity();
    try tracer.answers_write(written.writer(), &methods);
    try std.testing.expectEqualStrings("", written.items);
}

test "metrics by operation and status: each one's line names it, in the order of their values" {
    var sim = init_time(.{ .resolution = 1000 });
    var tracer = try Tracer.init(std.testing.allocator, sim.time(), .{});
    defer tracer.deinit(std.testing.allocator);

    // The project file's own names: what it says is what the tables must.
    // The server's own code asks the tables alone.
    const operations = project_names.operations_all;
    const statuses = project_names.statuses_all;
    for (operations) |operation| {
        tracer.count(.{ .requests_by_operation = .{ .operation = operation } }, 1);
    }
    for (statuses) |status| {
        tracer.count(.{ .requests_by_status = .{ .status = status } }, 1);
    }
    var index: usize = 0;
    for (tracer.events_metric) |metric_maybe| {
        const metric = metric_maybe orelse continue;
        var expected_buffer: [metric_line_max]u8 = undefined;
        const expected = if (index < operations.len) try std.fmt.bufPrint(
            &expected_buffer,
            "metric: requests_by_operation operation={s} value=1",
            .{project_names.compiled.operations[@intFromEnum(operations[index])].name},
        ) else try std.fmt.bufPrint(
            &expected_buffer,
            "metric: requests_by_status status={s} value=1",
            .{project_names.compiled.status_names[
                @intFromEnum(statuses[index - operations.len])
            ]},
        );
        var line_buffer: [metric_line_max]u8 = undefined;
        try std.testing.expectEqualStrings(expected, metric_line(metric, &line_buffer));
        index += 1;
    }
    try std.testing.expectEqual(operations.len + statuses.len, index);
}
