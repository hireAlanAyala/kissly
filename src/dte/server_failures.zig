//! The server's side of the failure record (`failure_record.zig`): the
//! reference each operation takes with its slot, the one log line every
//! failure gets, and the record a failed request leaves, written where
//! the slot is given up on (`cancel_slot`). It owns the reference, the
//! line and the record; when a slot is given up on is the pipeline's
//! (`server.zig`). Functions that take the server (`Server.Failures`).
//!
//! Where a failure is answered without a slot (no sidecar ready, every
//! slot stuck: `dispatch_sidecar`; a cross-site write refused:
//! `cross_site_refuse`), there is no reference: its page has none, and
//! no record is written.
//!
//! Every kind of operation is recorded: a request (its first render of a
//! stream too, which is told to ask again and shows the user nothing), a
//! stream's re-render, an operation submitted for a worker's run, and a
//! cron's run that is given up on (`slot_failed`, but a cron's refusal
//! for room: `record_wanted`), a cron's run whose CALL never went out
//! (`cron_unsent`), and a worker's run that did not return
//! (`worker_run_failed`). A worker's run holds no slot: it takes a
//! reference of its own when its CALL is sent
//! (`WorkerDispatch.Entry.reference`), and its record names its
//! dispatch and its attempt (always 1: a run is never run again).
//!
//! With call records kept (`--failures=calls`, `kissly dev`), every
//! CALL of a slot that the sidecar answered and the server took is
//! recorded too, when the server is done with it and nothing failed it
//! (`call_done`): a request's (both of two round trips, or of one
//! rerouted, a record each under its one reference), a submitted
//! operation's (both of its two), a cron's run's, a stream's
//! re-render's. A CALL whose operation fails is in that failure's
//! record and in no other. A worker's run is not: it is never
//! replayed.
//!
//! Every record says how long its CALL took (`failure_record.Duration`),
//! in ticks: from the tick its CALL was sent in (`pending_since`, kept
//! for the response timeout already) to the tick its answer arrived in
//! (`call_answered`), or the tick the server gave up on it.
//!
//! With failure pages showing their record (`--development`,
//! `kissly dev`), the record of a failed request is kept for its page
//! (`failure_page.Development`), which the server writes right after
//! (`page_write`).

const std = @import("std");
const assert = std.debug.assert;
const marks = @import("marks.zig");
const failure_record = @import("failure_record.zig");
const failure_words = @import("failure_words.zig");
const protocol = @import("protocol.zig");
const constants = @import("constants.zig");
const project_shapes = @import("project.zig");
const failure_page = @import("failure_page.zig");
const cross_site = @import("cross_site.zig");
const declines = @import("declines.zig");
const http = @import("http.zig");
const route_table = @import("route_table.zig");
const handler_random = @import("handler_random.zig");
const reference_given = @import("reference_given.zig");
const server_file = @import("server.zig");
// The server's scope: these lines are the server's, wherever they are.
const log = marks.wrap_log(std.log.scoped(.server));

const CancelOutcome = server_file.CancelOutcome;
const CommitStage = server_file.CommitStage;

pub fn ServerFailuresType(comptime App: type, comptime Server: type) type {
    return struct {
        const PipelineSlot = Server.PipelineSlot;
        const Connection = std.meta.Child(@FieldType(Server, "connections"));

        /// Why a slot is given up on: the cause, and the sidecar's own
        /// text when it answered with the failure flag, the database's
        /// when it refused a handler's write, or the server's own
        /// (`text_required`).
        pub const Failure = struct {
            cause: failure_record.Cause,
            text: []const u8 = "",
            /// The action whose route turned the request away
            /// (`route_declined`), which the slot does not name; null
            /// for any other cause.
            operation: ?App.Operation = null,
            /// One of many saves refused alike, after the first: said and
            /// recorded as a number (`server_saves.zig`), not by itself,
            /// so that a busy site fills neither the log nor the record.
            counted: bool = false,
        };

        comptime {
            // Every stage but idle has its number in the record.
            for (std.enums.values(CommitStage)) |stage| {
                if (stage == .idle) continue;
                assert(@hasField(failure_record.Stage, @tagName(stage)));
            }
            assert(std.enums.values(failure_record.Stage).len ==
                std.enums.values(CommitStage).len - 1);
            assert(@sizeOf(App.Operation) <= @sizeOf(protocol.OperationValue));
            // The development page shows an operation's and a stage's
            // name whole.
            @setEvalBranchQuota(project_shapes.branches_max);
            for (std.meta.fieldNames(App.Operation)) |name| {
                assert(name.len <= failure_page.name_max);
            }
            for (std.meta.fieldNames(CommitStage)) |name| {
                assert(name.len <= failure_page.name_max);
            }
            // A record states a tick's length in a u16.
            assert(constants.tick_ms > 0);
            assert(constants.tick_ms <= std.math.maxInt(u16));
        }

        /// The most CALLs one operation sends: two round trips, or one
        /// whose route was rerouted (its second CALL is the handle's).
        const calls_max = 2;

        /// A new reference, for a slot being taken: from the server's
        /// random source (the state machine's, seeded at start and by
        /// the simulation's seed), so a simulation is the same for its
        /// seed. Never zero: zero is an idle slot's.
        pub fn reference_take(server: *Server) u128 {
            while (true) {
                const reference = server.state_machine.prng.int(u128);
                @import("stdx").maybe(reference == 0);
                if (reference != 0) return reference;
            }
        }

        /// Open the door for references given from outside
        /// (`reference_given.zig`): from here on a request's reference
        /// and its new visitor are the ones its `Benchmark-Reference`
        /// header states. False, and nothing changes, on any server but
        /// a development server whose key is the published one: the
        /// admin socket's `references_given` (`kissly benchmark`, on
        /// its own servers) is the one caller.
        pub fn references_give(server: *Server) bool {
            if (server.failure_development == null) return false;
            if (!server.state_machine.secret_key.published()) return false;
            server.references_given = true;
            return true;
        }

        /// What the request `conn` holds was given, where a value is
        /// taken from it. Asserted here, where the door is used, and
        /// not only where it was opened: development data, and the
        /// published key. The key's compare is 16 words, paid by a
        /// benchmark's server alone.
        fn reference_given_read(
            server: *const Server,
            conn: *const Connection,
        ) ?reference_given.Given {
            assert(server.references_given);
            assert(server.failure_development != null);
            assert(server.state_machine.secret_key.published());
            assert(conn.request != null);
            return reference_given.read(conn.recv_buf[0..conn.request_consumed]);
        }

        /// A request's slot takes the reference its request was given,
        /// in place of the one just drawn. An operation the server
        /// began itself (a completion, a cron's run, a stream's
        /// re-render) was given none and keeps its own, as a request
        /// without the header does.
        fn reference_given_take(server: *Server, slot: *PipelineSlot) void {
            assert(slot.reference != 0);
            if (slot.kind != .request) return;
            const given = reference_given_read(server, slot.connection.?) orelse return;
            slot.reference = given.reference;
        }

        /// Who asks, once per request, where it is admitted
        /// (`StateMachine.resolve_identity`). A visitor the server would
        /// draw is the one the request was given, on a server that
        /// takes references from outside.
        pub fn identity_resolve(server: *Server, conn: *const Connection) App.Identity {
            var identity = server.state_machine.resolve_identity(conn.request.?.identity_cookie);
            assert(identity.visitor != 0);
            if (identity.is_new_visitor and server.references_given) {
                if (reference_given_read(server, conn)) |given| identity.visitor = given.visitor;
            }
            return identity;
        }

        /// A slot being taken takes its reference and, with it, the
        /// seed its handlers' randomness is drawn from
        /// (`handler_random.zig`): one HMAC of the reference under the
        /// server's secret key. The reference is shown (failure pages,
        /// log lines); the key is what keeps the seed from following
        /// from it. Both stay the slot's until `pipeline_reset`, and
        /// every CALL of its operation carries the seed.
        pub fn slot_reference_take(server: *Server, slot: *PipelineSlot) void {
            assert(slot.kind != .none);
            assert(slot.reference == 0);
            assert(slot.now_us > 0);
            slot.reference = reference_take(server);
            // The one question a site's request pays for the door.
            if (server.references_given) reference_given_take(server, slot);
            slot.random = .{ .seed = handler_random.seed_derive(
                server.state_machine.secret_key,
                slot.reference,
            ) };
        }

        /// The operation a failure is of. The slot names it, but for a
        /// request whose operation the sidecar was to decide: a CALL
        /// of two round trips (the slot's is still the root), or of one
        /// whose route the sidecar was asked to run (the slot's is the
        /// server's guess, and another operation's route may have taken
        /// it). There the sidecar's failure text names it, as its SDK
        /// writes every failure of a phase: `[phase] .operation: why`.
        /// Used for the log and the record only, never to dispatch: a
        /// text that names no operation leaves the slot's. A route that
        /// turned a request away names its own (`Failure.operation`).
        pub fn operation_of(slot: *const PipelineSlot, text: []const u8) App.Operation {
            assert(slot.stage != .idle);
            if (slot.channel == null) return if (slot.msg_set) slot.msg().operation else .root;
            const named = slot.sidecar.operation;
            if (named != .root and !slot.sidecar.route_requested) return named;
            return text_operation(text) orelse named;
        }

        /// The operation a sidecar's failure text begins with
        /// (`[phase] .operation: `), or null.
        fn text_operation(text: []const u8) ?App.Operation {
            if (text.len == 0 or text[0] != '[') return null;
            const phase_end = std.mem.indexOf(u8, text, "] .") orelse return null;
            // A phase is a word: route, prefetch, handle, render.
            if (phase_end > "prefetch".len + 1) return null;
            const name_start = phase_end + "] .".len;
            const name_end = std.mem.indexOfScalarPos(u8, text, name_start, ':') orelse
                return null;
            return App.Operation.from_string(text[name_start..name_end]);
        }

        /// A RESULT with the failure flag, to a request region's CALL:
        /// why its slot is given up on. Its data is the failure's class,
        /// place and text (`protocol.parse_failure`, protocol 28): the
        /// cause is the class's (`Cause.of_class`), and the log and the
        /// record say the text and then the place, on one line
        /// (`protocol.Failure.said`). Data that is not a failure's is no
        /// correct sidecar's: `answer_violation`,
        /// its process given up on. Of any class, the process that
        /// answered takes its next CALL (the adapters' contract, 2.7):
        /// nothing of a phase outlives its CALL in a correct SDK, and one
        /// that cannot vouch for its own state ends itself.
        pub fn answered_failure(
            server: *Server,
            slot: *const PipelineSlot,
            data: []const u8,
        ) Failure {
            const failure = protocol.parse_failure(data) orelse {
                log.mark.warn("ref={x:0>32}: .{s}: sidecar: a failure whose {d} bytes are " ++
                    "not one of protocol {d}", .{
                    slot.reference,
                    @tagName(slot.sidecar.operation),
                    data.len,
                    protocol.protocol_version,
                });
                return .{ .cause = .answer_violation };
            };
            const said = failure.said(&server.failure_text_buf);
            return .{
                .cause = failure_record.Cause.of_class(failure.class, false),
                .text = said,
            };
        }

        /// A request that an action's `route` turned away
        /// (`protocol.RouteDeclined`): the one line it gets, and its
        /// cause, for its record. Its client is answered as one no route
        /// takes; in development its answer says the same words. Null
        /// when no route of the process's took it. Where every CALL is
        /// kept, each has its line, as it has its record; on a server
        /// users reach, `declines.zig` bounds those a visitor can cause.
        pub fn route_declined(
            server: *Server,
            slot: *const PipelineSlot,
            declined: protocol.RouteDeclined,
            operation: App.Operation,
        ) ?Failure {
            assert(slot.connection != null);
            assert((operation == .root) == (declined.decline == .no_match));
            const how = failure_page.Declined.of(declined.decline);
            const line_wanted = calls_kept(server) or !declines.visitors(declined.decline) or
                server.declines.line_wanted(operation, how, server.tick_count);
            const cause = failure_record.Cause.of_decline(declined.decline) orelse {
                if (line_wanted) log.mark.warn("ref={x:0>32}: turned away: {s}", .{
                    slot.reference, failure_page.declined_words(how),
                });
                return null;
            };
            const text = failure_page.declined_id_write(
                &server.failure_text_buf,
                how,
                declined.text,
            );
            if (line_wanted) log.mark.warn("ref={x:0>32}: .{s}: turned away: {s}", .{
                slot.reference,
                @tagName(operation),
                text,
            });
            return .{ .cause = cause, .text = text, .operation = operation };
        }

        /// The action whose address a request has but for its `:id`, and
        /// what stands there: of a request that `Server.native_route`
        /// found no route for. Null when the id is not what is wrong. A
        /// HEAD is no route's whatever its address.
        pub fn address_id_malformed(request: *const http.Request) ?struct {
            operation: App.Operation,
            text: []const u8,
        } {
            if (request.head) return null;
            const query = std.mem.indexOfScalar(u8, request.path, '?') orelse request.path.len;
            @setEvalBranchQuota(project_shapes.branches_max);
            const missed = route_table.find_id_malformed(
                App.routes,
                request.method,
                request.path[0..query],
            ) orelse return null;
            assert(missed.text.len > 0);
            return .{ .operation = App.routes[missed.index].operation, .text = missed.text };
        }

        /// The line of a request the server itself turned away: its
        /// address is no route's (the root's operation), or one's but for
        /// its `:id` (`address_id_malformed`), or the route of a Zig
        /// action, `operation`, returned null. Any visitor can ask for
        /// each without end, so it is bounded as `route_declined`'s lines
        /// are, and counted with them. No record.
        ///
        /// The path alone: what follows its `?` is what a visitor typed
        /// or was sent (a search, an address, a token of a mail), and is
        /// said by its size.
        pub fn request_unmapped(
            server: *Server,
            conn: *const Connection,
            operation: App.Operation,
        ) void {
            assert(conn.state == .ready);
            const request = &conn.request.?;
            const missed = if (operation == .root) address_id_malformed(request) else null;
            const said = if (missed) |value| value.operation else operation;
            const declined: failure_page.Declined = if (missed != null)
                .address_id_malformed
            else if (operation == .root) .no_match else .returned_null;
            if (!calls_kept(server) and
                !server.declines.line_wanted(said, declined, server.tick_count)) return;
            const path_len = std.mem.indexOfScalar(u8, request.path, '?') orelse request.path.len;
            var query_buffer: [query_said_max]u8 = undefined;
            log.mark.warn("unmapped request: {s} {s}{s} fd={d}{s}{s}: {s}", .{
                if (request.head) "HEAD" else @tagName(request.method),
                request.path[0..path_len],
                query_said(&query_buffer, request.path.len - path_len),
                conn.fd,
                if (said == .root) "" else ": .",
                if (said == .root) "" else @tagName(said),
                failure_page.declined_id_write(
                    &server.failure_text_buf,
                    declined,
                    if (missed) |value| value.text else "",
                ),
            });
        }

        const query_said_max = " (and a query of  bytes)".len + std.math.log10(
            @as(usize, std.math.maxInt(u32)),
        ) + 1;

        /// The size of a query, its `?` counted, or nothing when the
        /// address has none.
        fn query_said(buffer: *[query_said_max]u8, size: usize) []const u8 {
            assert(size <= std.math.maxInt(u32));
            if (size == 0) return "";
            return std.fmt.bufPrint(
                buffer,
                " (and a query of {d} bytes)",
                .{size},
            ) catch unreachable; // `query_said_max`.
        }

        /// What waits for a server started with `--development`
        /// (`Server.failure_development`) to stop, after an assertion
        /// (class `assertion`, cause `sidecar_assertion`; piece 9.5):
        /// its record is written, then its page is sent (a request's),
        /// then the server stops (`Server.Stop.assertion`), and `kissly
        /// dev` says the record's text and starts it again at the next
        /// save. A server users reach is never started so: there the
        /// request fails, and the server goes on.
        pub const AssertionStop = struct {
            /// The connection the failure page goes on, or null: no
            /// client (a cron's run, a submitted operation, a stream's
            /// re-render, a worker's run).
            connection: ?*const Connection,
            /// The tick the assertion was recorded in. The page is given
            /// at most `assertion_stop_ticks_max` to go: a client that
            /// reads nothing does not keep the server running.
            tick: u32,
        };

        /// 1 second of ticks: a page of a few KiB to a client on the
        /// same machine goes in well under one tick.
        pub const assertion_stop_ticks_max = @divExact(1000, constants.tick_ms);

        /// An assertion was recorded (`reference`): on a development
        /// server, the stop is asked once its page is sent
        /// (`assertion_stop_check`). The first assertion is the one the
        /// server stops for.
        fn assertion_stop_wait(server: *Server, connection: ?*const Connection) void {
            if (server.failure_development == null) return;
            if (server.assertion_stop != null) return;
            server.assertion_stop = .{ .connection = connection, .tick = server.tick_count };
        }

        /// Each tick, and after the IO's callbacks: an assertion waiting
        /// to stop the server stops it once its page is no longer being
        /// sent, or past its bound.
        pub fn assertion_stop_check(server: *Server) void {
            const waiting = server.assertion_stop orelse return;
            assert(server.failure_development != null);
            const sending = if (waiting.connection) |connection|
                connection.state == .sending
            else
                false;
            const waited = server.tick_count -% waiting.tick;
            if (sending and waited < assertion_stop_ticks_max) return;
            Server.Processes.stop_ask(server, .assertion);
        }

        /// The causes whose record always says more in its text: the
        /// statement that did not run, what a handle returned, or what
        /// there was no room for.
        fn text_required(cause: failure_record.Cause) bool {
            return switch (cause) {
                .status_unknown, .get_writes, .no_room, .pack_not_shown => true,
                else => cause.of_statement() or cause.declined() or cause.of_pack(),
            };
        }

        /// A slot given up on, before its client is answered and the
        /// slot reset: the one line every failure gets, with its
        /// reference, and a failed request's record. `unmapped` is not
        /// a failure of the operation's: the request is one the app does
        /// not accept, and has its line already (`route_declined`). It
        /// is recorded when an action's route turned it away.
        pub fn slot_failed(
            server: *Server,
            slot: *const PipelineSlot,
            outcome: CancelOutcome,
            failure_maybe: ?Failure,
        ) void {
            assert(slot.stage != .idle);
            assert(slot.reference != 0);
            // Pair: `unmapped` is the one outcome that may have no cause,
            // and the only one of a cause that is a route's.
            if (failure_maybe == null) assert(outcome == .unmapped);
            const failure = failure_maybe orelse return;
            assert((outcome == .unmapped) == failure.cause.declined());
            assert((failure.operation != null) == failure.cause.declined());
            // The text is the sidecar's (what a handler threw), the
            // database's (why it ran no statement: `Storage.raw_error`)
            // or the server's (`text_required`).
            if (failure.text.len > 0) {
                assert(failure.cause.answered_by_sidecar() or failure.cause == .query_failed or
                    text_required(failure.cause));
            }
            if (text_required(failure.cause)) assert(failure.text.len > 0);
            assert(failure.text.len <= protocol.failure_text_max);
            // Only a sidecar's text names an operation (`operation_of`).
            const operation = failure.operation orelse operation_of(
                slot,
                if (failure.cause.answered_by_sidecar()) failure.text else "",
            );
            // Where every CALL is kept, each has its line and its record.
            if (failure.counted and !calls_kept(server) and
                server.failure_development == null) return;
            if (outcome != .unmapped) log.mark.warn("ref={x:0>32}: error[{s}]: {s} .{s} " ++
                "({s}, {s}): {}", .{
                slot.reference,
                @tagName(failure.cause),
                @tagName(slot.kind),
                @tagName(operation),
                @tagName(failure_record.kind_of(failure.cause)),
                @tagName(slot.stage),
                failure_words.Line{
                    .cause = failure.cause,
                    .text = failure.text,
                    .saved = failure_words.saved(outcome_of(outcome)),
                },
            });
            // An assertion stops a development server, once its record
            // is written and its page sent (piece 9.5).
            if (failure.cause == .sidecar_assertion) {
                assertion_stop_wait(server, if (slot.kind == .request) slot.connection else null);
            }
            if (!record_wanted(server, slot, outcome, failure.cause)) return;
            const record = record_build(server, slot, operation, outcome, failure);
            const written = record_write(server, &record);
            // Only a request's client is given a page.
            if (slot.kind != .request) return;
            if (outcome == .unmapped) return;
            const development = server.failure_development orelse return;
            development.shown_set(.{
                .reference = record.reference,
                .operation = @tagName(operation),
                .stage = @tagName(slot.stage),
                .cause = failure.cause,
                .applied_op = record.applied_op,
                .call_duration = record.call_duration,
                .text = failure.text,
                .written = written,
                .frames_kept = written != null and server.failures.?.inputs and
                    record.call.len > 0,
            });
        }

        /// Write the failure page into `buffer` (`failure_page.zig`):
        /// the production page, or, with failure pages showing their
        /// record (`--development`), the page with the record under
        /// its message, kept by `slot_failed` just before (`cancel_slot`
        /// records, then answers). `reference` null is a request
        /// answered before it held a slot.
        pub fn page_write(
            server: *const Server,
            buffer: []u8,
            outcome: failure_page.Outcome,
            words: failure_page.Words,
            client: http.Client,
            set_cookie: ?[]const u8,
            retry_ms: ?u32,
            reference: ?u128,
            method: http.Method,
        ) u32 {
            if (retry_ms != null) assert(client == .engine_stream);
            // A request with no slot is told whether the handlers run.
            if (server.failure_development) |development| {
                development.handlers_ready = server.sidecar_any_ready();
            }
            // The engine's answer carries what its script does.
            if (words == .needs_script) assert(client == .navigation);
            switch (client) {
                // The engine's: its notice, the record in it in
                // development (`failure_page.write_engine`).
                .engine_call, .engine_stream => return failure_page.write_engine(
                    buffer,
                    failure_page.Notice.of(outcome, words),
                    server.bounds.engine_build,
                    set_cookie,
                    retry_ms,
                    reference,
                    server.failure_development,
                ),
                .navigation => {},
            }
            const development = server.failure_development orelse
                return failure_page.write(buffer, outcome, words, set_cookie, reference);
            const len = failure_page.write_development(
                buffer,
                outcome,
                words,
                set_cookie,
                reference,
                development,
            );
            return Server.Changes.failure_page_watch(server, method != .get, buffer, len);
        }

        /// Refuse a cross-site write (`cross_site.zig`): the failure
        /// page, outcome `failed` (asking again cannot work), before the
        /// request is anyone's. No visitor is minted and no cookie set:
        /// a browser whose cookie the cross-site request did not carry
        /// keeps it. No slot, so no reference and no record. One warning,
        /// at most `cross_site.refusals_warned_per_tick_max` a tick; its
        /// headers are someone else's bytes and are not logged. With
        /// `--development` the page names the cause and the headers.
        pub fn cross_site_refuse(
            server: *Server,
            conn: *Connection,
            decision: cross_site.Decision,
            headers: *const http.CrossSiteHeaders,
        ) void {
            assert(decision != .pass);
            assert(conn.state == .ready);
            // Pair: refused before `try_dispatch` resolved who asks.
            assert(conn.identity == null);
            if (server.cross_site_refusals.warn_wanted()) {
                log.mark.warn("cross-site write refused: {s} fd={d}", .{
                    @tagName(decision),
                    conn.fd,
                });
            }
            server.tracer.count(.{ .requests_by_failure = .{ .outcome = .failed } }, 1);
            comptime assert(failure_page.development_response_size_max <= http.send_buf_max);
            // The engine's call: its notice, the page's outcome, and in
            // development the same section a navigation is shown.
            const client = conn.client();
            const retry_ms = Server.StreamRenders.poll_retry(server, conn);
            const len = switch (client) {
                .engine_call, .engine_stream => if (server.failure_development != null)
                    failure_page.write_engine_refused_development(
                        &conn.send_buf,
                        server.bounds.engine_build,
                        retry_ms,
                        @tagName(decision),
                        headers,
                    )
                else
                    failure_page.write_engine(
                        &conn.send_buf,
                        .failed,
                        server.bounds.engine_build,
                        null,
                        retry_ms,
                        null,
                        null,
                    ),
                .navigation => if (server.failure_development != null)
                    failure_page.write_refused_development(
                        &conn.send_buf,
                        @tagName(decision),
                        headers,
                    )
                else
                    failure_page.write(&conn.send_buf, .failed, .outcome, null, null),
            };
            assert(len > 0);
            server.respond(conn, 0, len, .close);
        }

        /// A CALL was sent for the slot: its number in the operation,
        /// and the stage it waits in, for the record that will hold it.
        pub fn call_sent(slot: *PipelineSlot, stage: CommitStage) void {
            assert(slot.channel != null);
            assert(slot.reference != 0);
            assert(stage == .handle_pending or stage == .route_prefetch_pending);
            assert(slot.call_number < calls_max);
            // Pair: a route trip is only ever an operation's first CALL.
            if (stage == .route_prefetch_pending) assert(slot.call_number == 0);
            // Pair: a CALL before it was answered (`call_answered`), or
            // none before.
            if (slot.call_number == 0) assert(slot.sidecar.call_ticks == null);
            slot.call_number += 1;
            slot.call_stage = stage;
            slot.sidecar.call_ticks = null;
        }

        /// The slot's CALL was answered: its RESULT arrived
        /// (`shm_on_frame`), whatever it says. How long the CALL took is
        /// the ticks since it was sent. An answer that comes after the
        /// time limit cut the CALL off (its connection being closed for
        /// it) keeps the limit's.
        pub fn call_answered(server: *const Server, slot: *PipelineSlot) void {
            assert(slot.stage == .handle_pending or slot.stage == .route_prefetch_pending);
            assert(slot.call_number >= 1);
            if (slot.sidecar.call_ticks != null) {
                assert(slot.time_limit_passed);
                return;
            }
            slot.sidecar.call_ticks = server.tick_count -% slot.pending_since;
        }

        /// The time limit has passed for the slot's CALL
        /// (`timeout_sidecar_response`): its sidecar's connection is
        /// closed for it, and the close gives the slot up. The CALL took
        /// the limit, whenever the close comes.
        pub fn time_limit_pass(server: *const Server, slot: *PipelineSlot) void {
            assert(slot.stage == .handle_pending or slot.stage == .route_prefetch_pending);
            assert(!slot.time_limit_passed);
            assert(slot.sidecar.call_ticks == null);
            slot.time_limit_passed = true;
            slot.sidecar.call_ticks = server.tick_count -% slot.pending_since;
            assert(slot.sidecar.call_ticks.? >= constants.sidecar_response_timeout_ticks);
        }

        /// How long the slot's last CALL took, or null when it sent none:
        /// to its answer (`call_answered`), or, unanswered, to now, as
        /// the server gives it up.
        fn call_duration(
            server: *const Server,
            slot: *const PipelineSlot,
        ) ?failure_record.Duration {
            if (slot.call_number == 0) {
                assert(slot.sidecar.call_ticks == null);
                return null;
            }
            const ticks = slot.sidecar.call_ticks orelse ticks: {
                // Pair: a CALL that was not answered still waits for it.
                assert(slot.stage == .handle_pending or slot.stage == .route_prefetch_pending);
                break :ticks server.tick_count -% slot.pending_since;
            };
            return .{ .ticks = ticks, .tick_ms = constants.tick_ms };
        }

        /// The server is done with the slot's CALL, and nothing failed
        /// it: the operation's next CALL is about to be written over its
        /// frames (`wal_op_before` null), or the operation committed
        /// (`wal_op_before`: the log's next entry before its writes, 0
        /// with no log). With call records kept, the CALL and its answer
        /// are recorded now.
        ///
        /// Not when the answer is taken: past that the operation can
        /// still fail (its writes, its queries, the mutation turn's
        /// wait), and its failure record holds the same CALL. A commit is
        /// the last step that can fail, and the next CALL the last moment
        /// the frames are there: recorded at either, a CALL has one
        /// record, and the last one knows the log entry its writes went
        /// into.
        pub fn call_done(server: *Server, slot: *const PipelineSlot, wal_op_before: ?u64) void {
            assert(slot.channel != null);
            assert(slot.reference != 0);
            assert(slot.call_number >= 1);
            assert(slot.call_number <= calls_max);
            switch (slot.stage) {
                .execute_route_prefetch => assert(wal_op_before == null),
                .execute_writes => assert(wal_op_before != null),
                else => unreachable,
            }
            const writer = server.failures orelse return;
            if (!writer.calls) return;
            var record = call_record(server, slot);
            if (wal_op_before) |op_before| {
                if (server.wal) |wal| {
                    // One entry at most, this operation's.
                    assert(wal.op <= op_before + 1);
                    if (wal.op == op_before + 1) {
                        record.applied_op = op_before;
                        if (!wal.disabled) record.applied_checksum = wal.parent;
                    }
                }
            }
            _ = record_write(server, &record);
        }

        /// A slot let go because its client went (`on_connection_close`):
        /// a CALL whose answer the server took and had not gone on from
        /// (a two-trip request's route trip, its queries waiting for the
        /// mutation turn) is a CALL answered; one still unanswered, or
        /// one already recorded, is not recorded.
        pub fn call_abandoned(server: *Server, slot: *const PipelineSlot) void {
            assert(slot.stage != .idle);
            if (slot.stage != .execute_route_prefetch) return;
            call_done(server, slot, null);
        }

        fn call_record(server: *const Server, slot: *const PipelineSlot) failure_record.Record {
            assert(slot.now_us > 0);
            assert(server.sidecar_bus_wired);
            // Pair: the answer taken named the operation.
            assert(slot.sidecar.operation != .root);
            const frames = server.shm_bus.frames(server.slot_index(slot), slot.sidecar.request_id);
            // Empty when a sidecar wrote over its CALL in shared memory.
            @import("stdx").maybe(frames.call.len == 0);
            var record = failure_record.Record{
                .reference = slot.reference,
                .time_ms = @divFloor(slot.now_us, std.time.us_per_ms),
                .slot_kind = slot_kind_of(slot),
                .operation = @intFromEnum(slot.sidecar.operation),
                .stage = stage_of(slot.call_stage),
                .cause = null,
                .outcome = .answered,
                .call_number = slot.call_number,
                .handlers_fingerprint = slot.channel.?.handlers_fingerprint,
                .call_duration = call_duration(server, slot),
                .call = frames.call,
                .answer = frames.answer,
            };
            if (slot.kind == .submitted) submitted_dispatch_set(&record, slot);
            return record;
        }

        fn slot_kind_of(slot: *const PipelineSlot) failure_record.SlotKind {
            return switch (slot.kind) {
                .request => .request,
                .stream => .stream,
                .submitted => .submitted,
                .cron => .cron,
                .none => unreachable,
            };
        }

        /// `cause`, and where it says only that the database failed, which
        /// of its faults it was (`Storage.raw_disk`): for a statement that
        /// just did not run. Beside the cause and not in it, since the
        /// handlers' SDK is told `protocol.SqlFault`, which has one word
        /// for them.
        pub fn database_cause(
            storage: anytype,
            cause: failure_record.Cause,
        ) failure_record.Cause {
            if (cause != .database_fault) return cause;
            return switch (storage.raw_disk orelse return cause) {
                .not_writable => .database_not_writable,
                .damaged => .database_damaged,
                .not_a_database => .not_a_database,
                .disk_error => .database_fault,
                .disk_full, .locked => unreachable,
            };
        }

        /// Whether a record of every CALL is kept (`--failures=calls`).
        fn calls_kept(server: *const Server) bool {
            const writer = server.failures orelse return false;
            return writer.calls;
        }

        /// What became of the record, or null when the server keeps none.
        fn record_write(
            server: *Server,
            record: *const failure_record.Record,
        ) ?failure_record.Written {
            const writer = server.failures orelse return null;
            const written = writer.write(record);
            switch (written) {
                .written => server.tracer.count(.failure_records_written, 1),
                .dropped => server.tracer.count(.failure_records_dropped, 1),
                .unwritten => server.tracer.count(.failure_records_unwritten, 1),
            }
            return written;
        }

        /// Whether a slot given up on is recorded. A request's always,
        /// as its client saw a failure (the page, or for a stream's
        /// first render a retry and nothing on the screen); a stream's
        /// re-render always. A submitted operation always: it is not
        /// submitted again for the same cause, and the record says why
        /// it did not commit (after the failure operation, the dispatch
        /// ends with it). A cron's run refused for room the server
        /// lacks now is not a failure: the cron runs again without
        /// counting a failure (`cron.zig`); the line says so.
        ///
        /// A request a route turned away for what a visitor wrote is
        /// recorded only where every CALL is: a visitor who keeps
        /// sending them would push every real failure out of the ring.
        fn record_wanted(
            server: *const Server,
            slot: *const PipelineSlot,
            outcome: CancelOutcome,
            cause: failure_record.Cause,
        ) bool {
            if (cause.of_visitor() and !calls_kept(server)) return false;
            return switch (slot.kind) {
                .request, .stream, .submitted => true,
                .cron => outcome != .no_room,
                .none => unreachable,
            };
        }

        /// A cron's run that ended before its CALL went out: its query
        /// failed, or the CALL could not be sent (`cron_run_send`). Its
        /// stage is `prefetch`, the step it ended in.
        pub fn cron_unsent(
            server: *Server,
            slot: *const PipelineSlot,
            operation: App.Operation,
            failure: Failure,
        ) void {
            assert(slot.kind == .cron);
            assert(slot.stage == .idle);
            assert(slot.reference != 0);
            const cause = failure.cause;
            assert(cause == .query_failed or cause.of_statement() or cause == .send_failed);
            if (cause.of_statement()) assert(failure.text.len > 0);
            if (cause == .send_failed) assert(failure.text.len == 0);
            log.mark.warn("ref={x:0>32}: error[{s}]: cron .{s} ({s}, prefetch): {}", .{
                slot.reference,
                @tagName(cause),
                @tagName(operation),
                @tagName(failure_record.kind_of(cause)),
                failure_words.Line{
                    .cause = cause,
                    .text = failure.text,
                    .saved = failure_words.saved(.failed),
                },
            });
            _ = record_write(server, &.{
                .reference = slot.reference,
                .time_ms = @divFloor(slot.now_us, std.time.us_per_ms),
                .slot_kind = .cron,
                .operation = @intFromEnum(operation),
                .stage = .prefetch,
                .cause = cause,
                .outcome = .failed,
                .failure_text = failure.text,
            });
        }

        /// A worker's run that did not return: one record per run, with
        /// its own reference, its dispatch and its attempt (1: a
        /// dispatch is run once). `text` is the worker's, when it threw,
        /// or the server's, when it refused the run's answer. A run
        /// writes nothing: `nothing_applied`.
        pub fn worker_run_failed(
            server: *Server,
            run: WorkerRun,
            cause: failure_record.Cause,
            text: []const u8,
        ) void {
            assert(run.reference != 0);
            assert(run.dispatch_op > 0);
            assert(run.attempt == 1);
            assert(text.len <= protocol.failure_text_max);
            if (text.len > 0) {
                assert(cause.answered_by_sidecar() or cause == .answer_violation or
                    cause == .worker_deadline);
            }
            // Pair: the run's deadline is its timeout, checked each tick.
            if (cause == .worker_deadline) assert(run.call_ticks > 0);
            _ = record_write(server, &.{
                .reference = run.reference,
                .time_ms = server.state_machine.now_ms,
                .slot_kind = .worker_run,
                .operation = @intFromEnum(run.operation),
                .stage = null,
                .cause = cause,
                .outcome = .nothing_applied,
                .dispatch_op = run.dispatch_op,
                .dispatch_index = run.dispatch_index,
                .attempt = run.attempt,
                .call_duration = .{ .ticks = run.call_ticks, .tick_ms = constants.tick_ms },
                .failure_text = text,
            });
            // A worker's assertion stops a development server too, once
            // its record is written: there is no page (piece 9.5).
            if (cause == .sidecar_assertion) assertion_stop_wait(server, null);
        }

        /// A submitted operation's record names the dispatch it ends,
        /// and which of its submissions it is (`worker_attempt`).
        fn submitted_dispatch_set(record: *failure_record.Record, slot: *const PipelineSlot) void {
            assert(slot.kind == .submitted);
            assert(slot.sidecar.worker_completes_op != 0);
            assert(slot.sidecar.worker_attempt >= 1);
            record.dispatch_op = slot.sidecar.worker_completes_op;
            record.dispatch_index = slot.sidecar.worker_completes_index;
            record.attempt = slot.sidecar.worker_attempt;
        }

        /// What a worker's run's record names.
        pub const WorkerRun = struct {
            reference: u128,
            operation: App.Operation,
            dispatch_op: u64,
            dispatch_index: u8,
            attempt: u32,
            /// From its CALL being sent (`Entry.dispatched_tick`) to its
            /// answer arriving (`Entry.answered_tick`), or to the server
            /// ending it: its deadline, or its process's end.
            call_ticks: u32,
        };

        fn record_build(
            server: *const Server,
            slot: *const PipelineSlot,
            operation: App.Operation,
            outcome: CancelOutcome,
            failure: Failure,
        ) failure_record.Record {
            assert(slot.now_us > 0);
            var record = failure_record.Record{
                .reference = slot.reference,
                .time_ms = @divFloor(slot.now_us, std.time.us_per_ms),
                .slot_kind = slot_kind_of(slot),
                .operation = @intFromEnum(operation),
                .stage = stage_of(slot.stage),
                .cause = failure.cause,
                .outcome = outcome_of(outcome),
                .failure_text = failure.text,
            };
            if (record.outcome == .saved_not_shown) {
                // The log entry the writes went into: the last appended,
                // in this dispatch (`commit_handle`, then `commit_render`).
                if (server.wal) |wal| {
                    assert(wal.op > 1);
                    record.applied_op = wal.op - 1;
                    if (!wal.disabled) record.applied_checksum = wal.parent;
                }
            }
            if (slot.kind == .submitted) submitted_dispatch_set(&record, slot);
            // A Zig handler has no frame (`docs/plans/developer-primitives.md`).
            if (slot.channel != null) {
                assert(server.sidecar_bus_wired);
                const index = server.slot_index(slot);
                const frames = server.shm_bus.frames(index, slot.sidecar.request_id);
                record.call = frames.call;
                record.answer = frames.answer;
                // The frames are its last CALL's, when it sent one, and
                // the code that answered it is the channel's.
                record.call_number = slot.call_number;
                record.call_duration = call_duration(server, slot);
                if (slot.call_number > 0) {
                    record.handlers_fingerprint = slot.channel.?.handlers_fingerprint;
                }
            }
            return record;
        }

        /// Why a sidecar's answer was refused when it was read, as its
        /// record says it.
        pub fn refused(
            server: *Server,
            slot: *const PipelineSlot,
            outcome: CancelOutcome,
        ) Failure {
            if (outcome == .no_room) return no_room(server);
            const cause = refused_cause(slot, outcome);
            // A cause of the handle's with a text of its own is `failed`;
            // a violation found after it is told as itself.
            const told = slot.sidecar.refusal_cause == cause;
            if (told) assert(outcome == .failed);
            return .{ .cause = cause, .text = if (told) slot.sidecar.refusal_text() else "" };
        }

        /// An answer the server had no room for now, a sidecar's or a Zig
        /// handle's: what there was none of, as its refusal said it
        /// (`Workers.dispatches_have_room`, `page_buffer_refused_say`).
        fn no_room(server: *Server) Failure {
            const len = server.no_room_text_len;
            assert(len > 0);
            server.no_room_text_len = 0;
            return .{ .cause = .no_room, .text = server.failure_text_buf[0..len] };
        }

        /// The cause of a sidecar's answer refused when it was read
        /// (`parse_combined_result_into_slot`, a two-trip route result).
        /// An answer that refused with writes it did not keep failed,
        /// not over a limit: its handle's, an application's, cause.
        fn refused_cause(
            slot: *const PipelineSlot,
            outcome: CancelOutcome,
        ) failure_record.Cause {
            const unkept = slot.sidecar.handle_refused_unkept;
            const undeliverable = slot.sidecar.handle_items_undeliverable;
            const unplaceable = slot.sidecar.handle_items_unplaceable;
            if (unkept) assert(outcome == .failed);
            if (undeliverable) assert(outcome == .failed);
            if (unplaceable) assert(outcome == .failed);
            // One of the three at most: a later check runs only after the
            // one before it passed, and the last two are for answers of
            // different forms (`parse_handle_answer`).
            if (unkept) assert(!undeliverable);
            if (unkept) assert(!unplaceable);
            if (undeliverable) assert(!unplaceable);
            return switch (outcome) {
                .violation => .answer_violation,
                .failed => if (slot.sidecar.refusal_cause) |cause|
                    cause
                else if (unkept)
                    .refusal_unkept
                else if (undeliverable)
                    .items_undeliverable
                else if (unplaceable)
                    .items_unplaceable
                else
                    .answer_over_limit,
                .no_log => .no_log,
                // `no_room`, above.
                .no_room => unreachable,
                .unmapped, .nothing_applied, .saved_not_shown => unreachable,
            };
        }

        /// Why a Zig handle was refused (`native_handle_refused`).
        pub fn native_refused(server: *Server, outcome: CancelOutcome) Failure {
            return switch (outcome) {
                .failed => .{ .cause = .handle_refused },
                .no_room => no_room(server),
                .no_log => .{ .cause = .no_log },
                .unmapped, .nothing_applied, .saved_not_shown, .violation => unreachable,
            };
        }

        fn stage_of(stage: CommitStage) failure_record.Stage {
            return switch (stage) {
                .idle => unreachable,
                inline else => |stage_comptime| @field(
                    failure_record.Stage,
                    @tagName(stage_comptime),
                ),
            };
        }

        fn outcome_of(outcome: CancelOutcome) failure_record.Outcome {
            return switch (outcome) {
                .unmapped, .nothing_applied, .no_room => .nothing_applied,
                .failed, .violation, .no_log => .failed,
                .saved_not_shown => .saved_not_shown,
            };
        }

        /// The tick's end for the record: a tick's drops are said in one
        /// line (`Writer.tick`); each was counted when it was dropped.
        pub fn tick(server: *Server) void {
            assertion_stop_check(server);
            server.cross_site_refusals.tick();
            server.declines.tick(server.tick_count);
            const too_large = server.bounds.refusals.tick(server.connections);
            if (too_large > 0) {
                server.tracer.count(.{ .requests_by_failure = .{ .outcome = .failed } }, too_large);
            }
            connections_bound(server);
            const writer = server.failures orelse return;
            const dropped = writer.tick();
            assert(dropped <= writer.dropped);
        }

        /// The connections' bounds in time (`connection_bounds.zig`), and
        /// room for the clients that wait: asked of the kernel only while
        /// every place is taken.
        fn connections_bound(server: *Server) void {
            const bounds = &server.bounds;
            bounds.advance(server.connections);
            if (server.connections_used == server.connections.len) {
                const waiting = server.io.accept_waiting(server.listen_fd);
                bounds.room_make(server.connections, waiting);
            }
            const ended = bounds.ended;
            bounds.ended = .{};
            const tracer = server.tracer;
            if (ended.idle > 0) tracer.count(.connections_ended_idle, ended.idle);
            if (ended.room > 0) tracer.count(.connections_ended_room, ended.room);
            if (ended.request_late > 0) {
                tracer.count(.connections_ended_request_late, ended.request_late);
            }
            if (ended.send_slow > 0) tracer.count(.connections_ended_send_slow, ended.send_slow);
        }
    };
}
