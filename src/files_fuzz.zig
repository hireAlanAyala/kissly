//! Files fuzzer: the files a server serves from its own binary
//! (`dte/files.zig`, `server_files.zig`, `connection_files.zig`),
//! asked for among other requests through the whole server, in
//! `fuzz-sidecar` (the sidecar simulation's project declares eight
//! files, from no bytes to 4 MiB, three of them one send's size and a
//! byte to either side: `sim_sidecar_project.zig`).
//!
//! A few clients each send requests on a connection they keep, several at
//! once (pipelined) or one by one: a file, a HEAD of one, a file with a body
//! of no bytes, an address of the files' shape that names none (another
//! digest, a query after a file's address, the plain path), a GET with a body
//! (no request: the connection is closed with no answer), a page a handler
//! renders (through the simulated sidecar), a write on one round trip or on
//! two, which wait for each other, a request that asks for the
//! connection to be closed, a request over a limit (its body, its address or
//! its headers, a page's script's or not, with more behind it: it is answered
//! that it is too large, and nothing behind it is read as a request). Around
//! them the socket takes what it is sent at once or in parts of any size,
//! clients stop reading and read again, go away in the middle, and sends
//! fail.
//!
//! At times a crowd of clients takes every place the server has and holds
//! it, each in a way of its own: it sends nothing, or a request a byte a
//! second (its headers, or its body), or is answered and stays, or reads a
//! few bytes a second of a file, or sends a write and waits for its
//! answer; one ended comes back. Each but the last is ended within its
//! bound (`dte/connection_bounds.zig`), no idle one keeps
//! a place that somebody waits for, and the clients above are still
//! answered whole: one of theirs is ended only if it was idle for a second
//! with every place taken, and a request that had reached the server by
//! then is answered, and says the connection ends.
//!
//! At times the sidecar answers nothing for up to three seconds. The
//! writes sent then wait on their connections, a one-trip one for the
//! mutation turn and those behind it for that one
//! (`server_mutations.zig`), also while a crowd holds every place: none
//! is ended, however long its connection sent nothing, and each is
//! answered whole.
//!
//! Before them, the table's lookup alone (`files.find`) against a
//! search of every entry, on tables of no file, one, and a few.
//!
//! The oracle is what each client reads. A file's headers are written
//! here, from the words of the header table of `files.zig` and a table
//! of content types of this file's own: not by the function under test.
//! Every byte it is sent is, in
//! order, the next byte of the answers to its requests: a file's
//! headers and bytes exactly, a HEAD's headers and nothing after, the
//! unmapped answer, or a handler's page (a whole response of the length
//! it states). A connection is closed by the server only after an
//! answer that says so, or when a send failed; nothing is sent after an
//! answer that closes. When the run ends and nothing fails any more,
//! every request a client sent on a connection that was kept has its
//! whole answer: none was lost behind a file. Then the server holds a
//! connection for each client still connected and no other.

const std = @import("std");
const assert = std.debug.assert;
const stdx = @import("stdx");
const App = @import("app.zig");
const project_names = @import("project_names.zig");
const constants = @import("dte/constants.zig");
const failure_page = @import("dte/failure_page.zig");
const files = @import("dte/files.zig");
const fuzz = @import("fuzz_lib.zig");
const http = @import("dte/http.zig");
const sidecar_harness = @import("sim_sidecar_harness.zig");
const SimIO = @import("sim_io.zig").SimIO;
const PRNG = stdx.PRNG;
const TestHarness = sidecar_harness.TestHarness;

const log = std.log.scoped(.fuzz);

/// The clients: the large ones the harness leaves free (their buffers
/// hold more than two pieces of a file, what one tick can send).
const clients_count = 4;
const client_first = 4;
/// The answers a client waits for at once.
const expected_max = 8;
/// A handler's page: an operation of the simulation's project that the
/// sidecar renders (its login page).
const page_path = "/login";
/// A write whose rows the server reads before its first CALL: it waits
/// for the mutations before it to end, and those behind it wait for it
/// (`Mutations.Kind.barrier`).
const write_path = "/products";
const write_body = "{\"name\":\"A\"}";
/// The longest the sidecar answers nothing: with what waits for it, less
/// than a CALL's time, and longer than an idle connection keeps a place.
const sidecar_silent_ticks_max = 3 * ticks_a_second;
const unmapped_response = "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\n" ++
    "Content-Length: 16\r\nConnection: close\r\n\r\ninvalid request\n";
const unmapped_head_response = "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\n" ++
    "Connection: close\r\n\r\n";

comptime {
    assert(client_first + clients_count <= SimIO.clients_large);
    assert(client_first > TestHarness.http_slot_b);
    assert(project_names.compiled.files.len > 0);
    assert(sidecar_silent_ticks_max < constants.sidecar_response_timeout_ticks);
    assert(sidecar_silent_ticks_max > 2 * constants.connection_idle_min_ticks);
}

/// A file's headers as this fuzzer expects them: every header of the
/// table in `files.zig`, in its order, written here.
fn header_expected(buffer: []u8, file: *const files.File, keep_alive: bool) []const u8 {
    const types = [_]struct { extension: []const u8, content_type: []const u8 }{
        .{ .extension = ".css", .content_type = "text/css; charset=utf-8" },
        .{ .extension = ".js", .content_type = "text/javascript; charset=utf-8" },
        .{ .extension = ".png", .content_type = "image/png" },
        .{ .extension = ".txt", .content_type = "text/plain; charset=utf-8" },
        .{ .extension = ".woff2", .content_type = "font/woff2" },
    };
    const content_type = for (types) |entry| {
        if (std.mem.endsWith(u8, file.path, entry.extension)) break entry.content_type;
    } else unreachable;
    return std.fmt.bufPrint(buffer, "HTTP/1.1 200 OK\r\n" ++
        "Content-Type: {s}\r\n" ++
        "Content-Length: {d}\r\n" ++
        "Cache-Control: public, max-age=31536000, immutable\r\n" ++
        "X-Content-Type-Options: nosniff\r\n" ++
        "Content-Security-Policy: sandbox\r\n" ++
        "{s}\r\n", .{
        content_type,
        file.bytes.len,
        if (keep_alive) "" else "Connection: close\r\n",
    }) catch unreachable;
}

const Expected = union(enum) {
    /// A file's response: its headers, then its bytes unless a HEAD.
    file: struct { file: *const files.File, head: bool, keep_alive: bool },
    /// Nothing: the request was no request, and the server closes.
    cut,
    /// These bytes, after which the server closes.
    closing: []const u8,
    /// The page of a request over a limit: the server ends its side, and
    /// closes when the client has ended its own.
    too_large: struct { limit: http.TooLarge.Limit, engine: bool },
    /// A handler's page: a whole response of the length it states.
    page,
};

const Client = struct {
    connected: bool = false,
    /// It sent a request whose answer closes the connection: it sends
    /// nothing more on it.
    closing_sent: bool = false,
    /// A send to it may have failed since it last had nothing to read.
    may_be_cut: bool = false,
    stalled: bool = false,
    stalled_ticks: u32 = 0,
    /// Ticks since it was accepted, or was last owed anything.
    idle_ticks: u32 = 0,
    expected: [expected_max]Expected = undefined,
    expected_count: u8 = 0,
    /// Bytes of `expected[0]` read.
    expected_pos: usize = 0,
    /// A page's bytes, kept until its headers are whole.
    page_head: [1024]u8 = undefined,
    page_head_len: usize = 0,
    page_size: ?usize = null,
};

/// One of a crowd, and the ticks since it was accepted.
const Hostile = struct {
    way: Way = .silent,
    open_ticks: u32 = 0,
    /// It sent a write, and has no answer yet: its connection's end is a
    /// send that failed, or wrong. Answered, it is one of its way,
    /// `.answered`.
    writing: bool = false,
    may_be_cut: bool = false,

    const Way = enum { silent, headers, body, answered, slow };
};
const hostile_first = SimIO.client_small_first;
const hostile_count = constants.connections_max;
const ticks_a_second = 1_000 / constants.tick_ms;

const Stats = struct {
    crowds: u64 = 0,
    crowd_idle_ended: u64 = 0,
    crowd_late_ended: u64 = 0,
    crowd_slow_ended: u64 = 0,
    /// Of the clients that behave: let go while idle, and answered on a
    /// connection that was being let go.
    let_go: u64 = 0,
    let_go_answered: u64 = 0,
    writes: u64 = 0,
    crowd_writes: u64 = 0,
    /// Connections kept in a tick in which an idle one gave its place up,
    /// that had been without a byte for as long: they waited for the
    /// mutation turn, or behind one that does.
    barrier_kept: u64 = 0,
    behind_barrier_kept: u64 = 0,
    requests: u64 = 0,
    files_whole: u64 = 0,
    huge_whole: u64 = 0,
    heads: u64 = 0,
    pages: u64 = 0,
    unmapped: u64 = 0,
    pipelined: u64 = 0,
    behind_file: u64 = 0,
    behind_page: u64 = 0,
    closes: u64 = 0,
    cuts: u64 = 0,
    leaves: u64 = 0,
    leaves_mid_file: u64 = 0,
    stalls: u64 = 0,
    queries: u64 = 0,
    bodies_empty: u64 = 0,
    bodies_refused: u64 = 0,
    too_large: u64 = 0,
    piece_edges: u64 = 0,
};

const Env = struct {
    h: TestHarness,
    prng: PRNG,
    clients: [clients_count]Client,
    stats: Stats,
    /// Sends fail for a while (`SimIO.send_fault_probability`).
    faults_ticks: u32,
    crowd: [hostile_count]Hostile,
    /// The ticks the crowd stays, 0 when there is none, and how often its
    /// clients hold their place in each way.
    crowd_ticks: u32,
    crowd_weights: PRNG.EnumWeightsType(Hostile.Way),
    /// While it stays: whether sends never fail, so that one that reads
    /// slowly lives to its bound, and the client that seldom asks, so that
    /// it is idle long enough to give its place up.
    crowd_calm: bool,
    crowd_quiet: usize,
    /// The ticks the sidecar goes on answering nothing.
    sidecar_silent_ticks: u32,
    /// Ticks in a row in which somebody waited for a place.
    waited_ticks: u32,
    /// In this tick an idle one of the crowd was ended: for room, as no
    /// crowd stays for as long as an idle connection may.
    room_given: bool,
};

pub fn main(allocator: std.mem.Allocator, args: fuzz.FuzzArgs) !void {
    const events_max = args.events_max orelse 20_000;

    const env = try allocator.create(Env);
    defer allocator.destroy(env);

    env.prng = PRNG.from_seed(args.seed);
    env.clients = @splat(.{});
    env.stats = .{};
    env.faults_ticks = 0;
    env.crowd = @splat(.{});
    env.crowd_ticks = 0;
    env.sidecar_silent_ticks = 0;
    env.waited_ticks = 0;
    env.room_given = false;
    try env.h.init_with(allocator, .{ .wal = false, .wal_path = "", .seed = args.seed });
    defer env.h.deinit();

    tables_check(&env.prng);
    env.h.connect_sidecar();
    for (0..events_max) |_| step(env);
    finish(env);

    const stats = &env.stats;
    log.info("files fuzz: requests={d} files_whole={d} huge_whole={d} heads={d} pages={d} " ++
        "unmapped={d} pipelined={d} behind_file={d} behind_page={d} closes={d} cuts={d} " ++
        "leaves={d} leaves_mid_file={d} stalls={d} queries={d} bodies_empty={d} " ++
        "bodies_refused={d} piece_edges={d} too_large={d}", .{
        stats.requests,        stats.files_whole, stats.huge_whole, stats.heads,
        stats.pages,           stats.unmapped,    stats.pipelined,  stats.behind_file,
        stats.behind_page,     stats.closes,      stats.cuts,       stats.leaves,
        stats.leaves_mid_file, stats.stalls,      stats.queries,    stats.bodies_empty,
        stats.bodies_refused,  stats.piece_edges, stats.too_large,
    });
    log.info("files fuzz: crowds={d} crowd_idle_ended={d} crowd_late_ended={d} " ++
        "crowd_slow_ended={d} let_go={d} let_go_answered={d} writes={d} barrier_kept={d} " ++
        "behind_barrier_kept={d} crowd_writes={d}", .{
        stats.crowds,           stats.crowd_idle_ended, stats.crowd_late_ended,
        stats.crowd_slow_ended, stats.let_go,           stats.let_go_answered,
        stats.writes,           stats.barrier_kept,     stats.behind_barrier_kept,
        stats.crowd_writes,
    });
    // Each path the fuzzer is for was taken, once a run is long enough.
    // But for what a crowd meets: a run has few, and in some nobody waits
    // for the mutation turn as a place is given up.
    if (events_max < 20_000) return;
    assert(stats.files_whole > 100);
    assert(stats.huge_whole > 0);
    assert(stats.heads > 0);
    assert(stats.pages > 0);
    assert(stats.writes > 0);
    assert(stats.unmapped > 0);
    assert(stats.behind_file > 0);
    assert(stats.behind_page > 0);
    assert(stats.closes > 0);
    assert(stats.cuts > 0);
    assert(stats.leaves_mid_file > 0);
    assert(stats.stalls > 0);
    assert(stats.queries > 0);
    assert(stats.bodies_empty > 0);
    assert(stats.bodies_refused > 0);
    assert(stats.too_large > 0);
    assert(stats.piece_edges > 0);
}

/// `files.find` on small tables, the empty one and the one of a single
/// file first: the file whose address is the path, whole, and no other.
fn tables_check(prng: *PRNG) void {
    const names = [_][]const u8{
        "/assets/a.00000000000000000000000000000001.css",
        "/assets/a.00000000000000000000000000000002.css",
        "/assets/b/c.00000000000000000000000000000003.png",
        "/assets/b/d.00000000000000000000000000000004.png",
        "/engine-00000000000000000000000000000005.js",
    };
    var table: [names.len]files.File = undefined;
    var path: [files.path_size_max + 2]u8 = undefined;
    for (0..2048) |round| {
        // Sizes 0 and 1 as often as all the others.
        const size: usize = if (round % 2 == 0)
            round / 2 % 2
        else
            prng.int_inclusive(usize, names.len);
        // A sorted choice of `size` names.
        var count: usize = 0;
        for (names, 0..) |name, index| {
            const left = names.len - index;
            if (count == size) break;
            if (left > size - count and !prng.chance(PRNG.ratio(size - count, left))) continue;
            table[count] = .{ .path = name, .content_type = "x", .digest = index, .bytes = "" };
            count += 1;
        }
        assert(count == size);
        const tab = table[0..size];
        const base = names[prng.index(&names)];
        const asked: []const u8 = switch (prng.enum_uniform(enum {
            exact,
            shorter,
            query,
            longer,
            changed,
            other,
            empty,
        })) {
            .exact => base,
            .shorter => base[0..prng.int_inclusive(usize, base.len - 1)],
            .query => std.fmt.bufPrint(&path, "{s}?", .{base}) catch unreachable,
            .longer => std.fmt.bufPrint(&path, "{s}/", .{base}) catch unreachable,
            .changed => changed: {
                const copy = std.fmt.bufPrint(&path, "{s}", .{base}) catch unreachable;
                copy[prng.index(copy)] ^= 0x01;
                break :changed copy;
            },
            .other => "/login",
            .empty => "",
        };
        var want: ?*const files.File = null;
        for (tab) |*file| {
            if (std.mem.eql(u8, file.path, asked)) want = file;
        }
        const found = files.find(tab, asked);
        if (found != want) std.debug.panic("find({s}) in a table of {d}: {?*} not {?*}", .{
            asked, size, found, want,
        });
    }
}

const Action = enum { tick, request, leave, stall, socket, faults, crowd, silence };

fn step(env: *Env) void {
    const action = env.prng.enum_weighted(Action, .{
        .tick = 6_000,
        .request = 3_000,
        .leave = 100,
        .stall = 200,
        .socket = 200,
        .faults = 100,
        .crowd = 6,
        .silence = 16,
    });
    switch (action) {
        .tick => tick(env),
        .request => request(env),
        .leave => leave(env),
        .stall => {
            const index = env.prng.index(&env.clients);
            const client = &env.clients[index];
            if (!client.connected) return;
            client.stalled = !client.stalled;
            env.h.io.stall_client(client_first + index, client.stalled);
            env.stats.stalls += @intFromBool(client.stalled);
        },
        // How often the socket takes a send at once.
        .socket => {
            const blocked = env.prng.int_inclusive(u64, 4);
            env.h.io.send_now_fault_probability = PRNG.ratio(blocked, 4);
        },
        .faults => {
            if (env.crowd_ticks > 0 and env.crowd_calm) return;
            env.faults_ticks = env.prng.range_inclusive(u32, 1, 4);
            env.h.io.send_fault_probability = PRNG.ratio(1, 8);
        },
        .crowd => {
            if (env.crowd_ticks > 0) return;
            const longest = 2 * constants.send_progress_window_ticks + 10 * ticks_a_second;
            env.crowd_ticks = env.prng.range_inclusive(u32, ticks_a_second, longest);
            env.crowd_weights = fuzz.random_enum_weights(&env.prng, Hostile.Way);
            env.crowd_calm = env.prng.boolean();
            env.crowd_quiet = env.prng.index(&env.clients);
            env.stats.crowds += 1;
        },
        .silence => {
            if (env.sidecar_silent_ticks > 0) return;
            env.sidecar_silent_ticks =
                env.prng.range_inclusive(u32, 1, sidecar_silent_ticks_max);
        },
    }
}

fn tick(env: *Env) void {
    if (env.h.io.send_fault_probability.numerator > 0) {
        // A send to any client that is owed bytes may fail in this tick.
        for (&env.clients) |*client| {
            if (client.connected and client.expected_count > 0) client.may_be_cut = true;
        }
    }
    for (&env.clients) |*client| {
        // One that does not read its refusal is cut in the end.
        if (!client.connected or !client.stalled or client.expected_count == 0) continue;
        if (client.expected[client.expected_count - 1] == .too_large) client.may_be_cut = true;
    }
    for (&env.clients) |*client| {
        client.stalled_ticks = if (client.stalled) client.stalled_ticks + 1 else 0;
        // It reads too little for its time.
        const seconds_early = 2 * ticks_a_second;
        if (client.stalled_ticks + seconds_early > constants.send_progress_window_ticks) {
            client.may_be_cut = true;
        }
    }
    if (env.crowd_ticks > 0) crowd_act(env);
    if (env.sidecar_silent_ticks > 0) {
        env.sidecar_silent_ticks -= 1;
        env.h.tick_server();
    } else {
        env.h.tick_all();
    }
    crowd_check(env);
    waiting_check(env);
    if (env.faults_ticks > 0) {
        env.faults_ticks -= 1;
        if (env.faults_ticks == 0) env.h.io.send_fault_probability = PRNG.Ratio.zero();
    }
    for (&env.clients, 0..) |*client, index| {
        const accepted = client.connected and env.h.io.clients[client_first + index].accepted;
        const idle = accepted and client.expected_count == 0;
        client.idle_ticks = if (idle) client.idle_ticks + 1 else 0;
        read(env, client, client_first + index);
    }
}

/// What each of the crowd does before a tick: comes, or comes back, and
/// each second does a little of what holds its place.
fn crowd_act(env: *Env) void {
    const io = &env.h.io;
    env.crowd_ticks -= 1;
    for (&env.crowd, hostile_first..) |*hostile, io_index| {
        const sim_client = &io.clients[io_index];
        if (env.crowd_ticks == 0) {
            if (sim_client.connected) io.disconnect_client(io_index);
            continue;
        }
        if (!sim_client.connected) {
            if (!env.prng.chance(PRNG.ratio(1, 50))) continue;
            hostile.* = .{ .way = env.prng.enum_weighted(Hostile.Way, env.crowd_weights) };
            io.connect_client(io_index, TestHarness.http_listen_fd);
            if (env.prng.chance(PRNG.ratio(1, 8))) {
                hostile.* = .{ .way = .answered, .writing = true };
                const one_trip = env.prng.boolean();
                const path = if (one_trip) write_path else sidecar_harness.two_trips_path;
                io.inject_post(io_index, path, write_body);
            } else crowd_begin(io, io_index, hostile.way);
            continue;
        }
        if (hostile.writing) continue;
        if ((env.crowd_ticks + io_index) % ticks_a_second != 0) continue;
        switch (hostile.way) {
            .silent => {},
            .headers, .body => if (sim_client.accepted) io.inject_bytes(io_index, "a"),
            .answered => sim_client.recv_len = 0,
            .slow => {
                const left = sim_client.recv_len -| 3;
                const held = sim_client.recv_buf[0..sim_client.recv_len];
                stdx.copy_left(.exact, u8, held[0..left], held[held.len - left ..]);
                sim_client.recv_len = left;
            },
        }
    }
}

fn crowd_begin(io: *SimIO, io_index: usize, way: Hostile.Way) void {
    switch (way) {
        .silent => {},
        .headers => io.inject_bytes(io_index, "GET / HTTP/1.1\r\nX: "),
        .body => io.inject_bytes(io_index, "POST / HTTP/1.1\r\nContent-Length: 900\r\n\r\n"),
        .answered => {
            io.inject_bytes(io_index, "HEAD ");
            io.inject_bytes(io_index, App.files()[0].path);
            io.inject_bytes(io_index, " HTTP/1.1\r\n\r\n");
        },
        // More than its side holds: a send always waits for it.
        .slow => {
            const file = for (App.files()) |*file| {
                if (file.bytes.len == files.file_size_max) break file;
            } else unreachable;
            io.inject_bytes(io_index, "GET ");
            io.inject_bytes(io_index, file.path);
            io.inject_bytes(io_index, " HTTP/1.1\r\n\r\n");
        },
    }
}

/// What the server did with each of the crowd in the last tick, against
/// the bounds, counted here from when it was accepted.
fn crowd_check(env: *Env) void {
    const io = &env.h.io;
    // What a bound may be passed by: the second between two looks, and
    // the ticks its first bytes and its end take.
    const slack = 2 * ticks_a_second + 10;
    const waited = io.accept_waiting(TestHarness.http_listen_fd) > 0;
    env.waited_ticks = if (waited) env.waited_ticks + 1 else 0;
    env.room_given = false;
    for (&env.crowd, hostile_first..) |*hostile, io_index| {
        const sim_client = &io.clients[io_index];
        if (!sim_client.connected or !sim_client.accepted) continue;
        if (hostile.writing) {
            if (!crowd_write_check(env, hostile, io_index)) continue;
        }
        if (!sim_client.server_closed) {
            hostile.open_ticks += 1;
            switch (hostile.way) {
                .headers, .body => {
                    assert(hostile.open_ticks <= constants.request_arrival_max_ticks + slack);
                },
                // Its side fills at first, which with a few bytes more
                // may be the progress of one window, never of two.
                .slow => {
                    comptime assert(SimIO.client_small_recv_size <=
                        constants.send_progress_bytes_min);
                    const bound = 2 * constants.send_progress_window_ticks + slack;
                    assert(hostile.open_ticks <= bound);
                },
                .silent, .answered => {
                    const idle_long = hostile.open_ticks > slack;
                    if (idle_long and env.waited_ticks > hostile_count) {
                        @panic("an idle connection kept its place from a client that waits");
                    }
                },
            }
            continue;
        }
        const early = hostile.open_ticks + slack;
        switch (hostile.way) {
            .headers, .body => {
                assert(early > constants.request_arrival_max_ticks);
                env.stats.crowd_late_ended += 1;
            },
            // Or its send failed.
            .slow => {
                const failed = early <= constants.send_progress_window_ticks;
                env.stats.crowd_slow_ended += @intFromBool(!failed);
            },
            .silent, .answered => {
                env.stats.crowd_idle_ended += 1;
                if (sim_client.server_received_end) env.room_given = true;
            },
        }
        io.disconnect_client(io_index);
    }
}

/// One of the crowd that waits for its write's answer: false while it
/// does, however long.
fn crowd_write_check(env: *Env, hostile: *Hostile, io_index: usize) bool {
    const sim_client = &env.h.io.clients[io_index];
    assert(hostile.writing);
    assert(hostile.way == .answered);
    if (env.h.io.send_fault_probability.numerator > 0) hostile.may_be_cut = true;
    if (sim_client.recv_len == 0) {
        assert(!sim_client.server_received_end);
        if (!sim_client.server_closed) return false;
        assert(hostile.may_be_cut);
    } else {
        env.stats.crowd_writes += 1;
    }
    hostile.writing = false;
    hostile.open_ticks = 0;
    return true;
}

/// The connections that wait for the mutation turn, in a tick in which
/// another gave its place up. That none is ended is what each client
/// reads (`read`); here is that the run gets there.
fn waiting_check(env: *Env) void {
    const server = &env.h.server;
    var barrier_before = false;
    var next = server.mutation_waiting_head;
    while (next) |conn| : (next = conn.active_next) {
        assert(conn.state == .ready);
        const ticks = server.tick_count -% conn.dispatched_tick;
        if (env.room_given and ticks > constants.connection_idle_min_ticks) {
            env.stats.barrier_kept += @intFromBool(conn.waiting_barrier);
            const behind = barrier_before and !conn.waiting_barrier;
            env.stats.behind_barrier_kept += @intFromBool(behind);
        }
        if (conn.waiting_barrier) barrier_before = true;
    }
}

/// One to four requests on a client's connection, in one write.
fn request(env: *Env) void {
    const index = env.prng.index(&env.clients);
    const client = &env.clients[index];
    const io_index = client_first + index;
    if (env.crowd_ticks > 0 and index == env.crowd_quiet) {
        // Or just as its place may be given up.
        const due = client.idle_ticks + 1 >= constants.connection_idle_min_ticks;
        if (!env.prng.chance(if (due) PRNG.ratio(1, 2) else PRNG.ratio(1, 20))) return;
    }
    if (!client.connected) {
        // A connection for every client fits the server's.
        comptime assert(clients_count <= constants.connections_max);
        env.h.io.connect_client(io_index, TestHarness.http_listen_fd);
        client.* = .{ .connected = true };
        return;
    }
    if (client.closing_sent) return;
    const count = env.prng.range_inclusive(u8, 1, 4);
    for (0..count) |sent| {
        if (client.closing_sent) break;
        if (client.expected_count == expected_max) break;
        const behind_file = client.expected_count > 0 and
            client.expected[client.expected_count - 1] == .file;
        const behind_page = client.expected_count > 0 and
            client.expected[client.expected_count - 1] == .page;
        request_one(env, client, io_index);
        env.stats.requests += 1;
        env.stats.pipelined += @intFromBool(sent > 0);
        env.stats.behind_file += @intFromBool(behind_file);
        env.stats.behind_page += @intFromBool(behind_page);
    }
}

const Kind = enum {
    file,
    head,
    head_unmapped,
    other_digest,
    plain,
    page,
    write,
    write_two_trips,
    query,
    body_empty,
    body,
    too_large,
};

fn request_one(env: *Env, client: *Client, io_index: usize) void {
    const kind = env.prng.enum_weighted(Kind, .{
        .file = 12,
        .head = 3,
        .head_unmapped = 1,
        .other_digest = 1,
        .plain = 1,
        .page = 4,
        .write = 2,
        .write_two_trips = 2,
        .query = 1,
        .body_empty = 1,
        .body = 1,
        .too_large = 1,
    });
    request_send(env, client, io_index, kind);
}

fn request_send(env: *Env, client: *Client, io_index: usize, kind: Kind) void {
    assert(!client.closing_sent);
    assert(client.expected_count < expected_max);
    const io = &env.h.io;
    // The largest file seldom: it is most of a run's bytes.
    var file = &App.files()[env.prng.index(App.files())];
    if (file.bytes.len == files.file_size_max and !env.prng.chance(PRNG.ratio(1, 8))) {
        file = &App.files()[0];
    }
    const piece_max = @import("dte/connection_files.zig").piece_max;
    comptime assert(@import("project").file_piece_size == piece_max);
    const edge = file.bytes.len + 1 >= piece_max and file.bytes.len <= piece_max + 1;
    env.stats.piece_edges += @intFromBool(edge and kind == .file);
    const version = env.prng.enum_weighted(enum { keep, close, http_1_0 }, .{
        .keep = 12,
        .close = 1,
        .http_1_0 = 1,
    });
    const keep_alive = version == .keep;
    var line_end: []const u8 = switch (version) {
        .keep => " HTTP/1.1\r\n\r\n",
        .close => " HTTP/1.1\r\nConnection: close\r\n\r\n",
        .http_1_0 => " HTTP/1.0\r\n\r\n",
    };
    var answer: Expected = undefined;
    switch (kind) {
        .file, .head => {
            io.inject_bytes(io_index, if (kind == .head) "HEAD " else "GET ");
            io.inject_bytes(io_index, file.path);
            answer = .{ .file = .{
                .file = file,
                .head = kind == .head,
                .keep_alive = keep_alive,
            } };
        },
        .head_unmapped => {
            io.inject_bytes(io_index, "HEAD /nothing/here");
            answer = .{ .closing = unmapped_head_response };
        },
        .other_digest => {
            io.inject_bytes(io_index, "GET ");
            io.inject_bytes(io_index, file.path[0 .. file.path.len - 1]);
            answer = .{ .closing = unmapped_response };
        },
        .plain => {
            io.inject_bytes(io_index, "GET /assets/small.css");
            answer = .{ .closing = unmapped_response };
        },
        .page => {
            io.inject_bytes(io_index, "GET " ++ page_path);
            answer = .page;
        },
        .write, .write_two_trips => {
            io.inject_bytes(io_index, "POST ");
            const path = if (kind == .write) write_path else sidecar_harness.two_trips_path;
            io.inject_bytes(io_index, path);
            line_end = write_line_end(version == .http_1_0, version == .close);
            answer = .page;
            env.stats.writes += 1;
        },
        // A query is part of the path asked for: no file's address.
        .query => {
            io.inject_bytes(io_index, "GET ");
            io.inject_bytes(io_index, file.path);
            io.inject_bytes(io_index, if (env.prng.boolean()) "?v=2" else "?");
            answer = .{ .closing = unmapped_response };
            env.stats.queries += 1;
        },
        // A body of no bytes is no body: the file.
        .body_empty => {
            io.inject_bytes(io_index, "GET ");
            io.inject_bytes(io_index, file.path);
            line_end = switch (version) {
                .keep => " HTTP/1.1\r\nContent-Length: 0\r\n\r\n",
                .close => " HTTP/1.1\r\nContent-Length: 0\r\nConnection: close\r\n\r\n",
                .http_1_0 => " HTTP/1.0\r\nContent-Length: 0\r\n\r\n",
            };
            answer = .{ .file = .{ .file = file, .head = false, .keep_alive = keep_alive } };
            env.stats.bodies_empty += 1;
        },
        // A GET with a body is no request (`http.parse_request`): the
        // connection is closed, and no file is sent for it.
        .body => {
            io.inject_bytes(io_index, "GET ");
            io.inject_bytes(io_index, file.path);
            line_end = " HTTP/1.1\r\nContent-Length: 5\r\n\r\nhello";
            answer = .cut;
            env.stats.bodies_refused += 1;
        },
        .too_large => {
            answer = too_large_send(env, io_index);
            // Behind it, whole requests: read as one, they are answered.
            line_end = "\r\nGET " ++ page_path ++ " HTTP/1.1\r\n\r\nGET " ++ page_path ++
                " HTTP/1.1\r\n\r\n";
        },
    }
    io.inject_bytes(io_index, line_end);
    client.expected[client.expected_count] = answer;
    client.expected_count += 1;
    // After an answer that closes, the server reads nothing more.
    const closes = switch (answer) {
        .file => !keep_alive,
        .closing, .cut, .too_large => true,
        // A handler's page says itself whether the connection is kept
        // (`take_page` reads it): the server keeps it whatever the
        // request asked.
        .page => false,
    };
    if (closes) client.closing_sent = true;
}

fn write_line_end(http_1_0: bool, close: bool) []const u8 {
    assert(!(http_1_0 and close));
    const rest = std.fmt.comptimePrint("Content-Type: application/json\r\n" ++
        "Content-Length: {d}\r\n\r\n{s}", .{ write_body.len, write_body });
    if (http_1_0) return " HTTP/1.0\r\n" ++ rest;
    if (close) return " HTTP/1.1\r\nConnection: close\r\n" ++ rest;
    return " HTTP/1.1\r\n" ++ rest;
}

/// A request over a limit, but for the end of its line, and the answer
/// it is owed.
fn too_large_send(env: *Env, io_index: usize) Expected {
    const io = &env.h.io;
    const engine = env.prng.boolean();
    const limit = env.prng.enum_uniform(http.TooLarge.Limit);
    const engine_line = "Engine-Request: 00000000000000000000000000c0ffee 1\r\n";
    const long = "a" ** http.max_header_size;
    switch (limit) {
        .body => {
            var length: [64]u8 = undefined;
            io.inject_bytes(io_index, "POST " ++ page_path ++ " HTTP/1.1\r\n");
            if (engine) io.inject_bytes(io_index, engine_line);
            io.inject_bytes(io_index, std.fmt.bufPrint(&length, "Content-Length: {d}\r\n", .{
                env.prng.range_inclusive(u32, App.request_body_max() + 1, 1 << 20),
            }) catch unreachable);
        },
        .address => {
            io.inject_bytes(io_index, "GET /" ++ long ++ " HTTP/1.1\r\n");
            if (engine) io.inject_bytes(io_index, engine_line);
        },
        .headers => {
            io.inject_bytes(io_index, "GET / HTTP/1.1\r\n");
            const before = env.prng.boolean();
            if (engine and before) io.inject_bytes(io_index, engine_line);
            io.inject_bytes(io_index, "Cookie: " ++ long ++ "\r\n");
            if (engine and !before) io.inject_bytes(io_index, engine_line);
        },
    }
    return .{ .too_large = .{ .limit = limit, .engine = engine } };
}

/// A client goes away, whatever it is owed.
fn leave(env: *Env) void {
    const index = env.prng.index(&env.clients);
    const client = &env.clients[index];
    if (!client.connected) return;
    env.stats.leaves += 1;
    if (client.expected_count > 0 and client.expected[0] == .file) {
        const first = client.expected[0].file;
        if (client.expected_pos > 0 and !first.head and first.file.bytes.len > 0) {
            env.stats.leaves_mid_file += 1;
        }
    }
    env.h.io.disconnect_client(client_first + index);
    client.* = .{};
}

/// What the client was sent since it last read, against what it is owed.
fn read(env: *Env, client: *Client, io_index: usize) void {
    if (!client.connected) return;
    const sim_client = &env.h.io.clients[io_index];
    var bytes: []const u8 = sim_client.recv_buf[0..sim_client.recv_len];
    while (bytes.len > 0) {
        // Never a byte nobody asked for.
        assert(client.expected_count > 0);
        const refused = client.expected[0] == .too_large;
        // Its request had arrived when its place was given up: answered,
        // and told that the connection ends.
        if (sim_client.server_received_end and client.expected_pos == 0) {
            assert(!client.stalled);
            if (client.expected[0] == .file) client.expected[0].file.keep_alive = false;
            env.stats.let_go_answered += 1;
        }
        const taken = take(env, client, bytes);
        assert(taken > 0);
        bytes = bytes[taken..];
        if (refused and client.expected_count == 0) env.h.io.end_client(io_index);
    }
    sim_client.recv_len = 0;
    if (!sim_client.server_closed) return;

    // The server closed it: after an answer that says so, whole, or
    // because a send failed.
    const cut = client.expected_count > 0 and client.expected[0] == .cut;
    if ((client.expected_count == 0 or cut) and client.closing_sent) {
        // One that ended its side read its answer: it was not reset.
        assert(!(sim_client.send_ended and sim_client.reset));
        env.stats.closes += 1;
    } else if (client.expected_count == 0 and sim_client.server_received_end) {
        // Idle, and somebody waited: never sooner than a second.
        assert(env.crowd_ticks > 0);
        assert(client.idle_ticks + 2 >= constants.connection_idle_min_ticks);
        env.stats.let_go += 1;
    } else {
        assert(client.may_be_cut);
        env.stats.cuts += 1;
    }
    env.h.io.disconnect_client(io_index);
    client.* = .{};
}

/// The first bytes of `bytes` as the next bytes of the answer owed
/// first: how many were its.
fn take(env: *Env, client: *Client, bytes: []const u8) usize {
    assert(bytes.len > 0);
    assert(client.expected_count > 0);
    switch (client.expected[0]) {
        .file => |owed| {
            var header_buffer: [files.header_size_max]u8 = undefined;
            const header = header_expected(&header_buffer, owed.file, owed.keep_alive);
            const header_len = header.len;
            const body: []const u8 = if (owed.head) &.{} else owed.file.bytes;
            const size = header_len + body.len;
            const taken = @min(bytes.len, size - client.expected_pos);
            for (bytes[0..taken], client.expected_pos..) |byte, at| {
                const want = if (at < header_len) header[at] else body[at - header_len];
                if (byte != want) std.debug.panic("{s}: byte {d} of its response is {d}, " ++
                    "not {d}", .{ owed.file.path, at, byte, want });
            }
            client.expected_pos += taken;
            if (client.expected_pos == size) {
                env.stats.files_whole += @intFromBool(!owed.head);
                env.stats.heads += @intFromBool(owed.head);
                env.stats.huge_whole +=
                    @intFromBool(!owed.head and body.len == files.file_size_max);
                answered(client, !owed.keep_alive);
            }
            return taken;
        },
        .cut => @panic("bytes after a request that is none"),
        .closing => |want| {
            const taken = @min(bytes.len, want.len - client.expected_pos);
            assert(std.mem.eql(u8, bytes[0..taken], want[client.expected_pos..][0..taken]));
            client.expected_pos += taken;
            if (client.expected_pos == want.len) {
                env.stats.unmapped += 1;
                answered(client, true);
            }
            return taken;
        },
        .too_large => |owed| {
            var buffer: [http.send_buf_max]u8 = undefined;
            const len = failure_page.too_large_write(
                &buffer,
                owed.limit,
                if (owed.engine) .engine else .navigation,
                App.request_body_max(),
                App.engine_build(),
            );
            const want = buffer[0..len];
            const taken = @min(bytes.len, want.len - client.expected_pos);
            assert(std.mem.eql(u8, bytes[0..taken], want[client.expected_pos..][0..taken]));
            client.expected_pos += taken;
            if (client.expected_pos == want.len) {
                env.stats.too_large += 1;
                answered(client, true);
            }
            return taken;
        },
        .page => return take_page(env, client, bytes),
    }
}

/// A handler's page: its headers until they end, then the bytes its
/// `Content-Length` states.
fn take_page(env: *Env, client: *Client, bytes: []const u8) usize {
    if (client.page_size) |size| {
        const taken = @min(bytes.len, size - client.expected_pos);
        client.expected_pos += taken;
        if (client.expected_pos == size) {
            const head = client.page_head[0..client.page_head_len];
            assert(std.mem.startsWith(u8, head, "HTTP/1.1 200 OK\r\n"));
            env.stats.pages += 1;
            answered(client, std.mem.indexOf(u8, head, "Connection: close\r\n") != null);
        }
        return taken;
    }
    // A byte at a time until the headers end: they are short.
    assert(client.page_head_len < client.page_head.len);
    client.page_head[client.page_head_len] = bytes[0];
    client.page_head_len += 1;
    client.expected_pos += 1;
    const head = client.page_head[0..client.page_head_len];
    if (std.mem.endsWith(u8, head, "\r\n\r\n")) {
        const marker = "Content-Length: ";
        const at = std.mem.indexOf(u8, head, marker).? + marker.len;
        const end = std.mem.indexOfScalarPos(u8, head, at, '\r').?;
        const length = std.fmt.parseInt(usize, head[at..end], 10) catch unreachable;
        client.page_size = head.len + length;
        if (length == 0) return 1 + take_page_empty(env, client);
    }
    return 1;
}

fn take_page_empty(env: *Env, client: *Client) usize {
    const head = client.page_head[0..client.page_head_len];
    env.stats.pages += 1;
    answered(client, std.mem.indexOf(u8, head, "Connection: close\r\n") != null);
    return 0;
}

/// The answer owed first is whole. One that closes is the last the
/// connection is sent, whatever was asked behind it.
fn answered(client: *Client, closes: bool) void {
    assert(client.expected_count > 0);
    if (closes) {
        client.expected_count = 0;
        client.closing_sent = true;
    } else {
        stdx.copy_left(
            .inexact,
            Expected,
            client.expected[0 .. client.expected_count - 1],
            client.expected[1..client.expected_count],
        );
        client.expected_count -= 1;
    }
    client.expected_pos = 0;
    client.page_head_len = 0;
    client.page_size = null;
}

/// Nothing fails any more and every client reads: every answer owed
/// arrives whole, and the server holds the clients' connections only.
fn finish(env: *Env) void {
    const io = &env.h.io;
    io.send_fault_probability = PRNG.Ratio.zero();
    env.faults_ticks = 0;
    env.sidecar_silent_ticks = 0;
    if (env.crowd_ticks > 0) {
        env.crowd_ticks = 1;
        crowd_act(env);
    }
    for (&env.clients, 0..) |*client, index| {
        if (!client.connected) continue;
        if (client.stalled) io.stall_client(client_first + index, false);
        client.stalled = false;
    }
    // The most owed: every client's every answer the largest file, a
    // part of a piece a tick.
    const ticks_max = clients_count * expected_max * (files.file_size_max / 1024);
    for (0..ticks_max) |_| {
        var owed: u32 = 0;
        for (&env.clients) |*client| {
            // A client waiting for its close is owed the close.
            if (client.connected) owed += client.expected_count + @intFromBool(client.closing_sent);
        }
        if (owed == 0) break;
        tick(env);
    } else {
        for (&env.clients, 0..) |*client, index| {
            const sim_client = &io.clients[client_first + index];
            std.debug.print("client {d}: connected={} closing_sent={} owed={d} pos={d} " ++
                "first={s} unsent={d} server_closed={}\n", .{
                index,
                client.connected,
                client.closing_sent,
                client.expected_count,
                client.expected_pos,
                if (client.expected_count > 0) @tagName(client.expected[0]) else "-",
                sim_client.send_len - sim_client.send_pos,
                sim_client.server_closed,
            });
            for (env.h.server.connections) |*conn| {
                if (conn.state == .free or conn.fd != sim_client.fd) continue;
                std.debug.print("  connection: {s} recv_pos={d} file_pos={d} of {d}\n", .{
                    @tagName(conn.state),
                    conn.recv_pos,
                    conn.file_pos,
                    conn.file_body.len,
                });
            }
        }
        @panic("an answer a client is owed never arrived");
    }
    for (0..4) |_| tick(env);

    var connected: u32 = 0;
    for (&env.clients) |*client| {
        assert(client.expected_count == 0);
        connected += @intFromBool(client.connected);
    }
    // The sidecar's connections are the bus's, not these.
    assert(env.h.server.connections_used == connected);
    for (env.h.server.connections) |*conn| {
        assert(conn.state == .free or conn.state == .receiving);
    }
}
