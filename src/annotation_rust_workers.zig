//! Workers, and the actions they name, as a Rust file writes them.
//!
//! The build writes two modules at the top of a project's Rust program
//! (`annotation_rust_glue.zig`), `worker` and `action`, with a constant for
//! each worker and for each action a worker may name. A handle starts a
//! worker by one, `db.dispatch(worker::charge_payment, id, &data)`, and a
//! worker names an action by the other, `Named::action(action::charged, id,
//! data)`. The build must see both, so each is written out as a path of its
//! two names, where it is used:
//!
//! - `worker::<name>` in a [handle]'s own body, of a [worker] there is;
//! - `action::<name>` in a [worker]'s own body.
//!
//! A file brings the modules in with `use crate::{action, worker};`. A
//! `use` that takes a name out of one (`use crate::worker::charge_payment;`)
//! or gives one another name is refused: the name would stand in a body
//! with nothing that says what it is of. A variable called `worker` or
//! `action` is a name like any other.
//!
//! A worker's reads are held to what a worker may run: SQL written out in
//! the call, a SELECT (`reads_check`).

const std = @import("std");
const assert = std.debug.assert;

const binding = @import("annotation_binding.zig");
const body_checks = @import("annotation_body_checks.zig");
const diagnostic = @import("build_diagnostic.zig");
const mistakes = @import("annotation_mistakes.zig");
const rust = @import("annotation_rust.zig");
const scanner = @import("annotation_scanner.zig");
const sql = @import("annotation_sql.zig");

const Annotation = scanner.Annotation;
const File = rust.File;
const Range = rust.Range;
const Span = diagnostic.Span;
const Error = error{OutOfMemory};

/// The two modules, by the words every language has for them.
pub const worker_module = body_checks.primitive_worker;
pub const action_module = body_checks.primitive_operation;

/// Whether the token at `at` names the module `module` of the program's
/// root in a path, `worker::` or `crate::worker::`, and not a member of
/// something else.
fn module_named(file: *const File, at: u32, module: []const u8) bool {
    if (!file.is(at, module)) return false;
    if (!file.is(at + 1, "::")) return false;
    if (at == 0) return true;
    if (file.is(at - 1, ".")) return false;
    if (!file.is(at - 1, "::")) return true;
    return at >= 2 and file.is(at - 2, "crate");
}

/// The end of the `use` item that begins at `at`, past its `;`; null when
/// none does.
fn use_end(file: *const File, at: u32) ?u32 {
    if (!file.is(at, "use")) return null;
    const starts = at == 0 or file.is(at - 1, ";") or file.is(at - 1, "}") or
        file.is(at - 1, "{") or file.is(at - 1, "]") or file.is(at - 1, "pub") or
        file.is(at - 1, ")");
    if (!starts) return null;
    var end = at + 1;
    while (end < file.tokens.len and !file.is(end, ";")) end += 1;
    return @min(end + 1, @as(u32, @intCast(file.tokens.len)));
}

/// Every use of the two modules in a Rust file, a helper's too.
pub fn uses_check(
    arena: std.mem.Allocator,
    diagnostics: *diagnostic.List,
    file_index: u16,
    code: scanner.CodeRecord,
    annotations: []const Annotation,
) Error!void {
    assert(rust.rust_file(code.path));
    // Most files have neither word: they are not read.
    if (std.mem.indexOf(u8, code.code, worker_module) == null and
        std.mem.indexOf(u8, code.code, action_module) == null) return;
    const file = try rust.file_read(arena, code.code);
    var at: u32 = 0;
    while (at < file.tokens.len) {
        if (use_end(&file, at)) |end| {
            use_check(diagnostics, file_index, &file, .{ .start = at, .end = end });
            at = end;
            continue;
        }
        defer at += 1;

        const starts = module_named(&file, at, worker_module);
        if (!starts and !module_named(&file, at, action_module)) continue;
        const inside = inside_own(
            annotations,
            file_index,
            if (starts) .execute else .worker,
            file.tokens[at].start,
        );
        const named = at + 2 < file.tokens.len and file.tokens[at + 2].tag == .name;
        const name = if (named) file.word(at + 2) else "";
        const kind: diagnostic.Kind = if (!inside)
            if (starts) .worker_used_outside_handle else .action_used_outside_worker
        else if (!named)
            if (starts) .worker_not_called else .action_not_called
        else if (starts and !scanner.worker_declared(annotations, name))
            .worker_not_declared
        else
            continue;
        const unknown = kind == .worker_not_declared;
        const whole: Range = .{ .start = at, .end = if (named) at + 3 else at + 2 };
        const span = file.span_of(if (unknown) .{ .start = at + 2, .end = at + 3 } else whole);
        diagnostics.add(diagnostic.make(kind, file_index, span, .{
            .annotation = body_checks.annotation_around(code.path, annotations, span.start),
            .name = if (unknown) name else "",
            .related = if (unknown) scanner.annotation_place(
                mistakes.annotation_near(annotations, name, .worker),
            ) else null,
        }));
    }
}

/// A `use` of the program's own (`use crate::...`) brings a module in whole
/// and under its own name.
fn use_check(
    diagnostics: *diagnostic.List,
    file_index: u16,
    file: *const File,
    item: Range,
) void {
    assert(file.is(item.start, "use"));
    if (!file.is(item.start + 1, "crate") or !file.is(item.start + 2, "::")) return;
    for (item.start + 3..item.end) |index| {
        const at: u32 = @intCast(index);
        const starts = file.is(at, worker_module);
        if (!starts and !file.is(at, action_module)) continue;
        // `crate::x::worker` is another module's: the root's own stands
        // after `crate::`, or in its list.
        if (!root_member(file, item, at)) continue;
        if (!file.is(at + 1, "::") and !file.is(at + 1, "as")) continue;
        var end = at + 2;
        while (end < item.end and !file.is(end, ",") and !file.is(end, ";")) {
            end = if (file.is(end, "{")) file.close_of(end, item) else end + 1;
        }
        const kind: diagnostic.Kind = if (starts) .worker_not_called else .action_not_called;
        const span = file.span_of(.{ .start = at, .end = end });
        diagnostics.add(diagnostic.make(kind, file_index, span, .{ .annotation = null }));
    }
}

/// Whether the name at `at` in `use crate::...;` is directly under `crate`.
fn root_member(file: *const File, item: Range, at: u32) bool {
    const first = item.start + 3;
    assert(at >= first);
    if (at == first) return true;
    if (!file.is(first, "{")) return false;
    var member = first + 1;
    while (member < at) {
        // To after the next `,` of the list itself.
        while (member < at and !file.is(member, ",")) {
            member = if (file.is(member, "{")) file.close_of(member, item) else member + 1;
        }
        member += 1;
    }
    return member == at;
}

/// Whether the byte at `start` is in the body of a lifecycle `phase` of the
/// file.
fn inside_own(
    annotations: []const Annotation,
    file_index: u16,
    phase: scanner.Phase,
    start: u32,
) bool {
    for (annotations) |ann| {
        if (ann.phase != phase or ann.file_index != file_index) continue;
        if (ann.binding != .function) continue;
        const body = ann.binding.function.body;
        if (start >= body.start and start < body.end) return true;
    }
    return false;
}

/// The actions a worker's body names, `action::<name>`, in the order it
/// names them, once each: where each name is in `source`, its file.
pub fn actions_named(
    arena: std.mem.Allocator,
    source: []const u8,
    worker: *const Annotation,
) Error![]const Span {
    assert(worker.phase == .worker);
    const file = try rust.file_read(arena, source);
    const body = file.range_of(worker.binding.function.body);
    var names = std.ArrayList(Span).init(arena);
    for (body.start..body.end) |index| {
        const at: u32 = @intCast(index);
        if (!module_named(&file, at, action_module)) continue;
        if (at + 2 >= body.end or file.tokens[at + 2].tag != .name) continue;
        const name = file.span_of(.{ .start = at + 2, .end = at + 3 });
        for (names.items) |known| {
            if (std.mem.eql(u8, known.text(source), name.text(source))) break;
        } else try names.append(name);
    }
    return names.items;
}

/// One read through a worker's `db`: `db.query::<Row>(sql, params![..])` or
/// `db.query_all::<Row>(..)`.
pub const Read = struct {
    /// The type between `::<` and `>`; null when the call names none.
    row: ?Range,
    /// The call's first argument; null for a call of none.
    sql: ?Range,
    /// The token that names the call, `query` or `query_all`.
    call: u32,
};

/// The reads a worker's own body writes, in its order.
pub fn reads_of(
    arena: std.mem.Allocator,
    file: *const File,
    worker: *const Annotation,
) Error![]const Read {
    assert(worker.phase == .worker);
    const function = worker.binding.function;
    const header = try rust.header_read(arena, file, function.header) orelse return &.{};
    if (header.parameters.len < 2) return &.{};
    const db = header.parameters[1].name;
    const body = file.range_of(function.body);
    var reads = std.ArrayList(Read).init(arena);
    for (body.start..body.end) |index| {
        const at: u32 = @intCast(index);
        if (!file.is(at, db) or !file.is(at + 1, ".")) continue;
        if (at > body.start and file.is(at - 1, ".")) continue;
        if (!file.is(at + 2, "query") and !file.is(at + 2, "query_all")) continue;
        var open = at + 3;
        var row: ?Range = null;
        if (file.is(open, "::") and file.is(open + 1, "<")) {
            const close = file.close_of(open + 1, body);
            row = .{ .start = open + 2, .end = close - 1 };
            open = close;
        }
        if (!file.is(open, "(")) continue;
        const close = file.close_of(open, body);
        const arguments = try file.parts(
            arena,
            .{ .start = open + 1, .end = close - 1 },
            false,
        );
        try reads.append(.{
            .row = row,
            .sql = if (arguments.len == 0) null else arguments[0],
            .call = at + 2,
        });
    }
    return reads.items;
}

/// Every read a worker's body writes has SQL the build reads, and it is a
/// SELECT.
pub fn reads_check(
    arena: std.mem.Allocator,
    diagnostics: *diagnostic.List,
    worker: *const Annotation,
    source: []const u8,
) Error!void {
    if (worker.binding != .function) return;
    const file = try rust.file_read(arena, source);
    for (try reads_of(arena, &file, worker)) |read| {
        // A call of no argument: the compiler says so.
        const argument = read.sql orelse continue;
        const token = file.tokens[argument.start];
        const written = if (argument.len() == 1 and token.tag == .text)
            try rust.text_value(arena, token.text(source))
        else
            null;
        const kind: diagnostic.Kind = if (written) |text|
            if (sql.statement_read(text).verb == .select) continue else .worker_sql_not_select
        else
            .worker_sql_not_literal;
        diagnostics.add(diagnostic.make(kind, worker.file_index, file.span_of(argument), .{
            .annotation = worker.span,
        }));
    }
}

// =====================================================================
// Tests
// =====================================================================

const testing = std.testing;

const test_worker =
    \\use crate::{action, worker};
    \\pub struct Charge { amount: i64 }
    \\struct Order { total: i64 }
    \\// [worker] .charge
    \\// timeout 30s
    \\// failed .not_charged
    \\pub fn charge(ctx: &WorkerCtx<Charge>, db: &mut WorkerDb) -> Named {
    \\
;

const test_handle =
    \\}
    \\pub struct Prefetched { order: Option<Order> }
    \\pub enum Status { Ok }
    \\// [prefetch] .charged
    \\pub fn prefetch(ctx: &PrefetchCtx<Charge>, db: &mut PrefetchDb) -> Prefetched {
    \\    Prefetched { order: db.query("SELECT total FROM orders WHERE id = ?1", params![ctx.id]) }
    \\}
    \\// [handle] .charged
    \\pub fn handle(ctx: &HandleCtx<Charge, Prefetched>, db: &mut WriteDb) -> Status {
    \\
;

const Checked = struct { kinds: []const diagnostic.Kind, annotations: []const Annotation };

/// What the two checks say of a file of a worker and an action, of these
/// bodies, and `after`, which is in neither.
fn checked(arena: std.mem.Allocator, source: []const u8) !Checked {
    const diagnostics = try arena.create(diagnostic.List);
    diagnostics.* = .{};
    var phases = std.ArrayList(Annotation).init(arena);
    const path = "src/a.rs";
    try testing.expectEqual(
        0,
        try scanner.file_scan(arena, diagnostics, 0, source, path, &phases),
    );
    const files = [_]scanner.CodeRecord{.{ .path = path, .code = source }};
    try rust.place(arena, diagnostics, phases.items, &files);
    const kinds = try arena.alloc(diagnostic.Kind, diagnostics.errors_count);
    for (kinds, diagnostics.errors[0..kinds.len]) |*kind, found| kind.* = found.kind;
    return .{ .kinds = kinds, .annotations = phases.items };
}

test "a comment under an annotation in Rust: any but a directive mistyped" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const cron =
        \\// [cron] .sweep
        \\/// Every item is swept.
        \\// every 10s
        \\// Often enough.
        \\// [worker] .charge
        \\// Asks the bank.
        \\// timeout 90s
        \\/* Not asked
        \\ * twice. */
        \\// failed .not_charged
        \\/// Charges the order, as [`Status`] says.
        \\///
        \\/// # Panics
        \\/// Timeout of the bank's.
        \\pub fn charge(ctx: &WorkerCtx<Charge>, db: &mut WorkerDb) -> Named {}
        \\
    ;
    const found = try checked(arena, cron);
    try testing.expectEqual(0, found.kinds.len);
    try testing.expectEqual(2, found.annotations.len);
    try testing.expectEqual(10_000, found.annotations[0].every_ms);
    try testing.expectEqual(90_000, found.annotations[1].timeout_ms);
    try testing.expectEqualStrings("not_charged", found.annotations[1].failed.?);
    try testing.expectEqualStrings("charge", found.annotations[1].binding.function.name);

    // The mistyped one is what is said, not that the worker lacks its own;
    // of a `live` that is lost nothing else would be. An attribute goes
    // above the annotation.
    const live = "// [route] .list\n// match GET /\n// liev\npub fn route(_: &Request) {}\n";
    for ([_]struct { []const u8, []const u8, diagnostic.Kind }{
        .{ "// timeout 90s", "// timout 90s", .comment_under_annotation },
        .{ "// timeout 90s", "/// timeout 90s", .comment_under_annotation },
        .{ "// failed .not", "// faild .not", .comment_under_annotation },
        .{ "// every 10s", "// evry 10s", .comment_under_annotation },
        .{ "// [cron]", live ++ "// [cron]", .comment_under_annotation },
        .{ "pub fn", "#[allow(unused)]\npub fn", .declaration_not_a_function },
    }) |case| {
        const before, const after, const kind = case;
        errdefer std.debug.print("{s}\n", .{after});
        const wrong = try std.mem.replaceOwned(u8, arena, cron, before, after);
        try testing.expect(!std.mem.eql(u8, cron, wrong));
        var diagnostics: diagnostic.List = .{};
        var phases = std.ArrayList(Annotation).init(arena);
        _ = try scanner.file_scan(arena, &diagnostics, 0, wrong, "src/a.rs", &phases);
        try testing.expectEqual(1, diagnostics.errors_total);
        try testing.expectEqual(kind, diagnostics.errors[0].kind);
    }
}

test "a worker in Rust: what it names, in its order, and its reads" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const source = test_worker ++
        \\    let action = 3;
        \\    let order = db.query::<Order>("SELECT total FROM orders WHERE id = ?1", params![ctx.id]);
        \\    if action > 4 { return Named::action(action::refused, ctx.id, NoData); }
        \\    for _ in db.query_all::<Order>(r#"SELECT total FROM orders"#, params![]) {}
        \\    if action > 3 { return Named::action(crate::action::refused, ctx.id, NoData); }
        \\    Named::action(action::charged, ctx.id, Charge { amount: 1 })
        \\
    ++ test_handle ++
        \\    db.dispatch(worker::charge, ctx.id.unwrap(), &Charge { amount: 1 });
        \\    Status::Ok
        \\}
        \\
    ;
    const found = try checked(arena, source);
    try testing.expectEqual(0, found.kinds.len);
    const worker = for (found.annotations) |*ann| {
        if (ann.phase == .worker) break ann;
    } else unreachable;
    try testing.expect(worker.zig_in_process);
    try testing.expectEqualStrings("not_charged", worker.failed.?);
    const names = try actions_named(arena, source, worker);
    try testing.expectEqual(2, names.len);
    try testing.expectEqualStrings("refused", names[0].text(source));
    try testing.expectEqualStrings("charged", names[1].text(source));
    const file = try rust.file_read(arena, source);
    const reads = try reads_of(arena, &file, worker);
    try testing.expectEqual(2, reads.len);
    for (reads) |read| try testing.expectEqualStrings("Order", file.named(read.row.?).?);

    // The targets the whole build goes by: the failure's, then these.
    const files = [_]scanner.CodeRecord{.{ .path = "src/a.rs", .code = source }};
    const targets = try body_checks.worker_targets(arena, found.annotations, &files);
    try testing.expectEqual(3, targets.len);
    try testing.expect(targets[0].failure and !targets[1].failure);
    try testing.expectEqualStrings("charged", targets[2].operation);
}

test "a worker in Rust: what is refused, and where" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const names = "    Named::action(action::charged, ctx.id, NoData)\n";
    const ok = "    Status::Ok\n}\n";
    const cases = [_]struct { []const u8, []const u8, ?diagnostic.Kind }{
        .{ names, ok, null },
        // A worker from a worker, and an action from a handle.
        .{ "    worker::charge;\n" ++ names, ok, .worker_used_outside_handle },
        .{ names, "    action::charged;\n" ++ ok, .action_used_outside_worker },
        // Neither, in a helper.
        .{ names, ok ++ "fn help() { worker::charge; }\n", .worker_used_outside_handle },
        .{ names, "    worker::chrage;\n" ++ ok, .worker_not_declared },
        // A name taken out of its module, or the module's own changed.
        .{ names, ok ++ "use crate::worker::charge;\n", .worker_not_called },
        .{ names, ok ++ "use crate::{a::{b, c}, action::*};\n", .action_not_called },
        .{ names, ok ++ "use crate::{worker as jobs};\n", .worker_not_called },
        .{ names, ok ++ "use crate::{a::worker::b, worker};\n", null },
        .{ names, ok ++ "use other::worker::charge;\n", null },
        // Another's `worker`, and a variable.
        .{ names, "    let worker = other::worker::make();\n    worker.go();\n" ++ ok, null },
        // What a worker may run.
        .{
            "    db.query::<Order>(SQL, params![]);\n" ++ names,
            ok,
            .worker_sql_not_literal,
        },
        .{
            "    db.query_all::<Order>(\"DELETE FROM orders\", params![]);\n" ++ names,
            ok,
            .worker_sql_not_select,
        },
    };
    inline for (cases, 0..) |case, index| {
        errdefer std.debug.print("case {d}\n", .{index});
        const found = try checked(arena, test_worker ++ case[0] ++ test_handle ++ case[1]);
        if (case[2]) |kind| {
            try testing.expectEqualSlices(diagnostic.Kind, &.{kind}, found.kinds);
        } else try testing.expectEqual(0, found.kinds.len);
    }
}

test "a worker in Rust whose body names no action is refused, in Rust's words" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    // A helper cannot name one for it: the build reads the worker's body.
    const source = test_worker ++ "    helped(ctx)\n" ++ test_handle ++ "    Status::Ok\n}\n";
    const found = try checked(arena, source);
    try testing.expectEqual(0, found.kinds.len);
    const files = [_]scanner.CodeRecord{.{ .path = "src/a.rs", .code = source }};
    const targets = try body_checks.worker_targets(arena, found.annotations, &files);
    try testing.expectEqual(1, targets.len);
    try testing.expect(targets[0].failure);
    var diagnostics: diagnostic.List = .{};
    binding.worker_names_check(&diagnostics, found.annotations, targets);
    try testing.expectEqual(1, diagnostics.errors_count);
    try testing.expectEqual(.worker_names_no_action, diagnostics.errors[0].kind);
    const help = diagnostic.text_in(.rust, .worker_names_no_action).help;
    try testing.expect(std.mem.indexOf(u8, help, "`Named::action(action::payment_done,") != null);
}

test "a cron and a submitted action in Rust: placed, and their reads the server's" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const source =
        \\struct Hold { id: Id }
        \\pub struct Prefetched { holds: Vec<Hold> }
        \\pub enum Status { Ok }
        \\// [cron] .sweep
        \\// every 5m
        \\// [prefetch] .sweep
        \\pub fn prefetch(ctx: &PrefetchCtx<NoData>, db: &mut PrefetchDb) -> Prefetched {
        \\    Prefetched {
        \\        holds: db.query_all("SELECT id FROM holds WHERE at < ?1", params![ctx.now]),
        \\    }
        \\}
        \\// [handle] .sweep
        \\pub fn handle(ctx: &HandleCtx<NoData, Prefetched>, db: &mut WriteDb) -> Status {
        \\    Status::Ok
        \\}
        \\
    ;
    const found = try checked(arena, source);
    try testing.expectEqual(0, found.kinds.len);
    try testing.expectEqual(3, found.annotations.len);
    for (found.annotations) |ann| try testing.expect(ann.zig_in_process);
    const annotations = try arena.dupe(Annotation, found.annotations);
    const files = [_]scanner.CodeRecord{.{ .path = "src/a.rs", .code = source }};
    try rust.plans_set(arena, annotations, &files);
    const prefetch = for (annotations) |ann| {
        if (ann.phase == .prefetch) break ann;
    } else unreachable;
    try testing.expectEqualStrings("holds", prefetch.prefetch_keys[0].key);
    try testing.expectEqual(null, prefetch.two_trips);
    try testing.expectEqual(1, prefetch.prefetch_queries.len);
}
