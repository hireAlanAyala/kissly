//! How a page that is open learns of a save under `kissly dev`
//! (`packages/client/src/repaint.js` is the page's side).
//!
//! **In a build for `kissly dev` alone** (`App.development_assets`), and
//! there only when the server was started with `--development`: in a
//! shipped site's server nothing of this is compiled, and `question_path`
//! is an address like any that no route has.
//!
//! **A version** is what the server draws pages with, as a word that is
//! only ever compared, a later one the greater: the server's own start, and
//! how many times other handlers than before were paired since (`live.zig`,
//! `handlers_paired`). A save that changes a handler or a file of
//! `assets/` changes the second; one that compiles the server changes the
//! first.
//!
//! **A document says the version it was drawn under** (`word_insert`), so
//! a save that lands between a document and the page's first question is
//! not missed. It says `posted` when it answered a form the browser sent:
//! such a page is never asked for again.
//!
//! **The question**, `GET /engine-dev?seen=<version>`, is answered with
//! the version, as text: at once when it is another than the one seen,
//! else when one comes, at most `question_held_ms` later. While no process
//! runs the handlers there is nothing a page could be drawn with, so
//! nothing is answered.
//!
//! **A document drawn while no process runs them** (the failure page) says
//! the version of the last that did: the handlers that failed it, which
//! ended under its request, or that a save has just replaced. So it is
//! loaded again when others are there, and not for the same ones started
//! anew: a page whose handler ends its process would else be loaded, and
//! end it, for ever. Before any was paired it says `none`, which every
//! version is another than.
//!
//! It owns the questions held. Asked before a request is anyone's
//! (`server_files.zig`): no visitor, no cookie, no slot, no CALL. A held
//! question's connection stays `.ready`, which no bound ends
//! (`connection_bounds.zig`), so every one is answered here: in time, for
//! room, or because the server stops. Functions that take the server.

const std = @import("std");
const assert = std.debug.assert;
const stdx = @import("stdx");
const constants = @import("constants.zig");
const client_wire = @import("client_wire.zig");
const failure_page = @import("failure_page.zig");
const files = @import("files.zig");
const http = @import("http.zig");
const server_dev_files = @import("server_dev_files.zig");
const log = std.log.scoped(.server);

/// Under the prefix no route may begin with.
const question_path = files.engine_prefix ++ "dev?seen=";

/// The most a question is held. What it bounds: how long a connection of a
/// tab that was closed is kept, since a held request's connection is not
/// read. Why 25 s: under the 30 s and more after which proxies and
/// browsers give up a response that has not begun. An excess: it is
/// answered with the version seen, and the page asks again.
const question_held_ms = 25_000;
const question_held_ticks = @divExact(question_held_ms, constants.tick_ms);

/// The most questions held. What it bounds: the connections that wait for
/// a save, of the server's. Why 8: a browser asks once for all its tabs,
/// and a developer has a few browsers and a phone or two. An excess: the
/// oldest is answered with the version it has seen, and asks again a
/// moment later: slower, never stuck.
const questions_max = 8;

/// 16 hex digits, a dash, 16 more: every version is this long.
const version_size = 16 + 1 + 16;
/// The version of a document drawn before anything ran the handlers.
const version_none = "none";
const posted_word = " posted";
const word_open = "<script type=\"engine-dev\">";
const word_close = "</script>";
const word_size_max = word_open.len + version_size + posted_word.len + word_close.len;

comptime {
    assert(version_none.len < version_size);
    assert(questions_max <= constants.connections_max / 4);
    // Asked again before the page takes the silence for a server gone
    // (`questionMs` in repaint.js: 10 s more).
    assert(question_held_ms <= 25_000);
}

const Version = stdx.BoundedArrayType(u8, version_size);

pub fn ServerChangesType(comptime App: type, comptime Server: type) type {
    return struct {
        const Connection = @typeInfo(@FieldType(Server, "connections")).pointer.child;

        /// The server's side of it: nothing in a shipped site's.
        pub const State = if (built) struct {
            /// When this server started, in ms: zero until its first tick.
            start_ms: u64 = 0,
            /// The questions held, the oldest first.
            held: stdx.BoundedArrayType(Held, questions_max) = .{},
        } else struct {};

        const Held = struct {
            conn: *Connection,
            seen: Version,
            since_tick: u32,
        };

        /// Whether any of this is in the binary, and whether it runs.
        const built = App.development_assets != null;
        fn runs(server: *const Server) bool {
            return built and server.failure_development != null;
        }

        /// Before a process of the handlers is paired, take the build they
        /// must be of from what the last one left (`server_dev_files.Build`):
        /// a save of a page's own code makes another build and no other
        /// server. Only while none is paired, so that all that are are of one
        /// build, and the server's answers are stamped as their pages are.
        ///
        /// A build that another server is compiled for, and one that cannot
        /// be read, change nothing: its handlers are then of another build
        /// than the server takes, and are refused.
        pub fn build_learn(server: *Server) void {
            if (comptime !App.build_learned) return;
            for (&server.processes.channels) |*channel| if (channel.ready) return;
            build_set(server, &(build_read() orelse return));
        }

        /// What `build_learn` takes: the build beside the server, if this is
        /// a server for it.
        pub fn build_read() ?server_dev_files.Build {
            comptime assert(App.build_learned);
            return server_dev_files.Build.read_servable(
                App.development_assets.?,
                App.build_digest,
                App.engine,
            );
        }

        pub fn build_set(server: *Server, build: *const server_dev_files.Build) void {
            comptime assert(App.build_learned);
            assert(build.server == App.build_digest);
            assert((build.engine != 0) == App.engine);
            server.processes.build_digest = build.handlers;
            server.bounds.engine_build = build.engine;
        }

        /// The last handlers paired, or `none`.
        fn version(server: *const Server) Version {
            const state = &server.changes;
            const changes = server.live.streams.handlers_changes;
            // Pair: a ready process was paired (`handlers_paired`).
            if (server.sidecar_any_ready()) assert(changes > 0);
            if (changes == 0) return version_of(version_none);
            assert(state.start_ms > 0);
            var text: [version_size]u8 = undefined;
            const written = std.fmt.bufPrint(&text, "{x:0>16}-{x:0>16}", .{
                state.start_ms, changes,
            }) catch unreachable;
            assert(written.len == version_size);
            return version_of(written);
        }

        /// Whether a page that has `seen` would be drawn otherwise now.
        fn news(server: *const Server, now: *const Version, seen: *const Version) bool {
            if (!server.sidecar_any_ready()) return false;
            return !same(now, seen);
        }

        fn version_of(text: []const u8) Version {
            var result: Version = .{};
            result.push_slice(text);
            return result;
        }

        fn same(a: *const Version, b: *const Version) bool {
            return std.mem.eql(u8, a.const_slice(), b.const_slice());
        }

        /// Once a tick: the questions a save, their time or the server's
        /// end answers.
        pub fn tick(server: *Server) void {
            if (comptime !built) return;
            const state = &server.changes;
            if (state.start_ms == 0) {
                state.start_ms = @intCast(server.state_machine.now_ms);
                assert(state.start_ms > 0);
                if (runs(server) and !App.engine) {
                    // `dev` shows warnings and no less (`--log=warn`).
                    log.warn("no page of this project has code of its own, so a page that " ++
                        "is open is not drawn again after a save: reload it", .{});
                }
            }
            if (state.held.count() == 0) return;
            assert(runs(server));
            const now = version(server);
            // Backwards: an answer takes its question out.
            var index: usize = state.held.count();
            while (index > 0) {
                index -= 1;
                const held = &state.held.slice()[index];
                const elapsed = server.tick_count -% held.since_tick;
                if (news(server, &now, &held.seen)) {
                    answer_held(server, index, &now);
                } else if (elapsed >= question_held_ticks or server.stopping) {
                    const seen = held.seen;
                    answer_held(server, index, &seen);
                }
            }
        }

        /// Answer the ready request on `conn` if it is a page's question.
        /// Null: it is not, and it is answered as any other request. Else
        /// as `Files.respond`.
        pub fn respond(server: *Server, conn: *Connection) ?Connection.Responded {
            if (comptime !built) return null;
            if (!runs(server)) return null;
            assert(conn.state == .ready);
            assert(conn.identity == null);
            const request = &conn.request.?;
            if (request.method != .get or request.head) return null;
            if (!std.mem.startsWith(u8, request.path, question_path)) return null;
            // A page of another site could fill the places. Absent: a
            // browser says it on a trustworthy address alone, and a phone
            // on the network asks over plain http.
            switch (request.cross_site.sec_fetch_site) {
                .absent => {},
                .one => |site| if (!std.mem.eql(u8, site, "same-origin")) return null,
                .repeated => return null,
            }
            const seen_text = request.path[question_path.len..];
            if (seen_text.len == 0 or seen_text.len > version_size) return null;
            const seen = version_of(seen_text);

            const now = version(server);
            if (news(server, &now, &seen)) {
                conn.set_response(0, answer_write(conn, &now), .close);
                return .pending;
            }
            const state = &server.changes;
            if (state.held.count() == questions_max) {
                const oldest = state.held.slice()[0].seen;
                answer_held(server, 0, &oldest);
            }
            state.held.push(.{ .conn = conn, .seen = seen, .since_tick = server.tick_count });
            return .pending;
        }

        fn answer_held(server: *Server, index: usize, text: *const Version) void {
            const held = server.changes.held.ordered_remove(index);
            // Nothing else answers it or lets its connection go.
            assert(held.conn.state == .ready);
            assert(held.conn.identity == null);
            server.respond(held.conn, 0, answer_write(held.conn, text), .close);
        }

        fn answer_write(conn: *Connection, text: *const Version) u32 {
            const response = std.fmt.bufPrint(&conn.send_buf, "HTTP/1.1 200 OK\r\n" ++
                "Content-Type: text/plain\r\n" ++
                "Cache-Control: no-store\r\n" ++
                "Content-Length: {d}\r\n" ++
                "Connection: close\r\n" ++
                "\r\n" ++
                "{s}", .{ text.count(), text.const_slice() }) catch unreachable;
            return @intCast(response.len);
        }

        /// The element that says a document's version, into `buffer`.
        fn word_write(server: *const Server, posted: bool, buffer: *[word_size_max]u8) []const u8 {
            const now = version(server);
            return std.fmt.bufPrint(buffer, word_open ++ "{s}{s}" ++ word_close, .{
                now.const_slice(), if (posted) posted_word else "",
            }) catch unreachable;
        }

        /// Put the version into the document of `document_size` bytes at the start of
        /// `buffer`, before its last `script_size` bytes, the answer
        /// script, which stays the document's last node
        /// (`client_wire.document_write`). Returns the document's size.
        ///
        /// A document that leaves no room for it goes without, and its
        /// page is not drawn again after a save: a development server
        /// refuses no page that the shipped one shows.
        pub fn word_insert(
            server: *const Server,
            posted: bool,
            buffer: []u8,
            document_size: usize,
            script_size: usize,
        ) usize {
            if (comptime !built) return document_size;
            if (!runs(server)) return document_size;
            assert(script_size > 0);
            assert(script_size <= document_size);
            var word_buffer: [word_size_max]u8 = undefined;
            const word = word_write(server, posted, &word_buffer);
            if (document_size + word.len > buffer.len) return document_size;
            const at = document_size - script_size;
            stdx.copy_right(
                .exact,
                u8,
                buffer[at + word.len ..][0..script_size],
                buffer[at..document_size],
            );
            stdx.copy_disjoint(.exact, u8, buffer[at..][0..word.len], word);
            return document_size + word.len;
        }

        /// Make the failure page of `len` bytes in `buffer`, a
        /// navigation's, one that is loaded again by itself after the next
        /// save: the engine, the version, and an answer script that says
        /// nothing, after the document. Returns its new length.
        pub fn failure_page_watch(
            server: *const Server,
            posted: bool,
            buffer: []u8,
            len: u32,
        ) u32 {
            if (comptime !built) return len;
            if (!runs(server)) return len;
            // A project with no page code has no engine to load.
            if (!App.engine) return len;
            var tail: [client_wire.element_size + word_size_max + script_empty_size]u8 = undefined;
            const build = server.bounds.engine_build;
            client_wire.element_write(tail[0..client_wire.element_size], build);
            var word_buffer: [word_size_max]u8 = undefined;
            const word = word_write(server, posted, &word_buffer);
            stdx.copy_disjoint(.inexact, u8, tail[client_wire.element_size..], word);
            const pos = client_wire.element_size + word.len;
            const script_size = client_wire.script_write(tail[pos..], .{
                .build = build,
                .sum = client_wire.sum(&.{}),
            }, false, &.{});
            assert(script_size == script_empty_size);
            return failure_page.development_append(buffer, len, tail[0 .. pos + script_size]);
        }

        const script_empty_size = client_wire.script_size(&.{}, false);
    };
}

comptime {
    // Room for the tail beside the longest failure page.
    assert(failure_page.development_response_size_max + 1024 <= http.send_buf_max);
    assert(word_size_max + client_wire.element_size + 256 <= 1024);
}
