//! The server's side of reading packed files (`docs/plans/pack.md`): what a
//! browser gets that asks for one by its address. No byte of a file goes
//! through a server that has a bucket.
//!
//! **A public file's name is an address** (`<img src=...>`). It is answered
//! with a redirect to the store's own (`pack_store.link`), which is good for
//! at least six days, and the browser may keep the redirect for one. So a
//! page of a hundred pictures asks this server once a day for each.
//!
//! **A private file's name is none.** It gets what an unmapped address gets,
//! whoever asks: only an action of the application's can show it
//! (`page.pack`), which decided that this visitor may see it.
//!
//! **A development server's store is a folder**, and the addresses that it
//! signs (`pack_link.zig`) lead here. Their file is sent from a mapping of
//! it, as a file of the binary's is from the binary (`Connection.file`).
//!
//! Asked before the request is anyone's, as `server_files.zig` is: no
//! visitor, no cookie, no slot, no CALL. Functions that take the server
//! (`Server.PackFiles`).

const std = @import("std");
const assert = std.debug.assert;

const http = @import("http.zig");
const http_response = @import("http_response.zig");
const marks = @import("marks.zig");
const pack_name = @import("pack_name.zig");
const pack_store = @import("pack_store.zig");
const Folder = @import("pack_folder.zig").Folder;
// The server's scope: these lines are the server's, wherever they are.
const log = marks.wrap_log(std.log.scoped(.server));

/// How long a browser may keep the redirect of a public name, in seconds.
/// Why a day: the address it leads to is then good for six more
/// (`pack_store.link_window`), and a file seen every day costs one request
/// a day. A file that was deleted is shown for as long from what the
/// browser kept, as any picture is.
const redirect_keep_s = std.time.s_per_day;

/// Room for the headers of any answer here: the address, or the name to
/// save under at three bytes a byte, and the fixed lines.
const header_size_max = 512 + @max(
    pack_store.link_size_max,
    3 * pack_store.download_size_max,
);

comptime {
    assert(redirect_keep_s + std.time.s_per_day < pack_store.link_public_s);
    assert(header_size_max <= http.send_buf_max);
}

pub fn ServerPacksFilesType(comptime App: type, comptime Server: type) type {
    return struct {
        const Connection = std.meta.Child(@FieldType(Server, "connections"));
        // The server's own `Packing`, which is not public there.
        const Packing = @import("server_packs.zig").ServerPacksType(App, Server);

        /// Answer the ready request on `conn` if it is for a packed file
        /// that may be seen by its address alone. Null: it is not, and it
        /// goes on to the routes. Else as `Files.respond`.
        pub fn respond(server: *Server, conn: *Connection) ?Connection.Responded {
            if (comptime !App.uses_pack) return null;
            assert(conn.state == .ready);
            assert(conn.identity == null);
            const request = &conn.request.?;
            if (request.method != .get) return null;
            if (!std.mem.startsWith(u8, request.path, pack_name.prefix)) return null;
            const packs = server.packs.?;
            if (pack_name.read(request.path, &packs.key)) |object| {
                if (object.kind == .public) {
                    // A deleted file is shown no more: one read by its key,
                    // and none on a site where no file ever left.
                    if (Packing.gone_object(server, &object)) return null;
                    return redirect(server, conn, &object);
                }
                private_say(server, &object);
                return null;
            }
            return switch (packs.store) {
                .folder => |folder| file_send(folder, conn),
                // A bucket's addresses lead to its provider, and the
                // simulator's to nobody.
                .cloud, .memory => null,
            };
        }

        fn redirect(
            server: *Server,
            conn: *Connection,
            object: *const pack_name.Object,
        ) Connection.Responded {
            assert(object.kind == .public);
            var address_buffer: [pack_store.link_size_max]u8 = undefined;
            const address = server.packs.?.store.link(object, "", &address_buffer);
            const after = conn.after_decide(.keep);
            const headers = std.fmt.bufPrint(conn.send_buf[0..header_size_max], "HTTP/1.1 " ++
                "302 Found\r\n" ++
                "Location: {s}\r\n" ++
                std.fmt.comptimePrint("Cache-Control: public, max-age={d}\r\n", .{
                    redirect_keep_s,
                }) ++
                "Content-Length: 0\r\n" ++
                "{s}\r\n", .{ address, close_line(after) }) catch unreachable;
            return Connection.file.respond(conn, @intCast(headers.len), &.{}, .binary, after);
        }

        /// The header's line for what was decided of the connection
        /// (`Connection.after_decide`): kept says nothing.
        fn close_line(after: http_response.After) []const u8 {
            return if (after == .close) "Connection: close\r\n" else "";
        }

        /// A file of the folder, at an address that the folder signed.
        fn file_send(folder: *const Folder, conn: *Connection) ?Connection.Responded {
            const request = &conn.request.?;
            const opened = folder.link_open(request.path) orelse return null;
            const object = &opened.object;
            var key_buffer: [pack_name.key_size_max]u8 = undefined;
            const bytes = folder.file_map(object) catch |err| {
                log.mark.warn("pack: {s} cannot be sent from the folder of packed files: {s}. " ++
                    "Was it deleted, or is the database another folder's?", .{
                    object.key_write(&key_buffer), @errorName(err),
                });
                return null;
            };
            const after = conn.after_decide(.keep);
            var stream = std.io.fixedBufferStream(conn.send_buf[0..header_size_max]);
            const writer = stream.writer();
            writer.print("HTTP/1.1 200 OK\r\n" ++
                "Content-Type: {s}\r\n" ++
                "Content-Length: {d}\r\n" ++
                "Cache-Control: {s}\r\n" ++
                "X-Content-Type-Options: nosniff\r\n" ++
                "{s}", .{
                object.extension.content_type(),
                object.size,
                switch (object.kind) {
                    .public => "public, max-age=604800, immutable",
                    .private => "private, no-store",
                },
                close_line(after),
            }) catch unreachable;
            const download = opened.download();
            if (download.len > 0) {
                writer.writeAll("Content-Disposition: ") catch unreachable;
                pack_store.disposition_write(writer, download, .header) catch unreachable;
                writer.writeAll("\r\n") catch unreachable;
            }
            writer.writeAll("\r\n") catch unreachable;
            const header_len: u32 = @intCast(stream.pos);
            if (bytes.len == 0 or request.head) {
                if (bytes.len > 0) std.posix.munmap(bytes);
                return Connection.file.respond(conn, header_len, &.{}, .binary, after);
            }
            return Connection.file.respond(conn, header_len, bytes, .mapped, after);
        }

        /// In development, why the picture is not there: the page that says
        /// `<img src>` with a private name is a likely first try.
        fn private_say(server: *const Server, object: *const pack_name.Object) void {
            assert(object.kind == .private);
            if (server.failure_development == null) return;
            var key_buffer: [pack_name.key_size_max]u8 = undefined;
            log.mark.warn("pack: {s} is a private file, so its name is no address: nobody is " ++
                "shown a file by it. Show it by an action of yours that reads the row, " ++
                "decides whether this person may see it, and answers with " ++
                "page.pack(name, {{}}); the page then names that action's address. A file " ++
                "that anyone may see is packed with {{ public: true }}", .{
                object.key_write(&key_buffer),
            });
        }
    };
}
