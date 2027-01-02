//! The lines of both generated files, cut by what they are of: each action's,
//! and what is of the whole build. An action's are kept, and a build whose
//! action is made of the same has them already. Every line is written by
//! `compile_emit.zig`, for these as for the files written at once, and the
//! files are these lines in the order of their places.

const std = @import("std");
const assert = std.debug.assert;
const Sha256 = std.crypto.hash.sha2.Sha256;

const emit = @import("compile_emit.zig");
const facts = @import("compile_facts.zig");
const limits = @import("limits.zig");
const scan = @import("compile_scan.zig");

const Annotation = scan.Annotation;
const OperationEntry = scan.OperationEntry;

/// Where in a file a line is, and in which: every section's lines are after
/// those of the one before. The numbers are in the rows of a database: one is
/// never given another meaning.
pub const Section = enum(u8) {
    operations = 1,
    mutation_false = 2,
    mutation_true = 3,
    worker_true = 4,
    worker_false = 5,
    /// The `Status` enum: a status's place is its name.
    statuses = 6,
    /// The end of it, and the numbers' checksum.
    statuses_end = 7,
    routes = 8,
    prefetch_specs = 9,
    worker_timeouts = 10,
    worker_failures = 11,
    worker_operations = 12,
    cron_intervals = 13,
    live = 14,
    prefetch_keys = 15,
    handlers = 16,
    operation_statuses = 17,
    project_end = 18,
    manifest = manifest_first,
    manifest_end = 51,
};

/// The first section that is the manifest's, in the SQL of `get_output` too.
pub const manifest_first = 50;

/// Some lines of a file, in one place of it. `key` is their place among a
/// section's, as bytes in order; what is of the whole build has the empty
/// one, which is before every action's: a section begins with it, and with
/// what ends the section before. `piece` is for lines too long for one row.
pub const Row = struct { section: Section, key: []const u8, piece: u32, text: []const u8 };

/// Rows that are written and found together, in order, and never changed.
pub const Lines = struct {
    rows: []const Row,
    hash: [32]u8,

    fn of(rows: []const Row) Lines {
        assert(rows.len > 0);
        for (rows[1..], rows[0 .. rows.len - 1]) |*row, *before| assert(row_before(before, row));
        return .{ .rows = rows, .hash = lines_hash(rows) };
    }
};

/// What an action's lines follow from. An input left out of it would give an
/// action the lines of another: `made` has one row for it, and the second,
/// with other lines, is refused.
pub const MadeOf = struct {
    /// Of who read the facts, and of who writes the lines: this file and what it
    /// calls (`readers_digest`).
    made_by: u64,
    zig: @FieldType(facts.Options, "zig"),
    /// The hash of the text of `:options`.
    options: []const u8,
    name: []const u8,
    number: u16,
    /// The lines of the numbers between that none has are this one's.
    number_before: ?u16,
    /// The manifest's first entry, which has no comma before it, is of one of
    /// its annotations: of them the first.
    first: bool,
    /// A worker names it: it is submitted.
    submitted: bool,
    /// The numbers of what it names, in the order it does: its line has them in
    /// the order of these. Null for one that has none.
    named: []const ?u16,
    /// The readings its annotations are in, by their files' paths.
    versions: []const i64,
    /// Of each of these files its plan's, when it has one.
    plans: []const ?i64,

    /// As JSON. `make_part` asks for the same text of its database, where no
    /// fact need be read for it.
    pub fn text(made_of: *const MadeOf, arena: std.mem.Allocator) error{OutOfMemory}![]const u8 {
        assert(limits.hash_valid(made_of.options));
        assert(made_of.name.len > 0);
        assert(made_of.versions.len == made_of.plans.len);
        return std.json.stringifyAlloc(arena, .{
            made_of.made_by,
            @as(u8, switch (made_of.zig) {
                .server => 1,
                .process => 2,
            }),
            made_of.options,
            made_of.name,
            made_of.number,
            made_of.number_before,
            @intFromBool(made_of.first),
            @intFromBool(made_of.submitted),
            made_of.named,
            made_of.versions,
            made_of.plans,
        }, .{});
    }
};

/// An action's, of a project or of as much of one as they follow from:
/// `emit.emittable` was asked of it. `index` is its place in the registry.
pub const Given = struct {
    input: *const emit.Input,
    index: usize,
    number_before: ?u16,
    first: ?*const Annotation,
};

/// The annotation the manifest begins with. Of two in one place, the one that
/// is given first, as `emit.manifest_text` has it.
pub fn annotation_first(annotations: []const Annotation) ?*const Annotation {
    if (annotations.len == 0) return null;
    var first = &annotations[0];
    for (annotations[1..]) |*ann| {
        if (annotation_before({}, ann, first)) first = ann;
    }
    return first;
}

fn annotation_before(_: void, a: *const Annotation, b: *const Annotation) bool {
    return switch (std.mem.order(u8, a.file, b.file)) {
        .lt => true,
        .gt => false,
        .eq => a.line < b.line,
    };
}

/// Lines as they are written, each in its place. Those of one place are one
/// text, whoever adds to it.
const Writing = struct {
    rows: std.ArrayList(Row),
    text: std.ArrayList(u8),
    section: Section = .operations,
    key: []const u8 = "",

    fn init(arena: std.mem.Allocator) Writing {
        return .{ .rows = .init(arena), .text = .init(arena) };
    }

    /// The writer of what comes at a place, which is after every one before.
    fn at(writing: *Writing, section: Section, key: []const u8) !std.ArrayList(u8).Writer {
        if (section != writing.section or !std.mem.eql(u8, key, writing.key)) {
            try writing.place_end();
            writing.section = section;
            writing.key = key;
        }
        return writing.text.writer();
    }

    fn place_end(writing: *Writing) !void {
        // Of its own: `text` is written again.
        const text = try writing.rows.allocator.dupe(u8, writing.text.items);
        writing.text.clearRetainingCapacity();
        var pieces: PieceIterator = .{ .rest = text };
        var piece: u32 = 0;
        while (pieces.next()) |part| : (piece += 1) try writing.rows.append(.{
            .section = writing.section,
            .key = writing.key,
            .piece = piece,
            .text = part,
        });
    }

    fn end(writing: *Writing) !Lines {
        try writing.place_end();
        return Lines.of(writing.rows.items);
    }
};

/// An action's: in each table of actions its own line, with those of the
/// numbers before it that none has, and its entries in the lists that have one
/// for some.
pub fn lines_of_action(
    arena: std.mem.Allocator,
    given: *const Given,
) error{OutOfMemory}!Lines {
    const input = given.input;
    const entry = input.registry[given.index];
    if (given.number_before) |before| assert(before < entry.value);
    const annotations = input.annotations;
    const number = try key_of_number(arena, entry.value);
    var writing = Writing.init(arena);
    try emit.operation_row(try writing.at(.operations, number), entry);
    try emit.arm_row(try writing.at(
        if (entry.mutation) .mutation_true else .mutation_false,
        number,
    ), entry);
    try emit.arm_row(try writing.at(
        if (entry.worker) .worker_true else .worker_false,
        number,
    ), entry);
    for (try annotations_of(arena, annotations, entry.name, route_first)) |ann| {
        if (!emit.is_routed(ann)) continue;
        const key = try key_of_route(arena, ann.route_match.?.pattern, entry.name);
        try emit.route_row(try writing.at(.routes, key), ann.*);
    }
    // Before its own number, those nobody has.
    const from: usize = if (given.number_before) |before| before + 1 else 0;
    inline for (tables) |table| {
        const w = try writing.at(table.section, number);
        for (from..entry.value) |value| try table.unused(w, value);
        switch (table.section) {
            .worker_failures => try table.row(w, annotations, input.registry, entry),
            .worker_operations => try table.row(w, input.registry, input.targets, entry),
            .operation_statuses => try table.row(w, input.op_statuses, entry),
            else => try table.row(w, annotations, entry),
        }
        // Between two of the tables.
        if (table.section == .prefetch_keys) try handler_write(arena, &writing, input, entry);
    }
    for (try annotations_of(arena, annotations, entry.name, annotation_before)) |ann| {
        const w = try writing.at(.manifest, try key_of_annotation(arena, ann, entry.value));
        try emit.manifest_entry(w, ann.*, input.targets, input.op_statuses, ann == given.first);
    }
    return writing.end();
}

/// Of an action that runs in the server.
fn handler_write(
    arena: std.mem.Allocator,
    writing: *Writing,
    input: *const emit.Input,
    entry: OperationEntry,
) error{OutOfMemory}!void {
    const binding = try emit.handler_binding(
        arena,
        input.annotations,
        input.targets,
        input.folder,
        entry.name,
    ) orelse return;
    const number = try key_of_number(arena, entry.value);
    try emit.handler_row(try writing.at(.handlers, number), binding);
}

/// The tables with a line for every number, in the file's order.
const tables = .{
    table_of(.prefetch_specs, emit.prefetch_specs_unused, emit.prefetch_specs_row),
    table_of(.worker_timeouts, emit.worker_timeouts_unused, emit.worker_timeouts_row),
    table_of(.worker_failures, emit.worker_failures_unused, emit.worker_failures_row),
    table_of(.worker_operations, emit.worker_operations_unused, emit.worker_operations_row),
    table_of(.cron_intervals, emit.cron_intervals_unused, emit.cron_intervals_row),
    table_of(.live, emit.live_unused, emit.live_row),
    table_of(.prefetch_keys, emit.prefetch_keys_unused, emit.prefetch_keys_row),
    table_of(.operation_statuses, emit.operation_statuses_unused, emit.operation_statuses_row),
};

fn table_of(comptime section: Section, comptime unused: anytype, comptime row: anytype) struct {
    comptime section: Section = section,
    comptime unused: @TypeOf(unused) = unused,
    comptime row: @TypeOf(row) = row,
} {
    return .{};
}

/// An action's annotations in the order `before` says, those it does not tell
/// apart as they are given.
fn annotations_of(
    arena: std.mem.Allocator,
    annotations: []const Annotation,
    name: []const u8,
    comptime before: fn (void, *const Annotation, *const Annotation) bool,
) error{OutOfMemory}![]const *const Annotation {
    var own = std.ArrayList(*const Annotation).init(arena);
    for (annotations) |*ann| {
        if (std.mem.eql(u8, ann.operation, name)) try own.append(ann);
    }
    std.mem.sort(*const Annotation, own.items, {}, before);
    return own.items;
}

fn route_first(_: void, a: *const Annotation, b: *const Annotation) bool {
    // Those with no route are left out of the routes: in front, all alike.
    const a_match = &(a.route_match orelse return b.route_match != null);
    const b_match = &(b.route_match orelse return false);
    return emit.route_before(a_match.pattern, b_match.pattern) == .lt;
}

/// What of a whole project its build's own lines follow from.
pub const Build = struct {
    body_max: ?u32,
    /// Of its actions' numbers the last.
    number_last: u16,
    /// Whether any of its actions is one that writes, or a worker.
    writes: bool,
    works: bool,
    routes: u32,
    /// The actions that run in the server.
    handlers: u32,
    /// Of its registry (`emit.registry_checksum`).
    checksum: u32,
};

/// What is of the whole build: what each section begins with, and what ends
/// the one before.
pub fn lines_of_build(arena: std.mem.Allocator, build: *const Build) error{OutOfMemory}!Lines {
    const value_count = @as(usize, build.number_last) + 1;
    assert(build.handlers < value_count);
    var writing = Writing.init(arena);
    {
        const w = try writing.at(.operations, "");
        try emit.project_head(w, build.body_max);
        try emit.operations_head(w);
    }
    try emit.is_mutation_head(try writing.at(.mutation_false, ""));
    // Root is a read and no worker, so neither of its arms is ever empty.
    try emit.arm_end(try writing.at(.mutation_true, ""), false);
    {
        const w = try writing.at(.worker_true, "");
        if (build.writes) try emit.arm_end(w, true);
        try w.writeAll(emit.switch_end ++ "\n");
        try emit.is_worker_head(w);
    }
    if (build.works) try emit.arm_end(try writing.at(.worker_false, ""), true);
    {
        const w = try writing.at(.statuses, "");
        try emit.arm_end(w, false);
        try w.writeAll(emit.switch_end);
        try emit.operations_end(w);
        try emit.status_enum_head(w);
    }
    {
        const w = try writing.at(.statuses_end, "");
        try w.writeAll(emit.status_enum_end);
        try emit.checksum_row(w, build.checksum);
    }
    {
        const w = try writing.at(.routes, "");
        try w.writeAll("\n");
        try emit.routes_head(w, build.routes);
    }
    try tables_begin(&writing, build, value_count);
    try emit.manifest_head(try writing.at(.manifest, ""), build.body_max);
    try (try writing.at(.manifest_end, "")).writeAll(emit.manifest_end);
    return writing.end();
}

/// Statuses of the project, by name, of which `before` are before the first
/// of these in the `Status` enum: the framework's own, which are the build's
/// lines, among them.
pub fn lines_of_statuses(
    arena: std.mem.Allocator,
    before: u32,
    names: []const []const u8,
) error{OutOfMemory}!Lines {
    assert(before >= emit.statuses_framework.len);
    assert(before + names.len <= limits.statuses_max);
    var writing = Writing.init(arena);
    for (names, before + 1..) |name, value| {
        assert(name.len > 0); // The place of the build's own.
        try emit.status_row(try writing.at(.statuses, name), name, value);
    }
    return writing.end();
}

fn tables_begin(
    writing: *Writing,
    build: *const Build,
    value_count: usize,
) error{OutOfMemory}!void {
    {
        const w = try writing.at(.prefetch_specs, "");
        try emit.routes_end(w, build.routes);
        try w.writeAll("\n");
        try emit.prefetch_specs_head(w, value_count);
    }
    inline for (.{
        .{ Section.worker_timeouts, emit.prefetch_specs_end, emit.worker_timeouts_head },
        .{ Section.worker_failures, emit.table_end, emit.worker_failures_head },
        .{ Section.worker_operations, emit.table_end, emit.worker_operations_head },
        .{ Section.cron_intervals, emit.table_end, emit.cron_intervals_head },
        .{ Section.live, emit.table_end, emit.live_head },
        .{ Section.prefetch_keys, emit.table_end, emit.prefetch_keys_head },
    }) |begin| {
        const w = try writing.at(begin[0], "");
        try w.writeAll(begin[1] ++ "\n");
        try begin[2](w, value_count);
    }
    {
        const w = try writing.at(.handlers, "");
        try w.writeAll(emit.table_end ++ "\n");
        try emit.handlers_head(w, build.handlers);
    }
    {
        const w = try writing.at(.operation_statuses, "");
        if (build.handlers > 0) try w.writeAll(emit.table_end);
        try emit.operation_statuses_head(w, value_count);
    }
    try (try writing.at(.project_end, "")).writeAll(emit.table_end);
}

// =====================================================================
// As an action writes them
// =====================================================================

/// The number of the build's own lines in `build_lines`: no action's.
pub const number_build = -1;

/// And of the statuses that begin with the one at `done`: a part takes as many
/// as it may or those that are left. It follows from nothing else, such as
/// which part that is: in a build that finds its actions' lines it is another.
pub fn number_statuses(done: u32) i64 {
    assert(done % limits.part_statuses_max == 0);
    return number_build - 1 - @as(i64, done / limits.part_statuses_max);
}

/// What one action writes of lines, as lists for its writes, each JSON.
pub const Written = struct {
    lines: []const []const u8,
    made: []const []const u8,
    /// Which lines each action has, or the build: null for none.
    build: ?[]const u8,
    /// How many of them.
    count: u32,
};

/// Lines given one after the other, as long as there is room.
pub const Writes = struct {
    arena: std.mem.Allocator,
    rows: ListWriting,
    made: ListWriting,
    build: ListWriting,
    count: u32 = 0,

    pub fn init(arena: std.mem.Allocator) Writes {
        return .{
            .arena = arena,
            .rows = .init(arena),
            .made = .init(arena),
            .build = .init(arena),
        };
    }

    /// Lines, and for an action's what they were made of. False when there is
    /// no room for them beside the others: then none is taken.
    pub fn add(
        writes: *Writes,
        number: i64,
        made_of: ?[]const u8,
        lines: *const Lines,
    ) error{OutOfMemory}!bool {
        // An action's, and no other's, are found again by what made them.
        assert((made_of != null) == (number >= 0));
        const rows = try writes.arena.alloc([]const u8, lines.rows.len);
        // Beside the rows: two hashes more, and what is around each.
        var bytes: usize = 256 + 2 * (made_of orelse "").len;
        for (lines.rows, rows) |*row, *text| {
            text.* = try json_of(writes.arena, .{
                @intFromEnum(row.section), row.key, row.piece, row.text,
            });
            bytes += text.len + 1;
        }
        // A group goes on in another list under its hash again.
        bytes += bytes / (limits.written_list_bytes / 2) * 64;
        if (writes.bytes_written() + bytes > limits.written_bytes_max) return false;
        writes.rows.hash = &lines.hash;
        for (rows) |text| try writes.rows.append_text(text);
        try writes.rows.group_end();
        if (made_of) |text| try writes.made.append(.{ text, number, &lines.hash });
        try writes.number_add(number, &lines.hash);
        return true;
    }

    /// An action whose lines are there.
    pub fn known_add(writes: *Writes, number: i64, hash: []const u8) error{OutOfMemory}!bool {
        assert(limits.hash_valid(hash));
        if (writes.bytes_written() + 64 > limits.written_bytes_max) return false;
        try writes.number_add(number, hash);
        return true;
    }

    fn number_add(writes: *Writes, number: i64, hash: []const u8) error{OutOfMemory}!void {
        try writes.build.append(.{ number, hash });
        writes.count += 1;
    }

    fn bytes_written(writes: *const Writes) usize {
        return writes.rows.bytes + writes.made.bytes + writes.build.bytes;
    }

    pub fn end(writes: *Writes) error{OutOfMemory}!Written {
        const written: Written = .{
            .lines = try writes.rows.end(),
            .made = try writes.made.end(),
            .build = build: {
                const lists = try writes.build.end();
                // A number and a hash for each of a part's actions.
                assert(lists.len <= 1);
                break :build if (lists.len == 1) lists[0] else null;
            },
            .count = writes.count,
        };
        assert((written.build != null) == (written.count > 0));
        assert(writes.bytes_written() <= limits.written_bytes_max);
        assert(written.lines.len + written.made.len + 1 <= limits.written_lists_max);
        return written;
    }
};

fn json_of(arena: std.mem.Allocator, value: anytype) error{OutOfMemory}![]const u8 {
    return std.json.stringifyAlloc(arena, value, .{});
}

/// Rows, each a JSON list, in lists that each fit one value. Rows of one hash
/// are a group, `[hash, [row, ...]]`: it is said once in a list, and not in
/// each row.
const ListWriting = struct {
    lists: std.ArrayList([]const u8),
    list: std.ArrayList(u8),
    bytes: usize = 0,
    /// Of the rows that are to come, or empty when they are in no group.
    hash: []const u8 = "",
    group_open: bool = false,

    fn init(arena: std.mem.Allocator) ListWriting {
        return .{ .lists = .init(arena), .list = .init(arena) };
    }

    fn append(writing: *ListWriting, row: anytype) error{OutOfMemory}!void {
        try writing.append_text(try json_of(writing.list.allocator, row));
    }

    fn append_text(writing: *ListWriting, text: []const u8) error{OutOfMemory}!void {
        // With what begins its group, if it is the first of it, and with what
        // ends the group and the list.
        const group_bytes = if (writing.hash.len == 0) 0 else ",[\"\",[]]".len + writing.hash.len;
        if (writing.list.items.len + group_bytes + text.len + 2 > limits.written_list_bytes) {
            try writing.list_end();
        }
        const before = writing.list.items.len;
        if (writing.hash.len > 0 and !writing.group_open) {
            try writing.list.append(if (before == 0) '[' else ',');
            try writing.list.writer().print("[\"{s}\",", .{writing.hash});
            try writing.list.append('[');
            writing.group_open = true;
        } else try writing.list.append(if (before == 0) '[' else ',');
        try writing.list.appendSlice(text);
        writing.bytes += writing.list.items.len - before;
    }

    /// The rows of this hash are all written.
    fn group_end(writing: *ListWriting) error{OutOfMemory}!void {
        assert(writing.group_open);
        try writing.list.appendSlice("]]");
        writing.bytes += 2;
        writing.group_open = false;
        writing.hash = "";
    }

    fn list_end(writing: *ListWriting) error{OutOfMemory}!void {
        assert(writing.list.items.len > 0);
        // A group goes on in the next list, under its hash again.
        const hash = writing.hash;
        if (writing.group_open) try writing.group_end();
        writing.hash = hash;
        try writing.list.append(']');
        writing.bytes += 1;
        assert(writing.list.items.len <= limits.written_list_bytes);
        try writing.lists.append(try writing.list.toOwnedSlice());
    }

    fn end(writing: *ListWriting) error{OutOfMemory}![]const []const u8 {
        assert(!writing.group_open);
        if (writing.list.items.len > 0) try writing.list_end();
        return writing.lists.items;
    }
};

// =====================================================================
// Places, and the hashes
// =====================================================================

fn key_of_number(arena: std.mem.Allocator, number: u16) error{OutOfMemory}![]const u8 {
    return std.fmt.allocPrint(arena, "{d:0>5}", .{number});
}

/// The one that wins first (`emit.route_before`), then by name.
fn key_of_route(
    arena: std.mem.Allocator,
    pattern: []const u8,
    name: []const u8,
) error{OutOfMemory}![]const u8 {
    // A pattern is in one value of a write, and scores no more than its bytes.
    const score_max = 99_999;
    const score = emit.route_exactness(pattern);
    assert(score <= score_max);
    return std.fmt.allocPrint(arena, "{d:0>5}{s}", .{ score_max - score, name });
}

/// By path and line. The number tells apart what no scanner gives: two in one
/// place.
fn key_of_annotation(
    arena: std.mem.Allocator,
    ann: *const Annotation,
    number: u16,
) error{OutOfMemory}![]const u8 {
    // A path has no byte as low as 1, so one that begins another is before it.
    assert(limits.path_valid(ann.file));
    return std.fmt.allocPrint(arena, "{s}\x01{d:0>10}\x01{d:0>5}", .{ ann.file, ann.line, number });
}

fn row_before(a: *const Row, b: *const Row) bool {
    if (a.section != b.section) return @intFromEnum(a.section) < @intFromEnum(b.section);
    return switch (std.mem.order(u8, a.key, b.key)) {
        .lt => true,
        .gt => false,
        .eq => a.piece < b.piece,
    };
}

/// What rows are known by: each of a row's four, a text after its length, so
/// two lists of rows never join to the same bytes.
fn lines_hash(rows: []const Row) [32]u8 {
    var hasher = Sha256.init(.{});
    hasher.update("lines 1\n");
    for (rows) |*row| {
        number_add(&hasher, @intFromEnum(row.section));
        text_add(&hasher, row.key);
        number_add(&hasher, row.piece);
        text_add(&hasher, row.text);
    }
    return limits.hash_end(&hasher);
}

fn number_add(hasher: *Sha256, number: u64) void {
    var bytes: [8]u8 = undefined;
    std.mem.writeInt(u64, &bytes, number, .big);
    hasher.update(&bytes);
}

fn text_add(hasher: *Sha256, text: []const u8) void {
    number_add(hasher, text.len);
    hasher.update(text);
}

/// A text cut so that each part fits a row, as a text of its own: no
/// character is in two.
pub const PieceIterator = struct {
    rest: []const u8,

    pub fn next(pieces: *PieceIterator) ?[]const u8 {
        if (pieces.rest.len == 0) return null;
        var end = @min(pieces.rest.len, limits.line_bytes_max);
        if (end < pieces.rest.len) {
            // Ends within three bytes: the text is UTF-8.
            while (pieces.rest[end] & 0b1100_0000 == 0b1000_0000) end -= 1;
        }
        assert(end > 0);
        const piece = pieces.rest[0..end];
        pieces.rest = pieces.rest[end..];
        return piece;
    }
};

/// Both files, of all lines of a build: for a test, and for a stand-in of the
/// application. The application joins them in its database (`get_output`).
pub fn texts_join(arena: std.mem.Allocator, all: []const Lines) error{OutOfMemory}!emit.Texts {
    var project = std.ArrayList(u8).init(arena);
    var manifest = std.ArrayList(u8).init(arena);
    for (try rows_sorted(arena, all)) |*row| {
        const text = if (@intFromEnum(row.section) < manifest_first) &project else &manifest;
        try text.appendSlice(row.text);
    }
    return .{ .project = project.items, .manifest = manifest.items };
}

/// The rows of both files, in their order.
pub fn rows_sorted(arena: std.mem.Allocator, all: []const Lines) error{OutOfMemory}![]const Row {
    var rows = std.ArrayList(Row).init(arena);
    for (all) |*lines| try rows.appendSlice(lines.rows);
    std.mem.sort(Row, rows.items, {}, struct {
        fn less(_: void, a: Row, b: Row) bool {
            return row_before(&a, &b);
        }
    }.less);
    // No two are in one place.
    for (rows.items[1..], rows.items[0 .. rows.items.len - 1]) |*row, *before| {
        assert(row_before(before, row));
    }
    return rows.items;
}

test "lines: no character is cut, and joined the pieces are the text" {
    const size = limits.line_bytes_max;
    for ([_][]const u8{
        "a",
        "a" ** size,
        "a" ** (size + 1),
        "a" ** (size - 1) ++ "é",
        "a" ** (size - 2) ++ "é" ++ "b",
        "a" ** (size - 1) ++ "\u{1f600}" ** 4_000,
    }, [_]u32{ 1, 1, 2, 2, 2, 3 }) |text, count| {
        var joined = std.ArrayList(u8).init(std.testing.allocator);
        defer joined.deinit();

        var pieces: PieceIterator = .{ .rest = text };
        var counted: u32 = 0;
        while (pieces.next()) |piece| : (counted += 1) {
            try std.testing.expect(std.unicode.utf8ValidateSlice(piece));
            try std.testing.expect(piece.len <= size);
            try joined.appendSlice(piece);
        }
        try std.testing.expectEqual(count, counted);
        try std.testing.expectEqualStrings(text, joined.items);
    }
}

test "lines: a route's place is where the one that wins it first is" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    var random_state = std.Random.DefaultPrng.init(std.testing.random_seed);
    const random = random_state.random();
    const Route = struct { pattern: []const u8, name: []const u8, key: []const u8 };
    var routes: [200]Route = undefined;
    for (&routes, 0..) |*route, index| {
        var pattern = std.ArrayList(u8).init(arena);
        for (0..random.uintAtMost(u32, 12)) |_| {
            try pattern.appendSlice(if (random.boolean()) "/:a" else "/a");
        }
        if (pattern.items.len == 0) try pattern.append('/');
        const name = try std.fmt.allocPrint(arena, "a{d}", .{index});
        route.* = .{
            .pattern = pattern.items,
            .name = name,
            .key = try key_of_route(arena, pattern.items, name),
        };
    }
    for (&routes) |*a| for (&routes) |*b| {
        const order = switch (emit.route_before(a.pattern, b.pattern)) {
            .eq => std.mem.order(u8, a.name, b.name),
            else => |order| order,
        };
        try std.testing.expectEqual(order, std.mem.order(u8, a.key, b.key));
    };
}

test "lines: other rows have another hash, however they join" {
    const row: Row = .{ .section = .live, .key = "ab", .piece = 0, .text = "cd" };
    const hash = lines_hash(&.{row});
    for ([_]Row{
        .{ .section = .handlers, .key = "ab", .piece = 0, .text = "cd" },
        .{ .section = .live, .key = "abc", .piece = 0, .text = "d" },
        .{ .section = .live, .key = "ab", .piece = 1, .text = "cd" },
        .{ .section = .live, .key = "a", .piece = 0, .text = "bcd" },
    }) |other| try std.testing.expect(!std.mem.eql(u8, &hash, &lines_hash(&.{other})));
    try std.testing.expect(!std.mem.eql(u8, &hash, &lines_hash(&.{ row, row })));
    // One row whose text goes on with all that is hashed of a second, but for
    // how long its texts are.
    const second = [_]u8{0} ** 7 ++ [_]u8{@intFromEnum(Section.live)} ++ "ab" ++ [_]u8{0} ** 8;
    const both = "cd" ++ second ++ "cd";
    const joined: Row = .{ .section = .live, .key = "ab", .piece = 0, .text = both };
    const two = lines_hash(&.{ row, row });
    try std.testing.expect(!std.mem.eql(u8, &two, &lines_hash(&.{joined})));
}

test "lines: another input is another text of what they are made of" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const given: MadeOf = .{
        .made_by = 7,
        .zig = .server,
        .options = "0123456789abcdef" ** 2,
        .name = "get_order",
        .number = 3,
        .number_before = 2,
        .first = false,
        .submitted = false,
        .named = &.{ 8, 9 },
        .versions = &.{ 4, 5 },
        .plans = &.{ null, 6 },
    };
    const other: MadeOf = .{
        .made_by = 8,
        .zig = .process,
        .options = "fedcba9876543210" ** 2,
        .name = "get_orders",
        .number = 4,
        .number_before = null,
        .first = true,
        .submitted = true,
        .named = &.{ 9, 8 },
        .versions = &.{ 4, 8 },
        .plans = &.{ 6, null },
    };
    const text = try given.text(arena);
    try std.testing.expectEqualStrings(
        "[7,1,\"0123456789abcdef0123456789abcdef\",\"get_order\",3,2,0,0,[8,9],[4,5],[null,6]]",
        text,
    );
    inline for (std.meta.fields(MadeOf)) |field| {
        errdefer std.debug.print("{s}\n", .{field.name});
        var changed = given;
        @field(changed, field.name) = @field(other, field.name);
        try std.testing.expect(!std.mem.eql(u8, text, try changed.text(arena)));
    }
}

test "lines: written, each row is once in a list, under its own hash" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    // 20,000 bytes as JSON: three rows to a list, so the second group is in
    // three and the third begins where it ends.
    const text = "\"" ** limits.line_bytes_max;
    const groups = [_]struct { hash: []const u8, rows: u32 }{
        .{ .hash = "a" ** 32, .rows = 1 },
        .{ .hash = "b" ** 32, .rows = 7 },
        .{ .hash = "c" ** 32, .rows = 4 },
    };
    var writing = ListWriting.init(arena);
    for (groups) |group| {
        writing.hash = group.hash;
        for (0..group.rows) |index| try writing.append(.{ index, text });
        try writing.group_end();
    }
    const lists = try writing.end();
    try std.testing.expectEqual(4, lists.len);

    const Group = struct { []const u8, []const struct { u32, []const u8 } };
    var bytes: usize = 0;
    var of: usize = 0;
    var next: u32 = 0;
    for (lists) |list| {
        try std.testing.expect(list.len <= limits.written_list_bytes);
        bytes += list.len;
        for (try std.json.parseFromSliceLeaky([]const Group, arena, list, .{})) |group| {
            if (next == groups[of].rows) {
                of += 1;
                next = 0;
            }
            try std.testing.expectEqualStrings(groups[of].hash, group[0]);
            try std.testing.expect(group[1].len > 0);
            for (group[1]) |row| {
                try std.testing.expectEqual(next, row[0]);
                try std.testing.expectEqualStrings(text, row[1]);
                next += 1;
            }
        }
    }
    try std.testing.expectEqual(groups.len - 1, of);
    try std.testing.expectEqual(groups[of].rows, next);
    try std.testing.expectEqual(bytes, writing.bytes);
}
