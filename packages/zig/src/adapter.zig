//! The adapter: what answers a CALL with a project's actions. One
//! function, `answer`, given the CALL's name, its request's id and its
//! args, which writes the RESULT into a buffer of the caller's. The loop
//! over the pipe (`replay_pipe.zig`) calls it, and the live loop is to
//! call the same.
//!
//! Working, not official. It answers a request's CALLs: the two of one
//! that takes two trips, and the one of one trip, whose rows the server
//! read before the route ran; and those nobody asked for, a cron's and
//! the prefetch and handle of an action a worker named. A worker's own
//! run is `worker.zig`'s. A CALL it has no code for is answered with a
//! failure that says so.
//!
//! What a CALL holds, a row, or a visitor sent is never asserted on: it
//! is refused with a failure's answer, and the process answers the next
//! CALL. An assertion is on this code's own state, and one that fails
//! ends the process with nothing sent.

const std = @import("std");
const assert = std.debug.assert;
const project = @import("project");
const protocol = @import("protocol");

const action_check = @import("action_check.zig");
const context = @import("context.zig");
const encode = @import("encode.zig");
const json = @import("json.zig");
const memory = @import("memory.zig");
const pack_files = @import("packs.zig");
const Page = @import("page.zig").Page;
const query_reader = @import("query.zig");
const Rows = @import("rows.zig").Rows;
const storage = @import("storage.zig");

const wire = protocol.wire;
const Frame = encode.Frame;

const routes = project.routes(protocol.RouteType(project.Operation));

/// The compile-time steps of a table walked by an operation's name: a
/// project's most operations, each looked at a few times.
const branches_max = 200 * wire.operations_max;

/// `actions` is the table the build writes for Zig in a process
/// (`actions.generated.zig`): for each operation, its phases.
pub fn AdapterType(comptime actions: type) type {
    @setEvalBranchQuota(branches_max);
    const names = std.meta.declarations(actions);
    return struct {
        /// How a request's query is read, for the vectors that say it.
        pub const param_read = query_reader.param_read;

        /// The phase that runs, for the words of what is refused in it.
        const Running = struct { phase: []const u8, operation: []const u8 };

        comptime {
            // Every action's shape, whether or not a CALL reaches it.
            for (names) |name| {
                const Phases = @field(actions, name.name);
                if (@hasDecl(Phases, "worker")) {
                    _ = action_check.WorkerType(name.name, Phases);
                } else {
                    _ = action_check.ActionType(name.name, Phases);
                }
            }
            for (routes) |route| {
                if (!@hasDecl(actions, @tagName(route.operation))) {
                    @compileError("." ++ @tagName(route.operation) ++ " has a route and is not " ++
                        "in the table of actions: run `kissly build`");
                }
            }
        }

        /// Answer one CALL. The bytes returned are `out`'s. What the CALL
        /// used of the adapter's memory is zeros again when it returns.
        pub fn answer(
            call_name: []const u8,
            request_id: u64,
            args: []const u8,
            out: *[wire.frame_max]u8,
        ) []const u8 {
            assert(memory.refused() == null);
            // A run's memory is the machine's, and no request's is.
            assert(!memory.run_on());
            defer memory.clear();

            var running: ?Running = null;
            var frame: Frame = .{ .buffer = out };
            call_answer(call_name, request_id, args, &frame, &running);
            if (memory.refused()) |refusal| {
                // What was written of an answer that is not to be sent is
                // zeros too: it is the caller's to send, and to clear, only
                // what is returned.
                @memset(out[0..frame.used], 0);
                const class = refusal.class.?;
                return failure_answer(request_id, class, refusal.text(), running, out);
            }
            assert(frame.used >= wire.result_prefix_size);
            return out[0..frame.used];
        }

        fn failure_answer(
            request_id: u64,
            class: memory.Class,
            reason: []const u8,
            running: ?Running,
            out: *[wire.frame_max]u8,
        ) []const u8 {
            var words: [wire.failure_text_max + 1]u8 = undefined;
            var stream = std.io.fixedBufferStream(&words);
            const w = stream.writer();
            const cut = if (running) |action|
                w.print("[{s}] .{s}: {s}", .{ action.phase, action.operation, reason })
            else
                w.writeAll(reason);
            // Over its length it is cut, on a character.
            cut catch {};
            const text = wire.text_cut(stream.getWritten(), wire.failure_text_max);

            // The refusal is said: the frame's own writes are not refused.
            memory.clear();
            var frame: Frame = .{ .buffer = out };
            encode.result_begin(&frame, request_id, .failure);
            encode.failure(&frame, class, "", text);
            assert(memory.refused() == null);
            return out[0..frame.used];
        }

        fn call_answer(
            call_name: []const u8,
            request_id: u64,
            args: []const u8,
            frame: *Frame,
            running: *?Running,
        ) void {
            const Call = enum { route_prefetch, handle_render, submitted_prefetch };
            const call = std.meta.stringToEnum(Call, call_name) orelse {
                return memory.refuse(.call_unreadable, "`{s}` is not built in the Zig sidecar, " ++
                    "or is no CALL of this protocol", .{wire.text_cut(call_name, 64)});
            };
            const asked = wire.operation_context_read(args) orelse {
                return memory.refuse(.call_unreadable, "the CALL's context is not one: its " ++
                    "time, who asks, its seed and its order", .{});
            };
            if (call == .route_prefetch and asked.visitor == 0) {
                return memory.refuse(.call_unreadable, "route_prefetch: no visitor", .{});
            }
            var taker: Taker = .{ .bytes = args, .pos = wire.operation_context_size };
            switch (call) {
                .route_prefetch => route_prefetch(request_id, &asked, &taker, frame, running),
                .handle_render => handle_render(request_id, &asked, &taker, frame, running),
                .submitted_prefetch => submitted_prefetch(
                    request_id,
                    &asked,
                    &taker,
                    frame,
                    running,
                ),
            }
        }

        // -------------------------------------------------------------
        // An action nobody asks for: a cron's run, and one a worker names
        // -------------------------------------------------------------

        /// `[operation: u16 BE][id: 16 LE][body_len: u16 BE][body]`: the
        /// first trip of an action the server submits for a worker's run,
        /// or of a cron's run. Its prefetch says what to read, and the
        /// answer is that alone.
        fn submitted_prefetch(
            request_id: u64,
            asked: *const wire.OperationContext,
            taker: *Taker,
            frame: *Frame,
            running: *?Running,
        ) void {
            if (asked.visitor != 0 or asked.user != 0) {
                return memory.refuse(.call_unreadable, "submitted_prefetch: it names a visitor " ++
                    "or a user", .{});
            }
            const operation = std.mem.readInt(u16, taker.take(2)[0..2], .big);
            const id = std.mem.readInt(u128, taker.take(16)[0..16], .little);
            const body = taker.sized();
            if (!taker.finished("submitted_prefetch")) return;
            const call: Routed = .{ .request_id = request_id, .asked = asked, .id = id };
            inline for (names) |name| {
                const Phases = @field(actions, name.name);
                if (!@hasDecl(Phases, "worker") and
                    operation == @intFromEnum(@field(project.Operation, name.name)))
                {
                    const Action = action_check.ActionType(name.name, Phases);
                    if (!Action.unasked) {
                        return memory.refuse(.call_unreadable, "submitted_prefetch: no worker " ++
                            "names .{s}, and it is no cron", .{name.name});
                    }
                    running.* = .{ .phase = "prefetch", .operation = name.name };
                    const data = unasked_data(Action, body) orelse return;
                    var reads: storage.Storage = .{};
                    const declared = prefetch_run(Action, &call, data, &reads, running) orelse
                        return;
                    encode.result_begin(frame, request_id, .success);
                    return declarations_write(Action, &declared.numbers, &reads, frame);
                }
            }
            memory.refuse(.call_unreadable, "submitted_prefetch: the action number {d} has no " ++
                "handlers in this sidecar", .{operation});
        }

        /// The data of an action that runs with no visitor, as the server
        /// gives it. A worker's failed action is given what the server
        /// knows of the run, and may take of it the fields it has a use
        /// for.
        fn unasked_data(comptime Action: type, body: []const u8) ?Action.Data {
            const given = if (body.len > 0) body else "{}";
            const what = "the action's data";
            if (Action.failure) return json.read_lenient(Action.Data, given, what) catch null;
            return json.read(Action.Data, given, what) catch null;
        }

        /// Why a handle_render with no route section cannot be run as the
        /// CALL says who asks; null when it can. TypeScript's
        /// `browserRefusal`.
        fn unasked_refusal(comptime Action: type, browser: bool) ?[]const u8 {
            if (browser) {
                if (Action.asked) return null;
                return if (Action.cron)
                    "a cron's run names a visitor"
                else
                    "a worker submits it and it has no [route], and a request names a visitor";
            }
            return if (Action.unasked) null else "a request has no visitor";
        }

        /// What may dispatch while this handle runs. An action submitted
        /// for a worker's run takes that run's place, and dispatches less.
        fn dispatching_of(comptime Action: type, browser: bool) memory.Dispatching {
            return if (browser or Action.cron) .handle else .handle_submitted;
        }

        // -------------------------------------------------------------
        // The first trip: the route, and what to read
        // -------------------------------------------------------------

        /// A request as it was sent: its method's number, its target, the
        /// query included, and its body.
        const Request = struct { method: u8, target: []const u8, body: []const u8 };

        /// What the server read before the route ran, of a request of one
        /// trip: the action it found, the parameters it gave the action's
        /// reads, and their rows.
        const Whole = struct { operation: u16, params: []const u8, rows: Rows };

        /// `[method: u8][path_len: u16 BE][path][body_len: u16 BE][body]`.
        fn route_prefetch(
            request_id: u64,
            asked: *const wire.OperationContext,
            taker: *Taker,
            frame: *Frame,
            running: *?Running,
        ) void {
            const method = taker.take(1)[0];
            const target = taker.sized();
            const body = taker.sized();
            if (!taker.finished("route_prefetch")) return;
            const request: Request = .{ .method = method, .target = target, .body = body };
            route_run("route_prefetch", request_id, asked, &request, null, frame, running);
        }

        /// Run the one route the request's address is for and, when it
        /// accepts, answer what the CALL asks: what to read, or, given
        /// rows already, the whole request.
        fn route_run(
            call: []const u8,
            request_id: u64,
            asked: *const wire.OperationContext,
            request: *const Request,
            whole: ?*Whole,
            frame: *Frame,
            running: *?Running,
        ) void {
            const method = std.meta.intToEnum(protocol.http.Method, request.method) catch {
                return memory.refuse(.call_unreadable, "{s}: unknown method {d}", .{
                    call, request.method,
                });
            };
            const target = query_reader.text_utf8(request.target);
            const body = query_reader.text_utf8(request.body);
            if (memory.refused() != null) return;

            const query_at = std.mem.indexOfScalar(u8, target, '?');
            const path = target[0 .. query_at orelse target.len];
            const query = if (query_at) |at| target[at + 1 ..] else "";
            @setEvalBranchQuota(branches_max);
            const found = protocol.route_table.find(routes, method, path) orelse {
                // The server found the action by the address: a table that
                // gives none, or another, is not the server's.
                if (whole != null) return memory.refuse(.call_unreadable, "{s}: the server " ++
                    "sent action {d} a request that is no action's", .{
                    call, whole.?.operation,
                });
                encode.result_begin(frame, request_id, .route_declined);
                return encode.route_declined(frame, .{ .decline = .no_match, .operation = 0 });
            };
            inline for (routes, 0..) |route, index| {
                if (index == found.index) {
                    const name = @tagName(route.operation);
                    const Action = action_check.ActionType(name, @field(actions, name));
                    if (whole != null and whole.?.operation != @intFromEnum(Action.operation)) {
                        return memory.refuse(.call_unreadable, "{s}: the server sent action " ++
                            "{d} a request that is .{s}'s", .{ call, whole.?.operation, name });
                    }
                    var params = found.params;
                    query_params_add(route.query_params, query, &params);
                    if (memory.refused() != null) return;
                    running.* = .{ .phase = "route", .operation = name };
                    const message = Action.phases.route(.{
                        .given = params,
                        .query_names = route.query_params,
                    }, body);
                    if (memory.refused() != null) return;
                    if (message) |accepted| return prefetch_answer(
                        Action,
                        request_id,
                        asked,
                        accepted,
                        whole,
                        frame,
                        running,
                    );
                    encode.result_begin(frame, request_id, .route_declined);
                    return encode.route_declined(frame, .{
                        .decline = .returned_null,
                        .operation = @intFromEnum(route.operation),
                    });
                }
            }
            unreachable;
        }

        /// Run the prefetch for what the route gave, and answer with both;
        /// or, when the server has read what it asks for, with the whole
        /// request.
        fn prefetch_answer(
            comptime Action: type,
            request_id: u64,
            asked: *const wire.OperationContext,
            message: context.Message,
            whole: ?*Whole,
            frame: *Frame,
            running: *?Running,
        ) void {
            if (message.operation != Action.operation) {
                return memory.refuse(.threw, "it gave the action .{s}: a route's message is its " ++
                    "own action's", .{@tagName(message.operation)});
            }
            // Zero is how no id is written on the wire.
            const id: u128 = switch (message.id) {
                .none => 0,
                .some => |id| id,
                // As if the route had returned null, and the id told.
                .malformed => |text| {
                    encode.result_begin(frame, request_id, .route_declined);
                    return encode.route_declined(frame, .{
                        .decline = .id_malformed,
                        .operation = @intFromEnum(Action.operation),
                        .text = text,
                    });
                },
                .empty => return memory.refuse(.threw, "it gives the id \"\": an id is 32 " ++
                    "lowercase hex digits, and the action did not run. Give null if the action " ++
                    "has none", .{}),
            };
            // Read back as the handle will read it: what the prefetch is
            // given is what the handle is given.
            const data = json.read(Action.Data, message.data, "the route's data") catch return;
            const call: Routed = .{ .request_id = request_id, .asked = asked, .id = id };
            var reads: storage.Storage = .{};
            const declared = prefetch_run(Action, &call, data, &reads, running) orelse return;

            if (whole) |read| {
                // The rows are for the parameters the server took from the
                // request. The route decides them, and the handle is never
                // given rows read for others.
                if (params_match(&declared.numbers, &reads, read.params)) {
                    memory.statements_clear();
                    const rows_max = &declared.rows_max;
                    return action_run(Action, &call, data, rows_max, &read.rows, frame, running);
                }
            }
            encode.result_begin(frame, request_id, if (whole == null) .success else .rerouted);
            encode.route_result(
                frame,
                @intFromEnum(Action.operation),
                id,
                message.data,
            );
            declarations_write(Action, &declared.numbers, &reads, frame);
        }

        /// What a prefetch asked for, as the server reads it:
        /// `[query_count][queries][key_count][keys]`.
        fn declarations_write(
            comptime Action: type,
            numbers: []const u8,
            reads: *const storage.Storage,
            frame: *Frame,
        ) void {
            const start = frame.used;
            const fields = @typeInfo(storage.QueriesType(Action.Prefetch)).@"struct".fields;
            frame.byte(fields.len);
            inline for (fields, 0..) |field, index| {
                const statement = reads.asked[numbers[index]];
                encode.declaration(frame, field.type.mode, statement.bytes());
            }
            frame.byte(fields.len);
            inline for (fields) |field| encode.key(frame, field.name, field.type.mode);
            if (frame.used - start > wire.declarations_max) {
                memory.refuse(.limit, "its reads, with their SQL and parameters, are {d} " ++
                    "bytes; the most is {d} (declarations_max)", .{
                    frame.used - start, wire.declarations_max,
                });
            }
        }

        /// Run the prefetch, which says what it reads and is never given a
        /// row. Null when it was refused.
        fn prefetch_run(
            comptime Action: type,
            call: *const Routed,
            data: Action.Data,
            reads: *storage.Storage,
            running: *?Running,
        ) ?DeclaredType(storage.QueriesType(Action.Prefetch)) {
            assert(reads.count == 0);
            running.*.?.phase = "prefetch";
            const queries = Action.phases.prefetch(.{
                .id = if (call.id == 0) null else call.id,
                .data = data,
                .visitor = context.visitor_of(
                    @FieldType(Action.RequestContext, "visitor"),
                    call.asked.visitor,
                ),
                .user = if (call.asked.user == 0) null else call.asked.user,
                .now = @divFloor(call.asked.now_us, std.time.us_per_ms),
                .now_us = call.asked.now_us,
                .random = .{ .seed = call.asked.seed },
                .action = @tagName(Action.operation),
                .call = context.CallOrder.of(call.asked),
            }, reads);
            if (memory.refused() != null) return null;
            return queries_check(queries, reads);
        }

        // -------------------------------------------------------------
        // The handle and the render, given the rows
        // -------------------------------------------------------------

        /// `[operation: u16 BE][id: 16 LE][route_len: u16 BE][method: u8,
        /// path][params_len: u16 BE][params][body_len: u16 BE][body]
        /// [packs_len: u16 BE][packs][row_set_count: u8][row_sets]`.
        fn handle_render(
            request_id: u64,
            asked: *const wire.OperationContext,
            taker: *Taker,
            frame: *Frame,
            running: *?Running,
        ) void {
            const operation = std.mem.readInt(u16, taker.take(2)[0..2], .big);
            const id = std.mem.readInt(u128, taker.take(16)[0..16], .little);
            const route = taker.sized();
            const params = taker.sized();
            const body = taker.sized();
            const packs = taker.sized();
            if (taker.short) {
                return memory.refuse(.call_unreadable, "handle_render: the CALL ends inside " ++
                    "its args", .{});
            }
            if (!action_has(operation)) {
                return memory.refuse(.call_unreadable, "handle_render: the action number {d} " ++
                    "has no handlers in this sidecar", .{operation});
            }
            if (route.len == 0 and params.len > 0) {
                return memory.refuse(.call_unreadable, "handle_render: parameters and no route " ++
                    "section", .{});
            }
            if (!pack_files.section_check(packs)) return;
            memory.packs = packs;
            const browser = asked.visitor != 0;
            if (route.len > 0 and !browser) {
                return memory.refuse(.call_unreadable, "handle_render: a request, and no " ++
                    "visitor", .{});
            }
            if (route.len > 0) {
                const request: Request = .{
                    .method = route[0],
                    .target = route[1..],
                    .body = body,
                };
                var whole: Whole = .{
                    .operation = operation,
                    .params = params,
                    .rows = .{ .bytes = taker.bytes, .pos = taker.pos },
                };
                const call = "handle_render";
                return route_run(call, request_id, asked, &request, &whole, frame, running);
            }
            const call: Routed = .{
                .request_id = request_id,
                .asked = asked,
                .id = id,
            };
            inline for (names) |name| {
                const Phases = @field(actions, name.name);
                if (!@hasDecl(Phases, "worker") and
                    operation == @intFromEnum(@field(project.Operation, name.name)))
                {
                    const Action = action_check.ActionType(name.name, Phases);
                    if (unasked_refusal(Action, browser)) |refusal| {
                        return memory.refuse(.call_unreadable, "handle_render: .{s}: {s}", .{
                            name.name, refusal,
                        });
                    }
                    running.* = .{ .phase = "route", .operation = name.name };
                    const given = if (body.len > 0) body else "{}";
                    const data = if (browser)
                        json.read(Action.Data, given, "the route's data") catch return
                    else
                        unasked_data(Action, body) orelse return;
                    // The CALL has the rows and not the reads they are of:
                    // the prefetch is asked again how many each may give.
                    var reads: storage.Storage = .{};
                    const declared = prefetch_run(Action, &call, data, &reads, running) orelse
                        return;
                    memory.statements_clear();
                    const rows_max = &declared.rows_max;
                    var rows: Rows = .{ .bytes = taker.bytes, .pos = taker.pos };
                    return action_run(Action, &call, data, rows_max, &rows, frame, running);
                }
            }
            unreachable;
        }

        fn action_has(operation: u16) bool {
            inline for (names) |name| {
                if (!@hasDecl(@field(actions, name.name), "worker") and
                    operation == @intFromEnum(@field(project.Operation, name.name))) return true;
            }
            return false;
        }

        /// What the route gave, on this trip or the one before.
        const Routed = struct {
            request_id: u64,
            asked: *const wire.OperationContext,
            /// Zero for none, as the CALL has it.
            id: u128,
        };

        fn action_run(
            comptime Action: type,
            call: *const Routed,
            data: Action.Data,
            rows_max: *const [@typeInfo(Action.Prefetch).@"struct".fields.len]u32,
            rows: *Rows,
            frame: *Frame,
            running: *?Running,
        ) void {
            assert(memory.refused() == null);
            running.*.?.phase = "prefetch";
            var prefetched: Action.Prefetch = undefined;
            rows.read_all(Action.Prefetch, rows_max, &prefetched);
            if (memory.refused() != null) return;
            var ctx: Action.HandlerContext = .{
                .id = if (call.id == 0) null else call.id,
                .data = data,
                .visitor = context.visitor_of(
                    @FieldType(Action.HandlerContext, "visitor"),
                    call.asked.visitor,
                ),
                .user = if (call.asked.user == 0) null else call.asked.user,
                .now = @divFloor(call.asked.now_us, std.time.us_per_ms),
                .now_us = call.asked.now_us,
                .random = .{ .seed = call.asked.seed },
                .action = @tagName(Action.operation),
                .call = context.CallOrder.of(call.asked),
                .packs = pack_files.of(Action.Data, data, memory.packs),
                .prefetched = prefetched,
                .status = .ok,
            };
            const browser = call.asked.visitor != 0;

            // All of their memory is the handle's: a prefetch that ran in
            // this CALL has given its own back.
            assert(memory.statements_used == 0);
            var db: storage.Db = .{};
            running.*.?.phase = "handle";
            // Only while the handle runs can a worker be dispatched.
            assert(memory.dispatching == .closed);
            memory.dispatching = dispatching_of(Action, browser);
            const result: context.HandleResult = Action.phases.handle(ctx, &db);
            memory.dispatching = .closed;
            if (memory.refused() != null) return;
            const status = status_find(Action, result.status) orelse {
                // Not one the build read in the handle. The status alone
                // goes to the server, which holds it to the same list and
                // fails the request, its record saying so.
                encode.result_begin(frame, call.request_id, .success);
                return encode.handle_answer(frame, .{ .status = @tagName(result.status) });
            };
            const session, const user = session_read(result.session) orelse return;
            if (result.keep and result.status == .ok) {
                return memory.refuse(.threw, "keep = true beside .ok; the writes of .ok are " ++
                    "kept anyway", .{});
            }

            // Only a request has a browser to sign in or out; a user is
            // revoked from anywhere.
            if (!browser and session != .none and session != .revoke) {
                return memory.refuse(.threw, "it signs a visitor in or out, and no visitor " ++
                    "asked: this run is a cron's, or a worker's action", .{});
            }

            // Nobody asked for a page: nothing renders.
            var page: Page = .{};
            if (Action.asked and browser) {
                ctx.status = status;
                running.*.?.phase = "render";
                Action.phases.render(ctx, &page);
                if (memory.refused() != null) return;
                if (page.count == 0) {
                    return memory.refuse(.threw, "the render wrote nothing on page; every " ++
                        "branch of a render writes its answer: page.html(markup, .{{}}), " ++
                        "page.sig(values) or page.run(code, values)", .{});
                }
            }
            answer_write(frame, call.request_id, &db, &page, .{
                .status = @tagName(result.status),
                .session = session,
                .user = user,
                .keep = result.keep,
            });
        }

        fn answer_write(
            frame: *Frame,
            request_id: u64,
            db: *const storage.Db,
            page: *const Page,
            said: encode.Answer,
        ) void {
            var writes: [wire.writes_max]encode.Write = undefined;
            for (db.writes[0..db.count], writes[0..db.count]) |write, *each| {
                each.* = .{ .statement = write.statement.bytes(), .rows = write.rows };
            }
            var whole = said;
            whole.writes = writes[0..db.count];
            whole.pieces_count = page.count;
            whole.pieces = memory.page[0..memory.page_used];
            whole.dispatches_count = memory.dispatches_count;
            whole.dispatches = memory.dispatches[0..memory.dispatches_used];
            whole.deletes_count = memory.deletes_count;
            whole.deletes = memory.deletes[0..memory.deletes_used];
            encode.result_begin(frame, request_id, .success);
            encode.handle_answer(frame, whole);
        }
    };
}

/// The byte a handle's session is, and the user it names, zero for none;
/// null when it was refused.
fn session_read(session: context.Session) ?struct { wire.SessionByte, u128 } {
    const byte: wire.SessionByte, const user: u128 = switch (session) {
        .none => .{ .none, 0 },
        .sign_out => .{ .sign_out, 0 },
        .sign_in => |user| .{ .sign_in, user },
        .revoke => |user| .{ .revoke, user },
        .revoke_sign_in => |user| .{ .revoke_sign_in, user },
    };
    if (byte.names_user() and user == 0) {
        memory.refuse(.threw, "its session names the user zero, which is no id", .{});
        return null;
    }
    return .{ byte, user };
}

/// The action's own status, of the same name; null when the build did not
/// read it in the handle.
fn status_find(comptime Action: type, status: project.Status) ?Action.Status {
    const known = project.operation_statuses[@intFromEnum(Action.operation)];
    inline for (known) |each| {
        // `action_check.status_check` had each of them in the enum.
        if (each == status) return @field(Action.Status, @tagName(each));
    }
    return null;
}

/// What a prefetch declared, in the order of its fields: each one's read,
/// and the most rows it gives.
fn DeclaredType(comptime Queries: type) type {
    const count = @typeInfo(Queries).@"struct".fields.len;
    return struct { numbers: [count]u8, rows_max: [count]u32 };
}

/// Each field's read, in the fields' order; null when it was refused.
/// Every field holds a read of its own, and every read is in a field: the
/// server would run one that is in none for nothing.
fn queries_check(
    queries: anytype,
    reads: *const storage.Storage,
) ?DeclaredType(@TypeOf(queries)) {
    const fields = @typeInfo(@TypeOf(queries)).@"struct".fields;
    var declared: DeclaredType(@TypeOf(queries)) = undefined;
    // The field each read is in.
    var held: [wire.queries_max]?[]const u8 = @splat(null);
    inline for (fields, &declared.numbers, &declared.rows_max) |field, *number, *rows_max| {
        const query = @field(queries, field.name);
        number.* = query.number;
        rows_max.* = if (field.type.mode == .query_all) query.max else 1;
        if (number.* >= reads.count) {
            memory.refuse(.threw, "`{s}` is no read this prefetch asked for: it is what " ++
                "storage.query or storage.query_all gives", .{field.name});
            return null;
        }
        if (held[number.*]) |other| {
            memory.refuse(.threw, "`{s}` and `{s}` are one read, returned twice: each field " ++
                "has a read of its own", .{ other, field.name });
            return null;
        }
        held[number.*] = field.name;
    }
    for (reads.asked[0..reads.count], held[0..reads.count]) |asked, field| {
        if (field != null) continue;
        memory.refuse(.threw, "it asks for a read it does not return: {s}", .{asked.sql()});
        return null;
    }
    assert(reads.count == fields.len);
    return declared;
}

/// Whether the parameters the server gave its reads are the ones the
/// prefetch declares, byte for byte:
///
///     [query_count: u8] then per read [param_count: u8][params]
fn params_match(numbers: []const u8, reads: *const storage.Storage, params: []const u8) bool {
    if (params.len == 0 or params[0] != numbers.len) return false;
    var pos: usize = 1;
    for (numbers) |number| {
        const declared = reads.asked[number].parameters();
        if (!std.mem.startsWith(u8, params[pos..], declared)) return false;
        pos += declared.len;
    }
    return pos == params.len;
}

/// The route's `// query` parameters, beside the path's: decoded, the
/// first value of each name, and one not in the query left out. A name
/// both have is the query's.
fn query_params_add(
    comptime query_names: []const []const u8,
    query: []const u8,
    params: *protocol.parse.RouteParams,
) void {
    inline for (query_names) |name| {
        if (query_reader.param_read(query, name)) |value| param_set(params, name, value);
    }
}

fn param_set(params: *protocol.parse.RouteParams, name: []const u8, value: []const u8) void {
    for (params.keys[0..params.len], params.values[0..params.len]) |key, *held| {
        if (!std.mem.eql(u8, key, name)) continue;
        held.* = value;
        return;
    }
    // `routes_check`: a pattern's names and its query's together fit.
    assert(params.len < protocol.parse.max_route_params);
    params.keys[params.len] = name;
    params.values[params.len] = value;
    params.len += 1;
}

comptime {
    @setEvalBranchQuota(branches_max);
    for (routes) |route| {
        const count = protocol.parse.count_params(route.pattern) + route.query_params.len;
        if (count > protocol.parse.max_route_params) {
            @compileError(std.fmt.comptimePrint("[route] .{s}: its path and its query have " ++
                "{d} parameters; a Zig route takes at most {d} (max_route_params)", .{
                @tagName(route.operation), count, protocol.parse.max_route_params,
            }));
        }
    }
}

/// Takes a CALL's args apart, in order. Past their end it gives zeros and
/// remembers it, and the caller refuses the CALL once.
const Taker = struct {
    bytes: []const u8,
    pos: usize,
    short: bool = false,

    /// The longest `take` of a fixed size: an id's.
    const zeros: [16]u8 = @splat(0);

    fn take(taker: *Taker, comptime size: usize) []const u8 {
        comptime assert(size <= zeros.len);
        assert(taker.pos <= taker.bytes.len);
        if (taker.short or taker.bytes.len - taker.pos < size) {
            taker.short = true;
            return zeros[0..size];
        }
        const taken = taker.bytes[taker.pos..][0..size];
        taker.pos += size;
        return taken;
    }

    /// `[len: u16 BE][bytes]`.
    fn sized(taker: *Taker) []const u8 {
        const size = std.mem.readInt(u16, taker.take(2)[0..2], .big);
        if (taker.short or taker.bytes.len - taker.pos < size) {
            taker.short = true;
            return "";
        }
        const taken = taker.bytes[taker.pos..][0..size];
        taker.pos += size;
        return taken;
    }

    /// Whether the args were all there and nothing is after them; refused
    /// when not.
    fn finished(taker: *const Taker, call: []const u8) bool {
        if (!taker.short and taker.pos == taker.bytes.len) return true;
        memory.refuse(.call_unreadable, "{s}: its args of {d} bytes are not one request's", .{
            call, taker.bytes.len,
        });
        return false;
    }
};
