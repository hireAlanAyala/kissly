//! A visitor's contract: a private PDF, kept, shown to them, and removed.
//! A worker reads it from the store and keeps its first half, for anybody.

const std = @import("std");
const t = @import("kissly");

pub const Status = enum { ok, not_a_pdf };

const FileRow = struct { visitor: u128, file: []const u8, small: []const u8 };
pub const Prefetch = struct { kept: ?FileRow };
pub const Data = struct { file: []const u8 };

pub const Request = t.RequestContext(Data);
pub const Context = t.HandlerContext(Prefetch, Data, Status);

const kept_sql = "SELECT visitor, file, small FROM files WHERE id = ?1";

// [route] .add_file
// match POST /files/:id
pub fn route(params: t.RouteParams, body: []const u8) ?t.Message {
    var buffer: [1024]u8 = undefined;
    var memory = std.heap.FixedBufferAllocator.init(&buffer);
    const read = std.json.parseFromSliceLeaky(Data, memory.allocator(), body, .{
        .allocate = .alloc_always,
    }) catch return null;
    return t.Message.init(.add_file, params.get("id"), read);
}

// [prefetch] .add_file
pub fn prefetch(ctx: Request, storage: *t.Storage) t.Queries(Prefetch) {
    return .{ .kept = storage.query(FileRow, kept_sql, .{ctx.id}) };
}

// [handle] .add_file
pub fn handle(ctx: Context, db: *t.Db) t.HandleResult {
    const file = ctx.packs.file orelse return .{ .status = .not_a_pdf };
    if (file.public or !std.mem.eql(u8, file.kind, "pdf")) return .{ .status = .not_a_pdf };
    if (ctx.prefetched.kept != null) return .{ .status = .ok };
    db.execute(
        "INSERT INTO files (id, visitor, file) VALUES (?1, ?2, ?3)",
        .{ ctx.id, ctx.visitor, file.name },
        .{},
    );
    t.worker.copy_file(ctx.id, .{ .file = file.name });
    return .{ .status = .ok };
}

pub const Work = struct { file: []const u8 };

// [worker] .copy_file
// timeout 30s
// failed .copy_failed
pub fn copy_file(ctx: t.WorkerContext(Work), _: *t.ReadDb) !void {
    const whole = t.unpack(ctx.data.file, .{});
    const small = t.pack(whole[0 .. whole.len / 2], .{ .type = "text/plain", .public = true });
    t.action.file_copied(ctx.id, .{ .small = small });
}

pub const Copied = struct { small: []const u8 };
pub const CopiedRequest = t.RequestContext(Copied);
pub const CopiedContext = t.HandlerContext(Prefetch, Copied, Status);

// [prefetch] .file_copied
pub fn copied_prefetch(ctx: CopiedRequest, storage: *t.Storage) t.Queries(Prefetch) {
    return .{ .kept = storage.query(FileRow, kept_sql, .{ctx.id}) };
}

// [handle] .file_copied
pub fn copied_handle(ctx: CopiedContext, db: *t.Db) t.HandleResult {
    const small = ctx.packs.small orelse return .{ .status = .not_a_pdf };
    db.execute(
        "UPDATE files SET small = ?2 WHERE id = ?1",
        .{ ctx.id, small.name },
        .{ .rows = 1 },
    );
    return .{ .status = .ok };
}

pub const Failed = struct { reason: []const u8 };
pub const FailedRequest = t.RequestContext(Failed);
pub const FailedContext = t.HandlerContext(Prefetch, Failed, Status);

// [prefetch] .copy_failed
pub fn failed_prefetch(ctx: FailedRequest, storage: *t.Storage) t.Queries(Prefetch) {
    return .{ .kept = storage.query(FileRow, kept_sql, .{ctx.id}) };
}

// [handle] .copy_failed
pub fn failed_handle(ctx: FailedContext, db: *t.Db) t.HandleResult {
    db.execute(
        "UPDATE files SET failed = ?2 WHERE id = ?1",
        .{ ctx.id, ctx.data.reason },
        .{ .rows = 1 },
    );
    return .{ .status = .ok };
}

// [render] .add_file
pub fn render(ctx: Context, page: *t.Page) void {
    switch (ctx.status) {
        .ok => page.html("<p id=\"file\">kept</p>", .{}),
        .not_a_pdf => page.html("<p id=\"file\">not a pdf</p>", .{}),
    }
}

pub const ShownStatus = enum { ok, not_found };
pub const ShownData = struct {};
pub const ShownRequest = t.RequestContext(ShownData);
pub const ShownContext = t.HandlerContext(Prefetch, ShownData, ShownStatus);

// [route] .get_file
// match GET /files/:id
pub fn shown_route(params: t.RouteParams, _: []const u8) ?t.Message {
    return t.Message.init(.get_file, params.get("id"), ShownData{});
}

// [prefetch] .get_file
pub fn shown_prefetch(ctx: ShownRequest, storage: *t.Storage) t.Queries(Prefetch) {
    return .{ .kept = storage.query(FileRow, kept_sql, .{ctx.id}) };
}

// [handle] .get_file
pub fn shown_handle(ctx: ShownContext, _: *t.Db) t.HandleResult {
    const kept = ctx.prefetched.kept orelse return .{ .status = .not_found };
    if (kept.visitor != ctx.visitor) return .{ .status = .not_found };
    return .{ .status = .ok };
}

// [render] .get_file
pub fn shown_render(ctx: ShownContext, page: *t.Page) void {
    switch (ctx.status) {
        .ok => page.pack(ctx.prefetched.kept.?.file, .{ .download = "contract.pdf" }),
        .not_found => page.html("<!DOCTYPE html><title>None</title><p>No such file.</p>", .{}),
    }
}

// [route] .remove_file
// match DELETE /files/:id
pub fn removed_route(params: t.RouteParams, _: []const u8) ?t.Message {
    return t.Message.init(.remove_file, params.get("id"), ShownData{});
}

// [prefetch] .remove_file
pub fn removed_prefetch(ctx: ShownRequest, storage: *t.Storage) t.Queries(Prefetch) {
    return .{ .kept = storage.query(FileRow, kept_sql, .{ctx.id}) };
}

// [handle] .remove_file
pub fn removed_handle(ctx: ShownContext, db: *t.Db) t.HandleResult {
    const kept = ctx.prefetched.kept orelse return .{ .status = .not_found };
    if (kept.visitor != ctx.visitor) return .{ .status = .not_found };
    db.execute("DELETE FROM files WHERE id = ?1", .{ctx.id}, .{ .rows = 1 });
    t.pack_delete(kept.file, .{});
    return .{ .status = .ok };
}

// [render] .remove_file
pub fn removed_render(ctx: ShownContext, page: *t.Page) void {
    switch (ctx.status) {
        .ok => page.html("<p id=\"file\">removed</p>", .{}),
        .not_found => page.html("<p id=\"file\">none</p>", .{}),
    }
}

// [route] .get_small
// match GET /files/:id/small
pub fn small_route(params: t.RouteParams, _: []const u8) ?t.Message {
    return t.Message.init(.get_small, params.get("id"), ShownData{});
}

// [prefetch] .get_small
pub fn small_prefetch(ctx: ShownRequest, storage: *t.Storage) t.Queries(Prefetch) {
    return .{ .kept = storage.query(FileRow, kept_sql, .{ctx.id}) };
}

// [handle] .get_small
pub fn small_handle(ctx: ShownContext, _: *t.Db) t.HandleResult {
    const kept = ctx.prefetched.kept orelse return .{ .status = .not_found };
    return .{ .status = if (kept.small.len == 0) .not_found else .ok };
}

// [render] .get_small
pub fn small_render(ctx: ShownContext, page: *t.Page) void {
    var buffer: [256]u8 = undefined;
    const said = switch (ctx.status) {
        .ok => std.fmt.bufPrint(&buffer, "<p id=\"small\">{s}</p>", .{
            ctx.prefetched.kept.?.small,
        }) catch "<p id=\"small\">too long</p>",
        .not_found => "<p id=\"small\">none</p>",
    };
    page.html(said, .{});
}
