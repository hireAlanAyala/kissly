//! A packed file kept under an id. The page uploads it and sends its
//! name; the server says whether the name is a file of its own, and the
//! one kept before is deleted with the save.

const std = @import("std");
const t = @import("kissly");

pub const Status = enum { ok, not_a_file };

const FileRow = struct { file: []const u8 };
pub const Prefetch = struct { before: ?FileRow };

pub const Data = struct { file: []const u8, note: ?[]const u8 };

pub const Request = t.RequestContext(Data);
pub const Context = t.HandlerContext(Prefetch, Data, Status);

/// Room to read a body in: its text is copied here.
const body_memory = 4096;

// [route] .keep_file
// match POST /files/:id
pub fn route(params: t.RouteParams, body: []const u8) ?t.Message {
    var buffer: [body_memory]u8 = undefined;
    var memory = std.heap.FixedBufferAllocator.init(&buffer);
    const read = std.json.parseFromSliceLeaky(Data, memory.allocator(), body, .{
        .allocate = .alloc_always,
    }) catch return null;
    return t.Message.init(.keep_file, params.get("id"), read);
}

// [prefetch] .keep_file
pub fn prefetch(ctx: Request, storage: *t.Storage) t.Queries(Prefetch) {
    return .{ .before = storage.query(
        FileRow,
        "SELECT file FROM files WHERE id = ?1",
        .{ctx.id},
    ) };
}

// [handle] .keep_file
pub fn handle(ctx: Context, db: *t.Db) t.HandleResult {
    const file = ctx.packs.file orelse return .{ .status = .not_a_file };
    if (file.public or !std.mem.eql(u8, file.kind, "pdf")) return .{ .status = .not_a_file };
    if (ctx.prefetched.before) |before| {
        t.pack.delete(before.file, .{});
        // Once more changes nothing.
        t.pack.delete(before.file, .{});
        db.execute(
            "UPDATE files SET file = ?2 WHERE id = ?1",
            .{ ctx.id, file.name },
            .{ .rows = 1 },
        );
    } else {
        db.execute("INSERT INTO files (id, file) VALUES (?1, ?2)", .{ ctx.id, file.name }, .{});
    }
    return .{ .status = .ok };
}

// [render] .keep_file
pub fn render(ctx: Context, page: *t.Page) void {
    switch (ctx.status) {
        .ok => {
            const file = ctx.packs.file.?;
            if (ctx.data.note) |note| {
                page.pack(file.name, .{ .download = note });
            } else {
                page.pack(file.name, .{});
            }
            // A file is the whole answer.
            if (file.size == 0) page.sig(.{ .message = "Empty." });
        },
        .not_a_file => page.sig(.{ .message = "Choose a PDF." }),
    }
}
