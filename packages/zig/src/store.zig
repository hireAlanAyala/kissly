//! A worker's side of the store of packed files: one request over HTTP,
//! to the address the server gave. The bytes go between this process and
//! the store, as they do between a browser and the store: a bucket, or
//! under `kissly dev` the server itself. The process holds no key.
//!
//! Only a process of workers comes here, inside a run: what it allocates
//! is the run's memory, given back when the run ends.

const std = @import("std");

const memory = @import("memory.zig");

/// The largest file, and one byte more to tell a longer answer by.
const body_size_max = 16 * 1024 * 1024 + 1;

/// One request to the store.
pub const Request = struct {
    method: enum { get, put },
    /// Whole, as the server gave it.
    address: []const u8,
    /// Of what is sent; empty when nothing is.
    content_type: []const u8 = "",
    body: []const u8 = "",
    /// The bytes of the file that is fetched, as its name says them.
    size: u32 = 0,
    /// A further try waits this long first.
    after_ms: u32 = 0,
};

pub const Answer = union(enum) {
    /// The store answered: its status, and what it sent.
    answered: struct { status: u16, body: []const u8 },
    /// No answer, or one that was cut: why, in a word.
    unanswered: []const u8,
    /// The run has no memory left for the request or its answer.
    memory_full,
    /// The server gave the run up while it waited.
    stopped,
};

/// Send `request` and read the answer whole, into the run's memory. A
/// redirect is not followed: the address is the file's.
pub fn send(request: *const Request) Answer {
    const gpa = memory.allocator();
    var client: std.http.Client = .{ .allocator = gpa };
    defer client.deinit();

    const uri = std.Uri.parse(request.address) catch return .{ .unanswered = "no address" };
    var header_buffer: [16 * 1024]u8 = undefined;
    const put = request.method == .put;
    var opened = client.open(if (put) .PUT else .GET, uri, .{
        .server_header_buffer = &header_buffer,
        .keep_alive = false,
        .redirect_behavior = .unhandled,
        .headers = .{
            .accept_encoding = .{ .override = "identity" },
            .content_type = if (put) .{ .override = request.content_type } else .default,
        },
        .extra_headers = if (put) &.{
            .{ .name = "content-encoding", .value = "identity" },
            .{ .name = "if-none-match", .value = "*" },
        } else &.{},
    }) catch |err| return unanswered(err);
    defer opened.deinit();

    if (put) opened.transfer_encoding = .{ .content_length = request.body.len };
    opened.send() catch |err| return unanswered(err);
    if (put) opened.writeAll(request.body) catch |err| return unanswered(err);
    opened.finish() catch |err| return unanswered(err);
    opened.wait() catch |err| return unanswered(err);
    // Read or not, so that the answer is whole. A file's size is known:
    // its bytes are asked of the run's memory once, and one more to tell
    // a longer answer by.
    const most = @min(@as(usize, request.size) + 1, body_size_max);
    const body = gpa.alloc(u8, most) catch return .memory_full;
    const read = opened.reader().readAll(body) catch |err| return unanswered(err);
    return .{ .answered = .{
        .status = @intFromEnum(opened.response.status),
        .body = body[0..read],
    } };
}

fn unanswered(err: anytype) Answer {
    return switch (@as(anyerror, err)) {
        error.OutOfMemory => .memory_full,
        else => .{ .unanswered = @errorName(err) },
    };
}
