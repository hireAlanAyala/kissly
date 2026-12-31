//! Every note there is room for on a page: a page put together in two
//! buffers of the page's size, both there at once.

const std = @import("std");
const t = @import("kissly");

pub const Status = enum { ok };

const NoteRow = struct { name: []const u8 };
pub const Prefetch = struct { notes: []const NoteRow };
pub const Data = struct {};

pub const Request = t.RequestContext(Data);
pub const Context = t.HandlerContext(Prefetch, Data, Status);

// [route] .list_notes
// match GET /notes
pub fn route(_: t.RouteParams, _: []const u8) ?t.Message {
    return t.Message.init(.list_notes, null, Data{});
}

// [prefetch] .list_notes
pub fn prefetch(ctx: Request, storage: *t.Storage) t.Queries(Prefetch) {
    return .{ .notes = storage.query_all(
        NoteRow,
        100,
        "SELECT name FROM notes WHERE visitor = ?1 ORDER BY added_at LIMIT 100",
        .{ctx.visitor},
    ) };
}

// [handle] .list_notes
pub fn handle(_: Context, _: *t.Db) t.HandleResult {
    return .{ .status = .ok };
}

// [render] .list_notes
pub fn render(ctx: Context, page: *t.Page) void {
    var buffer: [t.page_max]u8 = undefined;
    const markup = document_write(&buffer, ctx.prefetched.notes) catch {
        page.html("<p>The notes do not fit a page.</p>", .{});
        return;
    };
    page.html(markup, .{});
}

fn document_write(buffer: []u8, notes: []const NoteRow) ![]const u8 {
    var list_buffer: [t.page_max]u8 = undefined;
    const list = try list_write(&list_buffer, notes);
    return std.fmt.bufPrint(buffer, "<!DOCTYPE html><title>Notes</title><ul>{s}</ul>", .{list});
}

fn list_write(buffer: []u8, notes: []const NoteRow) ![]const u8 {
    var stream = std.io.fixedBufferStream(buffer);
    const w = stream.writer();
    for (notes) |note| try w.print("<li>{s}</li>", .{note.name});
    return stream.getWritten();
}
