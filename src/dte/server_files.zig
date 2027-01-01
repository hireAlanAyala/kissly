//! The server's side of the files it serves (`files.zig`,
//! `docs/plans/client-travel.md`, section 4): the browser engine's one
//! file and the project's own, compiled into the binary
//! (`App.files`), each at an address that holds the digest of its bytes.
//!
//! `respond` is asked first of every request, where it is read and
//! before it is admitted (`Server.request_take`), so before it is
//! anyone's: a
//! GET or a HEAD whose whole path is a file's address is answered from
//! the binary's memory (`Connection.file`), with no cross-site check, no
//! visitor and no cookie, no slot, no sidecar and no CALL, on a
//! connection that is kept if the request asked. Every other request is
//! left to the routes: an address of the files' shape that names no
//! file (another digest, an old build's) gets what an unmapped address
//! gets.
//!
//! A HEAD is answered here whatever its path: a file's headers, or the
//! unmapped answer's headers. No route answers one.
//!
//! A plain `/assets/...` path is never served: a page or a stylesheet
//! names a file by its plain path and the build rewrites it to the
//! address with the digest, or refuses the build where it cannot
//! (`client_assets.zig`). So a plain path that reaches the server was
//! put together from parts none of which names `/assets/` whole, or by
//! code in the browser. It gets the unmapped answer, and in development
//! (`Server.failure_development`) the log says what to do.
//!
//! What a page of a project under `dev` reports of itself
//! (`staleSay` in `packages/client/src/engine.js`) arrives here too, at
//! `report_path`, and is a line of the development server's log: the
//! terminal is where a developer, or an agent with no browser open, looks.
//!
//! Under `kissly dev` the project's own files are not in the binary: they
//! are read from where the build put them (`server_dev_files.zig`), and a
//! page's question whether something was saved is answered first
//! (`server_changes.zig`). Neither is compiled into any other build.
//!
//! It owns every answer at a file's address, and every answer to a HEAD.
//! Functions that take the server (`Server.Files`), as
//! `server_answers.zig`'s do.

const std = @import("std");
const assert = std.debug.assert;
const stdx = @import("stdx");
const files = @import("files.zig");
const http = @import("http.zig");
const server_dev_files = @import("server_dev_files.zig");
const marks = @import("marks.zig");
// The server's scope: these lines are the server's, wherever they are.
const log = marks.wrap_log(std.log.scoped(.server));

/// Where the engine posts what a page in development has to say. Under the
/// prefix no route may begin with (`files.engine_prefix`). A server not
/// started with `--development` answers it as any unmapped address.
const report_path = files.engine_prefix ++ "report";

/// The most of a report that is logged. The engine's own is under 500
/// bytes with a file's path and a signal's name of a common length; the
/// smallest body limit a project can set (`http.body_max_floor`) takes it
/// whole. A longer one is cut.
const report_size_max = 1000;
const ReportText = stdx.BoundedArrayType(u8, report_size_max);

comptime {
    assert(report_size_max <= http.body_max_floor);
}

pub fn ServerFilesType(comptime App: type, comptime Server: type) type {
    return struct {
        const Connection = @typeInfo(@FieldType(Server, "connections")).pointer.child;

        comptime {
            files.check(App.files, App.engine_build);
        }

        /// Answer the ready request on `conn` if it is a file's or a
        /// HEAD. Null when it is neither: the request is the routes'.
        /// Else what became of the answer within this call
        /// (`Connection.Responded`: a file may be sent whole within it;
        /// an answer placed by `set_response` never is, `.pending`):
        /// the server acts on it when this returns
        /// (`Server.request_take`), and is never called back from inside.
        pub fn respond(server: *Server, conn: *Connection) ?Connection.Responded {
            assert(conn.state == .ready);
            // Before the request is anyone's.
            assert(conn.identity == null);
            assert(conn.waiting == .none);
            if (Server.Changes.respond(server, conn)) |responded| return responded;
            const request = &conn.request.?;
            if (request.head) assert(request.method == .get);
            if (server.failure_development != null) {
                if (page_report(request)) |text| {
                    log.mark.warn("a page reports: {s}", .{text.const_slice()});
                    const response = report_taken;
                    stdx.copy_disjoint(.exact, u8, conn.send_buf[0..response.len], response);
                    conn.set_response(0, response.len, .close);
                    return .pending;
                }
            }
            if (request.method != .get) return null;
            if (App.files.len > 0) {
                if (files.find(App.files, request.path)) |file| {
                    const after = conn.after_decide(.keep);
                    const header_len = files.header_write(&conn.send_buf, file, after == .keep);
                    const body: []const u8 = if (request.head) &.{} else file.bytes;
                    return Connection.file.respond(conn, header_len, body, .binary, after);
                }
            }
            if (App.development_assets) |directory| {
                if (dev_file_respond(conn, directory)) |responded| return responded;
            }
            if (std.mem.startsWith(u8, request.path, files.assets_prefix)) {
                plain_path_report(server, request.path);
            }
            if (!request.head) return null;
            Server.Failures.request_unmapped(server, conn, .root);
            const response = unmapped_head;
            stdx.copy_disjoint(.exact, u8, conn.send_buf[0..response.len], response);
            conn.set_response(0, response.len, .close);
            return .pending;
        }

        /// Answer a GET or a HEAD of a project's file under `kissly dev`,
        /// from where the build put it, as `respond` answers one of the
        /// binary's. Null: `request` is for none.
        fn dev_file_respond(conn: *Connection, directory: []const u8) ?Connection.Responded {
            const request = &conn.request.?;
            if (std.mem.eql(u8, request.path, server_dev_files.places_address)) {
                return places_respond(conn);
            }
            const mapped = server_dev_files.open(directory, request.path) orelse return null;
            const after = conn.after_decide(.keep);
            const header_len = files.header_write(&conn.send_buf, &mapped.file, after == .keep);
            if (request.head or mapped.memory.len == 0) {
                mapped.unmap();
                return Connection.file.respond(conn, header_len, &.{}, .binary, after);
            }
            return Connection.file.respond(conn, header_len, mapped.memory, .mapped, after);
        }

        /// Answer a page that asks where its code is written. Never kept
        /// by the browser: a line moves with a save, the address does not.
        fn places_respond(conn: *Connection) ?Connection.Responded {
            const request = &conn.request.?;
            if (request.head) return null;
            const memory = server_dev_files.places_open() orelse return null;
            const after = conn.after_decide(.keep);
            const header = std.fmt.bufPrint(&conn.send_buf, "HTTP/1.1 200 OK\r\n" ++
                "Content-Type: application/json\r\n" ++
                "Cache-Control: no-store\r\n" ++
                "Content-Length: {d}\r\n" ++
                "{s}\r\n", .{
                memory.len, if (after == .close) "Connection: close\r\n" else "",
            }) catch unreachable;
            return Connection.file.respond(conn, @intCast(header.len), memory, .mapped, after);
        }

        /// The text a page reports of itself, or null for any other
        /// request. Only the engine's own request is one: it carries
        /// `Engine-Request`, which a browser lets no page of another site
        /// send. The text is the page's word and goes to a terminal, so
        /// it is cut to `report_size_max`, and every byte but printable
        /// ASCII is a `?`: no line of its own, no colour, no escape.
        fn page_report(request: *const http.Request) ?ReportText {
            if (request.method != .post) return null;
            if (!std.mem.eql(u8, request.path, report_path)) return null;
            if (request.client != .engine_call) return null;
            var text: ReportText = .{};
            for (request.body[0..@min(request.body.len, report_size_max)]) |byte| {
                text.push(if (std.ascii.isPrint(byte)) byte else '?');
            }
            return text;
        }

        const report_taken = "HTTP/1.1 200 OK\r\n" ++
            "Content-Type: text/plain\r\n" ++
            "Content-Length: 0\r\n" ++
            "Connection: close\r\n" ++
            "\r\n";

        /// What a GET of an unmapped address is answered with
        /// (`Server.unmapped_response`), without its body: its headers
        /// state no length, and the connection closes.
        const unmapped_head = "HTTP/1.1 200 OK\r\n" ++
            "Content-Type: text/plain\r\n" ++
            "Connection: close\r\n" ++
            "\r\n";

        /// A path under `/assets/` that is no file's address. In
        /// development the log says why, once a request: a server that
        /// users reach says nothing more than for any unmapped address
        /// (the caller's line), so that a scan of the address space
        /// writes one line a request, not two.
        fn plain_path_report(server: *const Server, path: []const u8) void {
            if (server.failure_development == null) return;
            log.mark.warn("{s} is not served: a project's file is served only at the " ++
                "address the build gives it, and the build rewrites a path where it is " ++
                "written whole (src=\"/assets/app.css\", url(\"/assets/a.png\") in a " ++
                "stylesheet, a <style> or a style attribute, or a string that is the " ++
                "path and nothing else). This path was put together when the page was " ++
                "made or in the browser, from parts the build could not read as one, " ++
                "or it is the address of an earlier build: write each file's path " ++
                "whole, and choose among the whole paths", .{path});
        }
    };
}
