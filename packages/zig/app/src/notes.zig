//! The visitor's notes: a new one, refused when there are too many.

const std = @import("std");
const t = @import("kissly");

pub const Status = enum { ok, name_missing, too_many };

/// The most notes a visitor keeps.
const notes_max = 3;
/// The longest name, in bytes: a longer one is no request.
const name_max = 100;
/// Room to read a body in: its text is copied here.
const body_memory = 4096;

const NoteRow = struct { id: u128, name: []const u8 };

pub const Notes = struct {
    /// One more than may be kept is read, to tell a full list by.
    notes: []const NoteRow,
};

pub const Data = struct { name: []const u8, pinned: bool, parent: ?u128 };

pub const Request = t.RequestContext(Data);
pub const Context = t.HandlerContext(Notes, Data, Status);

// [route] .add_note
// match POST /notes
// query pinned
pub fn route(params: t.RouteParams, body: []const u8) ?t.Message {
    var buffer: [body_memory]u8 = undefined;
    var memory = std.heap.FixedBufferAllocator.init(&buffer);
    const Body = struct { name: []u8 };
    const read = std.json.parseFromSliceLeaky(Body, memory.allocator(), body, .{
        .allocate = .alloc_always,
        .ignore_unknown_fields = true,
        .duplicate_field_behavior = .use_last,
    }) catch return null;
    if (read.name.len > name_max) return null;
    // Pasted text can carry a control character, which no page may hold.
    for (read.name) |*char| {
        if (std.ascii.isControl(char.*)) char.* = ' ';
    }
    return t.Message.init(.add_note, null, Data{
        .name = read.name,
        .pinned = params.get("pinned") != null,
        .parent = null,
    });
}

// [prefetch] .add_note
pub fn prefetch(ctx: Request, storage: *t.Storage) t.Queries(Notes) {
    return .{
        .notes = storage.query_all(
            NoteRow,
            // One more than may be kept is read, to tell a full list by.
            notes_max + 1,
            "SELECT id, name FROM notes WHERE visitor = ?1 ORDER BY added_at LIMIT 4",
            .{ctx.visitor},
        ),
    };
}

// [handle] .add_note
pub fn handle(ctx: Context, db: *t.Db) t.HandleResult {
    if (ctx.data.name.len == 0) return .{ .status = .name_missing };
    if (ctx.prefetched.notes.len >= notes_max) return .{ .status = .too_many };
    db.execute(
        "INSERT INTO notes (id, visitor, name, pinned, parent, added_at) " ++
            "VALUES (?1, ?2, ?3, ?4, ?5, ?6)",
        .{
            ctx.random.id("note"), ctx.visitor,     ctx.data.name,
            ctx.data.pinned,       ctx.data.parent, ctx.now,
        },
        .{},
    );
    return .{ .status = .ok };
}

// [render] .add_note
pub fn render(ctx: Context, page: *t.Page) void {
    switch (ctx.status) {
        .ok => {
            page.html("<li>New</li>", .{ .append = "#notes" });
            page.sig(.{ .message = ctx.data.name, .kept = ctx.prefetched.notes.len + 1 });
        },
        .name_missing => page.sig(.{ .message = "A note needs a name." }),
        .too_many => page.sig(.{ .message = "There is no room for another note." }),
    }
}
