//! Actions that are not of their shape: each is refused when it is
//! compiled, in words that name the action and the phase. `build.zig`
//! compiles this file once for each, and holds the compiler's error to
//! the words beside the mistake's name (`adapter_mistakes`).

const std = @import("std");
const adapter = @import("adapter");
const t = @import("kissly");
const app = @import("actions").actions;
const items = app.get_item;

const name = @import("mistake").name;

/// The app's reading action, whole but for what a mistake takes the place
/// of.
const Prefetch = @typeInfo(@TypeOf(items.render)).@"fn".params[0].type.?.handler_prefetch;
const Status = @typeInfo(@TypeOf(items.render)).@"fn".params[0].type.?.handler_status;
const Data = @typeInfo(@TypeOf(items.render)).@"fn".params[0].type.?.handler_data;
const Request = t.RequestContext(Data);

fn chosen(comptime phase: []const u8, comptime mistaken: []const u8) bool {
    return std.mem.eql(u8, name, phase ++ "_" ++ mistaken);
}

const actions = struct {
    pub const get_item = if (std.mem.eql(u8, name, "data_mutable"))
        mistakes.data_mutable
    else
        struct {
            pub const route = if (chosen("route", "shape"))
                mistakes.route_shape
            else if (chosen("route", "error"))
                mistakes.route_error
            else if (chosen("route", "operation"))
                mistakes.route_operation
            else
                items.route;
            pub const prefetch = if (chosen("prefetch", "row"))
                mistakes.prefetch_row
            else if (chosen("prefetch", "list_of_none"))
                mistakes.prefetch_list_of_none
            else if (chosen("prefetch", "sql_made"))
                mistakes.prefetch_sql_made
            else if (chosen("prefetch", "list_sql_made"))
                mistakes.prefetch_list_sql_made
            else if (chosen("prefetch", "anytype"))
                mistakes.prefetch_anytype
            else if (chosen("prefetch", "error"))
                mistakes.prefetch_error
            else
                items.prefetch;
            pub const handle = if (chosen("handle", "returns"))
                mistakes.handle_returns
            else if (chosen("handle", "error"))
                mistakes.handle_error
            else if (chosen("handle", "status"))
                mistakes.handle_status
            else if (chosen("handle", "status_unknown"))
                mistakes.handle_status_unknown
            else if (chosen("handle", "random"))
                mistakes.handle_random
            else if (chosen("handle", "note"))
                mistakes.handle_note
            else if (chosen("handle", "worker_name"))
                mistakes.handle_worker_name
            else if (chosen("handle", "worker_data"))
                mistakes.handle_worker_data
            else if (chosen("handle", "context_data"))
                mistakes.handle_context_data
            else if (chosen("handle", "context_row"))
                mistakes.handle_context_row
            else if (chosen("handle", "context_field"))
                mistakes.handle_context_field
            else if (chosen("handle", "context_pointer"))
                mistakes.handle_context_pointer
            else if (chosen("handle", "try"))
                mistakes.handle_try
            else if (chosen("handle", "sql_made"))
                mistakes.handle_sql_made
            else if (chosen("handle", "sql_made_helper"))
                mistakes.handle_sql_made_helper
            else if (chosen("handle", "rows_negative"))
                mistakes.handle_rows_type(-1).handle
            else if (chosen("handle", "rows_large"))
                mistakes.handle_rows_type(1 << 32).handle
            else if (chosen("handle", "rows_part"))
                mistakes.handle_rows_type(1.5).handle
            else if (chosen("handle", "rows_word"))
                mistakes.handle_rows_type(.all).handle
            else
                items.handle;
            pub const render = if (chosen("render", "page"))
                mistakes.render_page
            else if (chosen("render", "error"))
                mistakes.render_error
            else if (chosen("render", "markup"))
                mistakes.render_markup
            else if (chosen("render", "status"))
                mistakes.render_status
            else if (chosen("render", "plain"))
                mistakes.render_plain
            else if (chosen("render", "list_mutable"))
                mistakes.render_list_type([]mistakes.Row).render
            else if (chosen("render", "list_optional"))
                mistakes.render_list_type(?[]const mistakes.Row).render
            else if (chosen("render", "list_of_text"))
                mistakes.render_list_type([]const []const u8).render
            else if (chosen("render", "list"))
                mistakes.render_list_type([]const mistakes.Row).render
            else if (chosen("render", "column"))
                mistakes.render_column
            else if (chosen("render", "row_mutable"))
                mistakes.render_row_mutable
            else if (chosen("render", "key"))
                mistakes.render_key
            else
                items.render;
        };
    pub const add_note = app.add_note;
    pub const sign_in = app.sign_in;
    pub const list_notes = app.list_notes;
    pub const leap = app.leap;
    pub const start_job = app.start_job;
    pub const keep_file = app.keep_file;
    pub const count_words = if (chosen("worker", "returns"))
        struct {
            pub const worker = mistakes.worker_returns;
        }
    else if (chosen("worker", "sql_made"))
        struct {
            pub const worker = mistakes.worker_sql_made;
        }
    else if (chosen("worker", "list_sql_made"))
        struct {
            pub const worker = mistakes.worker_list_sql_made;
        }
    else
        app.count_words;
};

const mistakes = struct {
    // Named, for the words of the compiler to name them the same each time.
    const Row = struct { name: []const u8 };
    const StatusFewer = enum { ok };
    const PrefetchPlain = struct { item: u32 };
    const RowPointer = struct { at: *u32 };
    const PrefetchColumn = struct { item: ?RowPointer };
    const RowMutable = struct { name: []u8 };
    const PrefetchMutable = struct { item: ?RowMutable };
    /// Longer than the wire has room for.
    const PrefetchKey = @Type(.{ .@"struct" = .{
        .layout = .auto,
        .fields = &.{.{
            .name = "a" ** 256,
            .type = ?Row,
            .default_value_ptr = null,
            .is_comptime = false,
            .alignment = @alignOf(?Row),
        }},
        .decls = &.{},
        .is_tuple = false,
    } });

    /// An action whose data has text that a phase could write over.
    const data_mutable = struct {
        const DataMutable = struct { name: []u8 };
        const Given = t.HandlerContext(Prefetch, DataMutable, Status);

        pub const route = items.route;

        pub fn prefetch(
            ctx: t.RequestContext(DataMutable),
            storage: *t.Storage,
        ) t.Queries(Prefetch) {
            return .{ .item = storage.query(
                @typeInfo(@TypeOf(@as(Prefetch, undefined).item)).optional.child,
                "SELECT name, price_cents, weight, sold_out FROM items WHERE id = ?1",
                .{ctx.id},
            ) };
        }

        pub fn handle(ctx: Given, db: *t.Db) t.HandleResult {
            _ = db;
            ctx.data.name[0] = 'x';
            return .{ .status = .ok };
        }

        pub fn render(ctx: Given, page: *t.Page) void {
            page.sig(.{ .name = ctx.data.name });
        }
    };

    /// No body.
    fn route_shape(params: t.RouteParams) ?t.Message {
        _ = params;
        return null;
    }

    fn route_error(params: t.RouteParams, body: []const u8) error{Bad}!?t.Message {
        _ = params;
        _ = body;
        return error.Bad;
    }

    /// An action there is not.
    fn route_operation(params: t.RouteParams, body: []const u8) ?t.Message {
        _ = params;
        _ = body;
        return t.Message.init(.get_itme, null, Data{});
    }

    fn prefetch_error(ctx: Request, storage: *t.Storage) error{Bad}!t.Queries(Prefetch) {
        _ = ctx;
        _ = storage;
        return error.Bad;
    }

    const Handled = t.HandlerContext(Prefetch, Data, Status);

    fn handle_error(ctx: Handled, db: *t.Db) error{Bad}!t.HandleResult {
        _ = ctx;
        _ = db;
        return error.Bad;
    }

    /// `ok` is written too.
    fn handle_status(ctx: Handled, db: *t.Db) t.HandleResult {
        _ = ctx;
        _ = db;
        return .{};
    }

    /// A status no action answers.
    fn handle_status_unknown(ctx: Handled, db: *t.Db) t.HandleResult {
        _ = ctx;
        _ = db;
        return .{ .status = .gone };
    }

    /// Something the operation's randomness does not have.
    fn handle_random(ctx: Handled, db: *t.Db) t.HandleResult {
        _ = db;
        _ = ctx.random.uuid("item");
        return .{ .status = .ok };
    }

    /// A worker the project has not: a name misspelt.
    fn handle_worker_name(ctx: Handled, db: *t.Db) t.HandleResult {
        _ = db;
        t.worker.count_wrods(ctx.id, .{ .text = "a" });
        return .{ .status = .ok };
    }

    /// Data that is not the worker's.
    fn handle_worker_data(ctx: Handled, db: *t.Db) t.HandleResult {
        _ = db;
        t.worker.count_words(ctx.id, .{ .words = 3 });
        return .{ .status = .ok };
    }

    /// A worker that returns what it found: it names an action.
    fn worker_returns(ctx: t.WorkerContext(Data), db: *t.ReadDb) u32 {
        _ = ctx;
        _ = db;
        return 3;
    }

    /// A field of its own in what the handle returns.
    fn handle_note(ctx: Handled, db: *t.Db) t.HandleResult {
        _ = ctx;
        _ = db;
        return .{ .status = .ok, .note = 1 };
    }

    // Something for the render, left on the context: each phase is given
    // what the request, the rows and Kissly say, and nothing a phase
    // before it wrote.

    fn handle_context_data(ctx: Handled, db: *t.Db) t.HandleResult {
        _ = db;
        ctx.data = .{};
        return .{ .status = .ok };
    }

    fn handle_context_row(ctx: Handled, db: *t.Db) t.HandleResult {
        _ = db;
        ctx.prefetched.item.?.name = "another";
        return .{ .status = .ok };
    }

    fn handle_context_field(ctx: Handled, db: *t.Db) t.HandleResult {
        _ = db;
        ctx.note = 1;
        return .{ .status = .ok };
    }

    fn handle_context_pointer(ctx: *Handled, db: *t.Db) t.HandleResult {
        _ = db;
        ctx.prefetched.item = null;
        return .{ .status = .ok };
    }

    /// Of its shape, with a `try` in it.
    fn handle_try(ctx: Handled, db: *t.Db) t.HandleResult {
        _ = ctx;
        _ = db;
        _ = try std.fmt.parseInt(u8, "1", 10);
        return .{ .status = .ok };
    }

    /// A write that says it changes `rows`.
    fn handle_rows_type(comptime rows: anytype) type {
        return struct {
            fn handle(ctx: Handled, db: *t.Db) t.HandleResult {
                _ = ctx;
                db.execute("DELETE FROM items", .{}, .{ .rows = rows });
                return .{ .status = .ok };
            }
        };
    }

    fn render_error(ctx: Handled, page: *t.Page) error{Bad}!void {
        _ = ctx;
        _ = page;
        return error.Bad;
    }

    /// The markup returned, and no page.
    fn render_markup(ctx: Handled) []const u8 {
        _ = ctx;
        return "";
    }

    /// Another row than the field's.
    fn prefetch_row(ctx: Request, storage: *t.Storage) t.Queries(Prefetch) {
        return .{ .item = storage.query(Row, "SELECT name FROM items WHERE id = ?1", .{ctx.id}) };
    }

    /// A list with room for nothing.
    fn prefetch_list_of_none(ctx: Request, storage: *t.Storage) t.Queries(Prefetch) {
        _ = storage.query_all(Row, 0, "SELECT name FROM items", .{});
        return items.prefetch(ctx, storage);
    }

    // SQL with a visitor's text in it, in each call that takes SQL. What a
    // visitor types is data: of the request, and of the run a worker is given.

    fn sql_made(typed: []const u8) []const u8 {
        const Kept = struct {
            var buffer: [256]u8 = undefined;
        };
        return std.fmt.bufPrint(
            &Kept.buffer,
            "SELECT name FROM items WHERE name = '{s}'",
            .{typed},
        ) catch "";
    }

    fn prefetch_sql_made(ctx: Request, storage: *t.Storage) t.Queries(Prefetch) {
        const Asked = @typeInfo(@FieldType(Prefetch, "item")).optional.child;
        return .{ .item = storage.query(Asked, sql_made(ctx.action), .{}) };
    }

    fn prefetch_list_sql_made(ctx: Request, storage: *t.Storage) t.Queries(Prefetch) {
        _ = storage.query_all(Row, 9, sql_made(ctx.action), .{});
        return items.prefetch(ctx, storage);
    }

    fn handle_sql_made(ctx: Handled, db: *t.Db) t.HandleResult {
        db.execute(sql_made(ctx.action), .{}, .{});
        return .{ .status = .ok };
    }

    /// Through a helper, whose SQL is not `comptime`: the text given is known,
    /// and the helper could be given any.
    fn handle_sql_made_helper(ctx: Handled, db: *t.Db) t.HandleResult {
        _ = ctx;
        write_any(db, "DELETE FROM items WHERE id = ''");
        return .{ .status = .ok };
    }

    fn write_any(db: *t.Db, sql: []const u8) void {
        db.execute(sql, .{}, .{ .rows = .any });
    }

    const WorkerData = @typeInfo(@TypeOf(app.count_words.worker)).@"fn".params[0].type.?
        .worker_data;

    fn worker_sql_made(ctx: t.WorkerContext(WorkerData), db: *t.ReadDb) !void {
        _ = db.query(Row, sql_made(ctx.data.text), .{});
    }

    fn worker_list_sql_made(ctx: t.WorkerContext(WorkerData), db: *t.ReadDb) !void {
        _ = db.query_all(Row, 9, sql_made(ctx.data.text), .{});
    }

    fn prefetch_anytype(ctx: Request, storage: anytype) t.Queries(Prefetch) {
        _ = ctx;
        _ = storage;
        unreachable;
    }

    /// The status alone.
    fn handle_returns(ctx: t.HandlerContext(Prefetch, Data, Status), db: *t.Db) Status {
        _ = ctx;
        _ = db;
        return .ok;
    }

    /// Given the page, and returning markup too.
    fn render_page(
        ctx: t.HandlerContext(Prefetch, Data, Status),
        page: *t.Page,
    ) []const u8 {
        _ = ctx;
        _ = page;
        return "";
    }

    /// Without a status the handle answers.
    fn render_status(
        ctx: t.HandlerContext(Prefetch, Data, StatusFewer),
        page: *t.Page,
    ) void {
        _ = ctx;
        _ = page;
    }

    /// A field of the prefetch that is no read.
    fn render_plain(
        ctx: t.HandlerContext(PrefetchPlain, Data, Status),
        page: *t.Page,
    ) void {
        _ = ctx;
        _ = page;
    }

    /// A field that is `List`. As a list of rows it is a read, and not
    /// the one the prefetch returns.
    fn render_list_type(comptime List: type) type {
        const PrefetchList = struct { item: List };
        return struct {
            fn render(ctx: t.HandlerContext(PrefetchList, Data, Status), page: *t.Page) void {
                _ = ctx;
                _ = page;
            }
        };
    }

    /// A read whose name does not fit.
    fn render_key(
        ctx: t.HandlerContext(PrefetchKey, Data, Status),
        page: *t.Page,
    ) void {
        _ = ctx;
        _ = page;
    }

    /// Text in a row that a phase could write over.
    fn render_row_mutable(
        ctx: t.HandlerContext(PrefetchMutable, Data, Status),
        page: *t.Page,
    ) void {
        _ = ctx;
        _ = page;
    }

    /// A row with a field no column gives.
    fn render_column(
        ctx: t.HandlerContext(PrefetchColumn, Data, Status),
        page: *t.Page,
    ) void {
        _ = ctx;
        _ = page;
    }
};

export fn adapter_compiled() void {
    var out: [256 * 1024]u8 = undefined;
    _ = adapter.AdapterType(actions).answer("", 1, "", &out);
    // No CALL runs a worker, so nothing above compiles the code of one.
    _ = &actions.count_words.worker;
}
