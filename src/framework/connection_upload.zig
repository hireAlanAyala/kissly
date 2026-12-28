//! A connection that takes in a packed file: `.uploading`. Only a server
//! whose store is the folder of `dev` and of tests has any
//! (`pack_folder.zig`): there the address that a page is told to send its
//! file to is the server's own (`pack_pass.put_address_write`). With a
//! bucket no file passes the server, and none of this runs.
//!
//! The file is written as it arrives, by the server's own loop, which
//! waits for the disk. It has its name in the folder once it is whole.
//!
//! What a provider asks of an upload is asked here (`pack_sign.PutHeaders`:
//! the type, the exact length, "only if absent"), so that a page which
//! would be refused by the bucket is refused under `dev`.
//!
//! One that is refused is closed without an answer, as a provider does to
//! a browser that is still sending; a line for the developer says why. A
//! page is not told whether its upload went well, by either: it says
//! "done", and the server asks the store (`server_packs.zig`).
//!
//! The functions of `Connection.upload_of`, in their own file as a
//! refusal's are (`connection_refusal.zig`).

const std = @import("std");
const assert = std.debug.assert;

const auth = @import("auth.zig");
const constants = @import("constants.zig");
const http = @import("http.zig");
const marks = @import("marks.zig");
const pack_name = @import("pack_name.zig");
const pack_pass = @import("pack_pass.zig");
const pack_sign = @import("pack_sign.zig");
const Folder = @import("pack_folder.zig").Folder;
const log = marks.wrap_log(std.log.scoped(.connection));

/// The most uploads at once. What it bounds: open files. Why 16: a browser
/// opens six connections to one server, and a developer has two or three
/// open. An excess is refused, and its page asks for another pass.
pub const uploads_max = 16;

/// How long an upload may be with nothing arriving. Why as long as a
/// request's whole arrival: this is a developer's machine, and what is
/// quiet for so long is a tab that was closed without a word.
const quiet_max_ticks = constants.request_arrival_max_ticks;

/// How long an upload may take. What it bounds: how long a client that
/// sends a byte now and then holds a place. Why ten minutes: 16 MiB at the
/// slowest a browser's tools can be told to be (28 KB a second).
const time_max_ticks = @divExact(10 * std.time.ms_per_min, constants.tick_ms);

/// What such a request begins with.
const line_prefix = "PUT " ++ pack_name.prefix;

const answer = "HTTP/1.1 200 OK\r\nContent-Length: 0\r\nConnection: close\r\n\r\n";

pub const Upload = struct {
    file: Folder.Upload,
    begun_tick: u32,
};

/// The uploads of a server, at a stable address.
pub const Uploads = struct {
    folder: *Folder,
    /// What the addresses are signed with: the key of the names.
    key: auth.Key,
    places: [uploads_max]?Upload = @splat(null),

    fn place_free(uploads: *Uploads) ?*?Upload {
        return for (&uploads.places) |*place| {
            if (place.* == null) break place;
        } else null;
    }

    pub fn open(uploads: *const Uploads) u32 {
        var count: u32 = 0;
        for (&uploads.places) |*place| {
            if (place.* != null) count += 1;
        }
        return count;
    }
};

pub fn UploadType(comptime Connection: type) type {
    return struct {
        /// What became of the bytes received so far.
        pub const Begun = enum {
            /// They are no upload's, or its headers are not whole yet.
            not_one,
            /// The connection is `.uploading`, its receive armed.
            under_way,
            /// It is over, saved or refused: the caller closes.
            over,
        };

        /// Look at the request being received, before it is read as one.
        pub fn begin(conn: *Connection, uploads: *Uploads) Begun {
            assert(conn.state == .receiving);
            assert(conn.upload == null);
            assert(conn.recv_completion.operation == .none);
            const received = conn.recv_buf[0..conn.recv_pos];
            if (!std.mem.startsWith(u8, received, line_prefix)) return .not_one;
            const head = http.head_read(received) orelse return .not_one;
            assert(head.size <= received.len);
            const place = open(uploads, &head) catch |err| {
                log.mark.warn("upload refused: {s} fd={d}", .{ @errorName(err), conn.fd });
                return .over;
            };
            place.*.?.begun_tick = conn.bounds.tick;
            conn.upload = place;
            conn.state = .uploading;
            if (!take(conn, uploads, received[head.size..])) return .over;
            receive(conn);
            return .under_way;
        }

        /// The place of the file whose upload `head` begins. An error's
        /// name is what the developer reads.
        fn open(uploads: *Uploads, head: *const http.Head) !*?Upload {
            const object = pack_pass.put_address_read(head.path, &uploads.key) orelse
                return error.ThisServerGaveNoSuchAddress;
            var put_headers: pack_sign.PutHeaders = .{};
            for (put_headers.pairs(&object)) |pair| {
                const value = head.header(pair.name) orelse return error.HeaderOfThePassMissing;
                if (!std.mem.eql(u8, value, pair.value)) return error.HeaderNotAsThePassSaid;
            }
            const place = uploads.place_free() orelse return error.TooManyUploadsAtOnce;
            const file = try uploads.folder.upload_begin(&object) orelse
                return error.ThePassHasEnded;
            place.* = .{ .file = file, .begun_tick = 0 };
            return place;
        }

        /// Write what arrived. Whether more is to come: with false the
        /// upload is over, and so is the connection's part in it.
        fn take(conn: *Connection, uploads: *Uploads, bytes: []const u8) bool {
            const upload = &conn.upload.?.*.?;
            // What follows the file is no request: the connection closes.
            const part = bytes[0..@min(bytes.len, upload.file.left)];
            uploads.folder.upload_write(&upload.file, part) catch |err| {
                drop(conn, uploads, @errorName(err));
                return false;
            };
            if (upload.file.left > 0) return true;
            const saved = uploads.folder.upload_end(&upload.file) catch |err| {
                conn.upload.?.* = null;
                conn.upload = null;
                log.mark.warn("upload: not saved: {s} fd={d}", .{ @errorName(err), conn.fd });
                return false;
            };
            conn.upload.?.* = null;
            conn.upload = null;
            log.mark.debug("upload: {s} fd={d}", .{ @tagName(saved), conn.fd });
            // Nothing was sent on this connection that its client has not
            // read, so there is room for these; its page does not need them.
            _ = conn.io.send_now(conn.fd, answer);
            return false;
        }

        fn drop(conn: *Connection, uploads: *Uploads, why: []const u8) void {
            const place = conn.upload.?;
            log.mark.warn("upload: dropped with {d} bytes to come: {s} fd={d}", .{
                place.*.?.file.left, why, conn.fd,
            });
            uploads.folder.upload_drop(&place.*.?.file);
            place.* = null;
            conn.upload = null;
        }

        fn receive(conn: *Connection) void {
            assert(conn.state == .uploading);
            assert(conn.upload != null);
            conn.bound.since_tick = conn.bounds.tick;
            const buffer = &conn.recv_buf;
            conn.io.recv(conn.fd, buffer, &conn.recv_completion, @ptrCast(conn), recv_callback);
        }

        fn recv_callback(ctx: *anyopaque, result: i32) void {
            const conn: *Connection = @ptrCast(@alignCast(ctx));
            assert(conn.fd > 0);
            assert(conn.state == .uploading);
            assert(conn.recv_completion.operation == .none);
            defer if (constants.verify) conn.invariants();

            const uploads = conn.bounds.uploads.?;
            if (result <= 0) {
                drop(conn, uploads, if (conn.bound.ending == .none)
                    "the browser ended it"
                else
                    "its time is over");
                return conn.do_close();
            }
            if (!take(conn, uploads, conn.recv_buf[0..@intCast(result)])) {
                return conn.do_close();
            }
            receive(conn);
        }

        /// Once a second (`connection_bounds.Bounds.advance`).
        pub fn sweep(conn: *Connection) void {
            assert(conn.state == .uploading);
            if (conn.bound.ending != .none) return;
            const tick = conn.bounds.tick;
            const quiet = tick -% conn.bound.since_tick >= quiet_max_ticks;
            const long = tick -% conn.upload.?.*.?.begun_tick >= time_max_ticks;
            if (!quiet and !long) return;
            // The receive in flight comes back with the end, and closes it.
            conn.bound.ending = .cut;
            conn.io.shutdown(conn.fd, .both);
        }

        /// `Connection.invariants`, for `.uploading`.
        pub fn invariants(conn: *const Connection) void {
            assert(conn.state == .uploading);
            assert(conn.fd > 0);
            assert(conn.request == null);
            assert(conn.identity == null);
            assert(conn.waiting == .none);
            assert(conn.bounds.uploads != null);
            assert(conn.upload.?.*.?.file.left > 0);
            assert(conn.recv_completion.operation == .recv);
            assert(conn.send_completion.operation == .none);
        }
    };
}
