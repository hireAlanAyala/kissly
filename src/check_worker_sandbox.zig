//! The kernel's part of running a worker's own code under `check`
//! (`check_worker_code.zig`): a process that has no network but the
//! stand-in that started it (`check_worker_standin.zig`), that can change
//! no file of the developer's, and that leaves nothing running behind it;
//! held so by the kernel and not by its good behaviour.
//!
//! Four things hold it, and they do different work:
//!
//! 1. **A network namespace of its own** (`enter`), made in a user
//!    namespace so that no privilege is needed. It has one interface, the
//!    loopback, and no route to anything else: whatever the worker's
//!    process does with a socket, by any system call, in any thread or
//!    child, no packet of it leaves the machine or reaches another
//!    program of it. This is the promise. Names are asked of the
//!    stand-in too: the file that says whom to ask (`/etc/resolv.conf`)
//!    is another in this process's view of the files (`files_hold`), so
//!    that a name is answered at once and not waited for.
//! 2. **A filter on `connect`** (`filter_install`, seccomp's user
//!    notification). The worker's code goes where it always goes,
//!    `https://api.bank.example/charges` or `127.0.0.1:21801`; nothing
//!    listens there in an empty namespace. So each `connect` is stopped
//!    and given to the stand-in (`Notifications.take`), which reads where
//!    it meant to go and connects that very socket to itself. The worker
//!    is told what `connect` would have told it. This is how the stand-in
//!    is reached and how it knows where a request was meant for; a worker
//!    that got round it (it cannot be, short of a kernel fault) would
//!    reach nothing, by 1.
//! 3. **A view of the files in which nothing can be written**
//!    (`files_hold`): every file system is read-only for the stand-in and
//!    all it starts, but a folder for files of the moment that is made
//!    for this run, is empty, and is gone with it (over `/tmp` and
//!    `TMPDIR`). A worker reads what the developer can read and changes
//!    nothing: it is run with what a test gave it, and a file it deleted
//!    or wrote would be the developer's. The project's `.env` files are
//!    empty files in this view: what they hold is for the real services.
//! 4. **Processes of its own** (`enter`, a PID namespace): the stand-in
//!    is the first process of it, and when the stand-in ends, by itself
//!    or because `check` was killed, the kernel ends every process in it.
//!    A child a worker started and let go of (`detached`) ends there too.
//!
//! The stand-in makes the `connect` itself, on its own copy of the
//! address, and the kernel never runs the worker's: there is no moment
//! between the check and the call in which another thread can change the
//! address. A socket of a file's name (`AF_UNIX`: a database's, Docker's)
//! is refused there. What is not held: a datagram sent to a socket of a
//! file's name without `connect` (`sendto`: the system log), and what the
//! worker reads of the machine (the user's name, other files of the home
//! folder).
//!
//! Where the machine cannot do this (no user namespaces for this user, a
//! container that forbids them, a kernel before 5.12), each step says
//! that it was refused, and the run is refused in words
//! (`Refusal.words`): nothing is run with less.
//!
//! Linux only, as the simulated server is.

const std = @import("std");
const builtin = @import("builtin");
const stdx = @import("stdx");
const assert = std.debug.assert;
const linux = std.os.linux;
const posix = std.posix;

/// Why the machine cannot hold a worker's process.
pub const Refusal = enum(u8) {
    user_namespace = 1,
    identity,
    loopback,
    names,
    filter,
    descriptor,
    processes,
    read_only,
    temporary,

    /// For a person: what was refused, and what would allow it.
    pub fn words(refusal: Refusal) []const u8 {
        return switch (refusal) {
            .user_namespace => "this machine does not let a program make a network of its " ++
                "own (a user namespace was refused): a container forbids it, or the system " ++
                "does (Ubuntu: `sysctl kernel.apparmor_restrict_unprivileged_userns`, others: " ++
                "`sysctl kernel.unprivileged_userns_clone`, `user.max_user_namespaces`)",
            .identity => "this machine let a network of its own be made, and refused the " ++
                "user's name in it (/proc/self/uid_map could not be written)",
            .loopback => "this machine let a network of its own be made, and refused to " ++
                "start its loopback: the system keeps a program from governing a network " ++
                "it made (Ubuntu: `sysctl kernel.apparmor_restrict_unprivileged_userns`)",
            .names => "this machine let a network of its own be made, and refused a view " ++
                "of the files in which names are asked of the stand-in (a mount over " ++
                "/etc/resolv.conf)",
            .filter => "this machine's kernel does not hand a process's `connect` to " ++
                "another (seccomp's user notification, Linux 5.9), or a container forbids it",
            .descriptor => "this machine does not let a program take a socket of a process " ++
                "it started (`pidfd_getfd` was refused: `sysctl kernel.yama.ptrace_scope` is " ++
                "2 or 3, or a container forbids it)",
            .processes => "this machine let processes of their own be made, and refused " ++
                "the list of them (a mount of /proc: a container hides parts of it)",
            .read_only => "this machine does not let a program make the files read-only " ++
                "for a process it starts (`mount_setattr`, Linux 5.12), so a worker could " ++
                "change or delete your files",
            .temporary => "this machine refused a folder of its own for the worker's files " ++
                "of the moment (a tmpfs over /tmp)",
        };
    }
};

/// Leave the machine's network and its list of processes: from here on
/// this process, and all it starts, has a loopback and nothing else, and
/// the next process it makes (`fork`) is the first of a list of their
/// own: when that one ends, the kernel ends all it started. The caller is
/// a process made for it, with one thread: the kernel refuses a user
/// namespace to a process with more.
pub fn enter() ?Refusal {
    const uid = linux.getuid();
    const gid = linux.getgid();
    const made = linux.unshare(linux.CLONE.NEWUSER | linux.CLONE.NEWNET | linux.CLONE.NEWNS |
        linux.CLONE.NEWPID | linux.CLONE.NEWUTS);
    if (errno(made) != .SUCCESS) return .user_namespace;
    // The same user inside as outside: a file the worker makes is the
    // developer's, and it is nobody's root.
    var buffer: [64]u8 = undefined;
    file_write("/proc/self/setgroups", "deny") catch return .identity;
    const uid_map = std.fmt.bufPrint(&buffer, "{d} {d} 1\n", .{ uid, uid }) catch unreachable;
    file_write("/proc/self/uid_map", uid_map) catch return .identity;
    const gid_map = std.fmt.bufPrint(&buffer, "{d} {d} 1\n", .{ gid, gid }) catch unreachable;
    file_write("/proc/self/gid_map", gid_map) catch return .identity;
    loopback_start() catch return .loopback;
    // The machine's name is the same on every machine: a worker that
    // sends it sends the same from a laptop and from a build server.
    _ = linux.syscall2(.sethostname, @intFromPtr(machine_name.ptr), machine_name.len);
    return null;
}

/// What the worker's process is told its machine is called.
pub const machine_name = "check";

/// What the worker's process reads in place of `/etc/resolv.conf`: names
/// are asked at the loopback, where the stand-in answers
/// (`check_worker_standin.zig`), once, and not waited for.
pub const names_file = "nameserver 127.0.0.1\noptions timeout:1 attempts:1\n";

/// What `files_hold` is told of the project.
pub const Files = struct {
    /// A file that holds `names_file`.
    names_path: [*:0]const u8,
    /// `TMPDIR`, when `check` has one.
    temporary: ?[*:0]const u8,
    /// Files that are empty for the worker: the project's `.env` files.
    hidden: []const [*:0]const u8,
};

/// The most bytes the worker's folder of the moment holds, in memory.
/// What it bounds: the machine's memory, against a worker that writes
/// for ever. Why this number: the loader's translations of a project's
/// files are a few MiB, a worker's own files of the moment (a picture, a
/// PDF) tens. Past it a write fails with "no space left on device", which
/// the worker's run then says.
const temporary_size_max = "size=256m,mode=1777";

/// The view of the files of this process and all it starts; nobody
/// else's. After `enter`, in the first process of the new list (the
/// kernel gives a list of processes only to one of them):
///
/// - `/proc` is that of the new list of processes;
/// - names are asked of the stand-in: `names_path` is over
///   `/etc/resolv.conf`. Without it a name is asked of the machine's own
///   server, which is not in this network: every lookup would wait for
///   its time to pass;
/// - every file system is read-only, and stays so for every child
///   (nothing here can undo it without the rights `execve` takes away);
/// - `/tmp` and `TMPDIR` are a folder of this run's own, in memory;
/// - each of `hidden` is an empty file.
///
/// A file this process opened for writing before `enter` stays open:
/// that is how the stand-in keeps what the worker printed.
/// The folder every program of the machine puts its files of the moment
/// in. Named here to be covered: the worker's process sees an empty one of
/// its own in its place, and nothing is made in the machine's.
const shared_temporary = "/tmp";

pub fn files_hold(files: *const Files) ?Refusal {
    // Nothing mounted here is seen outside.
    const private = linux.mount("none", "/", null, linux.MS.REC | linux.MS.PRIVATE, 0);
    if (errno(private) != .SUCCESS) return .names;
    if (errno(linux.mount("proc", "/proc", "proc", 0, 0)) != .SUCCESS) return .processes;
    switch (errno(linux.mount(files.names_path, "/etc/resolv.conf", null, linux.MS.BIND, 0))) {
        .SUCCESS => {},
        // A machine with no such file asks at the loopback already.
        .NOENT => {},
        else => return .names,
    }
    if (!read_only("/", true)) return .read_only;

    if (!temporary_make(shared_temporary)) return .temporary;
    if (files.temporary) |folder| {
        // A `TMPDIR` under /tmp is under the new one now: made there.
        std.fs.cwd().makePath(std.mem.span(folder)) catch {};
        // Over what it was, unless it is the folder just made: one that is
        // not there at all was no folder for the worker before either.
        const there = std.fs.cwd().statFile(std.mem.span(folder)) catch null;
        const ours = if (there) |stat| stat.kind == .directory else false;
        if (ours and !under(std.mem.span(folder), shared_temporary)) {
            if (!temporary_make(folder)) return .temporary;
        }
    }
    if (files.hidden.len == 0) return null;
    const empty = shared_temporary ++ "/.check-empty";
    const made = posix.openZ(empty, .{ .ACCMODE = .WRONLY, .CREAT = true }, 0o444) catch
        return .temporary;
    posix.close(made);
    for (files.hidden) |path| {
        if (errno(linux.mount(empty, path, null, linux.MS.BIND, 0)) != .SUCCESS) {
            return .read_only;
        }
        if (!read_only(path, false)) return .read_only;
    }
    // Its name is no file of the worker's folder; the mounts keep it.
    posix.unlinkZ(empty) catch {};
    return null;
}

/// An empty folder in memory over `folder`. A project that is itself
/// under it (one made to try something, a test's) would be gone from the
/// worker's view with everything else there: it is put back at its place,
/// read-only like every other file.
fn temporary_make(folder: [*:0]const u8) bool {
    var buffer: [std.fs.max_path_bytes]u8 = undefined;
    const project = posix.getcwd(&buffer) catch return false;
    const options = @intFromPtr(temporary_size_max.ptr);
    if (errno(linux.mount("tmpfs", folder, "tmpfs", 0, options)) != .SUCCESS) return false;
    if (!under(project, std.mem.span(folder))) return true;
    buffer[project.len] = 0;
    const place: [*:0]const u8 = @ptrCast(project.ptr);
    std.fs.cwd().makePath(project) catch return false;
    // This process is still in the folder itself, under its name or not.
    if (errno(linux.mount(".", place, null, linux.MS.BIND | linux.MS.REC, 0)) != .SUCCESS) {
        return false;
    }
    if (!read_only(place, true)) return false;
    posix.chdir(project) catch return false;
    return true;
}

/// Whether `path` is `folder` or in it.
fn under(path: []const u8, folder: []const u8) bool {
    const top = std.mem.trimRight(u8, folder, "/");
    if (!std.mem.startsWith(u8, path, top)) return false;
    return path.len == top.len or path[top.len] == '/';
}

/// Make the mount at `path` read-only, and with `all` every mount under
/// it (`mount_setattr`, Linux 5.12).
fn read_only(path: [*:0]const u8, all: bool) bool {
    // `struct mount_attr`, linux/mount.h.
    const Attributes = extern struct {
        set: u64,
        clear: u64 = 0,
        propagation: u64 = 0,
        userns_fd: u64 = 0,
    };
    const mount_attr_rdonly = 0x1;
    const at_recursive: usize = 0x8000;
    const attributes: Attributes = .{ .set = mount_attr_rdonly };
    const result = linux.syscall5(
        .mount_setattr,
        @bitCast(@as(isize, linux.AT.FDCWD)),
        @intFromPtr(path),
        if (all) at_recursive else 0,
        @intFromPtr(&attributes),
        @sizeOf(Attributes),
    );
    return errno(result) == .SUCCESS;
}

fn file_write(path: []const u8, text: []const u8) !void {
    const file = try std.fs.openFileAbsolute(path, .{ .mode = .write_only });
    defer file.close();

    try file.writeAll(text);
}

/// A new network namespace's loopback is down, and nothing connects to
/// 127.0.0.1 until it is up.
fn loopback_start() !void {
    const socket = try posix.socket(posix.AF.INET, posix.SOCK.DGRAM | posix.SOCK.CLOEXEC, 0);
    defer posix.close(socket);

    var request = std.mem.zeroes(linux.ifreq);
    stdx.copy_disjoint(.exact, u8, request.ifrn.name[0..2], "lo");
    if (errno(linux.ioctl(socket, linux.SIOCGIFFLAGS, @intFromPtr(&request))) != .SUCCESS) {
        return error.LoopbackNotRead;
    }
    request.ifru.flags.UP = true;
    if (errno(linux.ioctl(socket, linux.SIOCSIFFLAGS, @intFromPtr(&request))) != .SUCCESS) {
        return error.LoopbackNotStarted;
    }
}

/// The filter: `connect` is given to whoever holds the descriptor this
/// returns, and every other call runs. `io_uring_setup` is answered "no
/// such call": a ring connects without `connect`, and Node falls back to
/// its threads when it has none. A call of another architecture's table
/// (32-bit on a 64-bit kernel) ends the process: its numbers are others,
/// and its `connect` would pass.
///
/// Called in the child, between `fork` and `execve`. The filter is the
/// process's for good, and that of all it starts.
pub fn filter_install() ?posix.fd_t {
    const data = linux.SECCOMP.data;
    const no_such_call: u32 = @intFromEnum(linux.E.NOSYS);
    const arch = audit_arch;
    const filter = [_]Instruction{
        statement(BPF.LD | BPF.W | BPF.ABS, @offsetOf(data, "arch")),
        jump(BPF.JMP | BPF.JEQ | BPF.K, arch, 1, 0),
        statement(BPF.RET | BPF.K, linux.SECCOMP.RET.KILL_PROCESS),
        statement(BPF.LD | BPF.W | BPF.ABS, @offsetOf(data, "nr")),
        // x86-64 runs the x32 table under the same architecture, its
        // numbers from this bit up.
        jump(BPF.JMP | BPF.JGE | BPF.K, 0x4000_0000, 0, 1),
        statement(BPF.RET | BPF.K, linux.SECCOMP.RET.KILL_PROCESS),
        jump(BPF.JMP | BPF.JEQ | BPF.K, @intFromEnum(linux.SYS.connect), 0, 1),
        statement(BPF.RET | BPF.K, linux.SECCOMP.RET.USER_NOTIF),
        jump(BPF.JMP | BPF.JEQ | BPF.K, @intFromEnum(linux.SYS.io_uring_setup), 0, 1),
        statement(BPF.RET | BPF.K, linux.SECCOMP.RET.ERRNO | no_such_call),
        statement(BPF.RET | BPF.K, linux.SECCOMP.RET.ALLOW),
    };
    const program: Program = .{ .len = filter.len, .filter = &filter };
    // Without it the kernel refuses a filter to a process that is not root.
    if (errno(linux.prctl(@intFromEnum(linux.PR.SET_NO_NEW_PRIVS), 1, 0, 0, 0)) != .SUCCESS) {
        return null;
    }
    const result = linux.seccomp(
        linux.SECCOMP.SET_MODE_FILTER,
        linux.SECCOMP.FILTER_FLAG.NEW_LISTENER,
        &program,
    );
    if (errno(result) != .SUCCESS) return null;
    return @intCast(result);
}

/// The kernel's number for the table of system calls this program is
/// built for (`AUDIT_ARCH_*`, linux/audit.h: the machine's ELF number,
/// with the bits for 64 bits and little-endian). Written out: the
/// standard library's list of them does not compile in the version this
/// is built with.
const audit_arch: u32 = switch (builtin.cpu.arch) {
    .x86_64 => 0xc000_003e,
    .aarch64 => 0xc000_00b7,
    else => @compileError("the filter knows the system calls of x86-64 and of 64-bit ARM"),
};

comptime {
    const bits_64 = 0x8000_0000;
    const little_endian = 0x4000_0000;
    const machine: u32 = @intFromEnum(builtin.target.toElfMachine());
    assert(audit_arch == machine | bits_64 | little_endian);
}

/// One instruction of a filter, and a filter, as the kernel reads them
/// (`struct sock_filter`, `struct sock_fprog`, linux/filter.h).
const Instruction = extern struct { code: u16, jt: u8, jf: u8, k: u32 };
const Program = extern struct { len: u16, filter: [*]const Instruction };

/// The instructions a filter of system calls is made of
/// (linux/bpf_common.h): load a word of the call's data, compare it with
/// a constant and jump, return a constant.
const BPF = struct {
    const LD = 0x00;
    const JMP = 0x05;
    const RET = 0x06;
    const W = 0x00;
    const ABS = 0x20;
    const JEQ = 0x10;
    const JGE = 0x30;
    const K = 0x00;
};

comptime {
    assert(@sizeOf(Instruction) == 8);
    assert(@offsetOf(Program, "filter") == 8);
}

fn statement(code: u16, k: u32) Instruction {
    return .{ .code = code, .jt = 0, .jf = 0, .k = k };
}

fn jump(code: u16, k: u32, jt: u8, jf: u8) Instruction {
    return .{ .code = code, .jt = jt, .jf = jf, .k = k };
}

/// Where a connection was meant to go, as the worker's code named it.
pub const Destination = struct {
    /// `127.0.0.1`, `2001:db8::1`.
    host_buffer: [46]u8 = [_]u8{0} ** 46,
    host_len: u8 = 0,
    port: u16 = 0,

    pub fn host(destination: *const Destination) []const u8 {
        return destination.host_buffer[0..destination.host_len];
    }
};

/// The most connections whose destination is remembered between the
/// `connect` and the `accept` that follows it. What it bounds: this
/// table. Why this number: the stand-in holds at most
/// `check_worker_standin.connections_max` at once, and a `connect` is
/// accepted in the same turn of its loop or the next; four times that is
/// never reached. Past it the oldest is written over, and a connection
/// whose destination is gone is said to have gone to an address not
/// known.
const destinations_max = 64;

/// The stand-in's own addresses, where every stream's `connect` ends.
pub const Ours = struct {
    stream_4: posix.sockaddr.in,
    stream_6: ?posix.sockaddr.in6,
};

/// The `connect`s of the process held, as they come.
pub const Notifications = struct {
    fd: posix.fd_t,
    ours: Ours,
    /// By the port the worker's socket was given on our side of the
    /// loopback, which `accept` tells again.
    ports: [destinations_max]u16 = @splat(0),
    destinations: [destinations_max]Destination = [_]Destination{.{}} ** destinations_max,
    next: u8 = 0,
    /// A `connect` to a socket of a file's name was refused.
    file_sockets_refused: u32 = 0,
    /// `pidfd_getfd` was refused: the machine cannot do this
    /// (`Refusal.descriptor`).
    descriptor_refused: bool = false,

    /// Take one `connect` and answer it. The descriptor is readable.
    pub fn take(notifications: *Notifications) void {
        var request = std.mem.zeroes(linux.SECCOMP.notif);
        const received = linux.ioctl(
            notifications.fd,
            linux.SECCOMP.IOCTL_NOTIF.RECV,
            @intFromPtr(&request),
        );
        // Its process ended while it waited: nothing to answer.
        if (errno(received) != .SUCCESS) return;
        assert(request.data.nr == @intFromEnum(linux.SYS.connect));
        var response: linux.SECCOMP.notif_resp = .{
            .id = request.id,
            .val = 0,
            .@"error" = -@as(i32, @intFromEnum(notifications.connect(&request))),
            .flags = 0,
        };
        // Refused when the process has ended since: nobody waits for it.
        _ = linux.ioctl(notifications.fd, linux.SECCOMP.IOCTL_NOTIF.SEND, @intFromPtr(&response));
    }

    /// What `connect` is to return to the worker.
    fn connect(notifications: *Notifications, request: *const linux.SECCOMP.notif) linux.E {
        const thread: linux.pid_t = @intCast(request.pid);
        const length = request.data.arg2;
        var address: posix.sockaddr.storage align(8) = undefined;
        @memset(std.mem.asBytes(&address), 0);
        if (length < @sizeOf(posix.sa_family_t) or length > @sizeOf(posix.sockaddr.storage)) {
            return .INVAL;
        }
        const bytes = std.mem.asBytes(&address)[0..length];
        const local = [_]posix.iovec{.{ .base = bytes.ptr, .len = bytes.len }};
        const remote = [_]posix.iovec_const{.{
            .base = @ptrFromInt(request.data.arg1),
            .len = bytes.len,
        }};
        const read = linux.process_vm_readv(thread, &local, &remote, 0);
        if (errno(read) != .SUCCESS or read != bytes.len) return .FAULT;
        // The memory read is that of the call that waits only if the call
        // still waits: its thread's number may be another's by now.
        const valid = linux.ioctl(
            notifications.fd,
            linux.SECCOMP.IOCTL_NOTIF.ID_VALID,
            @intFromPtr(&request.id),
        );
        if (errno(valid) != .SUCCESS) return .INTR;

        const socket = notifications.socket_take(thread, request.data.arg0) orelse return .PERM;
        defer posix.close(socket);

        const family = @as(*const posix.sockaddr, @ptrCast(&address)).family;
        const stream = socket_stream(socket) orelse return .BADF;
        const ours = &notifications.ours;
        switch (family) {
            // A datagram socket's way of leaving its peer: as asked.
            posix.AF.UNSPEC => return connect_to(socket, @ptrCast(&address), @intCast(length)),
            posix.AF.INET, posix.AF.INET6 => {
                const size: usize = if (family == posix.AF.INET)
                    @sizeOf(posix.sockaddr.in)
                else
                    @sizeOf(posix.sockaddr.in6);
                if (length < size) return .INVAL;
                // A datagram goes where it was sent, and in this network
                // that is the loopback or nowhere: a name's question
                // reaches the stand-in (`files_hold`), and its answer
                // comes from the address that was asked.
                if (!stream) return connect_to(socket, @ptrCast(&address), @intCast(length));
                if (family == posix.AF.INET) {
                    const result = connect_to(socket, @ptrCast(&ours.stream_4), @intCast(size));
                    notifications.remember(socket, @ptrCast(&address));
                    return result;
                }
                const target = &(ours.stream_6 orelse return .NETUNREACH);
                const result = connect_to(socket, @ptrCast(target), @intCast(size));
                notifications.remember(socket, @ptrCast(&address));
                return result;
            },
            posix.AF.UNIX => {
                notifications.file_sockets_refused += 1;
                return .CONNREFUSED;
            },
            else => return .AFNOSUPPORT,
        }
    }

    /// Our own descriptor of the socket the worker's thread connects.
    fn socket_take(notifications: *Notifications, thread: linux.pid_t, target: u64) ?posix.fd_t {
        if (target > std.math.maxInt(i32)) return null;
        // A process's descriptors are asked of the process, and the
        // thread that called may not be its first.
        const process = process_of(thread) orelse return null;
        const pidfd = linux.pidfd_open(process, 0);
        if (errno(pidfd) != .SUCCESS) return null;
        defer posix.close(@intCast(pidfd));

        const socket = linux.pidfd_getfd(@intCast(pidfd), @intCast(target), 0);
        switch (errno(socket)) {
            .SUCCESS => return @intCast(socket),
            .PERM => {
                notifications.descriptor_refused = true;
                return null;
            },
            else => return null,
        }
    }

    fn remember(
        notifications: *Notifications,
        socket: posix.fd_t,
        asked: *const posix.sockaddr,
    ) void {
        var bound: posix.sockaddr.storage align(8) = undefined;
        var bound_length: posix.socklen_t = @sizeOf(posix.sockaddr.storage);
        const named = linux.getsockname(socket, @ptrCast(&bound), &bound_length);
        if (errno(named) != .SUCCESS) return;
        const port = address_port(@ptrCast(&bound)) orelse return;
        if (port == 0) return;
        const slot = notifications.next;
        notifications.next = (slot + 1) % destinations_max;
        notifications.ports[slot] = port;
        notifications.destinations[slot] = destination_of(asked);
    }

    /// Where the connection accepted from `peer` was meant to go; null
    /// when it is not one of this table (`destinations_max`).
    pub fn meant(notifications: *const Notifications, peer: *const posix.sockaddr) ?Destination {
        const port = address_port(peer) orelse return null;
        assert(port != 0);
        for (notifications.ports, notifications.destinations) |known, destination| {
            if (known == port) return destination;
        }
        return null;
    }
};

fn connect_to(socket: posix.fd_t, address: *const posix.sockaddr, length: posix.socklen_t) linux.E {
    return errno(linux.connect(socket, address, length));
}

/// Whether the socket is a stream's (TCP) and not a datagram's.
fn socket_stream(socket: posix.fd_t) ?bool {
    var kind: u32 = 0;
    var kind_length: posix.socklen_t = @sizeOf(u32);
    const got = linux.getsockopt(
        socket,
        posix.SOL.SOCKET,
        posix.SO.TYPE,
        std.mem.asBytes(&kind),
        &kind_length,
    );
    if (errno(got) != .SUCCESS) return null;
    return kind == posix.SOCK.STREAM;
}

/// The process a thread is of, from `/proc/<thread>/status`.
fn process_of(thread: linux.pid_t) ?linux.pid_t {
    var path_buffer: [64]u8 = undefined;
    const path = std.fmt.bufPrint(&path_buffer, "/proc/{d}/status", .{thread}) catch unreachable;
    const file = std.fs.openFileAbsolute(path, .{}) catch return null;
    defer file.close();

    var buffer: [4096]u8 = undefined;
    const size = file.readAll(&buffer) catch return null;
    return process_of_status(buffer[0..size]);
}

fn process_of_status(status: []const u8) ?linux.pid_t {
    var lines = std.mem.splitScalar(u8, status, '\n');
    while (lines.next()) |line| {
        const rest = cut_prefix(line, "Tgid:") orelse continue;
        const digits = std.mem.trim(u8, rest, " \t");
        return std.fmt.parseInt(linux.pid_t, digits, 10) catch null;
    }
    return null;
}

fn cut_prefix(text: []const u8, prefix: []const u8) ?[]const u8 {
    if (!std.mem.startsWith(u8, text, prefix)) return null;
    return text[prefix.len..];
}

fn address_port(address: *const posix.sockaddr) ?u16 {
    return switch (address.family) {
        posix.AF.INET => std.mem.bigToNative(
            u16,
            @as(*const posix.sockaddr.in, @ptrCast(@alignCast(address))).port,
        ),
        posix.AF.INET6 => std.mem.bigToNative(
            u16,
            @as(*const posix.sockaddr.in6, @ptrCast(@alignCast(address))).port,
        ),
        else => null,
    };
}

/// The address as a person writes it, and its port.
pub fn destination_of(address: *const posix.sockaddr) Destination {
    var destination: Destination = .{};
    var stream = std.io.fixedBufferStream(&destination.host_buffer);
    switch (address.family) {
        posix.AF.INET => {
            const in: *const posix.sockaddr.in = @ptrCast(@alignCast(address));
            const bytes: [4]u8 = @bitCast(in.addr);
            stream.writer().print("{d}.{d}.{d}.{d}", .{
                bytes[0], bytes[1], bytes[2], bytes[3],
            }) catch unreachable;
            destination.port = std.mem.bigToNative(u16, in.port);
        },
        posix.AF.INET6 => {
            const in6: *const posix.sockaddr.in6 = @ptrCast(@alignCast(address));
            const mapped = [_]u8{0} ** 10 ++ [_]u8{ 0xff, 0xff };
            if (std.mem.eql(u8, in6.addr[0..12], &mapped)) {
                stream.writer().print("{d}.{d}.{d}.{d}", .{
                    in6.addr[12], in6.addr[13], in6.addr[14], in6.addr[15],
                }) catch unreachable;
            } else {
                // Eight groups, written whole: no two ways to write one.
                for (0..8) |group| {
                    if (group > 0) stream.writer().writeByte(':') catch unreachable;
                    const value = std.mem.readInt(u16, in6.addr[group * 2 ..][0..2], .big);
                    stream.writer().print("{x}", .{value}) catch unreachable;
                }
            }
            destination.port = std.mem.bigToNative(u16, in6.port);
        },
        else => unreachable,
    }
    destination.host_len = @intCast(stream.pos);
    return destination;
}

pub fn errno(result: usize) linux.E {
    return linux.E.init(result);
}

comptime {
    // The namespaces, the filter's user notification and `pidfd_getfd`
    // are Linux's: `check` is refused elsewhere before this is reached.
    assert(builtin.os.tag == .linux);
}

test "under: a folder, and what is in it" {
    try std.testing.expect(under("/var/tmp/shop", "/var/tmp"));
    try std.testing.expect(under("/var/tmp", "/var/tmp/"));
    try std.testing.expect(!under("/var/tmpfiles/shop", "/var/tmp"));
    try std.testing.expect(!under("/home/ann/shop", "/var/tmp"));
}

test "process_of_status: the process of a thread" {
    const status = "Name:\tnode\nUmask:\t0022\nState:\tS (sleeping)\nTgid:\t4242\nNgid:\t0\n";
    try std.testing.expectEqual(@as(?linux.pid_t, 4242), process_of_status(status));
    try std.testing.expectEqual(@as(?linux.pid_t, null), process_of_status("Name:\tnode\n"));
    try std.testing.expectEqual(@as(?linux.pid_t, null), process_of_status("Tgid:\tmany\n"));
}

test "destination_of: an address as a person writes it" {
    const four: posix.sockaddr.in = .{
        .port = std.mem.nativeToBig(u16, 21801),
        .addr = @bitCast([4]u8{ 127, 0, 0, 1 }),
    };
    const first = destination_of(@ptrCast(&four));
    try std.testing.expectEqualStrings("127.0.0.1", first.host());
    try std.testing.expectEqual(@as(u16, 21801), first.port);

    var six: posix.sockaddr.in6 = .{
        .port = std.mem.nativeToBig(u16, 443),
        .flowinfo = 0,
        .addr = @splat(0),
        .scope_id = 0,
    };
    six.addr[15] = 1;
    try std.testing.expectEqualStrings("0:0:0:0:0:0:0:1", destination_of(@ptrCast(&six)).host());
    // An IPv4 address a dual socket was given.
    six.addr[10] = 0xff;
    six.addr[11] = 0xff;
    six.addr[12] = 192;
    six.addr[15] = 7;
    try std.testing.expectEqualStrings("192.0.0.7", destination_of(@ptrCast(&six)).host());
}
