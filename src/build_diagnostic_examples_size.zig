//! The examples of the kinds of a project past a limit of its size
//! (`build_diagnostic_size.zig`), for `build_diagnostic_examples.zig`:
//! the end of the code that passes the limit, not all of it. Each limit
//! is passed by a whole project in `annotation_size_test.zig`.

const std = @import("std");
const assert = std.debug.assert;
const examples = @import("build_diagnostic_examples.zig");
const diagnostic = @import("build_diagnostic.zig");
const protocol = @import("framework/protocol.zig");

const Example = examples.Example;
const Kind = diagnostic.Kind;

const ts = "src/orders.ts";
const handle = "// [handle] .place_order\nexport function handle(ctx, db) {\n";
const pattern_long = "/orders/" ++ "a" ** (protocol.route_pattern_max - 7);
const key_long = "b" ** (protocol.prefetch_key_max + 1);
const worker_long = "send_" ++ "c" ** (protocol.worker_name_max - 4);

comptime {
    assert(pattern_long.len == protocol.route_pattern_max + 1);
    assert(worker_long.len == protocol.worker_name_max + 1);
}

pub fn example(kind: Kind) ?Example {
    return switch (kind) {
        .actions_too_many => .{
            .path = ts,
            .source = "// [route] .place_order\n// match POST /orders/:id\n",
            .at = "[route] .place_order",
            .in = "[route] .place_order",
            .name = "place_order",
        },
        .statuses_too_many => .{
            .path = ts,
            .source = handle ++ "  return \"gift_wrap_unavailable\";\n",
            .at = "gift_wrap_unavailable",
            .in = "[handle] .place_order",
            .name = "gift_wrap_unavailable",
        },
        .action_statuses_too_many => .{
            .path = ts,
            .source = handle ++ "  return \"gift_wrap_unavailable\";\n",
            .at = "gift_wrap_unavailable",
            .in = "[handle] .place_order",
        },
        .workers_too_many => .{
            .path = ts,
            .source = "// [worker] .send_receipt\n// timeout 30s\n// failed .receipt_failed\n",
            .at = "[worker] .send_receipt",
            .in = "[worker] .send_receipt",
        },
        .cron_queries_too_many => .{
            .path = ts,
            .source = "// [prefetch] .purge_carts\nexport function prefetch(ctx, db) {\n",
            .at = "[prefetch] .purge_carts",
            .in = "[prefetch] .purge_carts",
        },
        .worker_name_too_long => .{
            .path = ts,
            .source = "// [worker] ." ++ worker_long ++ "\n// timeout 30s\n",
            .at = "[worker] ." ++ worker_long,
            .in = "[worker] ." ++ worker_long,
        },
        .worker_actions_too_many => .{
            .path = ts,
            .source = "// [worker] .charge_payment\nexport async function run(ctx, db) {\n" ++
                "  action.payment_disputed(ctx.id, {});\n",
            .at = "payment_disputed",
            .in = "[worker] .charge_payment",
            .name = "payment_disputed",
        },
        .route_pattern_too_long => .{
            .path = ts,
            .source = "// [route] .place_order\n// match POST " ++ pattern_long ++ "\n",
            .at = pattern_long,
            .in = "[route] .place_order",
        },
        .route_parameters_too_many => .{
            .path = ts,
            .source = "// [route] .move_item\n// match POST /:shop/:list/:id/:from/:to\n",
            .at = "/:shop/:list/:id/:from/:to",
            .in = "[route] .move_item",
        },
        .query_too_many => .{
            .path = ts,
            .source = "// match GET /shops/:id\n// query a\n// query b\n// query c\n// query d\n",
            .at = "// query d",
            .in = "",
        },
        .prefetch_name_too_long => .{
            .path = ts,
            .source = "export function prefetch(ctx, db) {\n  return {\n    " ++ key_long ++
                ": db.queryAll(\"SELECT id FROM orders LIMIT 50\"),\n",
            .at = key_long,
            .in = "",
        },
        .prefetch_name_twice => .{
            .path = ts,
            .source = "export function prefetch(ctx, db) {\n  return {\n" ++
                "    order: db.query(\"SELECT id FROM orders WHERE id = ?1\", [ctx.id]),\n" ++
                "    order: db.queryAll(\"SELECT id FROM lines LIMIT 50\"),\n",
            .at = "order: db.queryAll",
            .in = "",
        },
        else => null,
    };
}
