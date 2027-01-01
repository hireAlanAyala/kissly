//! The examples of the kinds of a Rust file alone
//! (`build_diagnostic_rust.zig`, `texts_own`), for the guide's page and the
//! golden file of `build_diagnostic_examples.zig`.

const diagnostic = @import("build_diagnostic.zig");
const product = @import("product.zig");
const words = @import("build_diagnostic_rust.zig");
const Example = @import("build_diagnostic_examples.zig").Example;

const prelude = "use " ++ product.package ++ "::prelude::*;";
const path = "src/orders.rs";
const handle = "// [handle] .place_order\n";
const prefetch = "// [prefetch] .place_order\n" ++
    "pub fn prefetch(ctx: &PrefetchCtx<NewOrder>, db: &mut PrefetchDb) -> Prefetched {\n";

pub fn example(kind: diagnostic.Kind) ?Example {
    return switch (kind) {
        .rust_beside_language => .{
            .path = path,
            .source = "// [route] .get_stock\n// match GET /stock/:id\n",
            .at = "[route] .get_stock",
            .in = "[route] .get_stock",
            .related = .{
                .path = "src/list.ts",
                .source = "// [route] .get_order\n// match GET /orders/:id\n",
                .at = "[route] .get_order",
            },
        },
        .rust_file_name => .{
            .path = "src/charge-card.rs",
            .source = prelude ++ "\n",
            .at = prelude,
            .name = "charge-card",
        },
        .rust_lifecycles_apart => .{
            .path = "src/order_page.rs",
            .source = "// [render] .place_order\n",
            .at = "[render] .place_order",
            .in = "[render] .place_order",
            .related = .{ .path = path, .source = handle, .at = "[handle] .place_order" },
        },
        .rust_context_unread => .{
            .path = path,
            .source = handle ++ "pub fn handle(ctx: &Ctx, db: &mut WriteDb) -> Status {\n",
            .at = "&Ctx",
            .in = "[handle] .place_order",
            .name = words.context_handle,
        },
        .rust_data_unread => .{
            .path = path,
            .source = handle ++
                "pub fn handle(ctx: &HandleCtx<(String, i64), Prefetched>, db: &mut WriteDb) " ++
                "-> Status {\n",
            .at = "(String, i64)",
            .in = "[handle] .place_order",
        },
        .rust_cron_data => .{
            .path = path,
            .source = "// [cron] .send_reminders\n// every 1h\n\n// [handle] .send_reminders\n" ++
                "pub fn handle(ctx: &HandleCtx<Due, Prefetched>, db: &mut WriteDb) -> Status {\n",
            .at = "Due",
            .in = "[handle] .send_reminders",
        },
        .rust_prefetched_other => .{
            .path = path,
            .source = prefetch ++ "}\n\n" ++ handle ++
                "pub fn handle(ctx: &HandleCtx<NewOrder, Rows>, db: &mut WriteDb) -> Status {\n",
            .at = "Rows",
            .in = "[handle] .place_order",
            .related = .{ .at = "[prefetch] .place_order" },
        },
        .rust_status_unread => .{
            .path = path,
            .source = "pub enum Status { Ok, SoldOut(i64) }\n\n" ++ handle ++
                "pub fn handle(ctx: &HandleCtx<NewOrder, Prefetched>, db: &mut WriteDb) " ++
                "-> Status {\n",
            .at = "Status",
            .after = "-> ",
            .in = "[handle] .place_order",
        },
        .rust_prefetch_body => .{
            .path = path,
            .source = prefetch ++ "    orders_read(ctx, db)\n}\n",
            .at = "orders_read(ctx, db)",
            .in = "[prefetch] .place_order",
        },
        .rust_row_unread => .{
            .path = path,
            .source = "struct Row(Id);\n\n" ++
                "pub struct Prefetched { order: Option<Row> }\n\n" ++ prefetch,
            .at = "Option<Row>",
            .in = "[prefetch] .place_order",
        },
        .rust_parameters_unread => .{
            .path = path,
            .source = prefetch ++
                "    Prefetched { order: db.query(\"SELECT id FROM orders WHERE id = ?1\", " ++
                "&given) }\n",
            .at = "&given",
            .in = "[prefetch] .place_order",
        },
        .rust_struct_use_form => .{
            .path = path,
            .source = "use crate::list_items::ItemRow as Row;\n\n" ++
                "pub struct Prefetched { order: Option<Row> }\n\n" ++ prefetch,
            .at = "crate::list_items::ItemRow as Row",
            .in = "[prefetch] .place_order",
            .name = "`as` gives it another name",
            .related = .{ .at = "Row", .after = "Option<" },
        },
        .rust_struct_use_unread => .{
            .path = path,
            .source = "use crate::list_items::ItemRow;\n\n" ++
                "pub struct Prefetched { order: Option<ItemRow> }\n\n" ++ prefetch,
            .at = "crate::list_items::ItemRow",
            .in = "[prefetch] .place_order",
            .name = "there is no `src/list_items.rs`",
            .related = .{ .at = "ItemRow", .after = "Option<" },
        },
        else => null,
    };
}
