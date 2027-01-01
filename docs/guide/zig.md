# How do I write an action in Zig?

Zig is working, not official: every command runs, and things are missing (the
last table). The program of your actions needs no Node.js and no package, and
`kissly` brings the compiler, Zig 0.14.1.

```
kissly new --zig myapp
cd myapp
kissly dev
```

An action, the order its functions run in, `schema.sql`, `migrations/`,
`tests/*.test` and the code in a page are what they are in TypeScript. So read
[the first feature](start.md) for what they mean, and this page for how they are
written. A project is in one language.

## The action

`src/add_vote.zig`: a person votes for an item, once. The comment above each
function is code.

```zig
const std = @import("std");
const t = @import("kissly");

pub const Status = enum { ok, already_voted, not_found };

const ItemRow = struct { name: []const u8 };
const VoteRow = struct { item_id: u128 };

pub const Prefetch = struct { item: ?ItemRow, vote: ?VoteRow };
pub const Data = struct {};

pub const Request = t.RequestContext(Data);
pub const Context = t.HandlerContext(Prefetch, Data, Status);

// [route] .add_vote
// match POST /items/:id/votes
pub fn route(params: t.RouteParams, _: []const u8) ?t.Message {
    return t.Message.init(.add_vote, params.get("id"), Data{});
}

// [prefetch] .add_vote
pub fn prefetch(ctx: Request, storage: *t.Storage) t.Queries(Prefetch) {
    return .{
        .item = storage.query(ItemRow, "SELECT name FROM items WHERE id = ?1", .{ctx.id}),
        .vote = storage.query(
            VoteRow,
            "SELECT item_id FROM votes WHERE item_id = ?1 AND visitor = ?2",
            .{ ctx.id, ctx.visitor },
        ),
    };
}

// [handle] .add_vote
pub fn handle(ctx: Context, db: *t.Db) t.HandleResult {
    if (ctx.prefetched.item == null) return .{ .status = .not_found };
    if (ctx.prefetched.vote != null) return .{ .status = .already_voted };
    db.execute(
        "INSERT INTO votes (item_id, visitor) VALUES (?1, ?2)",
        .{ ctx.id, ctx.visitor },
        .{},
    );
    return .{ .status = .ok };
}

// [render] .add_vote
pub fn render(ctx: Context, page: *t.Page) void {
    var buffer: [t.page_max]u8 = undefined;
    const message = switch (ctx.status) {
        .ok => std.fmt.bufPrint(
            &buffer,
            "You voted for {s}.",
            .{ctx.prefetched.item.?.name},
        ) catch "You voted.",
        .already_voted => std.fmt.bufPrint(
            &buffer,
            "You have already voted for {s}.",
            .{ctx.prefetched.item.?.name},
        ) catch "You have already voted.",
        .not_found => "That item is not there any more.",
    };
    page.sig(.{ .message = message });
}
```

- **The types at the top say what the action has**: its statuses, the rows it
  reads, and the data its route gives. Write all of them, empty ones too.
- **All four functions are written.** A handle that decides nothing is
  `pub fn handle(_: Context, _: *t.Db) t.HandleResult { return .{ .status = .ok }; }`.
- **None of them returns an error**, and `try` in one does not compile. A function
  it calls may return one, and the `catch` says what happens then.
- **Everything of Kissly is behind `t.`**. The rest is Zig's own: `std.json`,
  `std.fmt`, `std.debug.assert`, your own files beside the action.

## Reading and writing

| You write | It is |
|---|---|
| `item: ?ItemRow`, with `storage.query(ItemRow, sql, .{ctx.id})` | One row, or null |
| `items: []const ItemRow`, with `storage.query_all(ItemRow, 50, sql, .{})` | A list of at most 50, maybe empty. The SQL has the same `LIMIT 50` |
| `const ItemRow = struct { id: u128, name: []const u8 }` | A field for each column, by its name. `?` for one that may be NULL |
| `db.execute(sql, .{ ctx.id }, .{})` | An INSERT of one row |
| `db.execute(sql, .{ ctx.id }, .{ .rows = 1 })` | Any other write, and how many rows it changes. Another number saves nothing |
| `.{ .rows = .any }` | A write that may rightly change any number |

`ctx.id` is `?u128`, null when the route gave none. `ctx.visitor` is a `u128`,
and `ctx.now` the time in milliseconds. Rows and their text are gone when the
request is answered: keep nothing in a `var` outside the functions.

| A handle returns | It does |
|---|---|
| `.{ .status = .not_found }` | Refuses: a status that is not `.ok` loses the writes |
| `.{ .status = .declined, .keep = true }` | Says no, and keeps them |
| `.{ .status = .ok, .session = .{ .sign_in = user } }` | Signs a person in. `.sign_out`, `.{ .revoke = user }`: [sessions](sessions.md) |

`prefetch` may run twice for one request. Do not decide in it, or read a clock.

## The request's body

A route is given the body's bytes and reads them with `std.json`, in a buffer of
its own. Null turns the request away.

```zig
// [route] .create_item
// match POST /items/:id
pub fn route(params: t.RouteParams, body: []const u8) ?t.Message {
    var buffer: [body_memory]u8 = undefined;
    var memory = std.heap.FixedBufferAllocator.init(&buffer);
    const Body = struct { name: ?[]u8 = null };
    const sent = std.json.parseFromSliceLeaky(Body, memory.allocator(), body, .{
        .allocate = .alloc_always,
        .ignore_unknown_fields = true,
    }) catch return null;
    const name: []u8 = sent.name orelse &.{};
    // Pasted text can carry a control character, which no page may hold.
    for (name) |*char| {
        if (std.ascii.isControl(char.*)) char.* = ' ';
    }
    return t.Message.init(.create_item, params.get("id"), Data{
        .name = std.mem.trim(u8, name, " "),
    });
}
```

## The page

A render puts its text together in a buffer, and gives it to the page.
`t.page_max` is the most a page holds.

```zig
// [render] .list_items
pub fn render(ctx: Context, page: *t.Page) void {
    var buffer: [t.page_max]u8 = undefined;
    const markup = document_write(&buffer, ctx.prefetched.items) catch {
        page.html("<p>The items could not be shown.</p>", .{});
        return;
    };
    page.html(markup, .{});
}

/// The whole page, in `buffer`. An error is a page that does not fit.
fn document_write(buffer: []u8, items: []const ItemRow) ![]const u8 {
    var stream = std.io.fixedBufferStream(buffer);
    const writer = stream.writer();
    try writer.writeAll(document_start);
    try items_write(writer, null, items);
    try writer.writeAll("\n</body>\n</html>");
    return stream.getWritten();
}
```

- The page's own code is in it as in any other: `<script type="kissly">`,
  `{{name}}`, `onclick="vote(this)"`. Text given to `writeAll` is as
  you wrote it, with no brace written twice.
- `print` is for the parts with values, and there a brace of the page's is written
  `{{` and `}}`.
- `page.sig(.{ .message = "Saved." })` sets signals, and `page.html(list, .{})`
  puts a piece in place by its id, as [after a write](after-a-write.md) says.
- An id is a `u128`. In a signal it becomes its text by itself. In markup it is
  `{x:0>32}`.

## When something is wrong

- **The build refuses it**: Kissly's own errors, and the Zig compiler's.
- **`assert`, an index past the end, `unreachable`**: the process ends, nothing of
  the action is saved, and a new process answers the next request. The stack is in
  `dev`'s output, and `kissly replay <reference>` shows it again.
- **A value Kissly cannot take**, such as a parameter that is null where there is
  none: that request fails, by name, and the process goes on.

`kissly check` plays `tests/*.test` as [testing](testing.md) says. A plain
function's own test is a `test` in its file, and `.framework` names the command:
`unit_tests = zig test src/price.zig`.

## Not there yet

<!-- Workers, crons and packed files in Zig: their section goes here. -->

| Missing | Until then |
|---|---|
| Workers and crons | A project that needs one is written in TypeScript |
| Packed files | The same |
| In `audit.txt`, the asserts, and SQL that a helper makes | A test for each rule |
| A package of somebody else's | Its source, in your `src/` |
