//! The server's answers to the browser's engine
//! (`docs/plans/client-travel.md`, sections 3 and 4): which form a
//! request's answer takes, whether a sidecar's list fits it, measured on
//! the items as the sidecar sent them before any write of the answer is
//! applied, and the answer written. The bytes are `kissly.zig`'s; this
//! file binds them to the pipeline. It owns an answer's form and what
//! is written of it; when a slot answers is the pipeline's
//! (`server.zig`). Functions that take the server (`Server.Answers`), as
//! `server_workers.zig`'s do.
//!
//! A project's pages use the engine when its build says so
//! (`Bounds.engine_build`, `App.engine_page`: the seam the build fills).
//! A server whose build is zero has no engine: every request is
//! answered as before it, `Engine-Request` only giving the order of
//! dispatch.
//!
//! The forms:
//!
//! - `page`: a navigation of a page that does not use the engine: one
//!   document, its html items joined (`App.encode_response`).
//! - `engine_event`: the engine's call (`Engine-Request`), or its
//!   stream: one `answer` event, every item apart, in the list's order.
//! - `engine_document`: a navigation of a page that uses the engine:
//!   the html items, then the answer script, with the policy header.

const std = @import("std");
const assert = std.debug.assert;
const stdx = @import("stdx");
const constants = @import("constants.zig");
const failure_page = @import("failure_page.zig");
const files = @import("files.zig");
const http = @import("http.zig");
const http_response = @import("http_response.zig");
const client_wire = @import("client_wire.zig");
const protocol = @import("protocol.zig");
const sse = @import("sse.zig");
const marks = @import("marks.zig");
const server_file = @import("server.zig");
// The server's scope: these lines are the server's, wherever they are.
const log = marks.wrap_log(std.log.scoped(.server));

const CancelOutcome = server_file.CancelOutcome;

pub const Form = enum { page, engine_event, engine_document };

pub fn ServerAnswersType(comptime App: type, comptime Server: type) type {
    return struct {
        const PipelineSlot = Server.PipelineSlot;
        const Connection = @typeInfo(@FieldType(Server, "connections")).pointer.child;

        /// Look for the handlers' answers, each bus slot once. Stops,
        /// with the rest unread, when no large response buffer is free
        /// and one is coming back from a send (`waits`): the next
        /// answer may be a page that wants it, and is known only once
        /// read, when it could but be refused. An answer left unread
        /// is a slot in flight, so the loop does not sleep: it runs the
        /// IO at once (`Server.wait_next`; a tick that is due comes
        /// first and finds the same) and looks again, starting with the
        /// slot that waited: it is the first to take what came back, so
        /// none waits behind the others for ever. One pass of the IO at
        /// most: a send that does not come back in it is waited for by
        /// nobody (`response_pool.zig`).
        pub fn take(server: *Server) void {
            const pool = &server.response_pool;
            const slots: u8 = constants.pipeline_slots_max;
            assert(pool.take_from < slots);
            const first = pool.take_from;
            pool.take_from = 0;
            for (0..slots) |nth| {
                const bus_slot: u8 = @intCast((first + nth) % slots);
                if (waits(server)) {
                    pool.take_from = bus_slot;
                    return;
                }
                server.shm_bus.check_response(bus_slot);
            }
        }

        /// Whether the look for answers waits for the IO to run.
        fn waits(server: *const Server) bool {
            return server.response_pool.returns_soon(server.io.passes);
        }

        /// The form of the answer to the request on `conn`, routed to
        /// `operation`. A request is the engine's only on a server with
        /// an engine (`http.Client.of`).
        pub fn form(conn: *const Connection, operation: App.Operation) Form {
            switch (conn.client()) {
                .engine_call, .engine_stream => {
                    comptime assert(@TypeOf(App.engine_build) == u128);
                    assert(conn.bounds.engine_build != 0);
                    return .engine_event;
                },
                .navigation => {
                    if (App.engine_page(operation)) return .engine_document;
                    return .page;
                },
            }
        }

        /// Whether the answer read into `slot` keeps its list whole
        /// (`SidecarAnswer.Slot.items_kept`): an engine's form. Set
        /// before the answer is read. A submitted operation's or a
        /// cron's has no browser, and no list it may answer.
        pub fn items_kept(slot: *const PipelineSlot) bool {
            const conn = slot.connection orelse return false;
            return switch (form(conn, slot.sidecar.operation)) {
                .page => false,
                .engine_event, .engine_document => true,
            };
        }

        /// Set, before the answer of `slot` is read, whether it keeps its
        /// list whole (`items_kept`) and whether it may place or remove
        /// (`items_placeable`): one event of the engine's, a call's or a
        /// stream's, and not a navigation's document.
        pub fn items_form_set(slot: *PipelineSlot) void {
            slot.sidecar.items_kept = items_kept(slot);
            const conn = slot.connection orelse {
                assert(!slot.sidecar.items_kept);
                slot.sidecar.items_placeable = false;
                return;
            };
            const placeable = form(conn, slot.sidecar.operation) == .engine_event;
            if (placeable) assert(slot.sidecar.items_kept);
            slot.sidecar.items_placeable = placeable;
        }

        /// The items of the kept list of `slot`.
        pub fn items(
            slot: *const PipelineSlot,
            out: *[protocol.items_max]client_wire.Item,
        ) []const client_wire.Item {
            return client_wire.items_of(slot.sidecar.items(), out);
        }

        /// The stamp of the answer of `slot`: the server's build, and the
        /// sum the sidecar's list was read with
        /// (`handle_items_checksum`), the same as `client_wire.sum`.
        pub fn stamp(slot: *const PipelineSlot) client_wire.Stamp {
            // An engine's form has who asked (`items_kept`).
            const build = slot.connection.?.bounds.engine_build;
            assert(build != 0);
            return .{ .build = build, .sum = slot.sidecar.handle_items_checksum };
        }

        /// The bytes of the answer of `slot` in `form_value`, in the
        /// buffer it is written into: a call's headers and event; a
        /// document's header reserve and document.
        pub fn size(slot: *const PipelineSlot, form_value: Form) usize {
            var out: [protocol.items_max]client_wire.Item = undefined;
            const list = items(slot, &out);
            return switch (form_value) {
                .engine_event => http_response.engine_event_size(list),
                .engine_document => http_response.engine_document_size(
                    list,
                    App.is_live(slot.sidecar.operation),
                ),
                .page => unreachable,
            };
        }

        /// The markup bytes of the list, its html items' and its
        /// placements' past their selectors: what the SDK held to
        /// `page_max` (`answer.ts`), to tell a violation from a failure.
        fn html_size(list: []const client_wire.Item) usize {
            var total: usize = 0;
            for (list) |item| total += client_wire.markup_of(item).len;
            return total;
        }

        /// Null when the engine's answer of `slot` fits its response, in
        /// a large buffer if not in the connection's own; a live
        /// operation's document fits as a stream's event too, so that a
        /// page that loads is a page whose updates fit. Otherwise, with
        /// a warning, the render's failure: an html over what the SDK
        /// lets through (`http_response.answer_page_max`) was refused,
        /// a violation, where the answer was read. Before
        /// `.execute_writes`: nothing is applied of an answer refused
        /// here.
        pub fn refused(slot: *const PipelineSlot, conn: *const Connection) ?CancelOutcome {
            assert(slot.stage == .handle_pending);
            assert(slot.stream == null);
            const form_value = form(conn, slot.sidecar.operation);
            var out: [protocol.items_max]client_wire.Item = undefined;
            const list = items(slot, &out);
            const answer_size = size(slot, form_value);
            const live = App.is_live(slot.sidecar.operation);
            const fits_buffer = answer_size <= http.response_large_max;
            const fits_stream = form_value != .engine_document or !live or
                http_response.stream_event_fits(list);
            if (fits_buffer and fits_stream) return null;
            log.mark.warn("ref={x:0>32}: sidecar: handle RESULT refused: the engine's " ++
                "{s} of .{s} is {d} bytes, the limit is {d}{s}", .{
                slot.reference,
                @tagName(form_value),
                App.operation_name(slot.sidecar.operation),
                if (fits_buffer) client_wire.event_size(list) else answer_size,
                if (fits_buffer) http_response.stream_event_max else http.response_large_max,
                if (fits_buffer) " for a live page's event" else "",
            });
            // Pair: the SDK's `page_max` was held where the answer was
            // read (`sidecar_answer.zig`, `items_read`).
            if (constants.verify) assert(html_size(list) <= http_response.answer_page_max);
            return .failed;
        }

        /// As `refused`, for a stream's render: its event within a
        /// stream's (`http_response.stream_event_fits`).
        pub fn stream_refused(slot: *const PipelineSlot) ?CancelOutcome {
            assert(slot.stage == .handle_pending);
            assert(slot.stream != null);
            var out: [protocol.items_max]client_wire.Item = undefined;
            const list = items(slot, &out);
            if (http_response.stream_event_fits(list)) return null;
            log.mark.warn("ref={x:0>32}: sidecar: handle RESULT refused: the event of .{s} " ++
                "is {d} bytes, a stream's limit is {d}", .{
                slot.reference,
                App.operation_name(slot.sidecar.operation),
                client_wire.event_size(list),
                http_response.stream_event_max,
            });
            // Pair: the SDK's `page_max` was held where the answer was
            // read (`sidecar_answer.zig`, `items_read`).
            if (constants.verify) assert(html_size(list) <= http_response.answer_page_max);
            return .failed;
        }

        /// Whether the connection's own buffer holds the engine's answer
        /// of `slot`, which `refused` let through: else a large one is
        /// reserved (`page_buffer_reserve`).
        pub fn fits_connection(slot: *const PipelineSlot, conn: *const Connection) bool {
            return size(slot, form(conn, slot.sidecar.operation)) <= http.send_buf_max;
        }

        /// Pair: `item_check` (`sidecar_answer.zig`) refused a js or
        /// signals item with a line break, which would end its data line
        /// (`client_wire.event_write`), or with a `<`, which could end the
        /// answer script (`client_wire.script_write`). Walks of the items:
        /// called with `constants.verify` only.
        fn items_verify(list: []const client_wire.Item) void {
            for (list) |item| {
                switch (item.kind) {
                    .html => {},
                    .js, .signals => {
                        assert(std.mem.indexOfAny(u8, item.bytes, "\r\n") == null);
                        assert(std.mem.indexOfScalar(u8, item.bytes, '<') == null);
                    },
                    // Its selector is one line (`selector_length`).
                    .append, .prepend, .before, .after, .remove => {
                        const selector = client_wire.selector_of(item);
                        assert(selector.len >= 1);
                        assert(selector.len <= protocol.selector_max);
                        assert(std.mem.indexOfAny(u8, selector, "\r\n") == null);
                    },
                    .pack => unreachable, // Not written here (`server_packs.zig`).
                }
            }
        }

        /// Write the engine's answer of `slot` into `send_buf`, the
        /// buffer `page_buffer_reserve` chose, with `set_cookie`.
        pub fn write(
            server: *const Server,
            slot: *const PipelineSlot,
            conn: *const Connection,
            send_buf: []u8,
            set_cookie: ?[]const u8,
            retry_ms: ?u32,
        ) http_response.Response {
            // Pair: `StreamRenders.poll_retry` gave it, for this request.
            assert((retry_ms != null) == conn.request.?.polls());
            const form_value = form(conn, slot.sidecar.operation);
            var out: [protocol.items_max]client_wire.Item = undefined;
            const list = items(slot, &out);
            // Pair: `refused` and `page_buffer_reserve` sized the buffer.
            // `size` walks the list: paranoia, verify only.
            const answer_size = if (constants.verify) size(slot, form_value) else send_buf.len;
            if (constants.verify) items_verify(list);
            assert(answer_size <= send_buf.len);
            const stamp_value = stamp(slot);
            switch (form_value) {
                .engine_event => {
                    var pos = sse.encode_headers(send_buf, set_cookie, retry_ms);
                    pos += client_wire.event_write(send_buf[pos..], stamp_value, list);
                    assert(pos <= answer_size);
                    return .{ .offset = 0, .len = @intCast(pos), .after = .close };
                },
                .engine_document => {
                    assert(retry_ms == null);
                    const live = App.is_live(slot.sidecar.operation);
                    const body = send_buf[http_response.header_reserve..];
                    const document_len = client_wire.document_write(body, stamp_value, live, list);
                    if (constants.verify) {
                        assert(http_response.header_reserve + document_len == answer_size);
                    }
                    const len = Server.Changes.word_insert(
                        server,
                        conn.request.?.method != .get,
                        body,
                        document_len,
                        client_wire.script_size(list, live),
                    );
                    assert(http_response.header_reserve + len <= send_buf.len);
                    return http_response.backfill_headers(send_buf, len, set_cookie, true);
                },
                .page => unreachable,
            }
        }

        /// Write the stream's event of `slot` at `sse.stream_event_offset`
        /// of `conn.send_buf`, for `stream_open_written` or
        /// `stream_event_written`: its length.
        pub fn stream_event_write(slot: *const PipelineSlot, conn: *Connection) usize {
            assert(conn.client() == .engine_stream);
            var out: [protocol.items_max]client_wire.Item = undefined;
            const list = items(slot, &out);
            // Pair: `stream_refused` refused an event that does not fit.
            // Walks of the list, up to 64 KiB: paranoia, verify only.
            if (constants.verify) assert(http_response.stream_event_fits(list));
            if (constants.verify) items_verify(list);
            const len = client_wire.event_write(
                conn.send_buf[sse.stream_event_offset..],
                stamp(slot),
                list,
            );
            if (constants.verify) assert(len == client_wire.event_size(list));
            return len;
        }

        /// Whether a native handler's page, for the engine's call, fits
        /// a connection's buffer as one `answer` event of one html item
        /// (`native_write`). A native handler renders one page (Open 4 of
        /// `docs/plans/client-travel.md`): the engine reads it as a list
        /// of one.
        pub fn native_fits(html: []const u8) bool {
            const list = [_]client_wire.Item{.{ .kind = .html, .bytes = html }};
            return http_response.engine_event_size(&list) <= http.send_buf_max;
        }

        /// The most bytes of a native page of one line that
        /// `native_fits`: a connection's buffer less the event stream's
        /// headers and the event's framing. Each line break takes a data
        /// line of its own. For the warning that names the limit.
        pub const native_page_max: u32 = http.send_buf_max - sse.headers_max -
            (client_wire.event_empty_size + client_wire.html_line_overhead);

        /// Write a native handler's page, rendered into the scratch
        /// buffer (`App.render_buf_for_response`), as the engine's call's
        /// answer into `conn.send_buf`.
        pub fn native_write(
            conn: *Connection,
            html: []const u8,
            set_cookie: ?[]const u8,
            retry_ms: ?u32,
        ) http_response.Response {
            assert(conn.client().engine() != null);
            assert((retry_ms != null) == conn.request.?.polls());
            // A walk of the page: `native_fits` said so at the caller.
            if (constants.verify) assert(native_fits(html));
            const list = [_]client_wire.Item{.{ .kind = .html, .bytes = html }};
            const stamp_value: client_wire.Stamp = .{
                .build = conn.bounds.engine_build,
                .sum = client_wire.sum(&list),
            };
            var pos = sse.encode_headers(&conn.send_buf, set_cookie, retry_ms);
            pos += client_wire.event_write(conn.send_buf[pos..], stamp_value, &list);
            return .{ .offset = 0, .len = @intCast(pos), .after = .close };
        }

        /// Tell the page whose call is on `conn`, when it is of another
        /// build than the server's pages, that it is out of date. False, and
        /// nothing done: its own build's, or a request of no page's code.
        pub fn other_build_respond(server: *Server, conn: *Connection) bool {
            const engine = conn.client().engine() orelse return false;
            if (engine.build == server.bounds.engine_build) return false;
            log.mark.debug("engine: a call of another build fd={d}", .{conn.fd});
            notice_respond(server, conn, .out_of_date);
            return true;
        }

        /// The same of a request that was admitted and waited, under `kissly
        /// dev`, where another build may have come meanwhile
        /// (`Server.Changes.build_learn`). A stream holds a place by now: it is
        /// told to ask again, and is told then.
        pub fn build_learned_respond(server: *Server, conn: *Connection) bool {
            if (comptime !App.build_learned) return false;
            const engine = conn.client().engine() orelse return false;
            if (engine.build == server.bounds.engine_build) return false;
            if (server.live.place_of(server.connections, conn) == .none) {
                return other_build_respond(server, conn);
            }
            server.tracer.count(.{ .requests_by_failure = .{ .outcome = .nothing_applied } }, 1);
            Server.StreamRenders.stream_first_render_failed(server, conn, .nothing_applied, null);
            return true;
        }

        /// Answer the engine's call on `conn` with one of its notices
        /// (`failure_page.write_engine`), the connection closed after it.
        pub fn notice_respond(
            server: *Server,
            conn: *Connection,
            notice: failure_page.Notice,
        ) void {
            assert(conn.state == .ready);
            assert(conn.client().engine() != null);
            assert(notice == .out_of_date or notice == .not_done);
            const cookie_header = http_response.format_cookie_header(
                &conn.identity.?,
                .none,
                server.state_machine.secret_key,
            );
            const len = failure_page.write_engine(
                &conn.send_buf,
                notice,
                server.bounds.engine_build,
                if (cookie_header.len > 0) cookie_header.slice() else null,
                Server.StreamRenders.poll_retry(server, conn),
                null,
                null,
            );
            server.respond(conn, 0, len, .close);
        }

        /// In development, answer a request that an action's route turned
        /// away: `unmapped_respond`'s answer, naming the action and why
        /// (`failure_page.declined_words`): `declined` as the handlers'
        /// process said it, or null where the server itself did. That is
        /// a route it runs (a Zig handler's), which returned null, or an
        /// address that is an action's but for its `:id`. An address that
        /// is no action's is answered with those that are
        /// (`address_unknown_respond`). False, and nothing done, in
        /// production, for the engine's call of such an address, and for a
        /// file's or the framework's own.
        pub fn declined_respond(
            server: *Server,
            conn: *Connection,
            declined: ?Declined,
        ) bool {
            if (server.failure_development == null) return false;
            assert(conn.state == .ready);
            const request = &conn.request.?;
            const one = declined orelse native: {
                if (Server.native_route(request.method, request.path)) |match| {
                    break :native Declined{
                        .action = App.operation_name(match.operation),
                        .words = failure_page.declined_words(.returned_null),
                    };
                }
                const missed = Server.Failures.address_id_malformed(request) orelse {
                    if (conn.client().engine() != null) return false;
                    // A file, which no action serves: its own line says why
                    // it is not there (`server_files.zig`).
                    if (std.mem.startsWith(u8, request.path, files.assets_prefix)) return false;
                    // The framework's own addresses, which no action can
                    // have: one that is not served is told as little as in
                    // production, and a packed file's link is not said again.
                    if (std.mem.startsWith(u8, request.path, files.engine_prefix)) return false;
                    address_unknown_respond(server, conn);
                    return true;
                };
                break :native Declined{
                    .action = App.operation_name(missed.operation),
                    .words = failure_page.declined_id_write(
                        &server.failure_text_buf,
                        .address_id_malformed,
                        missed.text,
                    ),
                };
            };

            if (conn.client().engine() != null) {
                const cookie_header = http_response.format_cookie_header(
                    &conn.identity.?,
                    .none,
                    server.state_machine.secret_key,
                );
                const len = failure_page.write_engine_declined_development(
                    &conn.send_buf,
                    server.bounds.engine_build,
                    if (cookie_header.len > 0) cookie_header.slice() else null,
                    Server.StreamRenders.poll_retry(server, conn),
                    one.action,
                    one.words,
                );
                server.respond(conn, 0, len, .close);
                return true;
            }
            // Not a hot path: a developer's own request, turned away.
            const first = "invalid request\n";
            const response = std.fmt.bufPrint(&conn.send_buf, "HTTP/1.1 200 OK\r\n" ++
                "Content-Type: text/plain\r\n" ++
                "Content-Length: {d}\r\n" ++
                "Connection: close\r\n" ++
                "\r\n" ++
                "{s}{s}: {s}\n", .{
                first.len + one.action.len + ": \n".len + one.words.len,
                first,
                one.action,
                one.words,
            }) catch unreachable; // A name is at most `name_max`, the words `declined_words_max`.
            server.respond(conn, 0, @intCast(response.len), .close);
            return true;
        }

        /// The most addresses a page names when none of them was asked
        /// for. What it bounds: the page, in the send buffer with the
        /// path. Why this number: a screen of them; the rest are counted.
        const addresses_said_max = 32;

        /// The most of a path that is said again.
        const path_said_max = 256;

        comptime {
            const names = protocol.route_pattern_max + protocol.operation_name_max;
            const line = path_said_max + names + 64;
            assert((addresses_said_max + 4) * line <= http.send_buf_max);
        }

        /// In development, answer a request whose address no action takes:
        /// with the action that takes it by another method, or else with
        /// the addresses there are.
        fn address_unknown_respond(server: *Server, conn: *Connection) void {
            assert(server.failure_development != null);
            const request = &conn.request.?;
            assert(Server.native_route(request.method, request.path) == null);

            const head_room = 128;
            var stream = std.io.fixedBufferStream(conn.send_buf[head_room..]);
            // Not a hot path: a developer's own request. All of it fits
            // (`addresses_said_max`).
            addresses_write(stream.writer(), request) catch unreachable;
            const body_len = stream.getWritten().len;

            var head_buf: [head_room]u8 = undefined;
            const head = std.fmt.bufPrint(&head_buf, "HTTP/1.1 200 OK\r\n" ++
                "Content-Type: text/plain\r\n" ++
                "Content-Length: {d}\r\n" ++
                "Connection: close\r\n" ++
                "\r\n", .{body_len}) catch unreachable;
            const offset = head_room - head.len;
            stdx.copy_disjoint(.exact, u8, conn.send_buf[offset..head_room], head);
            server.respond(conn, @intCast(offset), @intCast(head.len + body_len), .close);
        }

        fn addresses_write(writer: anytype, request: *const http.Request) !void {
            const path = request.path[0..@min(request.path.len, path_said_max)];
            try writer.print("invalid request\nno action takes {s} {s}{s}\n", .{
                method_word(request.method),
                path,
                if (path.len < request.path.len) "..." else "",
            });
            var others: u32 = 0;
            for (std.enums.values(http.Method)) |method| {
                const match = Server.native_route(method, request.path) orelse continue;
                assert(method != request.method);
                others += 1;
                try writer.print(".{s} takes {s}, at this address\n", .{
                    App.operation_name(match.operation),
                    method_word(method),
                });
            }
            if (others > 0) return;

            try writer.writeAll("the addresses there are:\n");
            for (App.routes(), 0..) |route, index| {
                if (index == addresses_said_max) {
                    try writer.print("  and {d} more\n", .{App.routes().len - index});
                    break;
                }
                try writer.print("  {s} {s} is .{s}\n", .{
                    method_word(route.method),
                    route.pattern,
                    App.operation_name(route.operation),
                });
            }
            if (App.routes().len == 0) try writer.writeAll("  none\n");
        }

        fn method_word(method: http.Method) []const u8 {
            return switch (method) {
                .get => "GET",
                .put => "PUT",
                .post => "POST",
                .delete => "DELETE",
            };
        }

        /// The action whose route turned a request away, and how.
        pub const Declined = struct { action: []const u8, words: []const u8 };
    };
}
