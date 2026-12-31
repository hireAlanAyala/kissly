const std = @import("std");
const assert = std.debug.assert;
const stdx = @import("stdx");
const auth = @import("auth.zig");
const http = @import("http.zig");
const sse = @import("sse.zig");
const message = @import("message.zig");
const client_wire = @import("client_wire.zig");
const Identity = message.Identity;
const SessionChange = message.SessionChange;

/// HTTP response location in the send buffer.
pub const Response = struct {
    /// Byte offset into send_buf where the response starts.
    offset: u32,
    /// Total response length (headers + body).
    len: u32,
    /// What the response asks of its connection once sent: its own
    /// wish, whatever the request's (`After`).
    after: After,
};

/// What a response asks of its connection once it is sent. A response
/// with no Content-Length (an event) and a failure page ask it closed;
/// a page with its length lets it be kept. The request has a wish too
/// (`http.Request.close`): the connection combines the two, in one
/// place (`ConnectionType.set_response`), and a response written to be
/// kept that will be closed is made to say so (`close_instead`).
pub const After = enum { keep, close };

const header_connection = "\r\nConnection: ";
const header_keep_alive = "keep-alive";
const header_close = "close";

/// The response `backfill_headers` wrote into `send_buf`, saying
/// `Connection: close` in place of `Connection: keep-alive`: for a
/// request that asked its connection closed, so that the header says
/// what the server does. The headers before the value move five bytes
/// towards the body; nothing after it moves. Where the value is, is
/// `backfill_headers`' layout: the status line, the content type and
/// the Content-Length's digits, none of them searched for.
pub fn close_instead(send_buf: []u8, response: Response) Response {
    assert(response.after == .keep);
    comptime assert(header_keep_alive.len > header_close.len);
    const shift = header_keep_alive.len - header_close.len;
    const digits_at = response.offset + backfill_status_line.len +
        backfill_content_type.len + backfill_length_prefix.len;
    var value_at: usize = digits_at;
    while (send_buf[value_at] >= '0' and send_buf[value_at] <= '9') value_at += 1;
    assert(value_at > digits_at);
    assert(value_at <= digits_at + 10);
    // Pair: `backfill_headers` wrote the header here.
    assert(stdx.equal_bytes(
        [header_connection.len]u8,
        send_buf[value_at..][0..header_connection.len],
        header_connection[0..header_connection.len],
    ));
    value_at += header_connection.len;
    assert(stdx.equal_bytes(
        [header_keep_alive.len]u8,
        send_buf[value_at..][0..header_keep_alive.len],
        header_keep_alive[0..header_keep_alive.len],
    ));
    stdx.copy_right(
        .exact,
        u8,
        send_buf[response.offset + shift .. value_at + shift],
        send_buf[response.offset..value_at],
    );
    stdx.copy_disjoint(
        .exact,
        u8,
        send_buf[value_at + shift ..][0..header_close.len],
        header_close,
    );
    return .{
        .offset = @intCast(response.offset + shift),
        .len = @intCast(response.len - shift),
        .after = .close,
    };
}

/// Reserve space for HTTP headers so we can backfill Content-Length.
/// "HTTP/1.1 200 OK\r\n" (17) +
/// "Content-Type: text/html; charset=utf-8\r\n" (40) +
/// "Content-Length: NNNNNN\r\n" (24 for the 6 digits of a large
/// buffer's page; 28 for the 10 of any u32) +
/// "Cache-Control: no-cache\r\n" (25) +
/// "Vary: Cookie\r\n" (14) +
/// "Connection: keep-alive\r\n" (24) +
/// "Set-Cookie: __Host-visit_id=...;...\r\n" (235) and
/// "Clear-Site-Data: \"cache\"\r\n" (26; `cookie_header_max`, 261) +
/// "\r\n" (2) = 411 at most (a Content-Length of 10 digits), and
/// for a document of the browser's engine its policy
/// (`client_wire.policy_header`, 80): 491. Rounded up to 512, as
/// `docs/plans/client-travel.md` (section 3) has it. 21 bytes are left:
/// the next header moves every budget. Checked below.
pub const header_reserve: u32 = 512;

comptime {
    // The longest headers `backfill_headers` writes fit the reserve,
    // whatever the body's length (a u32 has at most 10 digits) and
    // whichever cookie: so a page of either buffer has the same reserve.
    const headers_max = "HTTP/1.1 200 OK\r\n".len +
        "Content-Type: text/html; charset=utf-8\r\n".len +
        "Content-Length: ".len + 10 + "\r\nConnection: keep-alive\r\n".len +
        backfill_cache.len + cookie_header_max + "\r\n".len;
    assert(headers_max == 411);
    assert(headers_max + client_wire.policy_header.len == 491);
    assert(headers_max + client_wire.policy_header.len <= header_reserve);
}

/// The buffer a response is encoded into: a connection's own
/// (`http.send_buf_max`), or a large one it borrowed from the pool
/// allocated at startup (`http.response_large_max`, `response_pool.zig`).
pub const ResponseBuffer = enum {
    connection,
    large,

    pub fn size(buffer: ResponseBuffer) u32 {
        return switch (buffer) {
            .connection => http.send_buf_max,
            .large => http.response_large_max,
        };
    }
};

/// The most bytes of page a navigation's answer can carry, in a page
/// that does not use the engine: what the header reserve before the
/// body (512, which holds the longest headers with a cookie and the
/// engine's policy) leaves of the buffer the answer is encoded into.
///
/// | buffer                 | the page             |
/// |------------------------|----------------------|
/// | connection's, 65,536   | 65,536-512 = 65,024  |
/// | large, 131,072         | 131,072-512 = 130,560|
///
/// The engine's own answers are measured below, on their items. A
/// sidecar's page is held to the smallest of every form's,
/// `answer_page_max` (130,320), by the SDK.
///
/// No length on the way is narrower than 32 bits: the response's offset
/// and length (`Response`), the connection's send positions, and
/// Content-Length, formatted from a u32 (6 digits here).
///
/// Why these buffers: `http.send_buf_max` (64 KiB per connection, a
/// benchmarked decision) and `http.response_large_max` (128 KiB,
/// borrowed by a sidecar's page over 64 KiB) say why.
///
/// What a page over it gets, and who checks: the SDK refuses at the
/// render a page over `answer_page_max` (`answer.ts`, `page_max` in the
/// vectors), and the server where it reads the answer, before any of
/// its writes are applied; one that fits a large buffer and not the
/// connection's borrows one, or is refused the same way when all are
/// held (`server.zig`, `page_buffer_reserve`).
///
/// Native handlers have the connection's budget only, and borrow
/// nothing: a native page is rendered straight into the connection's
/// own buffer (`render_buf_for_response` in `src/app.zig`) and its size
/// is bounded by the project at compile time (`list_max` in the shop's
/// `message.zig`); one over it still stops the server, in the HTML
/// writer or in `encode_response`.
pub fn page_max(buffer: ResponseBuffer) u32 {
    return buffer.size() - header_reserve;
}

/// The most bytes of page a handle answer can carry: the page of one
/// line that every form of answer delivers from a large buffer, the
/// smallest of their budgets. The CALL does not say which form its
/// request is answered in, so the SDK holds a render's html to this one
/// number (`page_max` in the generated protocol constants), and the
/// server takes a page of one line at it in every form:
///
/// | form                    | budget in a large buffer, one line       |
/// |-------------------------|------------------------------------------|
/// | a full page             | 131,072-512 = 130,560                    |
/// | the engine's event      | 131,072-384-102 = 130,586                |
/// | the engine's document   | 131,072-512-240 = 130,320 (live; 130,325)|
///
/// What the SDK cannot see stays the server's to refuse, as the
/// render's failure (nothing applied, the sidecar kept): a page of many
/// lines whose lines' framing does not fit (the engine's events give
/// each line a data line of its own), and a live page's document or
/// event over a stream's event (`stream_event_max`).
/// A page over this one number broke the protocol: the SDK refuses it at
/// the render, the server where it reads the answer
/// (`sidecar_answer.zig`, `items_read`), whatever the form.
pub const answer_page_max: u32 =
    @min(page_max(.large), engine_event_page_max, engine_document_page_max);

/// The html of one item of one line that the engine's call event holds
/// in a large buffer: the event's headers, its head and stamp, the
/// item's data line.
const engine_event_page_max: u32 = http.response_large_max - sse.headers_max -
    (client_wire.event_empty_size + client_wire.html_line_overhead);

/// The same for a navigation's document, live (the longer script): the
/// header reserve, the document's wrapping and its answer script.
const engine_document_page_max: u32 = http.response_large_max - header_reserve -
    @as(u32, @intCast(client_wire.document_size(&.{.{ .kind = .html, .bytes = "" }}, true)));

comptime {
    assert(answer_page_max == 130_320);
    assert(answer_page_max == engine_document_page_max);
    assert(engine_event_page_max == 130_586);
    // At the limit, a page of one line fits every form.
    assert(answer_page_max <= page_max(.large));
    assert(answer_page_max <= engine_event_page_max);
}

comptime {
    // Each subtrahend fits, so a budget regression fails to build
    // rather than underflowing at runtime (TB's `message_buffer.zig`
    // shape: comptime asserts guard a specific unsafe operation).
    assert(http.send_buf_max > header_reserve);
    assert(page_max(.connection) == 65_024);
    assert(page_max(.large) == 130_560);
    // A large page is one a connection's buffer cannot hold.
    assert(page_max(.large) > page_max(.connection));
    // The event stream's headers keep `sse.cookie_room` bytes for a
    // cookie (`sse.headers_max`): the longest the server writes fits.
    assert(cookie_header_max <= sse.cookie_room);
    // And, after the longest cookie, the `retry` event an answer to a
    // request that polls begins with (`sse.encode_headers`): no
    // answer's budget is less for it.
    assert(cookie_header_max + sse.retry_event_max <= sse.cookie_room);
}

/// The most bytes of a stream's event, its first or a later one: what a
/// connection's own buffer (`http.send_buf_max`) leaves once the answer
/// that opens a stream is in it, the longest of its parts
/// (`sse.stream_open_frame`): the headers with room for the longest
/// cookie and the chunk's size line (`sse.stream_event_offset`, 423),
/// and the chunk's CR LF. 65,536 - 423 - 2 = 65,111.
///
/// One bound for every event of a stream: a page fits a stream or does
/// not, whenever it is rendered. A stream never borrows a large buffer
/// (`response_pool.zig`): one per stream would be held for the stream's
/// whole life.
pub const stream_event_max = http.send_buf_max - sse.stream_event_offset -
    sse.stream_chunk_tail.len;

/// The most bytes of a live page that is one html item of one line: a
/// stream's event less its head and stamp and the item's data line.
/// Each line break takes a data line of its own, and each further item
/// its framing: `stream_event_fits` is the check.
pub const stream_page_max: u32 = stream_event_max -
    (client_wire.event_empty_size + client_wire.html_line_overhead);

comptime {
    assert(sse.stream_event_offset == 423);
    assert(stream_event_max == 65_111);
    assert(stream_page_max == 65_009);
    // Every chunk a connection's buffer holds has a size of at most
    // five hex digits (`sse.stream_chunk_head_max`).
    assert(http.send_buf_max < 1 << 20);
}

// =====================================================================
// The browser engine's answers (`kissly.zig`), measured on the items as
// the sidecar sent them, before any write of the answer is applied
// (`docs/plans/client-travel.md`, section 4). The budgets are a page's:
// a call's event and a document in a connection's own buffer or a large
// one borrowed; a live event, and a live operation's document, in a
// connection's own.
// =====================================================================

/// The bytes a call's answer takes in its buffer: the event stream's
/// headers with room for the longest cookie (`sse.headers_max`), then
/// its one event.
pub fn engine_event_size(items: []const client_wire.Item) usize {
    return sse.headers_max + client_wire.event_size(items);
}

/// The bytes a document's answer takes: the header reserve, then the
/// document and its script.
pub fn engine_document_size(items: []const client_wire.Item, live: bool) usize {
    return header_reserve + client_wire.document_size(items, live);
}

/// The bytes a live event takes after a stream's headers and the
/// chunk's size line: the event and the chunk's CR LF. Within
/// `stream_event_max` for a live operation's every answer: its events,
/// and its document at the navigation too, so that a page that loads is
/// a page whose updates fit (section 3).
pub fn stream_event_fits(items: []const client_wire.Item) bool {
    return client_wire.event_size(items) <= stream_event_max;
}

/// Write HTTP headers right-aligned into the reserved space before the body.
/// Always 200 OK — see decisions/always-200.md. `policy`: a document of
/// the browser's engine, sent with its Content-Security-Policy
/// (`client_wire.policy_header`).
pub fn backfill_headers(
    send_buf: []u8,
    body_len: usize,
    set_cookie_header: ?[]const u8,
    policy: bool,
) Response {
    // Build headers into a stack buffer.
    var hdr_buf: [header_reserve]u8 = undefined;
    var pos: usize = 0;

    const status_line = backfill_status_line;
    stdx.copy_disjoint(.exact, u8, hdr_buf[pos..][0..status_line.len], status_line);
    pos += status_line.len;

    const content_type = backfill_content_type;
    stdx.copy_disjoint(.exact, u8, hdr_buf[pos..][0..content_type.len], content_type);
    pos += content_type.len;

    const cl_prefix = backfill_length_prefix;
    stdx.copy_disjoint(.exact, u8, hdr_buf[pos..][0..cl_prefix.len], cl_prefix);
    pos += cl_prefix.len;

    var cl_buf: [10]u8 = undefined;
    const cl_str = stdx.format_u32(&cl_buf, @intCast(body_len));
    stdx.copy_disjoint(.exact, u8, hdr_buf[pos..][0..cl_str.len], cl_str);
    pos += cl_str.len;

    const conn_cache = header_connection ++ header_keep_alive ++ "\r\n" ++ backfill_cache;
    stdx.copy_disjoint(.exact, u8, hdr_buf[pos..][0..conn_cache.len], conn_cache);
    pos += conn_cache.len;

    if (set_cookie_header) |cookie_hdr| {
        assert(cookie_header_valid(cookie_hdr));
        stdx.copy_disjoint(.exact, u8, hdr_buf[pos..][0..cookie_hdr.len], cookie_hdr);
        pos += cookie_hdr.len;
    }

    if (policy) {
        const header = client_wire.policy_header;
        stdx.copy_disjoint(.exact, u8, hdr_buf[pos..][0..header.len], header);
        pos += header.len;
    }

    const crlf = "\r\n";
    stdx.copy_disjoint(.exact, u8, hdr_buf[pos..][0..crlf.len], crlf);
    pos += crlf.len;

    assert(pos <= header_reserve);

    // Copy headers right-aligned so they abut the body.
    const start = header_reserve - pos;
    stdx.copy_disjoint(.exact, u8, send_buf[start..][0..pos], hdr_buf[0..pos]);

    return .{
        .offset = @intCast(start),
        .len = @intCast(pos + body_len),
        .after = .keep,
    };
}

// What `backfill_headers` writes before the Content-Length's digits:
// `close_instead` finds the `Connection` header by them.
const backfill_status_line = "HTTP/1.1 200 OK\r\n";
const backfill_content_type = "Content-Type: text/html; charset=utf-8\r\n";
const backfill_length_prefix = "Content-Length: ";

/// What a browser may do with a page it keeps, on every page with a
/// Content-Length. `no-cache`: ask before using it again, which no
/// browser does for Back. `Vary: Cookie`: the copy is good only for the
/// cookie it was made for, so Back after a sign-out does not show it from
/// the browser's ordinary cache. Never `no-store`: Firefox and WebKitGTK
/// then ask the server at every Back, and Firefox loses what was typed
/// (docs/internal/decision-sessions.md, "Back after signing out").
///
/// Not on the answers to the engine's requests, whose own say `no-store`
/// (`requestOf`, `engine.js`), nor on the failure pages, which say so
/// themselves: no browser keeps those in its ordinary cache.
const backfill_cache = "Cache-Control: no-cache\r\n" ++ "Vary: Cookie\r\n";

/// Sent after the cookie, when the answer changes who is signed in on
/// this browser: it forgets the pages it keeps for Back whole (its
/// back/forward cache), which no header of the page itself reaches, and
/// its ordinary cache but in WebKitGTK, where `Vary: Cookie` does it.
pub const clear_site_data_header = "Clear-Site-Data: \"cache\"\r\n";

/// The longest a `CookieHeader` is: 235 + 26 = 261 bytes.
pub const cookie_header_max = auth.set_cookie_header_max + clear_site_data_header.len;

comptime {
    assert(clear_site_data_header.len == 26);
    assert(cookie_header_max == 261);
}

/// Whether `text` is what `format_cookie_header` writes when it writes
/// anything: the cookie's line, alone or with `clear_site_data_header`.
/// Every place that puts it among a response's headers asserts it.
pub fn cookie_header_valid(text: []const u8) bool {
    if (!std.mem.startsWith(u8, text, "Set-Cookie: ")) return false;
    if (text.len == auth.set_cookie_header_max) return std.mem.endsWith(u8, text, "\r\n");
    if (text.len != cookie_header_max) return false;
    return std.mem.endsWith(u8, text, "\r\n" ++ clear_site_data_header);
}

/// The header lines that tell a browser who it is from this answer on:
/// the Set-Cookie line, and `clear_site_data_header` when who is signed
/// in changes. One text, so an answer that carries the one carries the
/// other.
pub const CookieHeader = struct {
    buf: [cookie_header_max]u8,
    len: u16,

    pub fn slice(self: *const CookieHeader) []const u8 {
        return self.buf[0..self.len];
    }
};

/// The Set-Cookie header a response carries: the request's identity
/// with the handle's session change applied, signed, stamped with
/// `identity.issued_ms`. Zero-length when the cookie the browser sent
/// stays right: a visitor it already had, a session still valid, and no
/// change to this browser's session (a revoke of another user changes
/// none). A new visitor, and one whose session was over (`user_ended`),
/// get one whatever the handle answered. Signing out, and revoking the
/// user signed in here, keep the visitor and write the user id zero.
///
/// With it goes `clear_site_data_header`, but for a visitor who is only
/// new: no cookie the server can read said that somebody was signed in.
///
/// Called only for an answer whose session change took effect: after
/// the commit (a handler's page, or the page for writes saved and not
/// shown). A page for a request that failed passes `.none`.
pub fn format_cookie_header(
    identity: *const Identity,
    session: SessionChange,
    secret_key: *const auth.Key,
) CookieHeader {
    assert(identity.visitor != 0);
    assert(identity.issued_ms > 0);
    if (identity.cookie_stale()) assert(identity.user == 0);
    var result = CookieHeader{ .buf = undefined, .len = 0 };

    const changed: ?u128 = identity.user_changed(session);
    if (changed == null and !identity.is_new_visitor) return result;
    const user: u128 = changed orelse 0;
    if (session == .sign_in or session == .revoke_sign_in) assert(user != 0);
    if (changed == null) assert(identity.user == 0);

    const hdr = auth.format_set_cookie_header(
        result.buf[0..auth.set_cookie_header_max],
        .{ .visitor = identity.visitor, .user = user, .issued_ms = identity.issued_ms },
        secret_key,
    );
    assert(hdr.len == auth.set_cookie_header_max);
    result.len = @intCast(hdr.len);
    if (changed != null) {
        const clear = clear_site_data_header;
        stdx.copy_disjoint(.exact, u8, result.buf[result.len..][0..clear.len], clear);
        result.len += clear.len;
    }
    assert(cookie_header_valid(result.slice()));
    return result;
}

test "close_instead: a kept response says close, and nothing else of it changes" {
    // Every length of Content-Length's digits, with and without the
    // cookie and the policy: the response `close_instead` leaves is the
    // one `backfill_headers` wrote, its `keep-alive` read as `close`.
    const allocator = std.testing.allocator;
    const buffer = try allocator.alloc(u8, http.response_large_max);
    defer allocator.free(buffer);

    const expected = try allocator.alloc(u8, http.response_large_max);
    defer allocator.free(expected);

    const cookie = "Set-Cookie: " ++ "c" ** (auth.set_cookie_header_max - 14) ++ "\r\n" ++
        clear_site_data_header;
    const body_most = http.response_large_max - header_reserve;
    const body_lens = [_]usize{ 0, 9, 10, 99, 100, 12_345, body_most };
    for (body_lens) |body_len| {
        for ([_]bool{ false, true }) |with_cookie| {
            for ([_]bool{ false, true }) |policy| {
                for (buffer[header_reserve..][0..body_len], 0..) |*byte, index| {
                    byte.* = @truncate(index);
                }
                const kept = backfill_headers(
                    buffer,
                    body_len,
                    if (with_cookie) cookie else null,
                    policy,
                );
                try std.testing.expectEqual(After.keep, kept.after);
                const kept_bytes = buffer[kept.offset..][0..kept.len];
                const keep_text = header_connection ++ header_keep_alive ++ "\r\n";
                const close_text = header_connection ++ header_close ++ "\r\n";
                const keeps = std.mem.count(u8, kept_bytes, keep_text);
                try std.testing.expectEqual(@as(usize, 1), keeps);
                const expected_len = std.mem.replacementSize(u8, kept_bytes, keep_text, close_text);
                _ = std.mem.replace(u8, kept_bytes, keep_text, close_text, expected);

                const closed = close_instead(buffer, kept);
                try std.testing.expectEqual(After.close, closed.after);
                try std.testing.expectEqual(expected_len, closed.len);
                try std.testing.expectEqual(kept.offset + kept.len, closed.offset + closed.len);
                try std.testing.expectEqualSlices(
                    u8,
                    expected[0..expected_len],
                    buffer[closed.offset..][0..closed.len],
                );
            }
        }
    }
}

test "cookie header: Clear-Site-Data goes with a change of who is signed in, and only then" {
    const key = auth.Key.init("0123456789abcdef0123456789abcdef");
    const signed_in: Identity = .{ .visitor = 1, .user = 7, .is_new_visitor = false };
    const nobody: Identity = .{ .visitor = 1, .user = 0, .is_new_visitor = false };
    const new: Identity = .{ .visitor = 1, .user = 0, .is_new_visitor = true };
    const over: Identity = .{
        .visitor = 1,
        .user = 0,
        .is_new_visitor = false,
        .user_ended = true,
    };
    // `user`: whom the cookie names, null for no cookie at all.
    const Case = struct { identity: Identity, session: SessionChange, user: ?u128, clears: bool };
    const cases = [_]Case{
        .{ .identity = signed_in, .session = .none, .user = null, .clears = false },
        .{ .identity = signed_in, .session = .{ .revoke = 8 }, .user = null, .clears = false },
        .{ .identity = nobody, .session = .none, .user = null, .clears = false },
        .{ .identity = nobody, .session = .{ .revoke = 8 }, .user = null, .clears = false },
        .{ .identity = new, .session = .none, .user = 0, .clears = false },
        .{ .identity = new, .session = .{ .revoke = 8 }, .user = 0, .clears = false },

        .{ .identity = signed_in, .session = .sign_out, .user = 0, .clears = true },
        .{ .identity = signed_in, .session = .{ .sign_in = 8 }, .user = 8, .clears = true },
        .{ .identity = signed_in, .session = .{ .revoke = 7 }, .user = 0, .clears = true },
        .{ .identity = signed_in, .session = .{ .revoke_sign_in = 7 }, .user = 7, .clears = true },
        .{ .identity = nobody, .session = .{ .sign_in = 8 }, .user = 8, .clears = true },
        .{ .identity = new, .session = .{ .sign_in = 8 }, .user = 8, .clears = true },
        .{ .identity = over, .session = .none, .user = 0, .clears = true },
        .{ .identity = over, .session = .{ .revoke = 7 }, .user = 0, .clears = true },
        .{ .identity = over, .session = .{ .sign_in = 8 }, .user = 8, .clears = true },
    };
    for (cases) |case| {
        const header = format_cookie_header(&case.identity, case.session, &key);
        const text = header.slice();
        const user = case.user orelse {
            try std.testing.expectEqual(@as(usize, 0), text.len);
            continue;
        };
        const value_at = "Set-Cookie: ".len + auth.cookie_name.len + "=".len;
        const value = text[value_at..][0..auth.cookie_value_max];
        try std.testing.expectEqual(user, auth.verify_cookie(value, &key).?.user);
        const line = "\r\nClear-Site-Data: \"cache\"\r\n";
        try std.testing.expectEqual(case.clears, std.mem.endsWith(u8, text, line));
        const lines: usize = if (case.clears) 2 else 1;
        try std.testing.expectEqual(lines, std.mem.count(u8, text, "\r\n"));
    }
}

test "backfill_headers: every page varies with the cookie, and none says no-store" {
    var buffer: [http.send_buf_max]u8 = undefined;
    for ([_]bool{ false, true }) |policy| {
        const response = backfill_headers(&buffer, 0, null, policy);
        const headers = buffer[response.offset..][0..response.len];
        try std.testing.expectEqual(1, std.mem.count(u8, headers, "\r\nVary: Cookie\r\n"));
        try std.testing.expectEqual(
            1,
            std.mem.count(u8, headers, "\r\nCache-Control: no-cache\r\n"),
        );
        try std.testing.expect(std.mem.indexOf(u8, headers, "no-store") == null);
        try std.testing.expect(std.mem.indexOf(u8, headers, "Clear-Site-Data") == null);
    }
}
