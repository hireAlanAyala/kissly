//! Project tests: the example shop's rules, end to end
//! (`examples/ecommerce-ts/handlers/`), through the real server, the
//! real sidecar and its worker processes.
//!
//! An order's end and its payment (which may follow which, and the stock
//! given back), the guesses a login code takes, what is deleted, and
//! what a person may type. Users copy the shop, so each rule is held
//! here in the words the person is told.
//!
//! In a file of its own (`project_tests.zig` is near the size past which
//! a file is split), imported by that file: it uses its helpers, and so
//! is in its binary.

const std = @import("std");
const assert = std.debug.assert;
const builtin = @import("builtin");
const project_tests = @import("project_tests.zig");
const Shell = @import("shell.zig");
const http_response = @import("framework/http_response.zig");

const ProjectServer = project_tests.ProjectServer;

/// The shop, served, and one browser of it. An order is shown only to
/// the browser that placed it, so every request is that browser's.
const Shop = struct {
    shell: *Shell,
    project: []const u8,
    dev: ProjectServer,
    cookie: []const u8,
    /// The server's build, which a call of a page's script states.
    build: []const u8,

    fn open(shell: *Shell) !Shop {
        const project = try project_tests.project_scaffold_example(shell);
        errdefer std.fs.cwd().deleteTree(project) catch {};

        var dir = try std.fs.openDirAbsolute(project, .{});
        defer dir.close();

        try dir.writeFile(.{ .sub_path = "src/stock.ts", .data = stock_source });
        try dir.writeFile(.{ .sub_path = "src/purge_product.ts", .data = purge_product_source });
        // The stand-in for the payment provider, given two amounts more:
        // one whose outcome is never known, and one that takes longer
        // than the test.
        try project_tests.handler_edit(
            shell,
            dir,
            "src/charge_payment.ts",
            "    if (amount > card_limit_cents)",
            "    if (amount === 111) throw new Error(\"no answer\");\n" ++
                "    if (amount === 222) await new Promise((resolve) => " ++
                "setTimeout(resolve, 300_000));\n" ++
                "    if (amount > card_limit_cents)",
        );
        try project_tests.handler_edit(
            shell,
            dir,
            "src/charge_payment.ts",
            "// timeout 30s",
            "// timeout 10m",
        );

        var dev = try ProjectServer.start(shell, project);
        errdefer dev.stop();

        try dev.wait_until_serving();
        const first = try dev.request_with_cookie(.GET, "/login", null, null);
        return .{
            .shell = shell,
            .project = project,
            .dev = dev,
            .cookie = first.set_cookie orelse return error.TestUnexpectedResult,
            .build = build: {
                // A page that has a script: an order's, though there is none.
                const page = try dev.request(.GET, "/orders/" ++ id_prefix ++ "01", null);
                const body = page.body;
                const at = std.mem.indexOf(u8, body, "/kissly-") orelse
                    return error.TestUnexpectedResult;
                break :build body[at + "/kissly-".len ..][0..32];
            },
        };
    }

    fn close(shop: *Shop) void {
        shop.dev.stop();
        std.fs.cwd().deleteTree(shop.project) catch {};
    }

    /// Send a request, and hold its answer to one of the shop's own
    /// pages (not the framework's failure page) that says `expected`.
    fn expect(
        shop: *const Shop,
        method: std.http.Method,
        path: []const u8,
        payload: ?[]const u8,
        expected: []const u8,
    ) !void {
        assert(expected.len > 0);
        const answer = try shop.dev.request_with_cookie(method, path, payload, shop.cookie);
        const body = answer.response.body;
        errdefer std.debug.print("{s} {s} {s}\nexpected: {s}\nanswered: {s}\n", .{
            @tagName(method),
            path,
            if (payload) |bytes| bytes[0..@min(bytes.len, 200)] else "",
            expected,
            body[0..@min(body.len, 2000)],
        });
        try answer.response.expect_ok();
        try std.testing.expect(std.mem.indexOf(u8, body, expected) != null);
    }

    /// Something a person typed is refused, and each message is told:
    /// to a page's script as the signal beside its field, with every
    /// other field's (`fine`) empty and the page's `message` too; to any
    /// other request as markup, one element a message, and nothing else.
    fn expect_told(
        shop: *const Shop,
        method: std.http.Method,
        path: []const u8,
        payload: []const u8,
        told: []const Told,
        fine: []const []const u8,
    ) !void {
        assert(told.len > 0);
        const plain = try shop.dev.request_with_cookie(method, path, payload, shop.cookie);
        var markup = std.ArrayList(u8).init(shop.shell.arena.allocator());
        for (told) |field| {
            try markup.writer().print("<div class=\"error\">{s}</div>", .{field.message});
        }
        try plain.response.expect_ok();
        try std.testing.expectEqualStrings(markup.items, plain.response.body);

        const signals = try shop.call(method, path, payload);
        for (told) |field| {
            assert(field.message.len > 0);
            try expect_signal(signals, field.signal, field.message);
        }
        for (fine) |signal| try expect_signal(signals, signal, "");
        try expect_signal(signals, "message", "");
        const count = told.len + fine.len + 1;
        try std.testing.expectEqual(count, signals.object.count());
    }

    /// The signals an action answers a page's script with.
    fn call(
        shop: *const Shop,
        method: std.http.Method,
        path: []const u8,
        payload: ?[]const u8,
    ) !std.json.Value {
        const answer = try shop.dev.request_headers(method, path, payload, &.{
            .{ .name = "Kissly-Request", .value = "0123456789abcdef0123456789abcdef 1" },
            .{ .name = "Kissly-Build", .value = shop.build },
            .{ .name = "Cookie", .value = try shop.shell.fmt("__Host-tiger_id={s}", .{
                shop.cookie,
            }) },
        });
        errdefer std.debug.print("{s} {s}\n{s}\n", .{ @tagName(method), path, answer.body });
        const line = "\ndata: signals ";
        const at = std.mem.indexOf(u8, answer.body, line) orelse
            return error.TestUnexpectedResult;
        const rest = answer.body[at + line.len ..];
        return std.json.parseFromSliceLeaky(
            std.json.Value,
            shop.shell.arena.allocator(),
            rest[0..std.mem.indexOfScalar(u8, rest, '\n').?],
            .{},
        );
    }

    /// What `route` refuses, as an address nothing answers is: a request
    /// no page of the shop sends.
    fn expect_refused(
        shop: *const Shop,
        method: std.http.Method,
        path: []const u8,
        payload: []const u8,
    ) !void {
        const answer = try shop.dev.request_with_cookie(method, path, payload, shop.cookie);
        const body = answer.response.body;
        errdefer std.debug.print("{s} {s} {s}\nnot refused: {s}\n", .{
            @tagName(method),
            path,
            payload[0..@min(payload.len, 200)],
            body[0..@min(body.len, 2000)],
        });
        try std.testing.expectEqual(std.http.Status.ok, answer.response.status);
        try std.testing.expect(std.mem.startsWith(u8, body, "invalid request\n"));
    }

    fn product_create(shop: *const Shop, id: []const u8, price_cents: u64, stock: u64) !void {
        const created = try shop.dev.request(.POST, "/products", try shop.shell.fmt(
            "{{\"id\":\"{s}\",\"name\":\"Lamp\",\"price_cents\":{d},\"inventory\":{d}}}",
            .{ id, price_cents, stock },
        ));
        try created.expect_ok();
        try std.testing.expect(std.mem.indexOf(u8, created.body, "invalid request") == null);
        try shop.expect_stock(id, stock);
    }

    fn expect_stock(shop: *const Shop, id: []const u8, stock: u64) !void {
        const path = try shop.shell.fmt("/stock/{s}", .{id});
        try shop.expect(.GET, path, null, try shop.shell.fmt("<div>stock: {d}</div>", .{stock}));
    }

    fn order_place(shop: *const Shop, id: []const u8, lines: []const Line) !void {
        try shop.expect(.POST, "/orders", try shop.order_body(id, lines), "Order created");
    }

    fn order_body(shop: *const Shop, id: []const u8, lines: []const Line) ![]const u8 {
        var body = std.ArrayList(u8).init(shop.shell.arena.allocator());
        try body.writer().print("{{\"id\":\"{s}\",\"items\":[", .{id});
        for (lines, 0..) |line, index| {
            if (index > 0) try body.append(',');
            try body.writer().print("{{\"product_id\":\"{s}\",\"quantity\":{d}}}", .{
                line.product,
                line.quantity,
            });
        }
        try body.appendSlice("]}");
        return body.items;
    }

    /// Wait until the order's page shows `payment`.
    fn payment_wait(shop: *const Shop, id: []const u8, payment: []const u8) !void {
        try shop.dev.wait_until_body_as(
            .GET,
            try shop.shell.fmt("/orders/{s}", .{id}),
            shop.cookie,
            try shop.shell.fmt("payment: {s}", .{payment}),
        );
    }

    const Action = enum { cancel, confirm, fail, retry };

    fn order_act(shop: *const Shop, id: []const u8, action: Action, expected: []const u8) !void {
        const name: []const u8, const payload: ?[]const u8 = switch (action) {
            .cancel => .{ "cancel", null },
            .confirm => .{ "complete", "{\"result\":\"confirmed\"}" },
            .fail => .{ "complete", "{\"result\":\"failed\"}" },
            .retry => .{ "retry_payment", null },
        };
        const path = try shop.shell.fmt("/orders/{s}/{s}", .{ id, name });
        try shop.expect(.POST, path, payload, expected);
    }

    /// The order's page shows this status and this payment.
    fn expect_order(
        shop: *const Shop,
        id: []const u8,
        status: []const u8,
        payment: []const u8,
    ) !void {
        const path = try shop.shell.fmt("/orders/{s}", .{id});
        const page = try shop.dev.request_with_cookie(.GET, path, null, shop.cookie);
        try page.response.expect_ok();
        errdefer std.debug.print("{s}\n", .{page.response.body});
        for ([_][]const u8{
            try shop.shell.fmt("Order {s} &mdash; {s} &mdash; ", .{ id, status }),
            try shop.shell.fmt("payment: {s}", .{payment}),
        }) |part| {
            try std.testing.expect(std.mem.indexOf(u8, page.response.body, part) != null);
        }
        // An order that has ended offers no payment to try again.
        if (!std.mem.eql(u8, status, "pending")) {
            try std.testing.expect(std.mem.indexOf(
                u8,
                page.response.body,
                "Try the payment again",
            ) == null);
        }
    }
};

const Told = struct { signal: []const u8, message: []const u8 };

fn expect_signal(signals: std.json.Value, name: []const u8, value: []const u8) !void {
    errdefer std.debug.print("signal {s}\n", .{name});
    const signal = signals.object.get(name) orelse return error.TestUnexpectedResult;
    try std.testing.expectEqualStrings(value, signal.string);
}

const Line = struct { product: []const u8, quantity: u64 };

/// The stock of a product, deleted or not: the shop shows no deleted one.
const stock_source =
    \\import type { RouteRequest, RouteResult, RenderContext, Page } from "tigerweb-node";
    \\import type { PrefetchContext, PrefetchDb, HandleContext } from "tigerweb-node";
    \\
    \\// [route] .stock
    \\// match GET /stock/:id
    \\export function route(req: RouteRequest): RouteResult | null {
    \\  return { id: req.params.id };
    \\}
    \\
    \\// [prefetch] .stock
    \\export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
    \\  return { product: db.query("SELECT inventory FROM products WHERE id = ?1", [ctx.id]) };
    \\}
    \\
    \\// [handle] .stock
    \\export function handle(_ctx: HandleContext): string {
    \\  return "ok";
    \\}
    \\
    \\// [render] .stock
    \\export function render(ctx: RenderContext, page: Page): void {
    \\  page.html(`<div>stock: ${ctx.prefetched.product?.inventory}</div>`, {});
    \\}
    \\
;

/// A product taken out of the table, as an owner's own tool may: the
/// shop's delete keeps the row.
const purge_product_source =
    \\import type { RouteRequest, RouteResult, RenderContext, Page } from "tigerweb-node";
    \\import type { PrefetchContext, PrefetchDb, HandleContext, WriteDb } from "tigerweb-node";
    \\
    \\// [route] .purge_product
    \\// match POST /products/:id/purge
    \\export function route(req: RouteRequest): RouteResult | null {
    \\  return { id: req.params.id };
    \\}
    \\
    \\// [prefetch] .purge_product
    \\export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
    \\  return {};
    \\}
    \\
    \\// [handle] .purge_product
    \\export function handle(ctx: HandleContext, db: WriteDb): string {
    \\  db.execute("DELETE FROM products WHERE id = ?1", [ctx.id]).expectRows(1);
    \\  return "ok";
    \\}
    \\
    \\// [render] .purge_product
    \\export function render(_ctx: RenderContext, page: Page): void {
    \\  page.html("<div>Purged</div>", {});
    \\}
    \\
;

const id_prefix = "0" ** 30;

// Prices, which are what an order of one is charged: the provider
// answers each its own way (`Shop.open`, charge_payment.ts).
const price_paid = 100;
const price_unknown = 111;
const price_charging = 222;
const price_declined = 100_001;

test "example shop: how an order ends, by what became of its payment" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    var shop = try Shop.open(shell);
    defer shop.close();

    const paid = id_prefix ++ "a1";
    const unknown = id_prefix ++ "a2";
    const charging = id_prefix ++ "a3";
    const declined = id_prefix ++ "a4";
    const declined_other = id_prefix ++ "a5";
    try shop.product_create(paid, price_paid, 5);
    try shop.product_create(unknown, price_unknown, 5);
    try shop.product_create(charging, price_charging, 5);
    try shop.product_create(declined, price_declined, 5);
    try shop.product_create(declined_other, price_declined, 5);

    const not_paid = "The order is not paid, and cannot be confirmed";
    const not_retryable = "The payment is not one to try again";
    for ([_]OrderKept{
        .{
            .product = paid,
            .order = id_prefix ++ "b1",
            .payment = "paid",
            .ends = "The order is paid, and cannot ",
            .confirm = null,
            .retry = not_retryable,
        },
        .{
            .product = unknown,
            .order = id_prefix ++ "b2",
            .payment = "unknown",
            .ends = "It is not known whether the payment went through",
            .confirm = not_paid,
            .retry = "Trying the payment again",
        },
    }) |case| try order_kept_check(&shop, case);

    // A paid order is confirmed, and the answer shows it so. It then
    // ends no other way, and is not charged again.
    const order_paid = id_prefix ++ "b1";
    try shop.order_act(order_paid, .confirm, "&mdash; confirmed &mdash; $1.00");
    for ([_]Shop.Action{ .cancel, .fail, .confirm, .retry }) |action| {
        try shop.order_act(order_paid, action, "Order is not pending");
    }
    try shop.expect_order(order_paid, "confirmed", "paid");
    try shop.expect_stock(paid, 4);

    // A declined order was not charged: it is not confirmed, and may be
    // cancelled, or fail. Each line's stock goes back, once.
    for ([_]Shop.Action{ .cancel, .fail }, [_][]const u8{ "b5", "b6" }) |action, suffix| {
        const order = try shell.fmt("{s}{s}", .{ id_prefix, suffix });
        try shop.order_place(order, &.{
            .{ .product = declined, .quantity = 2 },
            .{ .product = declined_other, .quantity = 3 },
        });
        try shop.payment_wait(order, "declined");
        try shop.order_act(order, .confirm, not_paid);
        try shop.expect_stock(declined, 3);
        try shop.expect_stock(declined_other, 2);

        const ended = if (action == .cancel) "cancelled" else "failed";
        const answer = if (action == .cancel) "Cancelled" else "&mdash; failed &mdash;";
        try shop.order_act(order, action, answer);
        // It ended: nothing more is given back, and it is never charged.
        for ([_]Shop.Action{ .cancel, .fail, .confirm, .retry }) |again| {
            try shop.order_act(order, again, "Order is not pending");
        }
        try shop.expect_order(order, ended, "declined");
        try shop.expect_stock(declined, 5);
        try shop.expect_stock(declined_other, 5);
    }

    // The products are gone when the orders end, each its own way: a
    // deleted one keeps its row and takes its stock back; one whose row
    // was removed does not keep an order from ending.
    const order_cancelled = id_prefix ++ "b7";
    const order_failed = id_prefix ++ "b8";
    for ([_][]const u8{ order_cancelled, order_failed }) |order| {
        try shop.order_place(order, &.{
            .{ .product = declined, .quantity = 2 },
            .{ .product = declined_other, .quantity = 2 },
        });
        try shop.payment_wait(order, "declined");
    }
    try shop.expect(.DELETE, "/products/" ++ declined, null, "Deleted");
    try shop.expect(.POST, "/products/" ++ declined_other ++ "/purge", null, "Purged");
    try shop.expect_stock(declined, 1);
    try shop.order_act(order_cancelled, .cancel, "Cancelled");
    try shop.expect_stock(declined, 3);
    try shop.order_act(order_failed, .fail, "&mdash; failed &mdash;");
    try shop.expect_stock(declined, 5);
    try shop.expect(.GET, "/products/" ++ declined, null, "Product not found");

    // Last: its worker answers nothing until its timeout, and `dev` runs
    // one of a worker at once, so no other payment would end meanwhile.
    try order_kept_check(&shop, .{
        .product = charging,
        .order = id_prefix ++ "b3",
        .payment = "charging",
        .ends = "The payment is being taken: try again in a moment",
        .confirm = not_paid,
        .retry = not_retryable,
    });
}

/// An order charged, or perhaps charged: neither cancelled nor failed,
/// and the person is told which it is. Nothing of the order or the stock
/// changes.
const OrderKept = struct {
    product: []const u8,
    order: []const u8,
    payment: []const u8,
    ends: []const u8,
    confirm: ?[]const u8,
    retry: []const u8,
};

fn order_kept_check(shop: *Shop, kept: OrderKept) !void {
    try shop.order_place(kept.order, &.{.{ .product = kept.product, .quantity = 1 }});
    try shop.payment_wait(kept.order, kept.payment);
    try shop.order_act(kept.order, .cancel, kept.ends);
    try shop.order_act(kept.order, .fail, kept.ends);
    if (kept.confirm) |refused| try shop.order_act(kept.order, .confirm, refused);
    try shop.expect_order(kept.order, "pending", kept.payment);
    try shop.expect_stock(kept.product, 4);
    try shop.order_act(kept.order, .retry, kept.retry);
}

test "example shop: a login code takes five wrong guesses, and a new code starts again" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    var shop = try Shop.open(shell);
    defer shop.close();

    // Four wrong guesses, and the right code still signs in; after five
    // it does not; and a new code does.
    const ended = "Too many wrong codes. Ask for a new one";
    const cases = [_]struct { wrong: u32, answer: []const u8 }{
        .{ .wrong = 4, .answer = "Verified" },
        .{ .wrong = 5, .answer = ended },
        .{ .wrong = 4, .answer = "Verified" },
    };
    for (cases) |case| {
        try shop.expect(.POST, "/login/request", "{\"email\":\"a@example.com\"}", "Code sent");
        const code = try project_tests.login_code_read(shell, shop.project, "a@example.com");
        var other = code;
        other[5] = if (code[5] == '9') '0' else code[5] + 1;
        for (0..case.wrong) |_| try login_verify(&shop, &other, "Invalid code");
        try login_verify(&shop, &code, case.answer);
        if (case.wrong == 5) try login_verify(&shop, &other, ended);
    }
}

fn login_verify(shop: *const Shop, code: *const [6]u8, expected: []const u8) !void {
    const payload = "{{\"email\":\"a@example.com\",\"code\":\"{s}\"}}";
    const body = try shop.shell.fmt(payload, .{code});
    try shop.expect(.POST, "/login/verify", body, expected);
}

test "example shop: what is deleted is not found, whatever is asked of it" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    var shop = try Shop.open(shell);
    defer shop.close();

    const product = id_prefix ++ "a1";
    const deleted = id_prefix ++ "a2";
    const collection_path = "/collections/" ++ id_prefix ++ "c1";
    const members_path = collection_path ++ "/members";
    try shop.product_create(product, price_paid, 5);
    try shop.product_create(deleted, price_paid, 5);
    try shop.expect(
        .POST,
        "/collections",
        "{\"id\":\"" ++ id_prefix ++ "c1\",\"name\":\"Lights\"}",
        "Created",
    );

    // A deleted product cannot be edited, which would bring it back.
    try shop.expect(.DELETE, "/products/" ++ deleted, null, "Deleted");
    const edit = "{\"name\":\"Lamp\",\"price_cents\":1,\"inventory\":1,\"version\":1}";
    try shop.expect(.PUT, "/products/" ++ deleted, edit, "Product not found");
    try shop.expect(.GET, "/products/" ++ deleted, null, "Product not found");
    try shop.expect_stock(deleted, 5);

    // A collection takes a product that is there, and no other.
    const member = "{\"product_id\":\"" ++ product ++ "\"}";
    try shop.expect(.POST, members_path, member, "Added");
    for ([_][]const u8{ deleted, id_prefix ++ "ff" }) |missing| {
        const body = try shell.fmt("{{\"product_id\":\"{s}\"}}", .{missing});
        try shop.expect(.POST, members_path, body, "Product not found");
    }

    // A deleted collection is not there, for any of its actions.
    try shop.expect(.GET, collection_path, null, "Collection: Lights");
    try shop.expect(.DELETE, collection_path, null, "Deleted");
    const missing = "Collection not found";
    try shop.expect(.GET, collection_path, null, missing);
    try shop.expect(.POST, members_path, member, missing);
    try shop.expect(.DELETE, members_path ++ "/" ++ product, null, missing);
    try shop.expect(.DELETE, collection_path, null, missing);
}

test "example shop: nothing a person types gives the failure page" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    var shop = try Shop.open(shell);
    defer shop.close();

    const product = id_prefix ++ "a1";
    const product_path = "/products/" ++ product;
    const order = id_prefix ++ "b1";
    try shop.product_create(product, price_paid, 5);

    // The same order sent twice, by its browser and by another: it is
    // there, and nothing of it is shown. Its stock was taken once.
    const line = [_]Line{.{ .product = product, .quantity = 2 }};
    try shop.order_place(order, &line);
    const twice = try shop.order_body(order, &line);
    try shop.expect(.POST, "/orders", twice, "This order has already been placed");
    const stranger = try shop.dev.request(.POST, "/orders", twice);
    try stranger.expect_ok();
    try std.testing.expect(std.mem.indexOf(
        u8,
        stranger.body,
        "<div class=\"error\">This order has already been placed</div>",
    ) != null);
    try std.testing.expect(std.mem.indexOf(u8, stranger.body, "$") == null);
    try shop.expect_stock(product, 3);

    // A body that is JSON and no object, on every route that reads one:
    // no page sends it.
    const Route = struct { std.http.Method, []const u8 };
    for ([_]Route{
        .{ .POST, "/products" },
        .{ .PUT, product_path },
        .{ .POST, product_path ++ "/transfer-inventory/" ++ product },
        .{ .POST, "/collections" },
        .{ .POST, "/collections/" ++ product ++ "/members" },
        .{ .POST, "/orders" },
        .{ .POST, "/orders/" ++ order ++ "/complete" },
        .{ .POST, "/login/request" },
        .{ .POST, "/login/verify" },
    }) |route| {
        for ([_][]const u8{ "null", "5", "true", "\"x\"" }) |body| {
            try shop.expect_refused(route[0], route[1], body);
        }
    }

    try input_product(&shop, product_path);
    try input_login(&shop);
    try input_quantity(&shop, product, order);
    try input_image(&shop, product_path);
    try input_total(&shop);
    try input_lists(&shop);
}

const product_signals = [_][]const u8{
    "name_error",
    "description_error",
    "price_error",
    "inventory_error",
};
const name_most = "n" ** 100;
const name_missing = "Give it a name.";
const name_long = "A name is at most 100 characters.";
const name_control = "The name holds a character that cannot be shown.";
const description_control = "The description holds a character that cannot be shown.";
const price_whole = "A price is a whole number of cents.";
const price_over = "A price is at most $1000000.00.";
const stock_whole = "Stock is a whole number, 0 or more.";
const stock_over = "Stock is at most 1000000000.";
const email_missing = "Give your email address.";
const email_long = "An email address is at most 254 characters.";
const email_control = "The email address holds a character that cannot be shown.";
const quantity_whole = "A quantity is a whole number, 1 or more.";

/// A product's fields, new and edited: the most is taken, one more is
/// not, and every field's message comes in one answer.
fn input_product(shop: *const Shop, product_path: []const u8) !void {
    const shell = shop.shell;
    const new = "{{\"id\":\"" ++ id_prefix ++ "{s}\",{s}}}";
    const most = try shell.fmt(new, .{
        "d0",
        "\"name\":\"" ++ name_most ++ "\",\"price_cents\":100000000," ++
            "\"inventory\":1000000000,\"description\":\"tab\\tline\\n\"",
    });
    try (try shop.dev.request(.POST, "/products", most)).expect_ok();
    try shop.expect(.GET, "/products/" ++ id_prefix ++ "d0", null, "$1000000.00");

    const names = product_signals;
    // What was sent, and the message of each field, in their order.
    const Case = struct { []const u8, [4][]const u8 };
    for ([_]Case{
        .{ "\"price_cents\":1,\"inventory\":0", .{ name_missing, "", "", "" } },
        .{ "\"name\":\" \",\"price_cents\":1,\"inventory\":1", .{ name_missing, "", "", "" } },
        .{ "\"name\":{},\"price_cents\":1,\"inventory\":1", .{ name_missing, "", "", "" } },
        .{
            "\"name\":\"n\\u000b\",\"price_cents\":1,\"inventory\":1",
            .{ name_control, "", "", "" },
        },
        .{
            "\"name\":\"n\",\"price_cents\":1,\"inventory\":1,\"description\":\"\\u0000\"",
            .{ "", description_control, "", "" },
        },
        .{ "\"name\":\"n\",\"price_cents\":null,\"inventory\":1", .{ "", "", price_whole, "" } },
        .{ "\"name\":\"n\",\"price_cents\":1.5,\"inventory\":1", .{ "", "", price_whole, "" } },
        .{
            "\"name\":\"n\",\"price_cents\":100000001,\"inventory\":1",
            .{ "", "", price_over, "" },
        },
        .{ "\"name\":\"n\",\"price_cents\":0,\"inventory\":-1", .{ "", "", "", stock_whole } },
        .{ "\"name\":\"n\",\"price_cents\":0", .{ "", "", "", stock_whole } },
        .{
            "\"name\":\"n\",\"price_cents\":0,\"inventory\":1000000001",
            .{ "", "", "", stock_over },
        },
        .{
            "\"name\":\"" ++ name_most ++ "n\",\"price_cents\":-1,\"inventory\":\"5\"," ++
                "\"description\":\"\\u0007\"",
            .{ name_long, description_control, price_whole, stock_whole },
        },
    }) |case| {
        errdefer std.debug.print("{s}\n", .{case[0]});
        var told = std.ArrayList(Told).init(shell.arena.allocator());
        var fine = std.ArrayList([]const u8).init(shell.arena.allocator());
        for (names, case[1]) |name, message| {
            if (message.len == 0) {
                try fine.append(name);
            } else {
                try told.append(.{ .signal = name, .message = message });
            }
        }
        const body = try shell.fmt(new, .{ "d1", case[0] });
        try shop.expect_told(.POST, "/products", body, told.items, fine.items);
        try fine.append("image_url_error");
        try shop.expect_told(.PUT, product_path, body, told.items, fine.items);
    }
    try shop.expect(.GET, "/products/" ++ id_prefix ++ "d1", null, "Product not found");

    // Taken: every message is gone, and the form is empty for the next.
    const taken = try shop.call(.POST, "/products", try shell.fmt(new, .{
        "d1", "\"name\":\"n\",\"price_cents\":0,\"inventory\":0",
    }));
    for (names) |name| try expect_signal(taken, name, "");
    for ([_][]const u8{ "name", "description", "price_cents", "inventory" }) |field| {
        try expect_signal(taken, field, "");
    }
    try expect_signal(taken, "message", "Product added.");
    // A product no page names is not one a page sends.
    const nameless = "{\"name\":\"n\",\"price_cents\":0,\"inventory\":0}";
    try shop.expect_refused(.POST, "/products", nameless);

    // A collection's one field.
    const collection = "{{\"id\":\"" ++ id_prefix ++ "c1\",\"name\":\"{s}\"}}";
    for ([_][2][]const u8{
        .{ "", name_missing },
        .{ name_most ++ "n", name_long },
        .{ "n\\u000b", name_control },
    }) |case| {
        const told = [_]Told{.{ .signal = "collection_name_error", .message = case[1] }};
        const body = try shell.fmt(collection, .{case[0]});
        try shop.expect_told(.POST, "/collections", body, &told, &.{});
    }
    const added = try shop.call(.POST, "/collections", try shell.fmt(collection, .{name_most}));
    try expect_signal(added, "collection_name_error", "");
    try expect_signal(added, "collection_name", "");
    try expect_signal(added, "message", "Collection added.");
}

/// An email and a code. The email is read with (`prefetch`) before it is
/// judged, whatever it holds.
fn input_login(shop: *const Shop) !void {
    const shell = shop.shell;
    const ask = "{{\"email\":\"{s}\"}}";
    const email_most = "e" ** 254;
    try shop.expect(.POST, "/login/request", try shell.fmt(ask, .{email_most}), "Code sent");
    for ([_][2][]const u8{
        .{ "", email_missing },
        .{ email_most ++ "e", email_long },
        .{ "e" ** 8_000, email_long },
        .{ "e\\u0000", email_control },
    }) |case| {
        const told = [_]Told{.{ .signal = "email_error", .message = case[1] }};
        try shop.expect_told(.POST, "/login/request", try shell.fmt(ask, .{case[0]}), &told, &.{});
        const verify = "{{\"email\":\"{s}\",\"code\":\"123456\"}}";
        const body = try shell.fmt(verify, .{case[0]});
        try shop.expect_told(.POST, "/login/verify", body, &told, &.{"code_error"});
    }
    const code_wrong = [_]Told{.{ .signal = "code_error", .message = "A code is six digits." }};
    for ([_][]const u8{ "", "12345", "12345a", "1234567" }) |code| {
        const body = try shell.fmt("{{\"email\":\"a@b.c\",\"code\":\"{s}\"}}", .{code});
        try shop.expect_told(.POST, "/login/verify", body, &code_wrong, &.{"email_error"});
    }
    try shop.expect_told(.POST, "/login/verify", "{}", &.{
        .{ .signal = "email_error", .message = email_missing },
        code_wrong[0],
    }, &.{});

    // Not a guess: a code that is no code is not counted, and one that
    // is wrong is told beside its field.
    try shop.expect(.POST, "/login/request", "{\"email\":\"t@b.c\"}", "Code sent");
    for (0..6) |_| {
        const typed = "{\"email\":\"t@b.c\",\"code\":\"12\"}";
        try shop.expect(.POST, "/login/verify", typed, "A code is six digits.");
    }
    const code = try project_tests.login_code_read(shell, shop.project, "t@b.c");
    const verify = "{{\"email\":\"t@b.c\",\"code\":\"{s}\"}}";
    var other = code;
    other[0] = if (code[0] == '9') '0' else code[0] + 1;
    const wrong = try shop.call(.POST, "/login/verify", try shell.fmt(verify, .{&other}));
    try expect_signal(wrong, "code_error", "Invalid code");
    try expect_signal(wrong, "message", "");
    const right = try shop.call(.POST, "/login/verify", try shell.fmt(verify, .{&code}));
    try expect_signal(right, "code_error", "");
    try expect_signal(right, "message", "Verified");
}

/// Quantities, of an order and of a transfer, and the email an order is
/// completed with.
fn input_quantity(shop: *const Shop, product: []const u8, order: []const u8) !void {
    const shell = shop.shell;
    const new = "{{\"id\":\"" ++ id_prefix ++ "b3\",\"items\":[{s}]}}";
    const told = [_]Told{.{ .signal = "quantity_error", .message = quantity_whole }};
    const transfer = try shell.fmt("/products/{s}/transfer-inventory/{s}", .{ product, product });
    for ([_][]const u8{ "0", "-1", "1.5", "null", "\"1\"", "1e400" }) |quantity| {
        const line = try shell.fmt("{{\"product_id\":\"{s}\",\"quantity\":{s}}}", .{
            product, quantity,
        });
        const alone = try shell.fmt(new, .{line});
        try shop.expect_told(.POST, "/orders", alone, &told, &.{"items_error"});
        // Beside a good line of the same product: added, they would pass.
        const both = try shell.fmt("{{\"product_id\":\"{s}\",\"quantity\":2}},{s}", .{
            product, line,
        });
        const added = try shell.fmt(new, .{both});
        try shop.expect_told(.POST, "/orders", added, &told, &.{"items_error"});
        const body = try shell.fmt("{{\"quantity\":{s}}}", .{quantity});
        try shop.expect_told(.POST, transfer, body, &told, &.{});
    }
    try shop.expect_told(.POST, "/orders", try shell.fmt(new, .{""}), &.{
        .{ .signal = "items_error", .message = "An order needs a product." },
    }, &.{"quantity_error"});
    try shop.expect(.GET, "/orders/" ++ id_prefix ++ "b3", null, "Order not found");
    try shop.expect_stock(product, 3);

    const complete = try shell.fmt("/orders/{s}/complete", .{order});
    for ([_][2][]const u8{ .{ "e" ** 255, email_long }, .{ "e\\u0000", email_control } }) |case| {
        const with_email = "{{\"result\":\"confirmed\",\"email\":\"{s}\"}}";
        const body = try shell.fmt(with_email, .{case[0]});
        const email = [_]Told{.{ .signal = "email_error", .message = case[1] }};
        try shop.expect_told(.POST, complete, body, &email, &.{});
    }
}

/// The longest address of an image reaches its worker and comes back
/// from it: the product shows the thumbnail. 3,000 bytes of JSON, its
/// quotes among them.
fn input_image(shop: *const Shop, product_path: []const u8) !void {
    const shell = shop.shell;
    const edit = "{{\"name\":\"Lamp\",\"price_cents\":100,\"inventory\":3,\"version\":{d}," ++
        "\"image_url\":\"{s}\"}}";
    const url_most = "u" ** 2998;
    const url_over = try shell.fmt(edit, .{ 2, url_most ++ "u" });
    try shop.expect_told(.PUT, product_path, url_over, &.{
        .{ .signal = "image_url_error", .message = "The address of the image is too long." },
    }, &product_signals);
    try shop.expect(.PUT, product_path, try shell.fmt(edit, .{ 2, url_most }), "Updated");
    try shop.dev.wait_until_body(.GET, product_path, "/thumb.jpg");
}

/// An order whose total JavaScript would not hold exactly is refused,
/// with nothing taken.
fn input_total(shop: *const Shop) !void {
    // `input_product` made it: $1,000,000 each, a billion in stock.
    const product = id_prefix ++ "d0";
    const order = id_prefix ++ "b2";
    const line = [_]Line{.{ .product = product, .quantity = 1_000_000_000 }};
    const body = try shop.order_body(order, &line);
    try shop.expect(.POST, "/orders", body, "The order's total is too large");
    try shop.expect_stock(product, 1_000_000_000);
    try shop.expect(.GET, "/orders/" ++ order, null, "Order not found");
}

/// The pages that list products and collections, holding as many as they
/// show, each with the longest name and a long description. And fifty
/// deleted products, first by id, hide none.
fn input_lists(shop: *const Shop) !void {
    const shell = shop.shell;
    // Three bytes each: the most a character of a name takes.
    const name = "\u{5B57}" ** 100;
    const description = "d" ** 7_000;
    const list_most = 50;
    for (0..list_most) |index| {
        const id = try shell.fmt("{x:0>32}", .{0x1000 + index});
        const body = try shell.fmt(
            "{{\"id\":\"{s}\",\"name\":\"{s}\",\"price_cents\":1,\"inventory\":1," ++
                "\"description\":\"{s}\"}}",
            .{ id, name, description },
        );
        try (try shop.dev.request(.POST, "/products", body)).expect_ok();
        const collection = try shell.fmt("{{\"id\":\"{s}\",\"name\":\"{s}\"}}", .{ id, name });
        try shop.expect(.POST, "/collections", collection, "Created");
        const gone = try shell.fmt("{x:0>32}", .{0x100 + index});
        try shop.product_create(gone, 1, 1);
        try shop.expect(.DELETE, try shell.fmt("/products/{s}", .{gone}), null, "Deleted");
    }
    const pages = [_]struct { path: []const u8, names_min: u32 }{
        // Three products and a collection made before these come first by
        // id.
        .{ .path = "/", .names_min = list_most - 3 + list_most - 1 },
        .{ .path = "/products", .names_min = list_most - 3 },
        .{ .path = "/products?q=%E5%AD%97", .names_min = list_most },
        .{ .path = "/collections", .names_min = list_most - 1 },
    };
    for (pages) |page| {
        const answer = try shop.dev.request(.GET, page.path, null);
        errdefer std.debug.print("{s}: {d} bytes\n", .{ page.path, answer.body.len });
        try answer.expect_ok();
        try std.testing.expect(std.mem.count(u8, answer.body, name) >= page.names_min);
        if (page.path.len > 1) continue;
        // The home page is live: with four long names more, and as many
        // orders as it shows, it is still one event of a stream.
        const names_more = 4 * 500;
        const orders = list_most * 220;
        try std.testing.expect(
            answer.body.len + names_more + orders <= http_response.stream_page_max,
        );
    }
}

test "example shop: in a browser, a message is beside its field and what was typed stays" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    var shop = try Shop.open(shell);
    defer shop.close();

    try shell.exec("node packages/client/test/shop_page.js {base}", .{
        .base = try shell.fmt("http://localhost:{d}", .{shop.dev.port}),
    });
}
