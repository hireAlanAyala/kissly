//! An example of every kind of mistake `kissly check` refuses a test
//! for (`check_refusal.Kind`): a test or a list of steps of a small
//! shop, with the one mistake in it. Each is given to the parser
//! (`check_steps.zig`) and held to the shop (`check_before.zig`) as
//! `check` does it, and what they refuse is written as `check` writes
//! it. Nothing here says where a mistake is or what is said of it: an
//! example the code does not refuse, or refuses for another reason,
//! fails the tests below.
//!
//! They are the guide's page of these errors
//! (`docs/guide/testing-errors.md`, written by `main` here) and the
//! golden file `testdata/check_refusals.txt`, as
//! `build_diagnostic_examples.zig` is for the build's errors.

const std = @import("std");
const assert = std.debug.assert;
const check_before = @import("check_before.zig");
const check_kept = @import("check_kept.zig");
const check_lists = @import("check_lists.zig");
const check_refusal = @import("check_refusal.zig");
const check_shown = @import("check_shown.zig");
const check_steps = @import("check_steps.zig");
const http = @import("dte/http.zig");
const project_shapes = @import("dte/project.zig");
const migrations = @import("dte/migrations.zig");
const route_table = @import("dte/route_table.zig");
const SqliteStorage = @import("dte/storage.zig").SqliteStorage;

const Kind = check_refusal.Kind;
const Refusals = check_refusal.Refusals;

const Example = struct {
    /// The file the mistake is in: a test, or a list of steps
    /// (`lists_suffix`).
    path: []const u8 = test_path,
    text: []const u8,
    /// Whether the project takes files (`uses_pack`).
    packs: bool = true,
    /// What the guide says under the example: what a person needs at
    /// this error and the error does not say.
    note: []const u8 = "",
};

const test_path = "tests/paid_order.test";
const list_path = "tests/sign_in.steps";
const lists_suffix = ".steps";
/// The shop's one file of kept rows, of its first migration, which a
/// test begins from; an example whose mistake is in the rows is this
/// file with other rows.
const kept_path = "tests/kept/0001_first_orders.sql";
const kept_suffix = ".sql";
const kept_rows = "INSERT INTO orders (rowid, id, status) VALUES (1, '5f0c', 'pending');\n";
const from = "from kept/0001_first_orders.sql\n";

/// A shop with one of each thing a test names: a page, a page of one
/// row, an action that makes a row and one that changes it, a worker
/// with the action it names and the one it fails to, the two actions of
/// signing in, and a cron of every minute.
fn ShopType(comptime packs: bool) type {
    return struct {
        pub const Operation = enum(u16) {
            list_products = 0,
            get_order = 1,
            create_order = 2,
            cancel_order = 3,
            charge_payment = 4,
            payment_charged = 5,
            payment_failed = 6,
            request_login_code = 7,
            verify_login_code = 8,
            purge_login_codes = 9,

            pub fn is_worker(operation: Operation) bool {
                return operation == .charge_payment;
            }
        };
        pub const Status = enum { ok, not_found, order_paid, code_expired };
        const operations_named = project_shapes.EnumOperationsType(Operation);
        pub const operations = operations_named.operations;
        pub const operation_name = operations_named.operation_name;
        pub const operation_from_name = operations_named.operation_from_name;
        pub fn status_name(status: Status) []const u8 {
            return @tagName(status);
        }
        pub const Route = struct { operation: Operation, method: http.Method, pattern: []const u8 };
        pub fn route_find(method: http.Method, path: []const u8) ?route_table.Found {
            return route_table.find(routes_said, method, path);
        }
        pub fn routes() []const Route {
            return routes_said;
        }
        const routes_said: []const Route = &.{
            .{ .operation = .list_products, .method = .get, .pattern = "/products" },
            .{ .operation = .get_order, .method = .get, .pattern = "/orders/:id" },
            .{ .operation = .create_order, .method = .post, .pattern = "/orders" },
            .{ .operation = .cancel_order, .method = .post, .pattern = "/orders/:id/cancel" },
            .{ .operation = .request_login_code, .method = .post, .pattern = "/login/request" },
            .{ .operation = .verify_login_code, .method = .post, .pattern = "/login/verify" },
        };
        pub fn operation_statuses() []const []const Status {
            return &operation_statuses_said;
        }
        const operation_statuses_said = [_][]const Status{
            &.{.ok},
            &.{ .ok, .not_found },
            &.{.ok},
            &.{ .ok, .not_found, .order_paid },
            &.{},
            &.{ .ok, .not_found },
            &.{.ok},
            &.{.ok},
            &.{ .ok, .code_expired },
            &.{.ok},
        };
        pub fn worker_failures() []const ?Operation {
            return &worker_failures_said;
        }
        const worker_failures_said = [_]?Operation{
            null, null, null, null, .payment_failed, null, null, null, null, null,
        };
        pub fn worker_operations() []const []const Operation {
            return &worker_operations_said;
        }
        const worker_operations_said = [_][]const Operation{
            &.{}, &.{}, &.{}, &.{}, &.{.payment_charged}, &.{}, &.{}, &.{}, &.{}, &.{},
        };
        pub fn cron_intervals_ms() []const ?u32 {
            return &cron_intervals_ms_said;
        }
        const cron_intervals_ms_said = [_]?u32{
            null, null, null, null, null, null, null, null, null, 60_000,
        };
        pub fn request_body_max() u32 {
            return 4096;
        }
        pub fn uses_pack() bool {
            return packs;
        }
    };
}

const shop_tables =
    \\CREATE TABLE products (id TEXT PRIMARY KEY, name TEXT NOT NULL, inventory INTEGER NOT NULL);
    \\CREATE TABLE orders (id TEXT PRIMARY KEY, status TEXT NOT NULL);
    \\CREATE TABLE login_codes (email TEXT PRIMARY KEY, code TEXT NOT NULL);
;

/// The shop's migrations, for the examples of kept rows: its tables,
/// and a column that came later.
const shop_schema: migrations.Schema = schema: {
    @setEvalBranchQuota(1_000_000);
    const terms = "ALTER TABLE orders ADD COLUMN terms INTEGER NOT NULL DEFAULT 1;";
    const files = [_]migrations.Migration{
        .{
            .number = 1,
            .name = "0001_initial.sql",
            .sql = shop_tables,
            .digest = migrations.digest_of(shop_tables),
        },
        .{
            .number = 2,
            .name = "0002_order_terms.sql",
            .sql = terms,
            .digest = migrations.digest_of(terms),
        },
    };
    const sql = shop_tables ++ terms;
    break :schema .{ .sql = sql, .digest = migrations.digest_of(sql), .migrations = &files };
};

/// The shop's one list of steps, which the examples of a test play.
const sign_in =
    \\steps: ask for a code by email, and give it back
    \\
    \\they POST /login/request {"email": "$email"}
    \\    -> request_login_code ok
    \\let code = SELECT code FROM login_codes WHERE email = $email
    \\they POST /login/verify {"email": "$email", "code": "$code"}
    \\    -> verify_login_code ok
    \\
;

const name = "test: a paid order cannot be cancelled\n\n";
const steps_name = "steps: ask for a code by email, and give it back\n\n";
const order =
    \\ann POST /orders {"id": "$order"}
    \\    -> create_order ok
    \\
;

fn example_of(kind: Kind) Example {
    return switch (kind) {
        .character => .{ .text = "test: a paid order\x07 cannot be cancelled\n" },
        .limit => .{
            .text = name ++ "after 8785h\n",
            .note = "Every limit of a test is in [the limits](reference-limits.md).",
        },
        .name_missing => .{ .text = "ann GET /products\n    -> list_products ok\n" },
        .name_repeated => .{
            .text = name ++ "after 1s\n\ntest: a cancelled order gives its stock back\n",
        },
        .steps_missing => .{ .text = "test: a paid order cannot be cancelled\n" },
        .step_unknown => .{ .text = name ++ "wait 5m\n" },
        .name_form => .{ .text = name ++ "Ann GET /products\n    -> list_products ok\n" },
        .method_unknown => .{
            .text = name ++ "ann PATCH /orders/$order\n    -> get_order ok\n",
        },
        .path_form => .{ .text = name ++ "ann GET orders/$order\n    -> get_order ok\n" },
        .body_form => .{ .text = name ++ "ann GET /products {}\n    -> list_products ok\n" },
        .ending_form => .{
            .text = name ++ order ++ "charge_payment $order ends\n    -> payment_failed ok\n",
        },
        .given_form => .{
            .text = name ++ order ++
                "charge_payment $order ends payment_charged\n    given [3998]\n    -> ok\n",
        },
        .sql_form => .{ .text = name ++ "expect DELETE FROM orders\n    -> 1\n" },
        .let_form => .{ .text = name ++ "let code SELECT code FROM login_codes\n" },
        .time_form => .{ .text = name ++ "after 1d\n" },
        .expectation_place => .{ .text = name ++ "after 10m\n    -> get_order ok\n" },
        .answer_missing => .{ .text = name ++ "ann GET /products\n    shows \"Lamp\"\n" },
        .answer_form => .{ .text = name ++ "ann GET /products\n    -> list_products\n" },
        .page_text_form => .{
            .text = name ++ "ann GET /products\n    -> list_products ok\n    shows \"Lamp\n",
            .note = "The text is looked for in what a person reads: the page without its " ++
                "tags, `&amp;` as `&`, and spaces and line ends as one space. What a field " ++
                "holds, a picture's `alt`, a `title`, a `placeholder` and the texts an answer " ++
                "sets with `page.sig` count too.",
        },
        .page_has_form => .{
            .text = name ++ "ann GET /products\n    -> list_products ok\n" ++
                "    shows #products 'Lamp'\n",
            .note = "A line that does not begin with a quote looks for an element: a CSS " ++
                "selector, to the line's end or to the text in double quotes that the element " ++
                "holds. An element's name that begins with a capital letter, `shows Lamp`, " ++
                "is read as a text whose quotes were forgotten.",
        },
        .page_selector_refused => .{
            .text = name ++ "ann GET /products\n    -> list_products ok\n" ++
                "    shows a:hover \"Lamp\"\n",
            .note = "Refused so by name: `:hover`, `:active`, `:focus-visible`, `:visited`, " ++
                "and every `::part`. So is `[hidden]` of the element looked for, as what a " ++
                "page hides matches nothing, and a `$name` that is not in an id, a class or " ++
                "the value of an attribute. A selector that is not CSS is refused under this " ++
                "name too, by the program that runs the pages, before any test is played.",
        },
        .page_step_form => .{ .text = name ++ "ann clicks Pay\n    -> nothing\n" },
        .value_form => .{
            .text = name ++ "expect SELECT inventory > 0 FROM products\n    -> true\n",
        },
        .from_form => .{ .text = name ++ "from first_orders.sql\nat 2026-02-01 10:00\n" },
        .from_place => .{
            .text = name ++ "at 2026-02-01 10:00\n" ++ from ++ "ann GET /products\n" ++
                "    -> list_products ok\n",
        },
        .from_at => .{ .text = name ++ from ++ "ann GET /products\n    -> list_products ok\n" },
        .from_unknown => .{
            .text = name ++ "from kept/0001_frist_orders.sql\nat 2026-02-01 10:00\n" ++
                "ann GET /products\n    -> list_products ok\n",
        },
        .from_migration => .{
            .text = name ++ "from kept/0003_first_orders.sql\nat 2026-02-01 10:00\n" ++
                "ann GET /products\n    -> list_products ok\n",
            .note = "The number is the newest migration there was when the rows were kept, " ++
                "and not the newest there is now.",
        },
        .kept_statement => .{
            .path = kept_path,
            .text = kept_rows ++ "UPDATE orders SET status = 'paid';\n",
            .note = "Also refused: a function (`random()`, `datetime('now')`), a `SELECT`, a " ++
                "`?`, and a column left out whose default is the clock. No trigger runs when " ++
                "the rows are put in: the file holds what the triggers of its day wrote.",
        },
        .kept_row => .{
            .path = kept_path,
            .text = kept_rows ++
                "INSERT INTO orders (rowid, id, status, terms) VALUES (2, '77ab', 'paid', 1);\n",
            .note = "A `CHECK`, a `NOT NULL`, a `UNIQUE` and a `REFERENCES` of that day refuse " ++
                "a row in the same way. A later migration that fails on the rows is no " ++
                "mistake of the file: the test fails, and names the migration.",
        },
        .packs_form => .{ .text = name ++ "ann packs $photo html 48213 public\n" },
        .packs_access => .{ .text = name ++ "ann packs $photo jpg 48213\n" },
        .list_name_missing => .{
            .path = list_path,
            .text = "they POST /login/request {\"email\": \"$email\"}\n" ++
                "    -> request_login_code ok\n",
        },
        .list_steps_missing => .{
            .path = list_path,
            .text = "steps: ask for a code by email, and give it back\n",
        },
        .list_person => .{
            .path = list_path,
            .text = steps_name ++ "ann POST /login/request {\"email\": \"$email\"}\n" ++
                "    -> request_login_code ok\n",
        },
        .list_plays => .{
            .path = list_path,
            .text = steps_name ++ "they plays sign_up {\"email\": \"$email\"}\n",
        },
        .they_unknown => .{ .text = name ++ "they GET /products\n    -> list_products ok\n" },
        .plays_form => .{ .text = name ++ "ann plays sign_in.steps\n" },
        .list_unknown => .{
            .text = name ++ "ann plays sing_in {\"email\": \"ann@example.com\"}\n",
        },
        .list_value_missing => .{ .text = name ++ "ann plays sign_in\n" },
        .list_value_unused => .{
            .text = name ++
                "ann plays sign_in {\"email\": \"ann@example.com\", \"name\": \"Ann\"}\n",
        },
        .packs_unused => .{
            .text = name ++ "ann packs $photo jpg 48213 private\n",
            .packs = false,
        },
        .path_unknown => .{
            .text = name ++ "ann GET /order/$order\n    -> get_order not_found\n",
            .note = "A query string may follow a path: `ann GET /products?q=lamp`.",
        },
        .action_unreached => .{ .text = name ++ "ann GET /products\n    -> get_order ok\n" },
        .status_never => .{
            .text = name ++ order ++
                "ann POST /orders/$order/cancel\n    -> cancel_order cancelled\n",
        },
        .worker_unknown => .{
            .text = name ++ order ++ "charge $order ends threw\n    -> payment_failed ok\n",
        },
        .ending_never => .{
            .text = name ++ order ++ "charge_payment $order ends cancel_order\n    -> ok\n",
        },
        .cron_unknown => .{ .text = name ++ "purge_codes runs 30s late\n" },
        .late_range => .{ .text = name ++ "purge_login_codes runs 10m late\n" },
        .value_unknown => .{
            .text = name ++ order ++
                "expect SELECT status FROM orders WHERE id = $ordr\n    -> pending\n",
        },
        .value_known => .{ .text = name ++ order ++ "let order = SELECT id FROM orders\n" },
        .value_inside_text => .{
            .text = name ++ order ++
                "expect SELECT status FROM orders WHERE id = '$order'\n    -> pending\n",
        },
        .value_in_page_text => .{
            .text = name ++ order ++
                "ann GET /orders/$order\n    -> get_order ok\n    hides \"Order $order\"\n",
        },
        .sql_refused => .{ .text = name ++ "expect SELECT stock FROM products\n    -> 5\n" },
        .sql_parameter => .{
            .text = name ++ "expect SELECT status FROM orders WHERE id = ?\n    -> pending\n",
        },
        .row_columns => .{
            .text = name ++ "expect SELECT name, inventory FROM products\n    -> Lamp\n",
        },
        .rows_unordered => .{
            .text = name ++ "expect SELECT name FROM products\n    -> Lamp\n    -> Shade\n",
        },
        .hides_unmatched => .{
            .text = name ++ order ++ "ann GET /orders/$order\n    -> get_order ok\n" ++
                "    shows #cancel \"Cancel the order\"\n" ++
                "ann POST /orders/$order/cancel\n    -> cancel_order ok\n" ++
                "ann GET /orders/$order\n    -> get_order ok\n    hides #cancle\n",
            .note = "As for a text, the `shows` may be in any test or played list. `hides " ++
                "#cancel \"Cancel\"` needs a `shows` of `#cancel` with a text that says " ++
                "\"Cancel\": the element shown with another text, or the text shown " ++
                "elsewhere, is not enough.",
        },
        .time_backwards => .{ .text = name ++ "after 1h\nat 2026-01-01 00:00\n" },
        .page_closed => .{ .text = name ++ "ann sees\n" },
        .hides_unshown => .{
            .text = name ++ order ++ "ann POST /orders/$order/cancel\n" ++
                "    -> cancel_order order_paid\n    hides \"Cancled\"\n",
            .note = "The `shows` may be in any test of `tests/`, or in a list of steps that a " ++
                "test plays, and may show more than the text: `shows \"Cancelled on Friday\"` " ++
                "is enough for `hides \"Cancelled\"`. A test run by its name is held to the " ++
                "same: the others are read for their `shows`, and not played. In a copy of the " ++
                "project with only some of its tests, those are all there are.",
        },
    };
}

/// What `check` refuses in the example of `kind`, read and held to the
/// shop in `check`'s own order (`check_main.zig`, `lists_read` and its
/// tests'): the text first, and the project only for a text that reads.
fn example_refusals(arena: std.mem.Allocator, kind: Kind) !Refusals {
    const example = example_of(kind);
    var storage = try SqliteStorage.init(":memory:", null);
    defer storage.deinit();

    storage.script_execute(shop_tables);
    var refusals: Refusals = .{};
    if (std.mem.endsWith(u8, example.path, kept_suffix)) {
        const number = check_steps.kept_number(example.path["tests/".len..]);
        const failed = try check_kept.rows_check(
            arena,
            &shop_schema,
            number,
            example.path,
            example.text,
            &refusals,
        );
        assert(failed == null);
        return refusals;
    }
    inline for (.{ true, false }) |packs| {
        if (packs == example.packs) {
            const Before = check_before.BeforeType(ShopType(packs));
            if (std.mem.endsWith(u8, example.path, lists_suffix)) {
                const written = try check_steps.parse_list(arena, example.text, &refusals);
                if (written) |*list| {
                    const values = try check_lists.values_used(arena, list.steps);
                    try Before.check_list(arena, storage.db, list, values, &refusals);
                }
            } else {
                var list: check_lists.List = .{
                    .name = "sign_in",
                    .path = list_path,
                    .content = sign_in,
                    .written = null,
                    .values = &.{},
                    .refusals = .{},
                };
                list.written = try check_steps.parse_list(arena, sign_in, &list.refusals);
                list.values = try check_lists.values_used(arena, list.written.?.steps);
                try Before.check_list(arena, storage.db, &list.written.?, list.values, &list
                    .refusals);
                // The shop's own list is right: an example's mistake is its own.
                assert(list.refusals.total == 0);
                const written = try check_steps.parse(arena, example.text, &refusals);
                if (written) |*read| {
                    try Before.check(arena, storage.db, &.{list}, read, &refusals);
                    var shown: check_shown.Shown = .{ .arena = arena };
                    try shown.test_add(example.text);
                    try shown.list_add(&list);
                    if (refusals.total == 0) try shown.refuse(read.steps, &refusals);
                    // As `check_main.zig` does, of a test that is right so far.
                    if (read.from != null and refusals.total == 0) {
                        const path = try std.fs.path.join(arena, &.{ "tests", read.from.?.text });
                        const found = std.mem.eql(u8, path, kept_path);
                        _ = try check_kept.from_check(
                            arena,
                            &shop_schema,
                            path,
                            read.from.?,
                            found,
                            &refusals,
                        );
                    }
                }
            }
        }
    }
    return refusals;
}

/// The example of `kind`, as `check` writes what it refuses.
fn example_write(arena: std.mem.Allocator, writer: anytype, kind: Kind) !void {
    const example = example_of(kind);
    const refusals = try example_refusals(arena, kind);
    try refusals.write(writer, .{ .path = example.path, .content = example.text });
}

/// Every kind's example, in the order of the kinds:
/// `testdata/check_refusals.txt`. `Refusals.write` ends each with a
/// blank line.
fn examples_write(arena: std.mem.Allocator, writer: anytype) !void {
    for (std.enums.values(Kind)) |kind| try example_write(arena, writer, kind);
}

/// `docs/guide/testing-errors.md`: every kind and its example.
fn guide_write(arena: std.mem.Allocator, writer: anytype) !void {
    try writer.writeAll(guide_head);
    var printed: std.ArrayListUnmanaged(u8) = .empty;
    for (std.enums.values(Kind)) |kind| {
        printed.clearRetainingCapacity();
        try example_write(arena, printed.writer(arena), kind);
        // Without the blank line that parts two errors of one file.
        const shown = std.mem.trimRight(u8, printed.items, "\n");
        try writer.print("\n## `{s}`\n\n```\n{s}\n```\n", .{ @tagName(kind), shown });
        const note = example_of(kind).note;
        if (note.len > 0) try writer.print("\n{s}\n", .{note});
    }
}

const guide_head =
    \\# What `check` says when it refuses a test
    \\
    \\<!-- Written by `./zig/zig build check-errors` from
    \\src/check_refusal.zig and src/check_refusal_examples.zig. Do not edit:
    \\change the words there, and build this page again. -->
    \\
    \\`kissly check` reads every test before it runs one. A test with a
    \\mistake in its text, or one that asks for what your project does not
    \\have, is not run. The other tests are.
    \\
    \\Look the error up by the name in `error[...]`. Each section below is
    \\one name, with an example as `check` prints it:
    \\
    \\- `-->` is the file, the line and the column.
    \\- The caret is under the exact text, with what is wrong with it.
    \\- `= why:` is why the rule exists.
    \\- `= help:` is what to write. It names your own actions, statuses and
    \\  paths.
    \\
    \\`error[step_new]` and `error[reach_lost]` are not about a test's text:
    \\[what `check` finds on its own](testing-check.md#two-errors-that-stop-check).
    \\
;

/// `./zig/zig build check-errors`, from the repository's root: writes
/// the guide's page and the golden file. `ci -- scan` runs it and fails
/// when either differs from what is committed.
pub fn main() !void {
    var arena_instance = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena_instance.deinit();

    const arena = arena_instance.allocator();
    var output: std.ArrayListUnmanaged(u8) = .empty;
    try guide_write(arena, output.writer(arena));
    try std.fs.cwd().writeFile(.{ .sub_path = guide_path, .data = output.items });
    output.clearRetainingCapacity();
    try examples_write(arena, output.writer(arena));
    try std.fs.cwd().writeFile(.{ .sub_path = golden_path, .data = output.items });
}

const guide_path = "docs/guide/testing-errors.md";
const golden_path = "src/testdata/check_refusals.txt";

const testing = std.testing;

test "check refusals: every kind's example is refused once, for that kind" {
    var arena_instance = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_instance.deinit();

    const arena = arena_instance.allocator();
    for (std.enums.values(Kind)) |kind| {
        const example = example_of(kind);
        const refusals = try example_refusals(arena, kind);
        errdefer {
            const stderr = std.io.getStdErr().writer();
            stderr.print("the example of {s}:\n", .{@tagName(kind)}) catch {};
            refusals.write(stderr, .{ .path = example.path, .content = example.text }) catch {};
        }
        try testing.expectEqual(@as(u32, 1), refusals.total);
        try testing.expectEqual(kind, refusals.items.get(0).kind);
    }
}

test "check refusals: every kind's example, as check writes it, is the golden file" {
    var arena_instance = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_instance.deinit();

    const arena = arena_instance.allocator();
    var output: std.ArrayListUnmanaged(u8) = .empty;
    try examples_write(arena, output.writer(arena));
    // A changed wording or a new kind: `./zig/zig build check-errors`
    // writes the file again; read its diff before committing it.
    try testing.expectEqualStrings(@embedFile("testdata/check_refusals.txt"), output.items);
}

test "check refusals: the shop's list, and a test that plays it, are refused nothing" {
    var arena_instance = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_instance.deinit();

    const arena = arena_instance.allocator();
    var storage = try SqliteStorage.init(":memory:", null);
    defer storage.deinit();

    storage.script_execute(shop_tables);
    var refusals: Refusals = .{};
    const text = name ++ order ++ "ann plays sign_in {\"email\": \"ann@example.com\"}\n" ++
        "charge_payment $order ends payment_charged\n    -> ok\n" ++
        "ann POST /orders/$order/cancel\n    -> cancel_order order_paid\n";
    const written = (try check_steps.parse(arena, text, &refusals)).?;
    const list = try check_lists.test_list(arena, "sign_in", sign_in);
    const Before = check_before.BeforeType(ShopType(true));
    try Before.check(arena, storage.db, &.{list}, &written, &refusals);
    try testing.expectEqual(@as(u32, 0), refusals.total);
}

test "check refusals: the shop's kept rows, and a test that begins from them, are refused nothing" {
    var arena_instance = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_instance.deinit();

    const arena = arena_instance.allocator();
    var refusals: Refusals = .{};
    const schema = &shop_schema;
    const failed = try check_kept.rows_check(arena, schema, 1, kept_path, kept_rows, &refusals);
    try testing.expect(failed == null);
    try testing.expectEqual(@as(u32, 0), refusals.total);
    const text = name ++ from ++ "at 2026-02-01 10:00\nann GET /products\n" ++
        "    -> list_products ok\n";
    const written = (try check_steps.parse(arena, text, &refusals)).?;
    const path = try std.fs.path.join(arena, &.{ "tests", written.from.?.text });
    try testing.expectEqualStrings(kept_path, path);
    const from_word = written.from.?;
    try testing.expect(try check_kept.from_check(arena, schema, path, from_word, true, &refusals));
    try testing.expectEqual(@as(u32, 0), refusals.total);
}
