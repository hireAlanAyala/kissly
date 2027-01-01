const std = @import("std");
const stdx = @import("stdx");
const builtin = @import("builtin");
const posix = std.posix;
const assert = std.debug.assert;
const marks = @import("marks.zig");
const log = marks.wrap_log(std.log.scoped(.io));

const InnerIO = switch (builtin.target.os.tag) {
    .linux => @import("io/linux.zig").IO,
    .macos, .ios, .tvos, .watchos => @import("io/darwin.zig").IO,
    else => @compileError("IO not supported on this platform"),
};

/// IO layer — wraps TigerBeetle's io_uring implementation with the
/// callback signature used by connection.zig and message_bus.zig.
///
/// TB's IO uses typed callbacks: `fn(Context, *Completion, RecvError!usize)`.
/// Our consumers use raw callbacks: `fn(*anyopaque, i32)`.
/// This wrapper bridges the two: each operation stores the raw callback,
/// submits to TB's ring, and the bridge callback unwraps the typed result
/// to i32 before calling our callback.
///
/// This is the production IO seam — in simulation, the entire struct is
/// replaced by SimIO with the same interface.
pub const IO = struct {
    pub const fd_t = posix.fd_t;

    pub const Completion = struct {
        /// Raw callback — fires with (context, i32 result).
        context: *anyopaque = undefined,
        callback: CallbackFn = undefined,

        /// Embedded TB completion — used by the io_uring ring.
        inner: InnerIO.Completion = undefined,

        /// Intrusive linked list for deferred callback queue.
        next: ?*Completion = null,

        /// Operation state — for assertion compatibility with
        /// connection.zig. **Principled addition to TB's shape:**
        /// TB's `src/io/linux.zig:Completion` tracks operation kind
        /// internally via a tagged union; our wrapper's raw-i32
        /// callback shape lost that invariant, so we replay it here
        /// as a minimal enum used only by `assert(.operation == .none)`
        /// preconditions. Variant names match the public verbs.
        operation: Op = .none,
        const Op = enum { none, recv, send, connect };
    };

    pub const CallbackFn = *const fn (*anyopaque, i32) void;

    inner: InnerIO,
    /// How often the IO has run: counted when a run begins (`run`,
    /// `run_for_ns`, `run_once_for_ns`), each of which submits what is
    /// queued and runs the completions that are there. 64 bits, so
    /// that it never comes round to an old value. Who queued an
    /// operation after pass n knows that the kernel had it, and its
    /// completion ran if it was done at once, when the count is no
    /// longer n (`ResponsePool.returns_soon`).
    passes: u64 = 0,

    pub fn init() !IO {
        return .{
            // 256 entries — enough for connections_max recv/send + timeouts.
            .inner = try InnerIO.init(256, 0),
        };
    }

    pub fn deinit(self: *IO) void {
        self.inner.deinit();
    }

    /// Create a non-blocking TCP listening socket bound to the given
    /// address. **Principled addition to TB's IO surface:** TB's
    /// `io/linux.zig` exposes `open_socket_tcp` + `listen` as separate
    /// verbs (their server.zig composes them); our wrapper fuses the
    /// pair into one synchronous helper because we only need the
    /// composed shape (socket → bind → listen). Callers that ever
    /// need them decomposed can use `posix.socket` + `posix.bind`
    /// + `posix.listen` directly.
    ///
    /// `backlog`: how many connections the kernel holds until they are
    /// accepted (`constants.listen_backlog` for the HTTP listener).
    pub fn open_listener(_: *IO, address: std.net.Address, backlog: u31) !fd_t {
        assert(backlog > 0);
        const fd = try posix.socket(
            address.any.family,
            posix.SOCK.STREAM | posix.SOCK.NONBLOCK | posix.SOCK.CLOEXEC,
            0,
        );
        errdefer posix.close(fd);

        posix.setsockopt(
            fd,
            posix.SOL.SOCKET,
            posix.SO.REUSEADDR,
            &std.mem.toBytes(@as(c_int, 1)),
        ) catch {};
        posix.setsockopt(
            fd,
            posix.IPPROTO.TCP,
            posix.TCP.NODELAY,
            &std.mem.toBytes(@as(c_int, 1)),
        ) catch {};

        // `::` is every address, IPv4's too, whatever the machine's setting.
        if (address.any.family == posix.AF.INET6) try ipv6_only_clear(fd);
        try posix.bind(fd, &address.any, address.getOsSockLen());
        try posix.listen(fd, backlog);

        log.debug("listener bound fd={d}", .{fd});
        return fd;
    }

    /// Fails when a socket listens on `port`, on any address of the
    /// machine. Two servers can listen on one port of two addresses, and
    /// what a server names by its port (shared memory, the sidecar's and
    /// the admin socket) would then be both's: the second took the
    /// first's. Asked by a bind that never listens, which a listening
    /// socket refuses. Two servers started in the same instant can both
    /// pass it, before either listens.
    pub fn port_free_check(_: *IO, port: u16) !void {
        assert(port != 0);
        const every_6 = std.net.Address.initIp6(.{0} ** 16, port, 0, 0);
        bind_check(every_6) catch |err| switch (err) {
            // A machine with no IPv6.
            error.AddressFamilyNotSupported,
            error.AddressNotAvailable,
            => try bind_check(std.net.Address.initIp4(.{ 0, 0, 0, 0 }, port)),
            else => return err,
        };
    }

    fn bind_check(address: std.net.Address) !void {
        const flags = posix.SOCK.STREAM | posix.SOCK.CLOEXEC;
        const fd = try posix.socket(address.any.family, flags, 0);
        defer posix.close(fd);

        // As the listener has: connections that ended a moment ago are
        // no reason to refuse.
        try posix.setsockopt(
            fd,
            posix.SOL.SOCKET,
            posix.SO.REUSEADDR,
            &std.mem.toBytes(@as(c_int, 1)),
        );
        if (address.any.family == posix.AF.INET6) try ipv6_only_clear(fd);
        try posix.bind(fd, &address.any, address.getOsSockLen());
    }

    fn ipv6_only_clear(fd: fd_t) !void {
        assert(fd > 0);
        // <netinet/in.h>: the standard library names it for Linux only.
        const ipv6_v6only: u32 = if (is_linux) std.os.linux.IPV6.V6ONLY else 27;
        const off = std.mem.toBytes(@as(c_int, 0));
        try posix.setsockopt(fd, posix.IPPROTO.IPV6, ipv6_v6only, &off);
    }

    /// Create a unix socket listener. **Principled addition to TB's
    /// IO surface:** TB has no unix-socket listener analog because
    /// their VSR cluster is TCP-only; our sidecar uses a unix socket
    /// (`dte/message_bus.zig`) so this verb exists here to
    /// keep the server-setup shape symmetric with `open_listener`.
    ///
    /// `backlog`: how many connections the kernel holds for it until
    /// they are accepted (it holds one more than asked). One past them,
    /// a client's non-blocking connect fails at once (EAGAIN), so the
    /// caller asks for as many as may connect before it next accepts.
    ///
    /// The socket is its owner's alone (mode 0600) from the moment its
    /// name exists (`unix_bind_private`): a connect needs the right to
    /// write it, so no other user of the machine can connect. Its mode is
    /// read back from the name before the listen, and a socket another
    /// user could connect to is removed and refused.
    pub fn open_unix_listener(_: *IO, path: []const u8, backlog: u31) !fd_t {
        assert(path.len > 0);
        assert(path.len < 108);
        assert(backlog > 0);

        var unlink_path: [108]u8 = undefined;
        stdx.copy_disjoint(.exact, u8, unlink_path[0..path.len], path);
        unlink_path[path.len] = 0;
        posix.unlinkZ(@ptrCast(unlink_path[0 .. path.len + 1])) catch {};

        const fd = try posix.socket(
            posix.AF.UNIX,
            posix.SOCK.STREAM | posix.SOCK.NONBLOCK | posix.SOCK.CLOEXEC,
            0,
        );
        errdefer posix.close(fd);

        var addr: posix.sockaddr.un = .{ .path = undefined };
        stdx.copy_disjoint(.exact, u8, addr.path[0..path.len], path);
        addr.path[path.len] = 0;

        try unix_bind_private(fd, &addr);
        errdefer posix.unlinkZ(@ptrCast(unlink_path[0 .. path.len + 1])) catch {};
        // The pair of `unix_bind_private`: what the kernel made, asked of
        // the name and not of the descriptor.
        const stat = try posix.fstatatZ(
            posix.AT.FDCWD,
            @ptrCast(unlink_path[0 .. path.len + 1]),
            posix.AT.SYMLINK_NOFOLLOW,
        );
        if (!posix.S.ISSOCK(stat.mode)) return error.SocketNotPrivate;
        if (stat.mode & 0o077 != 0) return error.SocketNotPrivate;
        try posix.listen(fd, backlog);

        log.debug("unix listener bound on {s} fd={d} backlog={d}", .{ path, fd, backlog });
        return fd;
    }

    /// Bind a Unix socket to its path with mode 0600, whatever the
    /// process's umask: the name is never there with another mode, as it
    /// would be with a chmod after the bind, in which time another user
    /// could connect.
    ///
    /// Linux: the mode of the file a bind makes is the mode of the
    /// socket's own inode, less the umask (unix(7)), so it is set on the
    /// descriptor first. That touches nothing else of the process.
    /// Elsewhere a socket's descriptor has no mode to set, and the umask
    /// is narrowed for the one call: no other thread makes a file while
    /// a listener is opened, which is at the start.
    fn unix_bind_private(fd: fd_t, address: *const posix.sockaddr.un) !void {
        assert(fd > 0);
        assert(address.path[0] != 0);
        if (is_linux) {
            try posix.fchmod(fd, 0o600);
            try posix.bind(fd, @ptrCast(address), @sizeOf(posix.sockaddr.un));
        } else {
            const umask_before = std.c.umask(0o177);
            defer _ = std.c.umask(umask_before);

            try posix.bind(fd, @ptrCast(address), @sizeOf(posix.sockaddr.un));
        }
    }

    const is_linux = builtin.target.os.tag == .linux;

    /// Apply TCP socket options on accepted connections.
    /// Matches TigerBeetle's io/common.zig: Linux-specific options
    /// (KEEPIDLE, KEEPINTVL, KEEPCNT, USER_TIMEOUT, NODELAY) are
    /// guarded — macOS doesn't expose the same TCP constants.
    ///
    /// They find a peer that is gone; a peer that lives and does
    /// nothing is the server's to end (`connection_bounds.zig`). What
    /// each bounds was measured (`docs/internal/send-stall-findings.md`):
    /// - USER_TIMEOUT, 90 s: how long sent data may stay unacknowledged,
    ///   or wait untransmitted behind a zero receive window. A client
    ///   that stops reading, or vanishes, is aborted after it (92.5 to
    ///   94 s measured); the pending send fails and the connection
    ///   closes, giving back a borrowed large buffer. Progress, a byte
    ///   taken, starts it again: a client that trickles is not closed by it.
    ///   90 s is TigerBeetle's formula over our keepalive values
    ///   (`tcp_user_timeout_ms = (keepidle + keepintvl * keepcnt)` in
    ///   TB's `constants.zig`): 60 + 10 × 3. TB's own, 5 + 4 × 3 = 17 s,
    ///   are for replicas on one network; a browser's link stalls
    ///   longer. A client that stops reading is cut sooner by the server
    ///   (`constants.send_progress_window_ms`).
    /// - KEEPALIVE after 60 s idle, every 10 s, 3 probes: finds a peer
    ///   that vanished while nothing was being sent (USER_TIMEOUT
    ///   decides when it is given up). A live peer answers them.
    /// A failure to set one is ignored: the connection works without.
    pub fn set_tcp_options(fd: fd_t) void {
        posix.setsockopt(
            fd,
            posix.SOL.SOCKET,
            posix.SO.KEEPALIVE,
            &std.mem.toBytes(@as(c_int, 1)),
        ) catch {};
        if (is_linux) {
            posix.setsockopt(
                fd,
                posix.IPPROTO.TCP,
                posix.TCP.NODELAY,
                &std.mem.toBytes(@as(c_int, 1)),
            ) catch {};
            posix.setsockopt(
                fd,
                posix.IPPROTO.TCP,
                posix.TCP.KEEPIDLE,
                &std.mem.toBytes(@as(c_int, 60)),
            ) catch {};
            posix.setsockopt(
                fd,
                posix.IPPROTO.TCP,
                posix.TCP.KEEPINTVL,
                &std.mem.toBytes(@as(c_int, 10)),
            ) catch {};
            posix.setsockopt(
                fd,
                posix.IPPROTO.TCP,
                posix.TCP.KEEPCNT,
                &std.mem.toBytes(@as(c_int, 3)),
            ) catch {};
            posix.setsockopt(
                fd,
                posix.IPPROTO.TCP,
                posix.TCP.USER_TIMEOUT,
                &std.mem.toBytes(@as(c_int, 90_000)),
            ) catch {};
        }
    }

    /// Synchronous non-blocking accept. Direct syscall, not through
    /// the ring. **Principled divergence from TB:** TB uses
    /// `io.accept` as an async ring op matching their per-connection
    /// VSR lifecycle. For our shape (SQLite is the bottleneck, not
    /// syscall overhead) the async accept adds complexity with no
    /// latency gain; the synchronous variant matches our server
    /// tick model cleanly.
    pub fn try_accept(_: *IO, listen_fd: fd_t) ?fd_t {
        const fd = posix.accept(
            listen_fd,
            null,
            null,
            posix.SOCK.NONBLOCK | posix.SOCK.CLOEXEC,
        ) catch return null;
        return fd;
    }

    /// How many clients the kernel has connected on the TCP listener and
    /// nobody has accepted: Linux says it of a listener where it says the
    /// segments in flight of a connection (`tcpi_unacked`, `tcp(7)`).
    /// Elsewhere whether there is one. **Principled addition to TB's IO
    /// surface:** its server never makes room for one client by ending
    /// another (`connection_bounds.zig`).
    pub fn accept_waiting(_: *IO, listen_fd: fd_t) u32 {
        assert(listen_fd > 0);
        if (is_linux) {
            const info = tcp_info(listen_fd) orelse return 0;
            return std.mem.bytesToValue(u32, info[tcp_info_unacked..][0..4]);
        }
        var polled = [1]posix.pollfd{.{
            .fd = listen_fd,
            .events = posix.POLL.IN,
            .revents = 0,
        }};
        const ready = posix.poll(&polled, 0) catch return 0;
        assert(ready <= 1);
        return @intCast(ready);
    }

    /// The bytes the peer of a TCP connection has acknowledged of all it
    /// was ever sent, or null where the kernel does not say (not Linux,
    /// or older than 4.1). Not what `send` took: the kernel holds up to
    /// megabytes of it, and takes more only when a third of that is gone.
    pub fn delivered(_: *IO, fd: fd_t) ?u64 {
        assert(fd > 0);
        if (!is_linux) return null;
        const info = tcp_info(fd) orelse return null;
        return std.mem.bytesToValue(u64, info[tcp_info_bytes_acked..][0..8]);
    }

    // `struct tcp_info` (linux/tcp.h) up to `tcpi_bytes_acked`: eight
    // bytes of flags, 24 `u32`, of which `tcpi_unacked` is the fifth, and
    // three `u64`. The tests below hold both to a real socket.
    const tcp_info_unacked = 8 + 4 * 4;
    const tcp_info_bytes_acked = 8 + 24 * 4 + 2 * 8;
    const tcp_info_size = tcp_info_bytes_acked + 8;

    fn tcp_info(fd: fd_t) ?[tcp_info_size]u8 {
        comptime assert(is_linux);
        var info: [tcp_info_size]u8 align(8) = undefined;
        var size: posix.socklen_t = info.len;
        const linux = std.os.linux;
        const result = linux.getsockopt(fd, linux.IPPROTO.TCP, linux.TCP.INFO, &info, &size);
        if (linux.E.init(result) != .SUCCESS) return null;
        assert(size <= info.len);
        if (size < info.len) return null;
        return info;
    }

    /// The process group of the process on the other end of a connected
    /// Unix socket: the pid the kernel recorded when that process
    /// connected (`SO_PEERCRED` on Linux, `LOCAL_PEERPID` on macOS),
    /// and that pid's group now (getpgid(2)). Null when the kernel gives
    /// none (a peer in another pid namespace reads as 0), or when no
    /// process has that pid any more.
    ///
    /// **Principled addition to TB's IO surface:** TB's peers are
    /// replicas and clients it never signals. The server reads this
    /// once, at accept, and checks it against the group of the process
    /// a READY says it is, which its supervisor started: a process is
    /// paired only if it runs in that group, so that a kill of that
    /// group reaches it (`SidecarProcesses.sidecar_ready_attested`,
    /// `docs/internal/decision-sidecar-fault-model.md`). A pid is never
    /// kept, nor signalled: by the time it is read it may be another
    /// process's. A pid reused between the connect and this call names
    /// the group of whoever took it, which matches a supervised group
    /// only if that process runs in it. The syscall is called directly:
    /// `posix.getsockopt` leaves its length argument unset on the way in.
    pub fn peer_group(io: *IO, fd: fd_t) ?posix.pid_t {
        assert(fd >= 0);
        const pid = io.peer_pid(fd) orelse return null;
        const group = getpgid(pid);
        if (group <= 0) return null;
        return group;
    }

    /// The pid of the process that connected the Unix socket `fd`, as
    /// the kernel recorded it then; null when it gives none. Read once,
    /// at accept, beside its group: the server compares it with the pid
    /// of its own child, the process the READY names, which no other
    /// process can have while that child is not reaped (contract clause
    /// P9, `SidecarProcesses.sidecar_ready_child`). Never signalled.
    pub fn peer_pid(_: *IO, fd: fd_t) ?posix.pid_t {
        assert(fd >= 0);
        const pid: posix.pid_t = switch (builtin.target.os.tag) {
            .linux => pid: {
                var credentials: PeerCredentials = undefined;
                var size: posix.socklen_t = @sizeOf(PeerCredentials);
                const result = posix.system.getsockopt(
                    fd,
                    posix.SOL.SOCKET,
                    posix.SO.PEERCRED,
                    @ptrCast(&credentials),
                    &size,
                );
                if (posix.errno(result) != .SUCCESS) return null;
                if (size != @sizeOf(PeerCredentials)) return null;
                break :pid credentials.pid;
            },
            .macos, .ios, .tvos, .watchos => pid: {
                var pid: posix.pid_t = 0;
                var size: posix.socklen_t = @sizeOf(posix.pid_t);
                const result = posix.system.getsockopt(
                    fd,
                    darwin_sol_local,
                    darwin_local_peerpid,
                    @ptrCast(&pid),
                    &size,
                );
                if (posix.errno(result) != .SUCCESS) return null;
                if (size != @sizeOf(posix.pid_t)) return null;
                break :pid pid;
            },
            else => comptime unreachable,
        };
        if (pid <= 0) return null;
        return pid;
    }

    /// Linux's `struct ucred` (socket(7)), which the standard library
    /// does not declare.
    const PeerCredentials = extern struct {
        pid: posix.pid_t,
        uid: posix.uid_t,
        gid: posix.gid_t,
    };

    /// macOS `<sys/un.h>`: `SOL_LOCAL` and `LOCAL_PEERPID`, which the
    /// standard library does not declare.
    const darwin_sol_local: i32 = 0;
    const darwin_local_peerpid: u32 = 0x002;

    /// getpgid(2), which the standard library does not declare.
    extern "c" fn getpgid(pid: posix.pid_t) posix.pid_t;

    /// Submit an async recv through io_uring.
    pub fn recv(
        self: *IO,
        fd: fd_t,
        buffer: []u8,
        completion: *Completion,
        context: *anyopaque,
        callback: CallbackFn,
    ) void {
        assert(buffer.len > 0);
        assert(completion.operation == .none);
        completion.context = context;
        completion.callback = callback;
        completion.operation = .recv;
        self.inner.recv(
            *Completion,
            completion,
            recv_bridge,
            &completion.inner,
            @intCast(fd),
            buffer,
        );
    }

    fn recv_bridge(
        completion: *Completion,
        _: *InnerIO.Completion,
        result: InnerIO.RecvError!usize,
    ) void {
        completion.operation = .none;
        const bytes: i32 = if (result) |n| @intCast(n) else |_| -1;
        completion.callback(completion.context, bytes);
    }

    /// Submit an async send through io_uring.
    pub fn send(
        self: *IO,
        fd: fd_t,
        buffer: []const u8,
        completion: *Completion,
        context: *anyopaque,
        callback: CallbackFn,
    ) void {
        assert(buffer.len > 0);
        assert(completion.operation == .none);
        completion.context = context;
        completion.callback = callback;
        completion.operation = .send;
        self.inner.send(
            *Completion,
            completion,
            send_bridge,
            &completion.inner,
            @intCast(fd),
            buffer,
        );
    }

    fn send_bridge(
        completion: *Completion,
        _: *InnerIO.Completion,
        result: InnerIO.SendError!usize,
    ) void {
        completion.operation = .none;
        const bytes: i32 = if (result) |n| @intCast(n) else |_| -1;
        completion.callback(completion.context, bytes);
    }

    /// Open a non-blocking TCP client socket. Companion to
    /// `open_listener` — same shape, just no bind/listen. Caller
    /// submits `connect()` to bring the socket up through the ring.
    ///
    /// **Principled addition (H.4):** TB has no client-socket helper
    /// on their IO wrapper because their VSR clients talk to replicas
    /// over a pre-established pool via `MessageBus`. Our benchmark
    /// load generator (and any future client-shape tool) needs
    /// `socket(2)` with the same NONBLOCK/CLOEXEC/NODELAY defaults
    /// `open_listener` applies. Exposing the helper here rather than
    /// open-coding it per-caller keeps the client-socket setup
    /// shape consistent across the project.
    pub fn open_client_socket(_: *IO, family: u16) !fd_t {
        const fd = try posix.socket(
            family,
            posix.SOCK.STREAM | posix.SOCK.NONBLOCK | posix.SOCK.CLOEXEC,
            0,
        );
        errdefer posix.close(fd);
        posix.setsockopt(
            fd,
            posix.IPPROTO.TCP,
            posix.TCP.NODELAY,
            &std.mem.toBytes(@as(c_int, 1)),
        ) catch {};
        return fd;
    }

    /// Submit an async connect through io_uring / kqueue.
    /// Callback fires once with result = 0 on success, -1 on error —
    /// same raw-i32 convention as recv/send.
    ///
    /// **Principled addition (H.4):** TB's `io/linux.zig` and
    /// `io/darwin.zig` already expose `connect` with typed callbacks
    /// (TB:965). We bridge that to our raw-i32 callback shape here,
    /// matching the `recv_bridge`/`send_bridge` pattern. Connect is
    /// a prerequisite for client-side code paths (benchmark load
    /// generator in benchmark_load.zig, plus any future admin-probe
    /// or health-check tool); recv/send already work for any fd, so
    /// exposing connect completes the client-shape verb set.
    pub fn connect(
        self: *IO,
        fd: fd_t,
        address: std.net.Address,
        completion: *Completion,
        context: *anyopaque,
        callback: CallbackFn,
    ) void {
        assert(completion.operation == .none);
        completion.context = context;
        completion.callback = callback;
        completion.operation = .connect;
        self.inner.connect(
            *Completion,
            completion,
            connect_bridge,
            &completion.inner,
            @intCast(fd),
            address,
        );
    }

    fn connect_bridge(
        completion: *Completion,
        _: *InnerIO.Completion,
        result: InnerIO.ConnectError!void,
    ) void {
        completion.operation = .none;
        const code: i32 = if (result) |_| 0 else |_| -1;
        completion.callback(completion.context, code);
    }

    /// Non-blocking send — try to send immediately without the ring.
    /// **Principled fast-path addition:** TB's `io/linux.zig` exposes
    /// `send_now` as an internal synchronous syscall to avoid ring
    /// overhead on small payloads; we forward it through the wrapper
    /// because `connection.zig`'s response-send path uses it for the
    /// common "fits in one write" case before falling back to
    /// async `send()`. TB's equivalent pattern lives in their
    /// `io.SendBuffer` fast-path logic.
    pub fn send_now(self: *IO, fd: fd_t, buffer: []const u8) ?usize {
        return self.inner.send_now(@intCast(fd), buffer);
    }

    /// Initiate graceful shutdown of a socket. **Principled
    /// addition:** thin forward to TB's `io.shutdown`; our callers
    /// (`connection.zig` on peer-close, `server.zig` on teardown)
    /// need the verb exposed at the wrapper level because they
    /// otherwise deal only in our `CallbackFn` shape. Error is
    /// swallowed — shutdown is best-effort; the fd is closed
    /// regardless.
    pub fn shutdown(self: *IO, fd: fd_t, how: posix.ShutdownHow) void {
        self.inner.shutdown(@intCast(fd), how) catch {};
    }

    pub fn close(_: *IO, fd: fd_t) void {
        posix.close(fd);
    }

    /// Run the event loop for the given duration. io_uring unified wait —
    /// one io_uring_enter() waits for recv/send completions and timeouts
    /// simultaneously. No epoll, no busy-polling.
    pub fn run_for_ns(self: *IO, ns: u64) void {
        self.passes += 1;
        self.inner.run_for_ns(@intCast(@min(ns, std.math.maxInt(u63)))) catch |err| {
            log.err("io_uring run_for_ns error: {}", .{err});
        };
    }

    /// Submit what is queued and run the completions that are ready,
    /// without waiting.
    pub fn run(self: *IO) void {
        self.passes += 1;
        self.inner.run() catch |err| {
            log.err("io_uring run error: {}", .{err});
        };
    }

    /// Wait until completions have run, or for `ns`, whichever is first.
    /// What their callbacks queued is submitted before it returns, as
    /// `run` does: an answer made in one is not left for the next wait.
    pub fn run_once_for_ns(self: *IO, ns: u64) void {
        assert(ns > 0);
        self.passes += 1;
        self.inner.run_once_for_ns(@intCast(@min(ns, std.math.maxInt(u63)))) catch |err| {
            log.err("io_uring run_once_for_ns error: {}", .{err});
        };
        self.submit_queued();
    }

    /// Give the kernel every operation queued since the last entry into
    /// it, now, in one entry, and run no callback. Nothing when nothing
    /// is queued.
    ///
    /// An answer is not sent by a call of its own: its send is queued
    /// (`Connection.send_queue`). The server calls this when a tick or
    /// a look ends (`Server.tick`, `Server.poll`), so the answers found
    /// together leave together, a lone answer leaves at once, and a
    /// server that stops right after has given its last answers over.
    ///
    /// What a full submission queue gets: the queue has 256 entries and
    /// each entry into the kernel empties it; an operation that found it
    /// full waits in a list of the ring's (`unqueued`) and is given an
    /// entry here, in a second pass. What bounds it: an operation is a
    /// completion some owner holds, a connection's receive or send
    /// (`constants.connections_max` of each), a sidecar socket's, so
    /// no more can wait than there are. Nothing is dropped.
    ///
    /// On kqueue, nothing: its operations are tried in the next `run`.
    pub fn submit_queued(self: *IO) void {
        self.inner.submit_queued() catch |err| {
            log.err("io_uring submit error: {}", .{err});
        };
    }
};

test "peer_group, peer_pid: the process that connected a socket, and its group" {
    var fds: [2]posix.fd_t = undefined;
    const result = std.c.socketpair(posix.AF.UNIX, posix.SOCK.STREAM, 0, &fds);
    try std.testing.expectEqual(@as(c_int, 0), result);
    defer for (fds) |fd| posix.close(fd);

    // `peer_group` reads no state of the IO: no ring is needed.
    var io: IO = undefined;
    const self_group = IO.getpgid(0);
    try std.testing.expect(self_group > 0);
    try std.testing.expectEqual(@as(?posix.pid_t, self_group), io.peer_group(fds[0]));
    try std.testing.expectEqual(@as(?posix.pid_t, self_group), io.peer_group(fds[1]));
    const self_pid: posix.pid_t = @intCast(std.c.getpid());
    try std.testing.expectEqual(@as(?posix.pid_t, self_pid), io.peer_pid(fds[0]));
}

/// What the kernel does with a socket's operations in flight when it is
/// shut down or closed: the behaviour `connection.zig` ends a stream by
/// (`terminate`) and `SimIO` models (`shutdown`, `close`). Checked on
/// the kernel the tests run on: io_uring.
const InFlightTest = struct {
    const Result = struct {
        completion: IO.Completion = .{},
        result: ?i32 = null,

        fn callback(context: *anyopaque, result: i32) void {
            const self: *Result = @ptrCast(@alignCast(context));
            assert(self.result == null);
            self.result = result;
        }
    };

    io: IO,
    server: fd_t,
    client: fd_t,

    const fd_t = posix.fd_t;

    /// A TCP connection over loopback, the server's end accepted, both
    /// ends' buffers small so that a send soon waits.
    fn init(test_case: *InFlightTest) !void {
        test_case.io = try IO.init();
        errdefer test_case.io.deinit();
        const any = try std.net.Address.parseIp4("127.0.0.1", 0);
        const listener = try test_case.io.open_listener(any, 128);
        defer posix.close(listener);

        var address: std.net.Address = undefined;
        var address_size: posix.socklen_t = @sizeOf(std.net.Address);
        try posix.getsockname(listener, &address.any, &address_size);

        test_case.client = try posix.socket(posix.AF.INET, posix.SOCK.STREAM, 0);
        const small = std.mem.toBytes(@as(c_int, 4096));
        try posix.setsockopt(test_case.client, posix.SOL.SOCKET, posix.SO.RCVBUF, &small);
        try posix.connect(test_case.client, &address.any, address.getOsSockLen());
        test_case.server = test_case.io.try_accept(listener).?;
        try posix.setsockopt(test_case.server, posix.SOL.SOCKET, posix.SO.SNDBUF, &small);
    }

    fn run_until_done(test_case: *InFlightTest, results: []const *const Result) !void {
        for (0..200) |_| {
            for (results) |result| {
                if (result.result == null) break;
            } else return;
            test_case.io.run_for_ns(10 * std.time.ns_per_ms);
        }
        return error.TestUnexpectedResult;
    }
};

test "io: a shutdown completes a receive and a send in flight" {
    if (builtin.target.os.tag != .linux) return error.SkipZigTest;
    var test_case: InFlightTest = undefined;
    try test_case.init();
    defer test_case.io.deinit();
    defer posix.close(test_case.client);
    defer posix.close(test_case.server);

    var receive: InFlightTest.Result = .{};
    var send: InFlightTest.Result = .{};
    var byte: [1]u8 = undefined;
    var bytes: [4096]u8 = undefined;
    @memset(&bytes, 'y');
    const callback = InFlightTest.Result.callback;
    test_case.io.recv(test_case.server, &byte, &receive.completion, &receive, callback);
    // Send until one waits: the client reads nothing, and what the kernel
    // holds for it is bounded. Not until the kernel refuses one: on a
    // loaded machine it finds room for more a while after (kcov on CI).
    for (0..1_000) |_| {
        send = .{};
        test_case.io.send(test_case.server, &bytes, &send.completion, &send, callback);
        for (0..5) |_| {
            if (send.result != null) break;
            test_case.io.run_for_ns(10 * std.time.ns_per_ms);
        }
        if (send.result == null) break;
        try std.testing.expect(send.result.? > 0);
    }
    // Both wait: the client sends nothing and reads nothing.
    try std.testing.expectEqual(@as(?i32, null), receive.result);
    try std.testing.expectEqual(@as(?i32, null), send.result);

    test_case.io.shutdown(test_case.server, .both);
    try test_case.run_until_done(&.{ &receive, &send });
    // End of file, and the send refused (EPIPE): neither waits on.
    try std.testing.expectEqual(@as(?i32, 0), receive.result);
    try std.testing.expectEqual(@as(?i32, -1), send.result);
}

test "io: submit_queued gives the kernel the sends queued, and runs no completion" {
    if (builtin.target.os.tag != .linux) return error.SkipZigTest;
    var test_case: InFlightTest = undefined;
    try test_case.init();
    defer test_case.io.deinit();
    defer posix.close(test_case.client);
    defer posix.close(test_case.server);

    var send: InFlightTest.Result = .{};
    var bytes: [8]u8 = undefined;
    const callback = InFlightTest.Result.callback;
    test_case.io.send(test_case.server, "answer", &send.completion, &send, callback);
    // Queued, and not the kernel's: the client has nothing to read.
    std.time.sleep(20 * std.time.ns_per_ms);
    try std.testing.expectError(
        error.WouldBlock,
        posix.recv(test_case.client, &bytes, posix.MSG.DONTWAIT),
    );

    test_case.io.submit_queued();
    // Sent within that entry, the socket having room, and nobody told:
    // the completion is the next run's.
    try std.testing.expectEqual(@as(?i32, null), send.result);
    try std.testing.expectEqual(.send, send.completion.operation);
    try std.testing.expectEqual(6, try posix.recv(test_case.client, &bytes, 0));
    try std.testing.expectEqualStrings("answer", bytes[0..6]);
    // Nothing is queued: it enters nothing, and tells nobody.
    test_case.io.submit_queued();
    try std.testing.expectEqual(@as(?i32, null), send.result);

    try test_case.run_until_done(&.{&send});
    try std.testing.expectEqual(@as(?i32, 6), send.result);
}

test "io: a submission refused while completions are owed takes them and goes through" {
    // Linux refuses with EBUSY until the completions it could not post
    // are taken. Trying again without taking them would be refused
    // for ever; taking them is what the retry is for, and needs no pause.
    if (builtin.target.os.tag != .linux) return error.SkipZigTest;
    var test_case: InFlightTest = undefined;
    try test_case.init();
    defer test_case.io.deinit();
    defer posix.close(test_case.client);
    defer posix.close(test_case.server);

    const inner = &test_case.io.inner;
    const callback = InFlightTest.Result.callback;
    var first: InFlightTest.Result = .{};
    test_case.io.send(test_case.server, "first.", &first.completion, &first, callback);
    test_case.io.submit_queued();
    // Sent, and its completion in the queue, taken by nobody.
    try std.testing.expectEqual(@as(u32, 1), inner.ring.cq_ready());
    try std.testing.expectEqual(@as(u32, 1), inner.ios_in_kernel);

    var second: InFlightTest.Result = .{};
    test_case.io.send(test_case.server, "second", &second.completion, &second, callback);
    inner.submit_refused_undrained_test = true;
    inner.submit_retries_max = 3;
    try inner.submit_queued();
    inner.submit_refused_undrained_test = false;
    // The first's completion was taken (not run), the second sent.
    try std.testing.expectEqual(@as(?i32, null), first.result);
    try std.testing.expectEqual(@as(u32, 0), inner.ios_queued);
    try std.testing.expectEqual(@as(u32, 1), inner.ios_in_kernel);
    var bytes: [12]u8 = undefined;
    var received: usize = 0;
    while (received < 12) received += try posix.recv(test_case.client, bytes[received..], 0);
    try std.testing.expectEqualStrings("first.second", &bytes);

    try test_case.run_until_done(&.{ &first, &second });
    try std.testing.expectEqual(@as(?i32, 6), first.result);
    try std.testing.expectEqual(@as(?i32, 6), second.result);
}

test "io: a submission refused without end stops at the limit, and not before it" {
    // The limit is the count of pauses (`submit_retries_max`, 5 s of
    // them on a server; 3 here). At the limit the submission still
    // goes; one refusal more and the IO gives up, where a server stops.
    if (builtin.target.os.tag != .linux) return error.SkipZigTest;
    var test_case: InFlightTest = undefined;
    try test_case.init();
    defer test_case.io.deinit();
    defer posix.close(test_case.client);
    defer posix.close(test_case.server);

    const inner = &test_case.io.inner;
    const callback = InFlightTest.Result.callback;
    var send: InFlightTest.Result = .{};
    var bytes: [8]u8 = undefined;
    inner.submit_retries_max = 3;

    test_case.io.send(test_case.server, "answer", &send.completion, &send, callback);
    inner.submit_faults_test = 100;
    try std.testing.expectError(error.SubmissionRefused, inner.submit_queued());
    // Three pauses, and the fourth refusal ended it.
    try std.testing.expectEqual(@as(u32, 96), inner.submit_faults_test);
    try std.testing.expectEqual(@as(u32, 1), inner.ios_queued);
    try std.testing.expectError(
        error.WouldBlock,
        posix.recv(test_case.client, &bytes, posix.MSG.DONTWAIT),
    );

    // Exactly as many refusals as the limit: it goes.
    inner.submit_faults_test = 3;
    try inner.submit_queued();
    try std.testing.expectEqual(@as(u32, 0), inner.submit_faults_test);
    try std.testing.expectEqual(@as(u32, 0), inner.ios_queued);
    try std.testing.expectEqual(6, try posix.recv(test_case.client, &bytes, 0));
    try test_case.run_until_done(&.{&send});
    try std.testing.expectEqual(@as(?i32, 6), send.result);
}

test "io: a send to a client that reads is over after one pass, whichever run it is" {
    // What a wait for a large buffer rests on (`passes`,
    // `ResponsePool.returns_soon`): a send given to the kernel with
    // room in the socket is done in that entry, and the one run that
    // follows, of any kind, counts one pass and runs its completion.
    if (builtin.target.os.tag != .linux) return error.SkipZigTest;
    var test_case: InFlightTest = undefined;
    try test_case.init();
    defer test_case.io.deinit();
    defer posix.close(test_case.client);
    defer posix.close(test_case.server);

    const io = &test_case.io;
    const callback = InFlightTest.Result.callback;
    const Run = enum { run, run_for_ns, run_once_for_ns };
    for ([_]Run{ .run, .run_for_ns, .run_once_for_ns }) |kind| {
        var send: InFlightTest.Result = .{};
        const pass = io.passes;
        io.send(test_case.server, "answer", &send.completion, &send, callback);
        io.submit_queued();
        // Giving it over is no pass, and runs no completion.
        try std.testing.expectEqual(pass, io.passes);
        try std.testing.expectEqual(@as(?i32, null), send.result);
        switch (kind) {
            .run => io.run(),
            .run_for_ns => io.run_for_ns(1),
            .run_once_for_ns => io.run_once_for_ns(1),
        }
        try std.testing.expectEqual(pass + 1, io.passes);
        try std.testing.expectEqual(@as(?i32, 6), send.result);
        var bytes: [8]u8 = undefined;
        try std.testing.expectEqual(6, try posix.recv(test_case.client, &bytes, 0));
    }
}

test "io: a submission Linux refuses for now is tried again, with nothing in the kernel" {
    // Nothing is with the kernel: no receive, no timeout. A wait for a
    // completion would have no end, and the answer would never leave.
    if (builtin.target.os.tag != .linux) return error.SkipZigTest;
    var test_case: InFlightTest = undefined;
    try test_case.init();
    defer test_case.io.deinit();
    defer posix.close(test_case.client);
    defer posix.close(test_case.server);

    var send: InFlightTest.Result = .{};
    var bytes: [8]u8 = undefined;
    const callback = InFlightTest.Result.callback;
    test_case.io.send(test_case.server, "answer", &send.completion, &send, callback);
    try std.testing.expectEqual(@as(u32, 0), test_case.io.inner.ios_in_kernel);
    test_case.io.inner.submit_faults_test = 3;
    test_case.io.submit_queued();
    try std.testing.expectEqual(@as(u32, 0), test_case.io.inner.submit_faults_test);
    try std.testing.expectEqual(6, try posix.recv(test_case.client, &bytes, 0));
    try std.testing.expectEqualStrings("answer", bytes[0..6]);

    // And in a run that waits: its timeout is in the refused submission.
    var second: InFlightTest.Result = .{};
    test_case.io.send(test_case.server, "second", &second.completion, &second, callback);
    test_case.io.inner.submit_faults_test = 3;
    test_case.io.run_for_ns(1 * std.time.ns_per_ms);
    try std.testing.expectEqual(@as(u32, 0), test_case.io.inner.submit_faults_test);
    try test_case.run_until_done(&.{ &send, &second });
    try std.testing.expectEqual(@as(?i32, 6), send.result);
    try std.testing.expectEqual(@as(?i32, 6), second.result);
    try std.testing.expectEqual(6, try posix.recv(test_case.client, &bytes, 0));
    try std.testing.expectEqualStrings("second", bytes[0..6]);
}

test "io: submit_queued gives the answer over with many operations in the kernel" {
    // A busy server: more connections with a receive out than its
    // slots, its sidecars and any small number a rule could hide
    // behind. The answer queued then leaves in that entry all the same.
    if (builtin.target.os.tag != .linux) return error.SkipZigTest;
    const connections = 128;
    var test_case: InFlightTest = undefined;
    try test_case.init();
    defer test_case.io.deinit();
    defer posix.close(test_case.client);
    defer posix.close(test_case.server);

    var pairs: [connections][2]posix.fd_t = undefined;
    var receives: [connections]InFlightTest.Result = @splat(.{});
    var received: [connections][8]u8 = undefined;
    const callback = InFlightTest.Result.callback;
    for (&pairs, &receives, &received) |*pair, *receive, *bytes| {
        const made = std.c.socketpair(posix.AF.UNIX, posix.SOCK.STREAM, 0, pair);
        try std.testing.expectEqual(@as(c_int, 0), made);
        test_case.io.recv(pair[0], bytes, &receive.completion, receive, callback);
    }
    defer for (pairs) |pair| posix.close(pair[0]);

    test_case.io.run();
    try std.testing.expectEqual(@as(u32, connections), test_case.io.inner.ios_in_kernel);

    var send: InFlightTest.Result = .{};
    var bytes: [8]u8 = undefined;
    test_case.io.send(test_case.server, "answer", &send.completion, &send, callback);
    test_case.io.submit_queued();
    try std.testing.expectEqual(@as(u32, connections + 1), test_case.io.inner.ios_in_kernel);
    try std.testing.expectEqual(6, try posix.recv(test_case.client, &bytes, posix.MSG.DONTWAIT));
    try std.testing.expectEqualStrings("answer", bytes[0..6]);

    // The other ends close: every receive comes back, and none is left.
    for (pairs) |pair| posix.close(pair[1]);
    var results: [connections + 1]*const InFlightTest.Result = undefined;
    for (results[0..connections], &receives) |*result, *receive| result.* = receive;
    results[connections] = &send;
    try test_case.run_until_done(&results);
    try std.testing.expectEqual(@as(?i32, 6), send.result);
}

test "io: run_once_for_ns leaves nothing its callbacks queued unsubmitted" {
    if (builtin.target.os.tag != .linux) return error.SkipZigTest;
    var test_case: InFlightTest = undefined;
    try test_case.init();
    defer test_case.io.deinit();
    defer posix.close(test_case.client);
    defer posix.close(test_case.server);

    // A connection in small: a request is answered in the callback of
    // its receive, as a Zig handler's is, and the callback of that
    // send arms the next receive.
    const Answerer = struct {
        io: *IO,
        fd: posix.fd_t,
        byte: [1]u8 = undefined,
        receive: IO.Completion = .{},
        send: IO.Completion = .{},
        received: u32 = 0,
        sent: u32 = 0,

        fn receive_arm(self: *@This()) void {
            self.io.recv(self.fd, &self.byte, &self.receive, self, on_receive);
        }

        fn on_receive(context: *anyopaque, result: i32) void {
            const self: *@This() = @ptrCast(@alignCast(context));
            assert(result == 1);
            self.received += 1;
            self.io.send(self.fd, "answer", &self.send, self, on_send);
        }

        fn on_send(context: *anyopaque, result: i32) void {
            const self: *@This() = @ptrCast(@alignCast(context));
            assert(result == 6);
            self.sent += 1;
            self.receive_arm();
        }
    };
    var answerer: Answerer = .{ .io = &test_case.io, .fd = test_case.server };
    answerer.receive_arm();
    test_case.io.submit_queued();

    // The request is there before the wait begins. The wait runs the
    // receive's callback, and the entry that takes its own timeout
    // back sends the answer and runs that callback too: the receive
    // armed there is the last thing queued, after the wait's last
    // entry for itself. It is the kernel's all the same when the wait
    // returns, and so is anything a callback queues at any point.
    try std.testing.expectEqual(1, try posix.sendto(test_case.client, "?", 0, null, 0));
    test_case.io.run_once_for_ns(std.time.ns_per_ms);
    try std.testing.expectEqual(1, answerer.received);
    try std.testing.expectEqual(1, answerer.sent);
    try std.testing.expectEqual(.recv, answerer.receive.operation);
    const ring = &test_case.io.inner.ring;
    try std.testing.expectEqual(0, ring.sq.sqe_tail -% ring.sq.sqe_head);
    try std.testing.expect(test_case.io.inner.unqueued.empty());

    var bytes: [8]u8 = undefined;
    try std.testing.expectEqual(6, try posix.recv(test_case.client, &bytes, posix.MSG.DONTWAIT));
    try std.testing.expectEqualStrings("answer", bytes[0..6]);

    // The receive is with the kernel: the next request completes it
    // with no entry in between to submit it.
    try std.testing.expectEqual(0, ring.cq_ready());
    try std.testing.expectEqual(1, try posix.sendto(test_case.client, "?", 0, null, 0));
    try std.testing.expectEqual(1, ring.cq_ready());
}

test "io: submit_queued leaves nothing behind a full submission queue" {
    if (builtin.target.os.tag != .linux) return error.SkipZigTest;
    // A ring of 2 entries, and 8 sends queued at once: 6 find it full.
    var io: IO = .{ .inner = try InnerIO.init(2, 0) };
    defer io.deinit();

    const sends_count = 8;
    var pairs: [sends_count][2]posix.fd_t = undefined;
    var results: [sends_count]InFlightTest.Result = undefined;
    for (&pairs, &results) |*pair, *result| {
        try std.testing.expectEqual(
            @as(c_int, 0),
            std.c.socketpair(posix.AF.UNIX, posix.SOCK.STREAM, 0, pair),
        );
        result.* = .{};
    }
    defer for (pairs) |pair| for (pair) |fd| posix.close(fd);

    const callback = InFlightTest.Result.callback;
    for (&pairs, &results, 0..) |*pair, *result, index| {
        const text: []const u8 = "01234567"[index..][0..1];
        io.send(pair[0], text, &result.completion, result, callback);
    }
    io.submit_queued();
    // Every one was sent, in the order queued, and nobody told yet.
    for (&pairs, &results, 0..) |*pair, *result, index| {
        var byte: [1]u8 = undefined;
        try std.testing.expectEqual(1, try posix.recv(pair[1], &byte, posix.MSG.DONTWAIT));
        try std.testing.expectEqual("01234567"[index], byte[0]);
        try std.testing.expectEqual(@as(?i32, null), result.result);
    }
    for (0..200) |_| {
        for (&results) |*result| {
            if (result.result == null) break;
        } else break;
        io.run_for_ns(std.time.ns_per_ms);
    } else return error.TestUnexpectedResult;
    for (&results) |*result| try std.testing.expectEqual(@as(?i32, 1), result.result);
}

test "io: the receiving side shut down: a receive in flight ends, and the peer is still sent to" {
    if (builtin.target.os.tag != .linux) return error.SkipZigTest;
    // Nothing had arrived: the end. A request had: the request, then the
    // end (`connection_bounds.zig`).
    for ([_]bool{ false, true }) |arrived| {
        var test_case: InFlightTest = undefined;
        try test_case.init();
        defer test_case.io.deinit();
        defer posix.close(test_case.client);
        defer posix.close(test_case.server);

        const callback = InFlightTest.Result.callback;
        var bytes: [16]u8 = undefined;
        var receive: InFlightTest.Result = .{};
        test_case.io.recv(test_case.server, &bytes, &receive.completion, &receive, callback);
        test_case.io.run_for_ns(10 * std.time.ns_per_ms);
        try std.testing.expectEqual(@as(?i32, null), receive.result);
        // In the socket, and its completion not taken yet.
        if (arrived) {
            const sent = try posix.sendto(test_case.client, "ping", 0, null, 0);
            try std.testing.expectEqual(4, sent);
        }
        test_case.io.shutdown(test_case.server, .recv);
        try test_case.run_until_done(&.{&receive});
        try std.testing.expectEqual(@as(?i32, if (arrived) 4 else 0), receive.result);

        var last: InFlightTest.Result = .{};
        test_case.io.recv(test_case.server, &bytes, &last.completion, &last, callback);
        try test_case.run_until_done(&.{&last});
        try std.testing.expectEqual(@as(?i32, 0), last.result);

        const answered = test_case.io.send_now(test_case.server, "pong");
        try std.testing.expectEqual(@as(?usize, 4), answered);
        try std.testing.expectEqual(4, try posix.recv(test_case.client, &bytes, 0));
        try std.testing.expectEqualStrings("pong", bytes[0..4]);
    }
}

test "io: what a client's machine took of what it was sent, not what the kernel holds" {
    if (builtin.target.os.tag != .linux) return error.SkipZigTest;
    var test_case: InFlightTest = undefined;
    try test_case.init();
    defer test_case.io.deinit();
    defer posix.close(test_case.client);
    defer posix.close(test_case.server);

    const before = test_case.io.delivered(test_case.server).?;
    var sent: u64 = 0;
    const bytes = [_]u8{'x'} ** 4096;
    for (0..1_000) |_| {
        if (test_case.io.send_now(test_case.server, &bytes)) |count| {
            sent += count;
        } else {
            std.time.sleep(std.time.ns_per_ms);
        }
    }
    // The client reads nothing: its machine took a part, and no more.
    const held = test_case.io.delivered(test_case.server).? - before;
    try std.testing.expect(held > 0);
    try std.testing.expect(held < sent);
    // It reads all of it: all of it is delivered.
    var buffer: [4096]u8 = undefined;
    var read: u64 = 0;
    while (read < sent) read += try posix.recv(test_case.client, &buffer, 0);
    for (0..200) |_| {
        if (test_case.io.delivered(test_case.server).? - before == sent) break;
        std.time.sleep(std.time.ns_per_ms);
    } else return error.TestUnexpectedResult;
}

test "io: how many clients wait to be accepted" {
    var io = try IO.init();
    defer io.deinit();

    const listener = try io.open_listener(try std.net.Address.parseIp4("127.0.0.1", 0), 128);
    defer posix.close(listener);

    var address: std.net.Address = undefined;
    var address_size: posix.socklen_t = @sizeOf(std.net.Address);
    try posix.getsockname(listener, &address.any, &address_size);
    try std.testing.expectEqual(@as(u32, 0), io.accept_waiting(listener));
    var clients: [3]posix.socket_t = undefined;
    for (&clients, 1..) |*client, count| {
        client.* = try posix.socket(posix.AF.INET, posix.SOCK.STREAM, 0);
        try posix.connect(client.*, &address.any, address.getOsSockLen());
        const waiting = io.accept_waiting(listener);
        if (builtin.target.os.tag == .linux) {
            try std.testing.expectEqual(@as(u32, @intCast(count)), waiting);
        } else {
            try std.testing.expectEqual(@as(u32, 1), waiting);
        }
    }
    for (clients) |client| {
        posix.close(io.try_accept(listener).?);
        posix.close(client);
    }
    try std.testing.expectEqual(@as(u32, 0), io.accept_waiting(listener));
}

test "io: a close leaves a receive in flight, and the socket open, until the peer ends it" {
    if (builtin.target.os.tag != .linux) return error.SkipZigTest;
    var test_case: InFlightTest = undefined;
    try test_case.init();
    defer test_case.io.deinit();

    var receive: InFlightTest.Result = .{};
    var byte: [1]u8 = undefined;
    const callback = InFlightTest.Result.callback;
    test_case.io.recv(test_case.server, &byte, &receive.completion, &receive, callback);
    test_case.io.run_for_ns(10 * std.time.ns_per_ms);
    test_case.io.close(test_case.server);
    for (0..5) |_| test_case.io.run_for_ns(10 * std.time.ns_per_ms);
    // Not cancelled, not completed.
    try std.testing.expectEqual(@as(?i32, null), receive.result);
    // And the client saw no close: the receive holds the socket open.
    var client_byte: [1]u8 = undefined;
    const client_read = posix.recv(test_case.client, &client_byte, posix.MSG.DONTWAIT);
    try std.testing.expectError(error.WouldBlock, client_read);

    // The receive completes when the peer ends the connection, long
    // after its fd was closed: into a completion its owner may have
    // reused by then.
    posix.close(test_case.client);
    try test_case.run_until_done(&.{&receive});
    try std.testing.expectEqual(@as(?i32, 0), receive.result);
}

test "io: a peer's shutdown is read in the next pass" {
    // What the server counts on for a worker process that leaves
    // (`Workers.run_failed_hold`): the process shuts its socket down,
    // and the one pass that follows runs the armed receive's callback,
    // with no wait. The shutdown queues the receive's completion on the
    // thread that armed it, and every pass enters the kernel.
    if (builtin.target.os.tag != .linux) return error.SkipZigTest;
    var io = try IO.init();
    defer io.deinit();

    for (0..200) |_| {
        var pair: [2]i32 = undefined;
        const made = std.os.linux.socketpair(posix.AF.UNIX, posix.SOCK.STREAM, 0, &pair);
        try std.testing.expectEqual(std.os.linux.E.SUCCESS, std.os.linux.E.init(made));
        defer posix.close(pair[0]);
        defer posix.close(pair[1]);

        var receive: InFlightTest.Result = .{};
        var byte: [1]u8 = undefined;
        io.recv(pair[0], &byte, &receive.completion, &receive, InFlightTest.Result.callback);
        io.run();
        io.run();
        try std.testing.expectEqual(@as(?i32, null), receive.result);

        try posix.shutdown(pair[1], .both);
        io.run();
        try std.testing.expectEqual(@as(?i32, 0), receive.result);
    }
}

test "io: a unix listener's socket is its owner's alone from its bind, whatever the umask" {
    if (builtin.target.os.tag != .linux) return error.SkipZigTest;
    var io = try IO.init();
    defer io.deinit();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    var path_buffer: [96]u8 = undefined;
    const path = try std.fmt.bufPrint(&path_buffer, ".zig-cache/tmp/{s}/s.sock", .{tmp.sub_path});
    // The widest umask: a bind that left the mode to it would make the
    // name open to every user (0777).
    const umask_before = std.os.linux.syscall1(.umask, 0);
    defer _ = std.os.linux.syscall1(.umask, umask_before);

    const first = try io.open_unix_listener(path, 1);
    const stat_first = try posix.fstatat(posix.AT.FDCWD, path, posix.AT.SYMLINK_NOFOLLOW);
    try std.testing.expect(posix.S.ISSOCK(stat_first.mode));
    try std.testing.expectEqual(@as(posix.mode_t, 0o600), stat_first.mode & 0o777);
    // The umask is the process's as it was: nothing but the socket was
    // narrowed.
    try tmp.dir.writeFile(.{ .sub_path = "other", .data = "", .flags = .{ .mode = 0o666 } });
    try std.testing.expectEqual(@as(posix.mode_t, 0o666), (try tmp.dir.statFile("other")).mode &
        0o777);

    // The name a killed server left: the next listener takes its place,
    // as private, and its owner connects to it.
    posix.close(first);
    const second = try io.open_unix_listener(path, 1);
    defer posix.close(second);

    const stat_second = try posix.fstatat(posix.AT.FDCWD, path, posix.AT.SYMLINK_NOFOLLOW);
    try std.testing.expectEqual(@as(posix.mode_t, 0o600), stat_second.mode & 0o777);
    var address: posix.sockaddr.un = .{ .path = undefined };
    @memset(&address.path, 0);
    stdx.copy_disjoint(.exact, u8, address.path[0..path.len], path);
    const client = try posix.socket(posix.AF.UNIX, posix.SOCK.STREAM, 0);
    defer posix.close(client);

    try posix.connect(client, @ptrCast(&address), @sizeOf(posix.sockaddr.un));
}

// The per-OS implementations are TigerBeetle's, and so are their tests.
// They are reached from here because a test binary cannot be rooted in
// `io/`: its files import their siblings of this file.
test {
    _ = @import("io/test.zig");
}
