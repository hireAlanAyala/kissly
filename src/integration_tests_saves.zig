//! What a real server keeps of what it said was saved
//! (`src/database_guarantees.zig`, promises 1, 4 and 5): the built
//! server of the Zig shop, its database a file, clients over TCP.
//!
//! Imported by `integration_tests.zig`, in its binary: no code of the
//! server's is here, and what the database holds is asked of a server.
//!
//! Each save here is an order: three writes (the product's stock, the
//! order, its line). So a save that went in by half is seen: the orders
//! there are and the stock left always add up to the stock at the start.

const std = @import("std");
const builtin = @import("builtin");
const assert = std.debug.assert;
const posix = std.posix;

const failure_page = @import("framework/failure_page.zig");

const tiger_web: []const u8 = @import("test_options").tiger_web_exe;

const product = "00000000000000000000000000000001";
const stock = 1_000_000;

/// Clients at once: more saves in flight than the server takes turns
/// for, so that a kill finds some on their way.
const clients_count = 8;
/// The most orders one round makes: a round ends long before.
const orders_max = 4096;

const Shop = struct {
    db: [:0]const u8,
    server: std.process.Child,
    port: u16,
    /// Not yet waited for: its process id is still its own.
    running: bool = true,

    /// Start a server on `db`, whose file writes past a limit fail with
    /// an error and do not kill it.
    fn start(db: [:0]const u8) !Shop {
        // No failure record: it would write past the limit too.
        const script = "trap '' XFSZ; exec \"$0\" start --port=0 --failures=0 --db=\"$1\"";
        var server = std.process.Child.init(
            &.{ "sh", "-c", script, tiger_web, db },
            std.testing.allocator,
        );
        server.stdout_behavior = .Pipe;
        server.stderr_behavior = .Pipe;
        try server.spawn();
        errdefer _ = server.kill() catch {};

        var line: [8]u8 = undefined;
        const size = try server.stdout.?.read(&line);
        if (size == 0) return error.ServerDidNotStart;
        const port = try std.fmt.parseInt(u16, std.mem.trim(u8, line[0..size], "\n"), 10);
        assert(port > 0);
        return .{ .db = db, .server = server, .port = port };
    }

    fn kill(shop: *Shop) !void {
        // Outright: nothing of the server's runs after this.
        try posix.kill(shop.server.id, posix.SIG.KILL);
        const term = try shop.wait();
        try std.testing.expectEqual(std.process.Child.Term{ .Signal = posix.SIG.KILL }, term);
    }

    fn wait(shop: *Shop) !std.process.Child.Term {
        assert(shop.running);
        shop.running = false;
        return shop.server.wait();
    }

    /// However a test ends, none of its servers is left behind.
    fn stop(shop: *Shop) void {
        if (!shop.running) return;
        posix.kill(shop.server.id, posix.SIG.TERM) catch {};
        _ = shop.wait() catch {};
    }

    /// One request on a connection of its own. The page, or null when
    /// the connection ended before the whole answer: nobody was told
    /// anything.
    fn ask(
        shop: *const Shop,
        method: []const u8,
        path: []const u8,
        body: []const u8,
        buffer: []u8,
    ) !?[]const u8 {
        const address = std.net.Address.initIp4(.{ 127, 0, 0, 1 }, shop.port);
        const stream = std.net.tcpConnectToAddress(address) catch return null;
        defer stream.close();

        var request: [512]u8 = undefined;
        const text = try std.fmt.bufPrint(&request, "{s} {s} HTTP/1.1\r\nHost: localhost\r\n" ++
            "Content-Length: {d}\r\nConnection: close\r\n\r\n{s}", .{
            method, path, body.len, body,
        });
        stream.writeAll(text) catch return null;
        var size: usize = 0;
        while (true) {
            const count = stream.read(buffer[size..]) catch return null;
            if (count == 0) return null;
            size += count;
            const answer = buffer[0..size];
            const head = std.mem.indexOf(u8, answer, "\r\n\r\n") orelse continue;
            const name = "Content-Length: ";
            const at = std.mem.indexOf(u8, answer[0..head], name) orelse return error.NoLength;
            const rest = answer[at + name.len .. head];
            const digits = rest[0 .. std.mem.indexOfScalar(u8, rest, '\r') orelse rest.len];
            const page_size = try std.fmt.parseInt(usize, digits, 10);
            assert(head + 4 + page_size <= buffer.len);
            if (size == head + 4 + page_size) return answer[head + 4 ..];
        }
    }

    fn product_make(shop: *const Shop) !void {
        var buffer: [16 * 1024]u8 = undefined;
        const body = std.fmt.comptimePrint("{{\"id\":\"{s}\",\"name\":\"lamp\"," ++
            "\"price_cents\":100,\"inventory\":{d}}}", .{ product, stock });
        const page = try shop.ask("POST", "/products", body, &buffer) orelse return error.NoAnswer;
        try expect_page(page, null);
    }

    fn order_make(shop: *const Shop, number: u32) !Answer {
        var buffer: [16 * 1024]u8 = undefined;
        var body: [256]u8 = undefined;
        const text = try std.fmt.bufPrint(&body, "{{\"id\":\"{x:0>32}\",\"items\":[{{" ++
            "\"product_id\":\"{s}\",\"quantity\":1}}]}}", .{ order_id(number), product });
        const page = try shop.ask("POST", "/orders", text, &buffer) orelse return .none;
        if (std.mem.indexOf(u8, page, "Order created") != null) return .saved;
        std.debug.print("order {d}: {s}\n", .{ number, page });
        return .refused;
    }

    fn order_there(shop: *const Shop, number: u32) !bool {
        var buffer: [16 * 1024]u8 = undefined;
        var path: [64]u8 = undefined;
        const text = try std.fmt.bufPrint(&path, "/orders/{x:0>32}", .{order_id(number)});
        const page = try shop.ask("GET", text, "", &buffer) orelse return error.NoAnswer;
        try expect_page(page, null);
        return std.mem.indexOf(u8, page, "Order not found") == null;
    }

    fn stock_left(shop: *const Shop) !u32 {
        var buffer: [16 * 1024]u8 = undefined;
        const path = "/products/" ++ product ++ "/inventory";
        const page = try shop.ask("GET", path, "", &buffer) orelse return error.NoAnswer;
        const said = "inventory: ";
        const at = std.mem.indexOf(u8, page, said) orelse return error.NoStock;
        const rest = page[at + said.len ..];
        var end: usize = 0;
        while (end < rest.len and std.ascii.isDigit(rest[end])) end += 1;
        return std.fmt.parseInt(u32, rest[0..end], 10);
    }
};

/// What became of a save, for whoever asked for it.
const Answer = enum(u8) { not_asked, saved, refused, none };

/// An order's id is none of a product's.
fn order_id(number: u32) u128 {
    return (@as(u128, 0xabc) << 64) | (number + 1);
}

fn expect_page(page: []const u8, outcome: ?failure_page.Outcome) !void {
    errdefer std.debug.print("{s}\n", .{page});
    try std.testing.expectEqual(outcome, failure_page.outcome_of(page));
}

/// A path for this test's database, and every file beside one.
const Files = struct {
    buffer: [128]u8 = undefined,
    db: [:0]const u8 = undefined,

    fn init(files: *Files, comptime name: []const u8) !void {
        try std.fs.cwd().makePath("./.zig-cache/tmp");
        files.db = try std.fmt.bufPrintZ(&files.buffer, "./.zig-cache/tmp/tiger-web-saves-" ++
            name ++ "-{x:0>8}.db", .{std.crypto.random.int(u32)});
    }

    fn deinit(files: *Files) void {
        for ([_][]const u8{ "", "-wal", "-shm", ".wal", ".failures" }) |suffix| {
            var path: [160]u8 = undefined;
            const text = std.fmt.bufPrint(&path, "{s}{s}", .{ files.db, suffix }) catch unreachable;
            std.fs.cwd().deleteFile(text) catch {};
        }
    }
};

/// The orders of one test, over its rounds: what each was answered.
const Orders = struct {
    answers: [orders_max]Answer = .{.not_asked} ** orders_max,
    next: std.atomic.Value(u32) = .init(0),
    saved: std.atomic.Value(u32) = .init(0),
    ending: std.atomic.Value(bool) = .init(false),

    /// One client: an order after the other, until the server is gone or
    /// the round is over.
    fn client(orders: *Orders, shop: *const Shop) void {
        while (!orders.ending.load(.acquire)) {
            const number = orders.next.fetchAdd(1, .monotonic);
            if (number >= orders_max) return;
            const answer = shop.order_make(number) catch .refused;
            orders.answers[number] = answer;
            switch (answer) {
                .saved => _ = orders.saved.fetchAdd(1, .release),
                .none => return,
                .not_asked, .refused => {},
            }
        }
    }

    /// `clients` make orders until `count` more were answered. Then the
    /// server is killed, with the others on their way, or they are waited for.
    fn round(
        orders: *Orders,
        shop: *Shop,
        clients: u32,
        count: u32,
        how: enum { kill, wait },
    ) !void {
        orders.ending.store(false, .release);
        const wanted = orders.saved.load(.acquire) + count;
        var threads: [clients_count]std.Thread = undefined;
        for (threads[0..clients]) |*thread| {
            thread.* = try std.Thread.spawn(.{}, client, .{ orders, shop });
        }
        var timer = try std.time.Timer.start();
        while (orders.saved.load(.acquire) < wanted) {
            if (timer.read() > 30 * std.time.ns_per_s) break;
            std.atomic.spinLoopHint();
        }
        if (how == .kill) try shop.kill();
        orders.ending.store(true, .release);
        for (threads[0..clients]) |thread| thread.join();
        try std.testing.expect(orders.saved.load(.acquire) >= wanted);
    }

    /// Every order that was answered is there, and one that was not is
    /// there whole or not at all.
    fn expect_kept(orders: *const Orders, shop: *const Shop) !void {
        var there: u32 = 0;
        var lost: u32 = 0;
        const asked = @min(orders.next.load(.acquire), orders_max);
        for (orders.answers[0..asked], 0..) |answer, number| {
            try std.testing.expect(answer == .saved or answer == .none);
            const found = try shop.order_there(@intCast(number));
            there += @intFromBool(found);
            if (answer == .saved and !found) lost += 1;
        }
        errdefer std.debug.print("{d} asked, {d} there, {d} answered as saved and lost\n", .{
            asked, there, lost,
        });
        try std.testing.expectEqual(@as(u32, 0), lost);
        try std.testing.expectEqual(@as(u32, stock) - there, try shop.stock_left());
    }
};

test "saves: a server killed right after its answers has every save it answered" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    var files: Files = .{};
    try files.init("killed");
    defer files.deinit();

    var orders: Orders = .{};
    // The first save is the product's, and the kill comes with nothing
    // else going on. Then one order alone; then many on their way.
    var shop = try Shop.start(files.db);
    defer shop.stop();

    try shop.product_make();
    try shop.kill();
    // Clients, and the answers they have when the server is killed.
    const rounds = [_][2]u32{
        .{ 1, 1 }, .{ clients_count, 5 }, .{ clients_count, 150 }, .{ 2, 40 },
    };
    for (rounds) |round| {
        shop = try Shop.start(files.db);
        try orders.expect_kept(&shop);
        try orders.round(&shop, round[0], round[1], .kill);
    }
    shop = try Shop.start(files.db);
    try orders.expect_kept(&shop);
}

test "saves: a server that is not killed has every save it answered" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    var files: Files = .{};
    try files.init("running");
    defer files.deinit();

    var orders: Orders = .{};
    var shop = try Shop.start(files.db);
    defer shop.stop();

    try shop.product_make();
    try orders.round(&shop, clients_count, 100, .wait);
    for (orders.answers[0..orders.next.load(.acquire)]) |answer| {
        try std.testing.expectEqual(Answer.saved, answer);
    }
    try orders.expect_kept(&shop);
}

test "saves: a COMMIT the disk refuses is never answered, and the next start has what was saved" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    var files: Files = .{};
    try files.init("full");
    defer files.deinit();

    var orders: Orders = .{};
    var shop = try Shop.start(files.db);
    defer shop.stop();

    try shop.product_make();
    try orders.round(&shop, 1, 3, .wait);
    const saved = orders.next.load(.acquire);

    // From here no file of the server's grows past what SQLite's log has:
    // the next COMMIT, which adds to it, gets an error from the disk.
    var path: [160]u8 = undefined;
    const sqlite_log = try std.fmt.bufPrint(&path, "{s}-wal", .{files.db});
    const size = (try std.fs.cwd().statFile(sqlite_log)).size;
    try std.testing.expect(size > 0);
    const limit: posix.rlimit = .{ .cur = size, .max = size };
    const code = std.os.linux.prlimit(shop.server.id, .FSIZE, &limit, null);
    try std.testing.expectEqual(posix.E.SUCCESS, posix.errno(code));

    // Reads are served, and the save gets no answer: neither "saved" nor
    // "nothing was changed".
    try std.testing.expectEqual(@as(u32, stock) - saved, try shop.stock_left());
    try std.testing.expectEqual(Answer.none, try shop.order_make(saved));
    const said = try shop.server.stderr.?.readToEndAlloc(std.testing.allocator, 256 * 1024);
    defer std.testing.allocator.free(said);

    const term = try shop.wait();
    errdefer std.debug.print("{}: {s}\n", .{ term, said });
    try std.testing.expectEqual(std.process.Child.Term{ .Signal = posix.SIG.ABRT }, term);
    try std.testing.expect(std.mem.indexOf(u8, said, "sqlite3_exec failed: ") != null);

    // With room again: what was saved is there, what was not is not, and
    // the server saves.
    shop = try Shop.start(files.db);
    try std.testing.expect(!try shop.order_there(saved));
    try orders.expect_kept(&shop);
    try std.testing.expectEqual(Answer.saved, try shop.order_make(saved));
    try std.testing.expect(try shop.order_there(saved));
}

// Wrong today, and written down as missing in `database_guarantees.zig`
// (promise 1). The lock on the database itself turns this round.
test "saves: a database by a second name is given a second server" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    var files: Files = .{};
    try files.init("named");
    defer files.deinit();

    var link: Files = .{};
    try link.init("link");
    defer link.deinit();

    var shop = try Shop.start(files.db);
    defer shop.stop();

    try shop.product_make();
    try std.fs.cwd().symLink(std.fs.path.basename(files.db), link.db, .{});
    var second = try Shop.start(link.db);
    defer second.stop();

    // Each saves to the one database, and has the other's saves in it.
    try std.testing.expectEqual(Answer.saved, try shop.order_make(0));
    try std.testing.expectEqual(Answer.saved, try second.order_make(1));
    try std.testing.expect(try shop.order_there(1));
    try std.testing.expect(try second.order_there(0));
}
