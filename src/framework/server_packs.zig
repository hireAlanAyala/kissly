//! The server's side of packed files (`docs/plans/pack.md`): it says what
//! is a file's name, and claims the file when a save names it.
//!
//! **What is a name.** A text whose mac holds (`pack_name.zig`), wherever it
//! stands in what a handle writes or gives a worker. A text that looks like
//! one and is not is stored as any text is: nothing is refused, and `dev`
//! says one line. Nobody can write a name but this server, and it writes one
//! only for a file its store has whole ("done"), so an upload that is not
//! finished cannot be named, and a save never asks the store.
//!
//! **What a save may name** (`claim`), public or private:
//!
//!   not claimed, up to  any file: it is claimed in the save's transaction.
//!   an hour old         Its name was told to whoever added it, and no page
//!                       has shown it.
//!   not claimed, older  none: it may be deleted any moment (`pack_expired`).
//!   claimed, at any     one that the rows this handle was given hold, a
//!   age                 public one as the whole of a column
//!                       (`pack_not_read`). A public file's name is on a
//!                       page for anybody to copy, and a row says whose a
//!                       file is. So only a row that was read under the
//!                       application's own rules says that a name may be
//!                       written again. A worker's end and a cron's run are
//!                       nobody's request, and are not asked.
//!   claimed, public,    any: somebody pasted a photo's address into a
//!   inside a longer     comment. It changes nothing about the file. Longer
//!   text                is what is not the whole of a parameter, or of a
//!                       string in a worker's data (`Values.whole`).
//!
//! The rows are searched, never the request: what a visitor sent proves
//! nothing. A handle that fails to look, and saves a row that a call sent
//! again saved before, is refused too: nothing tells the two apart.
//!
//! **An upload** (`docs/plans/pack.md`, ruling 4; its text: `pack_pass.zig`)
//! is three requests of a page, none of which reaches a handler. It asks
//! for a pass (`POST /kissly-pack`), and is answered with an address, or
//! with why not (`pack_admission.zig`). It sends the file there. It says
//! "done", and is answered with the name once the store says that the file
//! is there, whole. The page says "done" after any end of its upload, a
//! failed one too, for the file may be there all the same.
//!
//! The server's loop waits for no store. A "done" holds one of
//! `pack_store.calls_max` places until its store has answered; the
//! connection waits (`Connection.Waiting.pack`), at most as long as any
//! request does, and is then told to ask again.
//!
//! Nothing of an upload is kept here between its requests: the pass says
//! whose it is and which file. A server that dies loses the counters and the
//! calls under way, and the page asks again.
//!
//! Functions that take the server (`Server.Packing`), and its state,
//! `Packs`. An application that packs nothing has neither.

const std = @import("std");
const assert = std.debug.assert;
const stdx = @import("stdx");

const auth = @import("auth.zig");
const http = @import("http.zig");
const http_response = @import("http_response.zig");
const constants = @import("constants.zig");
const marks = @import("marks.zig");
const pack_name = @import("pack_name.zig");
const pack_pass = @import("pack_pass.zig");
const Admission = @import("pack_admission.zig").Admission;
const Cloud = @import("pack_cloud.zig").Cloud;
const Expiry = @import("server_packs_expiry.zig").Expiry;
const Folder = @import("pack_folder.zig").Folder;
const Memory = @import("pack_memory.zig").Memory;
const pack_store = @import("pack_store.zig");
const protocol = @import("protocol.zig");
const FailureCause = @import("failure_record.zig").Cause;
const server_file = @import("server.zig");
const rows_of_call = @import("sidecar_dispatch.zig").rows_of_call;
const parse_one_dispatch = @import("pending_dispatch.zig").parse_one_dispatch;
const Object = pack_name.Object;
// The server's scope: these lines are the server's, wherever they are.
const log = marks.wrap_log(std.log.scoped(.server));

/// The names one handle's rows can hold. No limit of its own: it is what
/// fits in a frame, at the shortest a name is.
const rows_names_max = @divFloor(protocol.frame_max, pack_name.name_size_min);

/// The files that a server's packs are kept in (`pack_store.zig`).
pub const Store = union(enum) {
    cloud: *Cloud,
    /// For development.
    folder: *Folder,
    /// The simulator's.
    memory: *Memory,

    pub fn room(store: Store) bool {
        return switch (store) {
            inline else => |kept| kept.room(),
        };
    }

    pub fn submit(store: Store, call: *pack_store.Call) void {
        switch (store) {
            inline else => |kept| kept.submit(call),
        }
    }

    fn tick(store: Store, now_ms: i64) void {
        switch (store) {
            inline .cloud, .folder => |kept| kept.tick(now_ms),
            // Its files come late by its clock, which is not set back.
            .memory => |kept| kept.tick(@max(now_ms, kept.now_ms)),
        }
    }

    /// An address the file can be read at (`pack_store.zig`).
    pub fn link(
        store: Store,
        object: *const Object,
        download: []const u8,
        buffer: *[pack_store.link_size_max]u8,
    ) []const u8 {
        return switch (store) {
            inline else => |kept| kept.link(object, download, buffer),
        };
    }

    /// Where the file is to be sent: the provider's own address, or, for a
    /// store that is no provider's, one that this server signed.
    pub fn upload_address(
        store: Store,
        object: *const Object,
        key: *const auth.Key,
        buffer: *[pack_store.link_size_max]u8,
    ) []const u8 {
        return switch (store) {
            .cloud => |cloud| cloud.upload_address(object, buffer),
            .folder, .memory => pack_pass.put_address_write(buffer, object, key),
        };
    }
};

/// The most "done"s of one visitor that are asked of the store at once.
/// What it bounds: one page's hold on the places, a quarter of them. Why 4:
/// a page with 60 photos asks for them as they arrive, and a place is held
/// for about 0.1 s. An excess is told `busy`, and asks again.
const visitor_calls_max = @divExact(pack_store.calls_max, 4);

/// How often a line is written of what a visitor can cause at will.
const line_ticks_min = @divExact(60 * std.time.ms_per_s, constants.tick_ms);

pub const Packs = struct {
    /// What names are signed with, from the server's own table
    /// (`Storage.packs_begin`).
    key: auth.Key,
    store: Store,
    /// Where this server listens: a worker's process is told whole
    /// addresses, a page's are its own server's. Set by whoever listens.
    port: u16 = 0,
    admission: Admission,

    /// The "done"s the store is being asked about.
    places: [pack_store.calls_max]Place = @splat(.{}),

    /// The lines of what visitors and the store can cause without end.
    refused_line: Line = .{},
    doubt_line: Line = .{},

    /// The files that the rows of the handle being committed name, by the
    /// random part of the name, sorted: read once in a commit, and only
    /// when it names a file that a save before it named.
    rows_names: stdx.BoundedArrayType(u128, rows_names_max) = .{},

    /// What ends the files that nobody saved.
    expiry: Expiry = .{},

    /// Why the last save was refused, for its line and its record
    /// (`server_saves.zig: failure`): in `Server.failure_text_buf`.
    refused_text: []const u8 = "",

    const Place = struct {
        /// Zero: free.
        visitor: u128 = 0,
        /// Among the server's connections. Null: it was told to ask again,
        /// and the place is held until the store has answered.
        connection: ?u32 = null,
        /// Read and written by the store until it is answered.
        call: pack_store.Call = undefined,
    };

    /// At most one a minute, with how many there were.
    const Line = struct {
        tick: ?u32 = null,
        count: u32 = 0,

        fn wanted(line: *Line, tick_count: u32) ?u32 {
            line.count +|= 1;
            if (line.tick) |tick_last| {
                if (tick_count -% tick_last < line_ticks_min) return null;
            }
            defer line.count = 0;

            line.tick = tick_count;
            return line.count;
        }
    };

    /// `key` is the database's (`Storage.packs_begin`). The store is its
    /// owner's to end.
    pub fn init(gpa: std.mem.Allocator, key: *const [32]u8, store: Store) !Packs {
        return .{
            .key = auth.Key.init(key),
            .store = store,
            .admission = try Admission.init(gpa),
        };
    }

    pub fn deinit(packs: *Packs, gpa: std.mem.Allocator) void {
        packs.admission.deinit(gpa);
        packs.* = undefined;
    }

    pub fn connections_waiting(packs: *const Packs) u32 {
        var count: u32 = 0;
        for (&packs.places) |*place| {
            if (place.connection == null) continue;
            assert(place.visitor != 0);
            count += 1;
        }
        return count;
    }

    /// A place to ask the store from, or null: all are taken, or
    /// `visitor` has its share.
    fn place_free(packs: *Packs, visitor: u128) ?*Place {
        assert(visitor != 0);
        if (!packs.store.room()) return null;
        var free: ?*Place = null;
        var taken: u32 = 0;
        for (&packs.places) |*place| {
            if (place.visitor == 0) free = place;
            if (place.visitor == visitor) taken += 1;
        }
        assert(taken <= visitor_calls_max);
        return if (taken == visitor_calls_max) null else free;
    }

    /// A public name counts only where it is the whole of a column. Its
    /// address may stand in any text a person wrote, and whoever pasted it
    /// into their own would have a row that holds it. A private name stands
    /// in a text only when a row was read with it: it counts there too, for
    /// an application that keeps its names in a column of JSON.
    fn rows_names_read(packs: *Packs, rows: []const u8) void {
        packs.rows_names.clear();
        defer std.mem.sortUnstable(u128, packs.rows_names.slice(), {}, std.sort.asc(u128));
        // The process that answers can write here: what cannot be read
        // holds nothing.
        var pos: usize = 0;
        while (pos < rows.len) {
            const header = protocol.read_row_set_header(rows, pos) orelse return;
            const count = protocol.read_row_count(rows, header.pos) orelse return;
            pos = count.pos;
            const cells = @as(u64, count.count) * header.count;
            // Each is a byte at least.
            if (cells > rows.len - pos) return;
            for (0..cells) |_| {
                const read = protocol.read_value(rows, pos) orelse return;
                pos = read.pos;
                switch (read.value) {
                    .text, .blob => |cell| packs.cell_names_read(cell),
                    .integer, .float, .null => {},
                }
            }
        }
    }

    fn cell_names_read(packs: *Packs, cell: []const u8) void {
        if (cell.len < pack_name.name_size_min) return;
        var finder: pack_name.Finder = .{ .text = cell };
        while (finder.next(&packs.key)) |object| {
            if (object.kind == .public and pack_name.read(cell, &packs.key) == null) continue;
            packs.rows_names.push(object.random);
        }
    }

    fn rows_hold(packs: *const Packs, object: *const Object) bool {
        const order = struct {
            fn order(a: u128, b: u128) std.math.Order {
                return std.math.order(a, b);
            }
        }.order;
        const names = packs.rows_names.const_slice();
        // Two files never have one random part.
        return std.sort.binarySearch(u128, names, object.random, order) != null;
    }
};

pub fn ServerPacksType(comptime App: type, comptime Server: type) type {
    return struct {
        const PipelineSlot = Server.PipelineSlot;
        const HandleDone = Server.HandleDone;
        const SidecarAnswer = @import("sidecar_answer.zig").SidecarAnswerType(App);
        const Connection = std.meta.Child(@FieldType(Server, "connections"));

        /// Take the request `conn` has read when it is one of an upload's:
        /// answered here, or it waits for the store.
        pub fn request_take(server: *Server, conn: *Connection) bool {
            if (comptime !App.uses_pack) return false;
            const request = &conn.request.?;
            assert(conn.identity != null);
            assert(conn.waiting == .none);
            if (request.method != .post) return false;
            if (std.mem.eql(u8, request.path, pack_pass.path)) {
                pass_give(server, conn, request.body);
                return true;
            }
            if (std.mem.eql(u8, request.path, pack_pass.path_done)) {
                done_take(server, conn, request.body);
                return true;
            }
            return false;
        }

        fn pass_give(server: *Server, conn: *Connection, body: []const u8) void {
            const packs = server.packs.?;
            const visitor = conn.identity.?.visitor;
            const ask = switch (pack_pass.ask_read(body)) {
                .ask => |ask| ask,
                .refused => |why| return refuse(server, conn, why),
            };
            if (packs.admission.pass(server.tick_count, visitor, ask.size)) |limit| {
                return limit_refuse(server, conn, limit);
            }
            const object = Server.PackExpiry.object_make(
                server,
                ask.kind,
                ask.size,
                ask.extension,
            );
            var address_buffer: [pack_store.link_size_max]u8 = undefined;
            var pass_buffer: [pack_pass.pass_size_max]u8 = undefined;
            answer(server, conn, &.{ .pass = .{
                .address = packs.store.upload_address(&object, &packs.key, &address_buffer),
                .content_type = object.extension.content_type(),
                .pass = pack_pass.pass_write(&pass_buffer, &object, visitor, &packs.key),
            } });
        }

        fn done_take(server: *Server, conn: *Connection, body: []const u8) void {
            const packs = server.packs.?;
            const visitor = conn.identity.?.visitor;
            const object = pack_pass.done_read(body, visitor, &packs.key) orelse
                return refuse(server, conn, .pass_invalid);
            // No save could name it any more.
            if (server.state_machine.now_ms - object.time_ms > pack_store.claim_ms) {
                return refuse(server, conn, .too_late);
            }
            const place = packs.place_free(visitor) orelse
                return answer(server, conn, &.{ .again = .busy });
            if (packs.admission.done(server.tick_count, visitor)) |limit| {
                return limit_refuse(server, conn, limit);
            }
            place.* = .{
                .visitor = visitor,
                .connection = @intCast(conn - server.connections.ptr),
                .call = .{ .request = .{ .stat = object } },
            };
            conn.waiting = .pack;
            packs.store.submit(&place.call);
        }

        /// Once a tick: what the store has answered since the last goes to
        /// whoever waits for it, and who waited long enough is told so.
        pub fn tick(server: *Server) void {
            if (comptime !App.uses_pack) return;
            const packs = server.packs.?;
            packs.store.tick(server.state_machine.now_ms);
            for (&packs.places) |*place| {
                if (place.visitor == 0) continue;
                if (place.call.answer) |*told| {
                    done_end(server, place.connection, &place.call.request.stat, told);
                    place.* = .{};
                    continue;
                }
                const conn = &server.connections[place.connection orelse continue];
                if (!server.deadline_passed(conn)) continue;
                place.connection = null;
                conn.waiting = .none;
                answer(server, conn, &.{ .again = .cannot_tell });
            }
        }

        fn done_end(
            server: *Server,
            connection: ?u32,
            object: *const Object,
            told: *const pack_store.Answer,
        ) void {
            const packs = server.packs.?;
            var name_buffer: [pack_name.name_size_max]u8 = undefined;
            const said: pack_pass.Answer = switch (told.*) {
                .there => |size| if (size == object.size)
                    .{ .name = pack_name.write(&name_buffer, object, &packs.key) }
                else
                    size_differs(object, size),
                .not_there => .{ .again = .not_there },
                .cannot_tell => |*doubt| doubted: {
                    if (packs.doubt_line.wanted(server.tick_count)) |count| {
                        log.mark.warn("pack: the store could not say whether a file is there: " ++
                            "{}. {d} time(s) since the last such line; the pages ask again", .{
                            doubt, count,
                        });
                    }
                    break :doubted .{ .again = .cannot_tell };
                },
                .saved, .exists, .listed, .deleted => unreachable, // `stat`'s answers.
            };
            const conn = &server.connections[connection orelse return];
            assert(conn.state == .ready);
            assert(conn.waiting == .pack);
            conn.waiting = .none;
            answer(server, conn, &said);
        }

        /// The address says the size, so no upload through a pass does it.
        fn size_differs(object: *const Object, size: u64) pack_pass.Answer {
            var key_buffer: [pack_name.key_size_max]u8 = undefined;
            log.mark.warn("pack: {s} has {d} bytes in the store, and was to have {d}: it is " ++
                "given no name. Does another program write to this store?", .{
                object.key_write(&key_buffer), size, object.size,
            });
            return .{ .refused = .{ .why = .size_differs, .after_s = 0 } };
        }

        fn limit_refuse(
            server: *Server,
            conn: *Connection,
            limit: @import("pack_admission.zig").Refused,
        ) void {
            const packs = server.packs.?;
            const after_s = Admission.window_left_s(server.tick_count);
            if (packs.refused_line.wanted(server.tick_count)) |count| {
                log.mark.warn("pack: an upload refused, over the limit of {s} in an hour, which " ++
                    "ends in {d} s. {d} time(s) since the last such line", .{
                    switch (limit) {
                        .visitor => "one visitor",
                        .site => "all visitors together",
                    },
                    after_s,
                    count,
                });
            }
            answer(server, conn, &.{ .refused = .{
                .why = switch (limit) {
                    .visitor => .visitor_limit,
                    .site => .site_limit,
                },
                .after_s = after_s,
            } });
        }

        fn refuse(server: *Server, conn: *Connection, why: pack_pass.Refused) void {
            answer(server, conn, &.{ .refused = .{ .why = why, .after_s = 0 } });
        }

        /// The connection closes after it, as after every answer that is
        /// no page: the next goes to its own.
        fn answer(server: *Server, conn: *Connection, said: *const pack_pass.Answer) void {
            assert(conn.state == .ready);
            assert(conn.waiting == .none);
            const cookie = http_response.format_cookie_header(
                &conn.identity.?,
                .none,
                server.state_machine.secret_key,
            );
            var text_buffer: [pack_pass.Answer.size_max]u8 = undefined;
            const text = said.write(&text_buffer);
            comptime assert(256 + auth.set_cookie_header_max + pack_pass.Answer.size_max <=
                http.send_buf_max);
            const response = std.fmt.bufPrint(&conn.send_buf, "HTTP/1.1 200 OK\r\n" ++
                "Content-Type: application/json\r\n" ++
                "Cache-Control: no-store\r\n" ++
                "Content-Length: {d}\r\n" ++
                "Connection: close\r\n" ++
                "{s}\r\n{s}", .{
                text.len, cookie.buf[0..cookie.len], text,
            }) catch unreachable;
            server.respond(conn, 0, @intCast(response.len), .close);
        }

        /// Whether the file that the render of `slot` answers with
        /// (`page.pack`) can be shown, before anything of the answer is
        /// applied. Who may see it is not asked: the action decided, by
        /// showing it.
        pub fn page_refused(
            server: *Server,
            slot: *PipelineSlot,
            conn: *const Connection,
        ) ?server_file.CancelOutcome {
            if (comptime !App.uses_pack) unreachable; // `SidecarAnswer.pack_check`.
            assert(slot.stage == .handle_pending);
            const why: []const u8 = why: {
                if (Server.Answers.form(conn, slot.sidecar.operation) == .engine_event) {
                    break :why "the page's script asked, which can be given no file. Name this " ++
                        "action's address in the markup, and the browser asks for the file " ++
                        "itself: <a href=\"...\">, or <img src=\"...\">";
                }
                const name = slot.sidecar.pack().name;
                if (pack_name.read(name, &server.packs.?.key) != null) return null;
                break :why "the name is no file's of this server. Give page.pack the name as " ++
                    "the row holds it. A name from another database is no name here";
            };
            // Said once a request: a visitor who asks again is told again.
            SidecarAnswer.refusal_told_of(
                &slot.sidecar,
                "render",
                .pack_not_shown,
                "page.pack cannot show its file: {s}",
                .{why},
            );
            SidecarAnswer.refusal_log(&slot.sidecar, slot.reference);
            return .failed;
        }

        /// The answer that sends the browser to the file, by an address
        /// good for `pack_store.link_private_s`: so nobody keeps it.
        pub fn page_write(
            server: *Server,
            slot: *const PipelineSlot,
            conn: *Connection,
        ) http_response.Response {
            if (comptime !App.uses_pack) unreachable; // `page_refused`.
            assert(slot.stage == .render);
            assert(slot.stream == null);
            const packs = server.packs.?;
            const pack = slot.sidecar.pack();
            const object = pack_name.read(pack.name, &packs.key).?;
            var address_buffer: [pack_store.link_size_max]u8 = undefined;
            const address = packs.store.link(&object, pack.download, &address_buffer);
            const cookie = http_response.format_cookie_header(
                &slot.identity.?,
                slot.sidecar.handle_session,
                server.state_machine.secret_key,
            );
            comptime assert(256 + auth.set_cookie_header_max + pack_store.link_size_max <=
                http.send_buf_max);
            const written = std.fmt.bufPrint(&conn.send_buf, "HTTP/1.1 302 Found\r\n" ++
                "Location: {s}\r\n" ++
                "Cache-Control: no-store\r\n" ++
                "Content-Length: 0\r\n" ++
                "Connection: close\r\n" ++
                "{s}\r\n", .{ address, cookie.slice() }) catch unreachable;
            return .{ .offset = 0, .len = @intCast(written.len), .after = .close };
        }

        /// In the transaction of a mutation, after its handle's writes and
        /// before anything is logged: every file it names is kept from now
        /// on. The cause when one may not be, or a claim was not written:
        /// the caller rolls back.
        ///
        /// What it costs a save that names none: one search of the bytes it
        /// writes for the letters of the prefix (`pack_name_benchmark.zig`).
        /// At its worst, the 2,500 names that fit in an answer: two HMACs, a
        /// look and an insert for each, about 10 ms.
        ///
        /// Every name is judged before any is claimed: a claim answers for
        /// the save under way too (`Storage.pack_claimed`), and one handle
        /// may name a new file twice, in a row and in a worker's data.
        pub fn claim(
            server: *Server,
            slot: *const PipelineSlot,
            done: *const HandleDone,
        ) ?FailureCause {
            if (comptime !App.uses_pack) return null;
            const packs = server.packs.?;
            assert(server.state_machine.storage.in_transaction());
            const texts = [_][]const u8{ done.writes, done.dispatches };
            var lookalikes: u32 = 0;
            var unclaimed: u32 = 0;
            var rows_read = false;
            for (texts, 0..) |text, index| {
                if (text.len < pack_name.name_size_min) continue;
                var finder: pack_name.Finder = .{ .text = text };
                var values: Values = .{ .text = text, .writes = index == 0 };
                while (finder.next(&packs.key)) |object| {
                    values.follow(&finder);
                    var key_buffer: [pack_name.key_size_max]u8 = undefined;
                    const claimed = server.state_machine.storage.pack_claimed(
                        object.key_write(&key_buffer),
                    );
                    if (!claimed) unclaimed += 1;
                    // Pasted into a text: its address is anybody's to say.
                    if (claimed and object.kind == .public and
                        !values.whole(&finder, &packs.key)) continue;
                    const cause = (if (claimed)
                        claimed_refused(server, slot, &object, &rows_read)
                    else
                        unclaimed_refused(slot, &object)) orelse continue;
                    refused(server, slot, done.operation, cause, &object, values.place());
                    return cause;
                }
                lookalikes += finder.lookalikes;
            }
            if (lookalikes > 0) lookalikes_log(server, slot, done.operation, lookalikes);
            if (unclaimed == 0) return null;
            for (texts) |text| {
                if (text.len < pack_name.name_size_min) continue;
                if (!claim_all(server, text)) {
                    return Server.own_write_cause(server.state_machine.storage);
                }
            }
            return null;
        }

        /// False when the database refused one. A name that is claimed
        /// already stays so.
        fn claim_all(server: *Server, text: []const u8) bool {
            const packs = server.packs.?;
            var finder: pack_name.Finder = .{ .text = text };
            while (finder.next(&packs.key)) |object| {
                var key_buffer: [pack_name.key_size_max]u8 = undefined;
                const file = object.key_write(&key_buffer);
                if (!server.state_machine.storage.pack_claim(file)) return false;
            }
            return true;
        }

        /// A file that no save has named.
        fn unclaimed_refused(slot: *const PipelineSlot, object: *const Object) ?FailureCause {
            return if (age_ms(slot, object) <= pack_store.claim_ms) null else .pack_expired;
        }

        /// A file that a save before this one named.
        fn claimed_refused(
            server: *Server,
            slot: *const PipelineSlot,
            object: *const Object,
            rows_read: *bool,
        ) ?FailureCause {
            const packs = server.packs.?;
            switch (slot.kind) {
                .submitted, .cron => return null,
                .request => {},
                .stream, .none => unreachable,
            }
            if (!rows_read.*) {
                packs.rows_names_read(rows_of(server, slot));
                rows_read.* = true;
            }
            return if (packs.rows_hold(object)) null else .pack_not_read;
        }

        /// By the operation's own time. Below zero when the clock was set
        /// back since the upload was allowed: as new as can be.
        fn age_ms(slot: *const PipelineSlot, object: *const Object) i64 {
            assert(slot.now_us > 0);
            return @divFloor(slot.now_us, std.time.us_per_ms) - object.time_ms;
        }

        /// The rows the handle was given: its CALL is still there. A handle
        /// written in Zig is sent no CALL, and has none to show.
        fn rows_of(server: *Server, slot: *const PipelineSlot) []const u8 {
            if (slot.channel == null) return "";
            const index = server.slot_index(slot);
            return rows_of_call(server.shm_bus.frames(index, slot.sidecar.request_id).call);
        }

        /// The values of a handle's writes and of its workers' data, one
        /// after another, as recorded: where a name that was found stands.
        const Values = struct {
            text: []const u8,
            writes: bool,
            pos: usize = 0,
            /// Which write, or which worker: counted from one, as a
            /// handler's author counts them.
            number: usize = 0,
            params_left: u8 = 0,
            value: []const u8 = "",
            sql: bool = false,

            /// On to the value that the name `finder` found last ends in.
            /// Names are asked for in their order.
            fn follow(values: *Values, finder: *const pack_name.Finder) void {
                assert(finder.text.ptr == values.text.ptr);
                while (values.pos < finder.at) {
                    if (values.writes) values.write_next() else {
                        const dispatch = parse_one_dispatch(values.text, &values.pos).?;
                        values.value = dispatch.args;
                        values.number += 1;
                    }
                }
            }

            /// [sql_len:2][sql][param_count:1][params].
            fn write_next(values: *Values) void {
                const text = values.text;
                values.sql = values.params_left == 0;
                if (values.sql) {
                    const size = std.mem.readInt(u16, text[values.pos..][0..2], .big);
                    values.value = text[values.pos + 2 ..][0..size];
                    values.pos += 2 + @as(usize, size);
                    values.params_left = text[values.pos];
                    values.number += 1;
                    values.pos += 1;
                } else {
                    const end = protocol.skip_params(text, values.pos, 1).?;
                    // [tag:1], and before a text [len:2].
                    values.value = text[@min(values.pos + 3, end)..end];
                    values.params_left -= 1;
                    values.pos = end;
                }
            }

            /// Whether the name is a value of its own: a whole parameter,
            /// or a whole string in a worker's data. In the text of the
            /// SQL nobody can tell, and it is taken for one: what a
            /// visitor sends is a parameter.
            fn whole(
                values: *const Values,
                finder: *const pack_name.Finder,
                key: *const auth.Key,
            ) bool {
                if (!values.writes) return pack_name.whole_in_json(finder);
                return values.sql or pack_name.read(values.value, key) != null;
            }

            fn place(values: *const Values) Place {
                assert(values.number > 0);
                return .{
                    .what = if (values.writes) "write" else "worker",
                    .number = values.number,
                };
            }
        };

        const Place = struct { what: []const u8, number: usize };

        /// Say which file, where, why and what to do. The file by its key
        /// in the store: whoever reads the log or a record can look for it
        /// there, and nobody can save it or see it with that.
        fn refused(
            server: *Server,
            slot: *const PipelineSlot,
            operation: App.Operation,
            cause: FailureCause,
            object: *const Object,
            place: Place,
        ) void {
            assert(cause.of_pack());
            const packs = server.packs.?;
            const claim_min = @divExact(pack_store.claim_ms, std.time.ms_per_min);
            const why = switch (cause) {
                .pack_expired => std.fmt.comptimePrint("and nothing had saved it. A file is " ++
                    "kept when a save names it within {d} minutes of its upload; after that " ++
                    "it may be deleted. The person has to add it again. If this happens " ++
                    "often, save the file's name as soon as it is there", .{claim_min}),
                // It is sent no rows (`rows_of`): reading one would not help.
                .pack_not_read => if (slot.channel == null)
                    "and a save had named it before. A handle in Zig cannot write such a name: " ++
                        "whoever sent it may have it from another person's page. Copy it from " ++
                        "the row that holds it in the SQL itself: INSERT INTO ... SELECT"
                else
                    "and a save had named it before, but no row this handle was given holds " ++
                        "its name: whoever sent it may have it from another person's page. " ++
                        "Read the row that holds it in this action's prefetch, with the " ++
                        "column that is the name and nothing else. If it is the same call " ++
                        "arriving twice, read the row that the first one saved, and write " ++
                        "nothing when it is there",
                else => unreachable,
            };
            var key_buffer: [pack_name.key_size_max]u8 = undefined;
            packs.refused_text = std.fmt.bufPrint(
                &server.failure_text_buf,
                "{s} {d} names the file {s}, which was added {d} minutes ago, {s}",
                .{
                    place.what,
                    place.number,
                    object.key_write(&key_buffer),
                    @divFloor(age_ms(slot, object), std.time.ms_per_min),
                    why,
                },
            ) catch unreachable; // Under 768 of 1,024 bytes.
            log.mark.warn("ref={x:0>32}: .{s}: {s}", .{
                slot.reference,
                @tagName(operation),
                packs.refused_text,
            });
        }

        /// Development only: on a server users reach, anyone can send such
        /// a text.
        fn lookalikes_log(
            server: *const Server,
            slot: *const PipelineSlot,
            operation: App.Operation,
            count: u32,
        ) void {
            assert(count > 0);
            if (server.failure_development == null) return;
            log.mark.warn("ref={x:0>32}: .{s}: it saved {d} text(s) that look like a packed " ++
                "file's name and are not one of this server's: stored as text, and no file " ++
                "is kept for them. Names from another database are no names here", .{
                slot.reference,
                @tagName(operation),
                count,
            });
        }
    };
}
