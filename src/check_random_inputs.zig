//! Where the random requests of `tiger-web check` take their inputs from
//! (`docs/plans/check.md`): the one place, so that inputs a developer
//! declares could join here. Today they are all inferred, and nothing is
//! declared.
//!
//! What it takes, from the project's written tests: they are in the
//! repository, repeat exactly, and hold no person's data.
//!
//! - The requests they send, as templates: an action's fields, their
//!   types and usual values.
//! - The files they add, by the names their requests give them.
//! - The ways they end each worker, the times they let pass, and the
//!   tests whole, as stories a run begins with (`stories`).
//!
//! And from the database as they are played: which key of which table
//! holds the value of each place of a request (`request_before`, `request_after`). A
//! value that a key held before the request ran names a row there is
//! (`product_id`, `products.id`); one that a key holds only after it is
//! the name of a row the action made (`id`, `orders.id`).
//!
//! An action no test sends has no request to start from: `check` says
//! which those are.

const std = @import("std");
const assert = std.debug.assert;
const check_random_tables = @import("check_random_tables.zig");
const check_steps = @import("check_steps.zig");
const http = @import("framework/http.zig");
const stdx = @import("stdx");

const json = std.json;
const Packs = check_steps.Packs;
const KeySet = check_random_tables.KeySet;
const Tables = check_random_tables.Tables;

/// A text of a request and its place in it: `path.2`, `query.page`,
/// `body.items[].product_id`. Every element of a list is one place.
pub const Placed = struct { place: []const u8, value: []const u8 };

/// A request of a test, with its `$names`.
pub const Template = struct {
    who: []const u8,
    method: http.Method,
    path: []const u8,
    body: ?json.Value,
    /// The files its test adds, whichever of them it names.
    packs: []const Packs = &.{},
};

/// How often each key held the values of a place.
const Held = struct {
    old: [check_random_tables.keys_max]u16 = @splat(0),
    new: [check_random_tables.keys_max]u16 = @splat(0),
};

/// What a place of an action's requests names.
pub const Names = struct {
    keys: KeySet,
    /// A row the action makes; else one there is.
    fresh: bool,
};

pub const Action = struct {
    name: []const u8,
    templates: std.ArrayListUnmanaged(Template) = .empty,
    held: std.StringArrayHashMapUnmanaged(Held) = .empty,
    /// The numbers its tests send, by their place.
    numbers: std.StringArrayHashMapUnmanaged(std.ArrayListUnmanaged(json.Value)) = .empty,
    /// The fields of its body, over all its templates: a value of each.
    fields: json.ObjectMap,

    pub fn names(action: *const Action, place: []const u8) ?Names {
        const held = action.held.getPtr(place) orelse return null;
        var old: u32 = 0;
        var new: u32 = 0;
        for (held.old, held.new) |a, b| {
            old += a;
            new += b;
        }
        if (old + new == 0) return null;
        const fresh = new > old;
        var keys: KeySet = .{};
        for (if (fresh) &held.new else &held.old, 0..) |count, key| {
            if (count > 0) keys.set(key);
        }
        assert(keys.count() > 0);
        return .{ .keys = keys, .fresh = fresh };
    }
};

/// How a test ends a worker.
pub const WorkerEnd = struct {
    worker: []const u8,
    /// The name of the worker's id in its test.
    id: []const u8,
    ending: check_steps.Ending,
    data: ?json.Value,
    /// As a template's.
    packs: []const Packs = &.{},
};

pub const Inputs = struct {
    /// Outlives every run.
    arena: std.mem.Allocator,
    actions: std.StringArrayHashMapUnmanaged(Action) = .empty,
    stories: std.ArrayListUnmanaged([]const check_steps.Step) = .empty,
    worker_ends: std.ArrayListUnmanaged(WorkerEnd) = .empty,
    afters: std.ArrayListUnmanaged(check_steps.After) = .empty,
    people: std.StringArrayHashMapUnmanaged(void) = .empty,
    /// The texts the tests send, that are no ids.
    texts: std.StringArrayHashMapUnmanaged(void) = .empty,
    /// Of the run being learned from.
    tables: ?Tables = null,

    pub fn test_add(inputs: *Inputs, written: *const check_steps.Test) !void {
        const arena = inputs.arena;
        assert(written.steps.len > 0);
        // A run of its own has no page: of a test that opens one, the
        // story is what comes before, and what its requests send is
        // learned all the same.
        const story_length = for (written.steps, 0..) |*step, index| switch (step.action) {
            .page => break index,
            .request => |*request| if (request.opens) break index,
            else => {},
        } else written.steps.len;
        try inputs.stories.append(arena, written.steps[0..story_length]);
        var packs: std.ArrayListUnmanaged(Packs) = .empty;
        for (written.steps) |*step| {
            if (step.action == .packs) try packs.append(arena, step.action.packs);
        }
        for (written.steps) |*step| switch (step.action) {
            .request => |*request| try inputs.request_add(request, packs.items),
            .worker_end => |*end| {
                const data: ?json.Value = switch (end.ending) {
                    .named => |named| if (named.data) |data|
                        try json_read(arena, data.text)
                    else
                        null,
                    else => null,
                };
                try inputs.worker_ends.append(arena, .{
                    .worker = end.worker.text,
                    .id = end.id.text,
                    .ending = end.ending,
                    .data = data,
                    .packs = packs.items,
                });
            },
            .after => |after| try inputs.afters.append(arena, after),
            .packs => |*packs_one| try inputs.people.put(arena, packs_one.who.text, {}),
            // How late a cron runs is each run's own (`Generator.crons_late`).
            // What a press sends is the page's to say, as a test runs.
            .expect, .let, .at, .runs_late, .page => {},
            // Its list's steps are in its place.
            .plays => unreachable,
        };
    }

    fn request_add(
        inputs: *Inputs,
        request: *const check_steps.Request,
        packs: []const Packs,
    ) !void {
        const arena = inputs.arena;
        const template: Template = .{
            .who = request.who.text,
            .method = request.method,
            .path = request.path.text,
            .body = if (request.body) |body| try json_read(arena, body.text) else null,
            .packs = packs,
        };
        try inputs.people.put(arena, template.who, {});
        const action = try inputs.action_of(request.expected.action.text);
        try action.templates.append(arena, template);
        const body = template.body orelse return inputs.texts_add(&template);
        var fields = body.object.iterator();
        while (fields.next()) |field| try action.fields.put(field.key_ptr.*, field.value_ptr.*);
        try inputs.numbers_add(action, "body", body);
        try inputs.texts_add(&template);
    }

    /// An action no test sends, by its route: all that is chosen of it are
    /// its ids.
    pub fn route_add(
        inputs: *Inputs,
        name: []const u8,
        method: http.Method,
        pattern: []const u8,
    ) !void {
        const arena = inputs.arena;
        assert(pattern[0] == '/');
        const action = try inputs.action_of(name);
        assert(action.templates.items.len == 0);
        try action.templates.append(arena, .{
            .who = "",
            .method = method,
            .path = try std.mem.replaceOwned(u8, arena, pattern, "/:", "/$"),
            .body = null,
        });
    }

    fn texts_add(inputs: *Inputs, template: *const Template) !void {
        for (try places_of_value(inputs.arena, template.path, template.body)) |*found| {
            if (found.value.len == 0 or id_or_name(found.value)) continue;
            // A text of a request, never a `$name` in another.
            if (std.mem.indexOfScalar(u8, found.value, '$') != null) continue;
            try inputs.texts.put(inputs.arena, found.value, {});
        }
    }

    /// Recursion as deep as the JSON of a test's line, which the parser
    /// of JSON bounded.
    fn numbers_add(
        inputs: *Inputs,
        action: *Action,
        place: []const u8,
        value: json.Value,
    ) error{OutOfMemory}!void {
        const arena = inputs.arena;
        switch (value) {
            .integer, .float => {
                const entry = try action.numbers.getOrPutValue(arena, place, .empty);
                try entry.value_ptr.append(arena, value);
            },
            .array => |array| for (array.items) |item| {
                const inner = try std.mem.concat(arena, u8, &.{ place, "[]" });
                try inputs.numbers_add(action, inner, item);
            },
            .object => |object| for (object.keys(), object.values()) |key, item| {
                const inner = try std.mem.concat(arena, u8, &.{ place, ".", key });
                try inputs.numbers_add(action, inner, item);
            },
            .null, .bool, .string, .number_string => {},
        }
    }

    fn action_of(inputs: *Inputs, name: []const u8) !*Action {
        const entry = try inputs.actions.getOrPut(inputs.arena, name);
        if (!entry.found_existing) {
            const own = try inputs.arena.dupe(u8, name);
            entry.key_ptr.* = own;
            entry.value_ptr.* = .{ .name = own, .fields = .init(inputs.arena) };
        }
        return entry.value_ptr;
    }

    // =================================================================
    // What the database says as the tests are played
    // =================================================================

    pub const Before = struct {
        places: []const Placed,
        held: []const KeySet,
    };

    /// `arena` is the run's, and is let go after `run_end`.
    pub fn run_begin(inputs: *Inputs, arena: std.mem.Allocator, db: [:0]const u8) !void {
        assert(inputs.tables == null);
        inputs.tables = try Tables.open(arena, db);
    }

    pub fn run_end(inputs: *Inputs) void {
        if (inputs.tables) |*tables| tables.close();
        inputs.tables = null;
    }

    /// Before a request is run: which keys hold its values. `path` and
    /// `body` have no `$name` left in them.
    pub fn request_before(
        inputs: *Inputs,
        arena: std.mem.Allocator,
        path: []const u8,
        body: ?[]const u8,
    ) !Before {
        const value = if (body) |text| try json_read(arena, text) else null;
        const places = try places_of_value(arena, path, value);
        const held = try arena.alloc(KeySet, places.len);
        for (places, held) |*found, *keys| {
            keys.* = try inputs.tables.?.holders(found.value);
        }
        return .{ .places = places, .held = held };
    }

    /// After it, when `action` answered it.
    pub fn request_after(inputs: *Inputs, name: []const u8, then: Before) !void {
        const action = try inputs.action_of(name);
        for (then.places, then.held) |*found, held| {
            const now = try inputs.tables.?.holders(found.value);
            const entry = try action.held.getOrPut(inputs.arena, found.place);
            if (!entry.found_existing) {
                entry.key_ptr.* = try inputs.arena.dupe(u8, found.place);
                entry.value_ptr.* = .{};
            }
            const counts = if (held.count() > 0)
                &entry.value_ptr.old
            else
                &entry.value_ptr.new;
            var keys = (if (held.count() > 0) held else now).iterate();
            while (keys.next()) |key| counts[key] +|= 1;
        }
    }
};

/// The JSON of a test's line: known to be an object, or of a request
/// that was made from one.
pub fn json_read(arena: std.mem.Allocator, text: []const u8) error{OutOfMemory}!json.Value {
    return json.parseFromSliceLeaky(json.Value, arena, text, .{
        .duplicate_field_behavior = .use_last,
        .allocate = .alloc_always,
    }) catch |err| switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        // Half a character, which JSON may write and no text holds: such
        // a request is sent as it is, and nothing is learned from it.
        else => .{ .object = .init(arena) },
    };
}

/// 32 lowercase hex digits: an id, as every path and `worker` takes it.
pub fn id_is(text: []const u8) bool {
    return stdx.parse_uuid(text) != null;
}

/// An id, or a `$name` in the place of a value.
pub fn id_or_name(text: []const u8) bool {
    if (id_is(text)) return true;
    return text.len > 1 and text[0] == '$' and check_steps.name_valid(text[1..]);
}

/// The texts of a request, in the order they stand in it: of its path
/// only the ids, as nothing else there is chosen by who sends it.
pub fn places_of_value(
    arena: std.mem.Allocator,
    path: []const u8,
    body: ?json.Value,
) error{OutOfMemory}![]const Placed {
    var places: std.ArrayListUnmanaged(Placed) = .empty;
    const question = std.mem.indexOfScalar(u8, path, '?') orelse path.len;
    var parts = std.mem.splitScalar(u8, path[0..question], '/');
    var number: u32 = 0;
    while (parts.next()) |part| : (number += 1) {
        if (!id_or_name(part)) continue;
        try places.append(arena, .{
            .place = try std.fmt.allocPrint(arena, "path.{d}", .{number}),
            .value = part,
        });
    }
    var fields = std.mem.tokenizeScalar(u8, path[@min(question + 1, path.len)..], '&');
    while (fields.next()) |field| {
        const equals = std.mem.indexOfScalar(u8, field, '=') orelse continue;
        try places.append(arena, .{
            .place = try std.mem.concat(arena, u8, &.{ "query.", field[0..equals] }),
            .value = std.Uri.percentDecodeInPlace(try arena.dupe(u8, field[equals + 1 ..])),
        });
    }
    if (body) |value| try places_add(arena, &places, "body", value);
    return places.items;
}

/// Recursion as deep as `value`, which JSON's parser read.
fn places_add(
    arena: std.mem.Allocator,
    places: *std.ArrayListUnmanaged(Placed),
    place: []const u8,
    value: json.Value,
) error{OutOfMemory}!void {
    switch (value) {
        .string => |text| try places.append(arena, .{ .place = place, .value = text }),
        .array => |array| for (array.items) |item| {
            const inner = try std.mem.concat(arena, u8, &.{ place, "[]" });
            try places_add(arena, places, inner, item);
        },
        .object => |object| for (object.keys(), object.values()) |key, item| {
            const inner = try std.mem.concat(arena, u8, &.{ place, ".", key });
            try places_add(arena, places, inner, item);
        },
        .null, .bool, .integer, .float, .number_string => {},
    }
}

// =====================================================================
// Tests
// =====================================================================

const testing = std.testing;

/// For tests: the inputs of the steps of one test.
pub fn test_inputs(arena: std.mem.Allocator, steps: []const u8) !Inputs {
    const Refusals = @import("check_refusal.zig").Refusals;
    var refusals: Refusals = .{};
    const text = try std.fmt.allocPrint(arena, "test: a\n{s}", .{steps});
    const written = (try check_steps.parse(arena, text, &refusals)).?;
    var inputs: Inputs = .{ .arena = arena };
    try inputs.test_add(&written);
    return inputs;
}

test "random inputs: what a test sends is a template" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const inputs = try test_inputs(arena,
        \\ann POST /orders?from=a%20b {"id": "$order", "items": [{"n": 2}, {"n": 3, "note": "x"}]}
        \\    -> buy ok
        \\ben POST /orders {"id": "$other", "gift": true}
        \\    -> buy ok
        \\charge $order ends charged {"key": "k1"}
        \\    -> ok
        \\after 10m
    );
    const buy = inputs.actions.getPtr("buy").?;
    try testing.expectEqual(@as(usize, 2), buy.templates.items.len);
    try testing.expectEqual(@as(usize, 3), buy.fields.count());
    try testing.expectEqual(@as(usize, 2), buy.numbers.get("body.items[].n").?.items.len);
    try testing.expectEqual(@as(usize, 2), inputs.people.count());
    try testing.expectEqual(@as(usize, 1), inputs.worker_ends.items.len);
    try testing.expectEqual(@as(usize, 1), inputs.afters.items.len);
    // No `$name` is a text to send in another place.
    try testing.expectEqual(@as(usize, 2), inputs.texts.count());
    try testing.expect(inputs.texts.contains("a b"));
    try testing.expect(inputs.texts.contains("x"));
}

test "random inputs: which key a place names is learned from the rows" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const arena = arena_state.allocator();
    const id_a = "0a" ** 16;
    const id_b = "0b" ** 16;
    var database = try check_random_tables.TestDatabase.init(arena, tmp.dir,
        \\CREATE TABLE lamps (id TEXT PRIMARY KEY);
        \\CREATE TABLE orders (id TEXT PRIMARY KEY, lamp TEXT);
        \\INSERT INTO lamps VALUES ('
    ++ id_a ++ "');");
    defer database.deinit();

    var inputs: Inputs = .{ .arena = arena };
    try inputs.run_begin(arena, database.path);
    defer inputs.run_end();

    const body = "{\"id\": \"" ++ id_b ++ "\", \"items\": [{\"lamp\": \"" ++ id_a ++ "\"}], " ++
        "\"note\": \"x\"}";
    const before = try inputs.request_before(arena, "/orders/" ++ id_a, body);
    try database.execute("INSERT INTO orders VALUES ('" ++ id_b ++ "', '" ++ id_a ++ "')");
    try inputs.request_after("buy", before);

    const buy = inputs.actions.getPtr("buy").?;
    const lamp = buy.names("body.items[].lamp").?;
    try testing.expect(!lamp.fresh);
    try testing.expectEqual(@as(usize, 0), lamp.keys.first_set().?);
    try testing.expect(!buy.names("path.2").?.fresh);
    const order = buy.names("body.id").?;
    try testing.expect(order.fresh);
    try testing.expectEqual(@as(usize, 1), order.keys.first_set().?);
    try testing.expectEqual(@as(?Names, null), buy.names("body.note"));
}
