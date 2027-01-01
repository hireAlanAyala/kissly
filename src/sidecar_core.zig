//! The core as a library: what every sidecar, in any language, is built
//! on. The process side of the shared-memory protocol
//! (`dte/shm_process.zig`, `Core`) behind a C boundary, with what a
//! process needs around it: where its region and its socket are, the map,
//! READY, and the one place it is idle. The header a C compiler reads is
//! written from this file (`header_write`) and committed as
//! `packages/core/sidecar_core.h`; a test holds the two together.
//!
//! **The boundary.** A process has one core for each region it is a
//! process of: one, but for a test that plays several processes
//! (`cores_max`). The caller owns every buffer; the core keeps a frame's
//! buffer (`frame_open`) and nothing else of the caller's once a function
//! returns, starts no thread and never calls back. Every function returns
//! a status; none stores anything when it refuses. An argument that
//! cannot be right is answered `invalid`, never by an assertion: the
//! caller is another language.
//!
//! **Two ways to open.** `open` is the whole of a sidecar's start: the
//! server's environment, the map, the socket, and READY by `ready`.
//! `open_region` is for an adapter that keeps the socket itself: a region
//! by name, a process id and a role; the core then has no socket, says no
//! READY and never learns that the server ended.
//!
//! **Threads.** `open`, `open_region`, `close`, `ready`, `take`, `leave`,
//! `wait` and `wait_arm` are for one thread, the one that runs the
//! process's loop. `finish`, `stopped`, `query`, `reply` and `collected` are for
//! any thread: a handler finishes its own CALL wherever it ran. No call
//! from a signal handler (a slot's lock may be held by the thread the
//! signal interrupted), and none in a child made by `fork`, which has
//! its parent's memory and not its place with the server: the core stops
//! such a child at its first call (`alive`).
//!
//! **Its checks are in it as shipped.** The library is built
//! ReleaseSafe (`build.zig`, and `exports` refuses another mode): what
//! the core asserts of the shared words holds in every sidecar.
//!
//! **What it links, and what it shows.** No C library: Linux system
//! calls, so one build serves glibc and musl. From the process it is
//! linked into it takes four names that every C library has (`environ`,
//! `memcpy`, `memset`, `getauxval`), and it gives that process the
//! `sidecar_*` functions and no other name: the compiler's support code
//! is not in the archive (`build.zig`, `archive_names.zig`), since its
//! `memcpy` and `sin` would be the host program's from then on. Nothing
//! is allocated but the one page that tells a forked child from its
//! parent: the cores are this file's static memory, and the region is
//! the server's.
//!
//! **Once in a process.** Which cores are open is this library's own
//! memory. Two copies of it in one process (two shared objects that each
//! hold the archive) know nothing of each other: both would open the
//! same region as the same process, and both take the same CALL. The
//! header says so; nothing both copies could see is kept, because a mark
//! left by a process that died would refuse the rightful open after it.
//!
//! **Which call may follow which** for a ticket is the table in
//! `docs/internal/sidecar-protocol.md` ("The core's calls"). For a core:
//! closed, `open`, opened, `ready`, ready; `take` and the waits only when
//! ready; ended once a wait found the socket closed, or the process said
//! it is leaving (`leave`), and every `take`
//! and wait after it says so; `close` from any of them. A core opened by
//! `open_region` is ready at once and never ended.
//!
//! A test build plants faults in it (`sidecar_core_planted.zig`, a root
//! file of its own): the library has no mode.

const std = @import("std");
const builtin = @import("builtin");
const assert = std.debug.assert;
const posix = std.posix;
const stdx = @import("stdx");
const protocol = @import("dte/protocol.zig");
const shm_layout = @import("dte/shm_layout.zig");
const shm_process = @import("dte/shm_process.zig");

comptime {
    // The map without a child's share and the processors are as Linux
    // gives them.
    assert(builtin.os.tag == .linux);
}

/// What a function did. One list for all of them; each function's
/// comment in the header names the ones it gives.
pub const Status = enum(c_int) {
    ok = 0,
    /// `take`: no CALL of this process's. `idle_ms` says how long to wait.
    none = 1,
    /// Another thread is inside a call that is one thread's: `take`, an
    /// open or a close, or a call with the same frame.
    busy = 2,
    /// The server closed the socket: the process exits.
    ended = 3,
    /// The core does not hold a slot under this ticket.
    not_held = 4,
    /// The server gave the CALL up.
    stopped = 5,
    /// `reply`, `collected`: not yet. `wait_arm`: sleep.
    waiting = 6,
    /// `reply`: what the server wrote is not this query's answer.
    broken = 7,
    /// Longer than a slot's area.
    too_long = 8,
    /// The bytes do not begin with this CALL's request id.
    not_this_call = 9,
    /// A QUERY of the run stands unanswered.
    query_stands = 10,
    /// `reply`: no QUERY of the run stands.
    no_query = 11,
    /// The run handed over every QUERY a run has.
    queries_spent = 12,
    /// Not for this core, or not now: `ready` twice, `take` before
    /// `ready`, a call on a core that is closed, a QUERY in a process of
    /// requests, the socket of a core that has none.
    out_of_order = 13,
    /// An argument that cannot be right: a null pointer, a pointer that
    /// is no core or no frame of the core, a buffer under `frame_max` or
    /// one that is a frame already, a frame past `frames_max`, a wait
    /// too long, a role that is none.
    invalid = 14,
    /// An open: the words are in the message buffer.
    refused = 15,
};

/// What this library is, readable before an open: an adapter compares it
/// with the numbers it was generated for, and says both when they differ.
pub const About = extern struct {
    /// `protocol.protocol_version`, which READY carries.
    protocol: u32,
    /// The size of a slot's area, and the least a frame's buffer holds.
    frame_max: u32,
    /// The most cores open at once in a process (`cores_max`).
    cores_max: u32,
    /// The most frames of one core (`frames_max`).
    frames_max: u32,
};

pub const Options = extern struct {
    /// The adapter's buffer for the words of a refusal, ended by a 0.
    message: ?[*]u8,
    message_size: u32,
};

/// What `open_region` is told, which `open` reads from the environment.
pub const RegionOptions = extern struct {
    /// The region's name as it is under /dev/shm, ended by a 0: the
    /// worker region's with its `-workers`.
    region: ?[*:0]const u8,
    /// The id the server knows this process by.
    process: u64,
    /// `protocol.ProcessRole`: 1 requests, 2 worker.
    role: u32,
    message_size: u32,
    message: ?[*]u8,
};

/// What READY says of the handlers, which the adapter knows once they
/// loaded. The rest of READY (the protocol's number, the process, its
/// role) is the core's own.
pub const ReadyOptions = extern struct {
    registry_checksum: u32,
    /// Big-endian, as READY carries them.
    handlers_fingerprint: [16]u8,
    build_digest: [16]u8,
};

/// What a core can tell of itself and `About` cannot know.
pub const Info = extern struct {
    /// The region's bytes, its header and every slot.
    region_size: u64,
    process: u64,
    slot_count: u32,
    /// `protocol.ProcessRole`.
    role: u32,
};

/// What a core counted since it was opened. Only what something reads
/// today.
pub const Counters = extern struct {
    /// The looks that found nothing and gave the processor up, on a
    /// machine that gives this process one (`take` NONE, `reply`
    /// WAITING).
    yields: u64,
};

/// A CALL taken. The numbers are for naming it (a log line, a table of
/// the adapter's); the ticket alone lets a call reach its slot.
pub const Call = extern struct {
    /// The slot, held; dead after its finish.
    ticket: u64,
    request_id: u64,
    /// The number the server gave the slot's use, as the server's own
    /// lines name it.
    assignment: u64,
    /// The CALL is the frame's first `frame_len` bytes; its name and its
    /// arguments are in it.
    frame_len: u32,
    name_offset: u32,
    name_len: u32,
    args_offset: u32,
    /// With `none`: how long to wait before the next look, 0 for none at
    /// all. The process's idle rule, in one place: the adapter never
    /// chooses.
    idle_ms: u32,
    /// The slot's index in its region.
    slot: u32,
};

comptime {
    assert(@sizeOf(Call) == 48);
    assert(@sizeOf(RegionOptions) == 32);
    assert(@sizeOf(Info) == 24);
}

/// The most cores open at once in a process. A sidecar has one. A test
/// that plays every process of one server in one process has one for
/// each: at most `slots_max` processes of requests, one for a slot, and
/// `worker_processes_max` worker processes. An open past them is refused
/// in words; `close` gives a place back.
pub const cores_max = shm_process.slots_max + protocol.worker_processes_max;

/// The most frames of one core: one for each CALL it can hold at once,
/// and one more for each to take a QUERY's answer in while the CALL's
/// own frame is still read. A frame is a few words of the core's; its
/// buffer is the adapter's. One past them is `invalid`: the adapter
/// keeps its frames and uses them again.
pub const frames_max = 2 * shm_process.slots_max;

/// The longest `wait`. A process waits a few milliseconds between looks
/// (`idle_ms`); one that asks for more than a minute has a unit wrong,
/// and is told rather than left asleep while its CALLs time out.
pub const wait_ms_max = 60_000;

/// The idle rule (`Call.idle_ms`), kept here alone: a process waits as it
/// is told (`packages/ts/src/shm_client.ts`, `worker_host.ts`; the
/// measurements are in `docs/internal/concurrency-findings.md`,
/// 2026-12-28). For this long after its last CALL a process looks again
/// at once: a busy process's next CALL waits for no timer.
pub const idle_after_ms = 10;
/// Then a millisecond between looks, which is what a request waits at
/// most for a process that was idle.
pub const idle_wait_ms = 1;
/// A worker process that has had no run for a second looks every five:
/// a run is seconds long, and a hundred idle worker processes looking
/// every millisecond took a core between them.
pub const idle_long_after_ms = 1_000;
pub const idle_long_wait_ms = 5;
/// A worker process with a run on looks for its stop: a millisecond is
/// the most a stop waits, and looking without a pause took a core a run.
pub const run_wait_ms = 1;

/// The longest an open waits for the server to take its connection. The
/// server accepts once a tick (10 ms), so a connection waits only while
/// the listener's queue is full, and that empties in a few ticks of a
/// server that runs. Five seconds is what the server gives a CALL
/// (`protocol.sidecar_response_timeout_ms`): a start that has waited
/// that long has a server that is stopped, and is refused in words
/// rather than left inside the open.
pub const connect_wait_ms_max = 5_000;

/// The names the server writes in a process's environment
/// (`dte/supervisor.zig`): the request region's name, the socket's path,
/// the role and the process's id.
const env_shm = "SHM";
const env_sock = "SOCK";
const env_role = "FRAMEWORK_ROLE";
const env_process = "FRAMEWORK_PROCESS";

/// The worker region's name is the request region's and this
/// (`dte/server.zig`).
const workers_suffix = "-workers";

/// What `open` reads of the environment. Each value is at most what its
/// buffer holds: a region's name has under 64 bytes (`shm_bus.zig`), a
/// socket's path at most 107 (`sockaddr_un`), a role's name is one of
/// two words, an id has at most 20 digits.
pub const Environment = struct {
    shm: ValueType(64) = .{},
    sock: ValueType(108) = .{},
    role: ValueType(16) = .{},
    process: ValueType(24) = .{},

    pub fn ValueType(comptime size: u8) type {
        return struct {
            bytes: [size]u8 = undefined,
            len: u8 = 0,
            state: enum { missing, set, too_long } = .missing,

            /// Looks at no byte past the first that does not fit.
            fn put(value: *@This(), text: [*:0]const u8) void {
                var len: u8 = 0;
                while (text[len] != 0) : (len += 1) {
                    if (len == size) {
                        value.state = .too_long;
                        return;
                    }
                    value.bytes[len] = text[len];
                }
                value.len = len;
                value.state = .set;
            }

            pub fn slice(value: *const @This()) []const u8 {
                assert(value.state == .set);
                return value.bytes[0..value.len];
            }
        };
    }

    /// One `NAME=value` of the environment. Of an entry that is none of
    /// ours, only the bytes that say so are read.
    fn entry(environment: *Environment, text: [*:0]const u8) void {
        inline for (.{
            .{ env_shm, &environment.shm },
            .{ env_sock, &environment.sock },
            .{ env_role, &environment.role },
            .{ env_process, &environment.process },
        }) |named| {
            const name, const value = named;
            const prefix = name ++ "=";
            const ours = for (prefix, 0..) |byte, index| {
                if (text[index] != byte) break false;
            } else true;
            if (ours) value.put(text + prefix.len);
        }
    }

    /// Read `entries`, the environment as a C library keeps it. With a
    /// name twice the last counts, as for `getenv` it is the first: the
    /// server writes each once.
    pub fn read(entries: [*:null]const ?[*:0]const u8) error{TooMany}!Environment {
        var environment: Environment = .{};
        var index: u32 = 0;
        while (entries[index]) |text| : (index += 1) {
            if (index == environ_entries_max) return error.TooMany;
            environment.entry(text);
        }
        return environment;
    }
};

/// The most entries of the environment that `open` looks through. Linux
/// gives a process 2 MiB of arguments and environment by default, in
/// which 65,536 entries are 32 bytes each; an environment with more is
/// refused in words rather than walked without an end.
const environ_entries_max = 65_536;

/// The process's environment, from its C library: the one thing, with
/// `memcpy`, `memset` and `getauxval`, that this library takes from the
/// process it is linked into, which every C library has. Not
/// `/proc/self/environ`: a process that has made itself undumpable
/// cannot read its own.
extern var environ: ?[*:null]const ?[*:0]const u8;

/// A process id as the server writes it: decimal, 1 to 2^64 - 1, no
/// sign, no leading 0.
pub fn process_id_parse(text: []const u8) ?u64 {
    if (text.len == 0 or text.len > 20) return null;
    if (text[0] == '0') return null;
    var id: u64 = 0;
    for (text) |digit| {
        if (digit < '0' or digit > '9') return null;
        id = std.math.mul(u64, id, 10) catch return null;
        id = std.math.add(u64, id, digit - '0') catch return null;
    }
    return id;
}

/// The wait before the next look, 0 for at once (`idle_after_ms` and
/// the constants after it).
pub fn idle_ms(role: protocol.ProcessRole, running: bool, idle_for_ms: u64) u32 {
    switch (role) {
        .requests => return if (idle_for_ms < idle_after_ms) 0 else idle_wait_ms,
        .worker => {
            if (running) return run_wait_ms;
            if (idle_for_ms < idle_after_ms) return 0;
            return if (idle_for_ms < idle_long_after_ms) idle_wait_ms else idle_long_wait_ms;
        },
    }
}

pub fn LibraryType(comptime Plant: type) type {
    return struct {
        const Core = shm_process.CoreType(Plant);

        const State = enum(u8) { closed, opened, ready, ended };

        /// A buffer of the adapter's with what the core knows of it: how
        /// many of its bytes an earlier frame may have left
        /// (`shm_process.Frame`). `sidecar_frame *` is its address.
        const FrameSlot = struct {
            frame: shm_process.Frame = undefined,
            /// A call is copying into it: a second one with the same
            /// frame is refused, not left to tear the first's bytes.
            busy: std.atomic.Value(bool) = .init(false),
        };

        /// One core. `sidecar_core *` is its address, and nothing a
        /// caller reads.
        pub const Instance = struct {
            /// Written under `places_busy` (an open, a close) and by the
            /// core's own thread (`ready`, a wait that found the end).
            state: std.atomic.Value(State) = .init(.closed),
            core: Core = undefined,
            map: shm_process.RegionMap = undefined,
            /// The region's name, which with `process` is what no two
            /// cores of a process share.
            name: Environment.ValueType(region_name_max) = .{},
            /// The server's socket, or -1: the adapter keeps it
            /// (`open_region`).
            socket: posix.fd_t = -1,
            role: protocol.ProcessRole = undefined,
            process: u64 = 0,
            /// The process may run on one processor only: a look that
            /// finds nothing gives it up, since what the process waits
            /// for cannot come while it looks.
            processor_one: bool = false,
            /// A process of requests took a CALL since its last take that
            /// found none. It takes until none is left, so the take that
            /// ends a round that ran something is not a look that found
            /// nothing: the processor is not given up for it.
            round_served: std.atomic.Value(bool) = .init(false),
            /// The tickets held: a worker process with one has a run on.
            held: std.atomic.Value(u32) = .init(0),
            /// When a CALL was last taken or finished, monotonic.
            worked_ns: std.atomic.Value(u64) = .init(0),
            yields: std.atomic.Value(u64) = .init(0),
            frames: [frames_max]FrameSlot = @splat(.{}),
            /// The frames made: stored after the frame it counts is whole.
            frames_count: std.atomic.Value(u32) = .init(0),
            /// A thread is inside `frame_open`.
            frames_busy: std.atomic.Value(bool) = .init(false),
        };

        pub var instances: [cores_max]Instance = @splat(.{});

        /// A thread is inside an open or a close: which places are taken,
        /// and by which region and process, is read and written under it.
        var places_busy: std.atomic.Value(bool) = .init(false);

        /// A page of this process's that a child made by `fork` gets
        /// empty (`MADV_WIPEONFORK`): 1 in the process that opened a
        /// core, 0 in its children. Made at the first open, never freed.
        var fork_mark: ?*const volatile u8 = null;

        /// Stop a child made by `fork` at its first call. It has its
        /// parent's cores in its memory, and none of them is its own: the
        /// region is not in its map (`RegionMap`), the server knows one
        /// process under the id, and a slot's lock may be held for ever
        /// by a thread that the child does not have. A line and an abort,
        /// not a fault somewhere in the call or a wait without an end.
        fn alive() void {
            const mark = fork_mark orelse return;
            if (Plant.planted(.fork_unchecked)) return;
            if (mark.* != 1) {
                @panic("used in a child made by fork: a child has none of its parent's " ++
                    "cores and can open none; fork before the first open, or start the " ++
                    "child as a program of its own (exec)");
            }
        }

        fn fork_mark_make() !void {
            assert(places_busy.load(.monotonic));
            if (fork_mark != null) return;
            const page = try posix.mmap(
                null,
                std.heap.pageSize(),
                posix.PROT.READ | posix.PROT.WRITE,
                .{ .TYPE = .PRIVATE, .ANONYMOUS = true },
                -1,
                0,
            );
            errdefer posix.munmap(page);

            try posix.madvise(page.ptr, page.len, posix.MADV.WIPEONFORK);
            page[0] = 1;
            fork_mark = &page[0];
        }

        /// The core a caller's pointer names, or null: not the address
        /// of one of this library's.
        fn instance_of(given: ?*Instance) ?*Instance {
            const address = @intFromPtr(given orelse return null);
            const base = @intFromPtr(&instances);
            if (address < base) return null;
            const offset = address - base;
            if (offset % @sizeOf(Instance) != 0) return null;
            if (offset / @sizeOf(Instance) >= cores_max) return null;
            return given.?;
        }

        pub fn about_read(out: ?*About) callconv(.c) void {
            const about = out orelse return;
            about.* = .{
                .protocol = protocol.protocol_version,
                .frame_max = protocol.frame_max,
                .cores_max = cores_max,
                .frames_max = frames_max,
            };
        }

        const Message = struct { bytes: ?[*]u8, size: u32 };

        /// What an open is to open, from the environment or from the
        /// adapter. No socket: the adapter keeps it.
        const Opening = struct {
            name: []const u8,
            process: u64,
            role: protocol.ProcessRole,
            sock: ?[]const u8,
            /// How long the connect may wait (`connect_wait_ms_max`; a
            /// test's is shorter).
            sock_wait_ms: u32 = connect_wait_ms_max,
        };

        /// Find the region and the socket the server gave this process
        /// (its environment), map the region and connect. Refused in
        /// words, and the process is as it was.
        pub fn open(options: ?*const Options, out: ?*?*Instance) callconv(.c) Status {
            alive();
            const given = options orelse return .invalid;
            const result = out orelse return .invalid;
            if (given.message == null and given.message_size != 0) return .invalid;
            const message: Message = .{ .bytes = given.message, .size = given.message_size };
            const entries = environ orelse &[_:null]?[*:0]const u8{};
            const environment = Environment.read(entries) catch {
                return refuse(message, "kissly core: the environment of this process has " ++
                    "more than {d} entries", .{environ_entries_max});
            };
            return open_environment(message, &environment, result);
        }

        /// `open`, given the environment: for the tests too, which
        /// cannot write their own process's.
        pub fn open_environment(
            message: Message,
            environment: *const Environment,
            out: *?*Instance,
        ) Status {
            inline for (.{
                .{ env_shm, &environment.shm },
                .{ env_sock, &environment.sock },
                .{ env_role, &environment.role },
                .{ env_process, &environment.process },
            }) |named| {
                const name, const value = named;
                switch (value.state) {
                    .set => {},
                    .missing => return refuse(message, "kissly core: " ++ name ++ " is not " ++
                        "set: the server sets it when it starts a handlers' process, and a " ++
                        "wrapper around the process must pass the environment on", .{}),
                    .too_long => return refuse(message, "kissly core: " ++ name ++ " is " ++
                        "longer than anything the server writes there", .{}),
                }
            }
            const role_name = environment.role.slice();
            const role = std.meta.stringToEnum(protocol.ProcessRole, role_name) orelse
                return refuse(message, "kissly core: " ++ env_role ++ " is \"{s}\"; the " ++
                    "server writes requests or worker", .{environment.role.slice()});
            const process = process_id_parse(environment.process.slice()) orelse
                return refuse(message, "kissly core: " ++ env_process ++ " is \"{s}\"; it is " ++
                    "the id the server started this process with, a decimal number from 1 " ++
                    "to 2^64 - 1", .{environment.process.slice()});

            // Set, and nothing in it: what a wrapper that clears the
            // variables it does not know leaves.
            if (environment.shm.len == 0) {
                return refuse(message, "kissly core: " ++ env_shm ++ " is empty: the server " ++
                    "writes the name of its shared memory there, and a wrapper around the " ++
                    "process must pass the environment on", .{});
            }
            // One name under /dev/shm, and no path out of it.
            if (std.mem.indexOfScalar(u8, environment.shm.slice(), '/') != null) {
                return refuse(message, "kissly core: " ++ env_shm ++ " is \"{s}\"; the server " ++
                    "writes a name under /dev/shm there, with no / in it", .{
                    environment.shm.slice(),
                });
            }
            var name_buf: [region_name_max]u8 = undefined;
            const name = std.fmt.bufPrint(&name_buf, "{s}{s}", .{
                environment.shm.slice(),
                if (role == .worker) workers_suffix else "",
            }) catch unreachable;
            return open_place(message, &.{
                .name = name,
                .process = process,
                .role = role,
                .sock = environment.sock.slice(),
            }, out);
        }

        /// Map a region the adapter names, as the process it says it is.
        /// For an adapter that connects to the server and says READY
        /// itself: this core has no socket, `take` is allowed at once,
        /// and it never learns that the server ended.
        pub fn open_region(options: ?*const RegionOptions, out: ?*?*Instance) callconv(.c) Status {
            alive();
            const given = options orelse return .invalid;
            const result = out orelse return .invalid;
            if (given.message == null and given.message_size != 0) return .invalid;
            const message: Message = .{ .bytes = given.message, .size = given.message_size };
            const text = given.region orelse return .invalid;
            if (given.process == 0) return .invalid;
            if (given.role > std.math.maxInt(u8)) return .invalid;
            const role = std.meta.intToEnum(protocol.ProcessRole, given.role) catch
                return .invalid;
            var name: Environment.ValueType(region_name_max) = .{};
            name.put(text);
            if (name.state == .too_long or name.len == 0) {
                return refuse(message, "kissly core: the region's name is empty, or longer " ++
                    "than any the server makes ({d} bytes)", .{region_name_max});
            }
            for (name.slice()) |byte| {
                // One name under /dev/shm, and no path out of it.
                if (byte == '/') return refuse(message, "kissly core: the region's name " ++
                    "\"{s}\" has a / in it; it is a name under /dev/shm", .{name.slice()});
            }
            return open_place(message, &.{
                .name = name.slice(),
                .process = given.process,
                .role = role,
                .sock = null,
            }, result);
        }

        /// Take a place for the core and open it there. One thread at a
        /// time in the process.
        fn open_place(message: Message, opening: *const Opening, out: *?*Instance) Status {
            assert(opening.name.len > 0);
            assert(opening.name.len <= region_name_max);
            assert(opening.process != 0);
            if (places_busy.swap(true, .acquire)) return .busy;
            defer places_busy.store(false, .release);

            var place: ?*Instance = null;
            for (&instances) |*instance| {
                if (instance.state.load(.monotonic) == .closed) {
                    if (place == null) place = instance;
                    continue;
                }
                // A second core for one process of one region would take
                // the first's CALLs, and each would judge a slot the
                // other holds.
                if (instance.process == opening.process and
                    std.mem.eql(u8, instance.name.slice(), opening.name))
                {
                    return .out_of_order;
                }
            }
            const instance = place orelse return refuse(message, "kissly core: this " ++
                "process has {d} cores open, the most; close one", .{cores_max});
            fork_mark_make() catch return refuse(message, "kissly core: this kernel " ++
                "cannot empty a page in a forked child (MADV_WIPEONFORK, Linux 4.14)", .{});
            const status = open_at(instance, message, opening);
            if (status == .ok) out.* = instance;
            return status;
        }

        fn open_at(instance: *Instance, message: Message, opening: *const Opening) Status {
            assert(places_busy.load(.monotonic));
            assert(instance.state.load(.monotonic) == .closed);
            const slots_most: u16 = switch (opening.role) {
                .requests => shm_process.slots_max,
                .worker => protocol.worker_processes_max,
            };
            var map = shm_process.RegionMap.open(opening.name, slots_most) catch |err| {
                return refuse(message, "kissly core: the shared memory /dev/shm/{s}: {s}", .{
                    opening.name,
                    switch (err) {
                        error.ShmOpenFailed => "it cannot be opened: no server made it, or " ++
                            "the server that did has ended",
                        error.NotTheSameRegion => "it was made again while it was opened: " ++
                            "another server started on its name",
                        error.RegionTooSmall => "it is shorter than its header says",
                        error.FrameMaxNotOurs => "its slots are not the size this build's " ++
                            "are: the server and this library are of two versions; build " ++
                            "the project again",
                        error.SlotCountInvalid => "it has no slots, or more than this " ++
                            "build knows: the server and this library are of two " ++
                            "versions; build the project again",
                        error.MapFailed => "it cannot be mapped",
                    },
                });
            };
            if (Plant.planted(.fork_unchecked)) {
                posix.madvise(map.reserved.ptr, map.reserved.len, posix.MADV.DOFORK) catch
                    unreachable;
            }
            const socket: posix.fd_t = if (opening.sock) |path| socket: {
                break :socket socket_connect(path, opening.sock_wait_ms) catch |err| {
                    map.close();
                    switch (err) {
                        error.NotAccepted => return refuse(message, "kissly core: the " ++
                            "server did not take a connection to its socket {s} in {d} ms: " ++
                            "it is stopped, or is not the one that started this process", .{
                            path, opening.sock_wait_ms,
                        }),
                        else => return refuse(message, "kissly core: the server's socket " ++
                            "{s} cannot be connected to: the server has ended, or is not " ++
                            "the one that started this process", .{path}),
                    }
                };
            } else -1;

            const cpus = posix.sched_getaffinity(0) catch null;
            instance.* = .{};
            instance.processor_one = if (cpus) |set| posix.CPU_COUNT(set) == 1 else false;
            instance.map = map;
            instance.socket = socket;
            instance.role = opening.role;
            instance.process = opening.process;
            stdx.copy_disjoint(.inexact, u8, &instance.name.bytes, opening.name);
            instance.name.len = @intCast(opening.name.len);
            instance.name.state = .set;
            instance.core = Core.init(map.slots, opening.process);
            instance.worked_ns.store(monotonic_ns(), .monotonic);
            // With no socket there is no READY to say: ready at once.
            instance.state.store(if (socket == -1) .ready else .opened, .release);
            return .ok;
        }

        /// Give the core's place back: the region out of the map, the
        /// socket closed. The caller's promise: no call is running on the
        /// core, on any thread, and none starts. What the core holds is
        /// not finished: the server gives those CALLs up as it does a
        /// process's that ended.
        pub fn close(given: ?*Instance) callconv(.c) Status {
            alive();
            const instance = instance_of(given) orelse return .invalid;
            if (places_busy.swap(true, .acquire)) return .busy;
            defer places_busy.store(false, .release);

            if (instance.state.load(.monotonic) == .closed) return .out_of_order;
            instance.state.store(.closed, .release);
            instance.map.close();
            if (instance.socket != -1) {
                // Closed already is the adapter's doing, and by now the
                // number may be another descriptor of the process's.
                if (std.os.linux.E.init(std.os.linux.close(instance.socket)) == .BADF) {
                    @panic(panic_socket);
                }
            }
            instance.socket = -1;
            return .ok;
        }

        /// Say READY to the server, once, after the handlers loaded.
        pub fn ready(given: ?*Instance, options: ?*const ReadyOptions) callconv(.c) Status {
            alive();
            const instance = instance_of(given) orelse return .invalid;
            const handlers = options orelse return .invalid;
            switch (instance.state.load(.acquire)) {
                .closed, .ready => return .out_of_order,
                .ended => return .ended,
                .opened => {},
            }
            assert(instance.socket != -1);
            var frame: [message_header_size + protocol.ready_frame_size]u8 = undefined;
            const payload = frame[message_header_size..];
            protocol.build_ready_frame(
                payload,
                handlers.registry_checksum,
                instance.process,
                std.mem.readInt(u128, &handlers.handlers_fingerprint, .big),
                std.mem.readInt(u128, &handlers.build_digest, .big),
                instance.role,
            );
            std.mem.writeInt(u32, frame[0..4], protocol.ready_frame_size, .big);
            const crc = shm_layout.crc_frame(protocol.ready_frame_size, payload);
            std.mem.writeInt(u32, frame[4..8], crc, .little);
            var sent: usize = 0;
            // A frame of 56 bytes into a socket's empty buffer: one send,
            // and never more than its bytes.
            while (sent < frame.len) {
                const flags = posix.MSG.NOSIGNAL;
                sent += posix.sendto(instance.socket, frame[sent..], flags, null, 0) catch {
                    instance.state.store(.ended, .release);
                    return .ended;
                };
            }
            instance.state.store(.ready, .release);
            return .ok;
        }

        /// Make a frame of the adapter's buffer: the core copies a CALL or
        /// a QUERY's answer into it, and keeps how much of it an earlier
        /// frame may have left, so that what the adapter reads after a
        /// frame's end is zeros and never the frame before. The buffer is
        /// the adapter's to keep where it is until the core is closed.
        pub fn frame_open(
            given: ?*Instance,
            bytes: ?[*]u8,
            size: u32,
            out: ?*?*FrameSlot,
        ) callconv(.c) Status {
            alive();
            const instance = instance_of(given) orelse return .invalid;
            const pointer = bytes orelse return .invalid;
            const result = out orelse return .invalid;
            if (size < protocol.frame_max) return .invalid;
            if (!opened(instance)) return .out_of_order;
            if (instance.frames_busy.swap(true, .acquire)) return .busy;
            defer instance.frames_busy.store(false, .release);

            const count = instance.frames_count.load(.monotonic);
            if (count == frames_max) return .invalid;
            const first = @intFromPtr(pointer);
            const end = std.math.add(usize, first, size) catch return .invalid;
            for (instance.frames[0..count]) |*other| {
                // Two frames over the same bytes: each would clear, and
                // not clear, by what the other left.
                const other_first = @intFromPtr(other.frame.bytes.ptr);
                const other_end = other_first + other.frame.bytes.len;
                if (first < other_end and other_first < end) return .invalid;
            }
            const made = &instance.frames[count];
            // Whatever the buffer holds, all of it may be left over.
            made.* = .{ .frame = shm_process.Frame.init(pointer[0..size]) };
            instance.frames_count.store(count + 1, .release);
            result.* = made;
            return .ok;
        }

        /// The frame a caller's pointer names, for this call alone
        /// (`frame_release`), or why not.
        fn frame_claim(instance: *Instance, given: ?*FrameSlot) union(enum) {
            frame: *FrameSlot,
            refused: Status,
        } {
            const address = @intFromPtr(given orelse return .{ .refused = .invalid });
            const base = @intFromPtr(&instance.frames);
            if (address < base) return .{ .refused = .invalid };
            const offset = address - base;
            if (offset % @sizeOf(FrameSlot) != 0) return .{ .refused = .invalid };
            const count = instance.frames_count.load(.acquire);
            if (offset / @sizeOf(FrameSlot) >= count) return .{ .refused = .invalid };
            const frame = given.?;
            if (frame.busy.swap(true, .acquire)) return .{ .refused = .busy };
            return .{ .frame = frame };
        }

        fn frame_release(frame: *FrameSlot) void {
            assert(frame.busy.load(.monotonic));
            frame.busy.store(false, .release);
        }

        /// The first CALL that is this process's to run, copied into
        /// `frame`. It makes no system call when it finds one, and none
        /// to look at the socket ever: the waits are where a process
        /// learns that the server ended.
        pub fn take(
            given: ?*Instance,
            frame: ?*FrameSlot,
            out: ?*Call,
        ) callconv(.c) Status {
            alive();
            const instance = instance_of(given) orelse return .invalid;
            const call_out = out orelse return .invalid;
            switch (instance.state.load(.acquire)) {
                .closed, .opened => return .out_of_order,
                .ended => return .ended,
                .ready => {},
            }
            const buffer = switch (frame_claim(instance, frame)) {
                .frame => |claimed| claimed,
                .refused => |status| return status,
            };
            defer frame_release(buffer);

            switch (instance.core.take(&buffer.frame)) {
                .busy => return .busy,
                .none => {
                    call_out.* = std.mem.zeroes(Call);
                    call_out.idle_ms = idle_now(instance);
                    // A load and a store, not one step: takes are one at a
                    // time, and this is every look of a process that waits.
                    if (instance.round_served.load(.monotonic)) {
                        instance.round_served.store(false, .monotonic);
                    } else {
                        look_empty(instance);
                    }
                    return .none;
                },
                .call => |call| {
                    // A worker process looks once for a run, and every
                    // look of its that finds none is an empty one.
                    if (instance.role == .requests) {
                        instance.round_served.store(true, .monotonic);
                    }
                    _ = instance.held.fetchAdd(1, .monotonic);
                    instance.worked_ns.store(monotonic_ns(), .monotonic);
                    const base = @intFromPtr(call.frame.ptr);
                    call_out.* = .{
                        .ticket = @intFromEnum(call.ticket),
                        .request_id = call.request_id,
                        .assignment = call.assignment,
                        .frame_len = @intCast(call.frame.len),
                        .name_offset = @intCast(@intFromPtr(call.name.ptr) - base),
                        .name_len = @intCast(call.name.len),
                        .args_offset = @intCast(@intFromPtr(call.args.ptr) - base),
                        .idle_ms = 0,
                        .slot = call.ticket.slot(),
                    };
                    return .ok;
                },
            }
        }

        /// The wait before the next look (`idle_ms`), as of now.
        fn idle_now(instance: *const Instance) u32 {
            const idle_for_ns = monotonic_ns() -| instance.worked_ns.load(.monotonic);
            const running = instance.held.load(.monotonic) != 0;
            return idle_ms(instance.role, running, idle_for_ns / std.time.ns_per_ms);
        }

        /// A look found nothing. On one processor what it looked for
        /// cannot come while this process runs: give the processor up.
        fn look_empty(instance: *Instance) void {
            if (!instance.processor_one) return;
            _ = std.os.linux.sched_yield();
            _ = instance.yields.fetchAdd(1, .monotonic);
        }

        /// Finish the CALL of `ticket` with `answer`, the adapter's
        /// bytes, read during this call only; none is "finished with
        /// nothing".
        pub fn finish(
            given: ?*Instance,
            ticket: u64,
            answer: ?[*]const u8,
            answer_len: u32,
        ) callconv(.c) Status {
            alive();
            const instance = instance_of(given) orelse return .invalid;
            if (answer == null and answer_len != 0) return .invalid;
            if (!opened(instance)) return .out_of_order;
            const bytes: []const u8 = if (answer) |pointer| pointer[0..answer_len] else &.{};
            const finished = instance.core.finish(@enumFromInt(ticket), bytes);
            switch (finished) {
                .ok, .too_long, .not_this_call => {
                    // The ticket is dead, whichever.
                    const held = instance.held.fetchSub(1, .seq_cst);
                    // The last answer of a process that leaves is stored:
                    // only now may the server learn of the end.
                    if (held == 1 and instance.core.leaving.load(.seq_cst)) {
                        socket_shut(instance);
                    }
                    instance.worked_ns.store(monotonic_ns(), .monotonic);
                },
                .not_held, .query_stands => {},
            }
            return switch (finished) {
                .ok => .ok,
                .not_held => .not_held,
                .query_stands => .query_stands,
                .too_long => .too_long,
                .not_this_call => .not_this_call,
            };
        }

        pub fn stopped(given: ?*Instance, ticket: u64) callconv(.c) Status {
            alive();
            const instance = instance_of(given) orelse return .invalid;
            if (!opened(instance)) return .out_of_order;
            return switch (instance.core.stopped(@enumFromInt(ticket))) {
                .ok => .ok,
                .stopped => .stopped,
                .not_held => .not_held,
            };
        }

        pub fn query(
            given: ?*Instance,
            ticket: u64,
            bytes: ?[*]const u8,
            bytes_len: u32,
        ) callconv(.c) Status {
            alive();
            const instance = instance_of(given) orelse return .invalid;
            const pointer = bytes orelse return .invalid;
            if (!opened(instance)) return .out_of_order;
            // A request's CALL has no QUERY: the server reads no `turn`
            // in the request region.
            if (instance.role != .worker) return .out_of_order;
            return switch (instance.core.query(@enumFromInt(ticket), pointer[0..bytes_len])) {
                .ok => .ok,
                .stopped => .stopped,
                .not_held => .not_held,
                .query_stands => .query_stands,
                .queries_spent => .queries_spent,
                .too_long => .too_long,
                .not_this_call => .not_this_call,
            };
        }

        pub fn reply(
            given: ?*Instance,
            ticket: u64,
            frame: ?*FrameSlot,
            reply_len: ?*u32,
        ) callconv(.c) Status {
            alive();
            const instance = instance_of(given) orelse return .invalid;
            const len_out = reply_len orelse return .invalid;
            if (!opened(instance)) return .out_of_order;
            if (instance.role != .worker) return .out_of_order;
            const buffer = switch (frame_claim(instance, frame)) {
                .frame => |claimed| claimed,
                .refused => |status| return status,
            };
            defer frame_release(buffer);

            switch (instance.core.reply(@enumFromInt(ticket), &buffer.frame)) {
                .answer => |answer| {
                    len_out.* = @intCast(answer.len);
                    return .ok;
                },
                .waiting => {
                    look_empty(instance);
                    return .waiting;
                },
                .stopped => return .stopped,
                .broken => return .broken,
                .not_held => return .not_held,
                .no_query => return .no_query,
            }
        }

        pub fn collected(given: ?*Instance, ticket: u64) callconv(.c) Status {
            alive();
            const instance = instance_of(given) orelse return .invalid;
            if (!opened(instance)) return .out_of_order;
            return switch (instance.core.collected(@enumFromInt(ticket))) {
                .ok => .ok,
                .waiting => .waiting,
                .not_held => .not_held,
            };
        }

        /// Sleep at most `ms` milliseconds, or until the server's socket
        /// has something to say; the only thing it says today is that it
        /// closed. With 0 it looks at the socket and does not sleep. A
        /// core with no socket only sleeps. A signal ends the sleep: the
        /// caller looks again and waits again, and a process whose timer
        /// is shorter than its wait still returns.
        pub fn wait(given: ?*Instance, ms: u32) callconv(.c) Status {
            alive();
            const instance = instance_of(given) orelse return .invalid;
            if (ms > wait_ms_max) return .invalid;
            switch (instance.state.load(.acquire)) {
                .closed, .opened => return .out_of_order,
                .ended => return .ended,
                .ready => {},
            }
            // A lost wake: asleep long past what was asked.
            const overlong = Plant.planted(.wait_overlong) and ms != 0;
            const timeout_ms: u32 = if (overlong) 3_600_000 else ms;
            if (instance.socket == -1) {
                // One sleep, which a signal ends early, as it ends a
                // wait on the socket.
                const time: std.os.linux.timespec = .{
                    .sec = timeout_ms / 1000,
                    .nsec = (timeout_ms % 1000) * std.time.ns_per_ms,
                };
                if (timeout_ms != 0) _ = std.os.linux.nanosleep(&time, null);
                return .ok;
            }
            return socket_look(instance, timeout_ms);
        }

        /// For an adapter that sleeps in its own event loop: whether to
        /// sleep, and how long at most, by the rule `take` gives its
        /// `idle_ms` by. It looks at the socket once and never sleeps.
        pub fn wait_arm(given: ?*Instance, ms: ?*u32) callconv(.c) Status {
            alive();
            const instance = instance_of(given) orelse return .invalid;
            const ms_out = ms orelse return .invalid;
            switch (instance.state.load(.acquire)) {
                .closed, .opened => return .out_of_order,
                .ended => return .ended,
                .ready => {},
            }
            if (instance.socket != -1 and socket_look(instance, 0) == .ended) return .ended;
            ms_out.* = idle_now(instance);
            return if (ms_out.* == 0) .ok else .waiting;
        }

        /// Say the process is leaving, before its last answer is stored.
        /// That answer says so itself (`response_last`, stored before
        /// `done`): the server learns in one look what the run came to and
        /// that the process is to be given no other. The server's socket is
        /// shut down once nothing is held, at once or at the last finish,
        /// never before: a server that read the close first would end the
        /// run as one whose process died, and kill the process before it
        /// could say why. The core is ended: nothing more is taken. What it
        /// holds is still finished by its ticket.
        pub fn leave(given: ?*Instance) callconv(.c) Status {
            alive();
            const instance = instance_of(given) orelse return .invalid;
            switch (instance.state.load(.acquire)) {
                .closed, .opened => return .out_of_order,
                // The server closed first: it gives this process nothing.
                .ended => return .ended,
                .ready => {},
            }
            if (instance.socket == -1) return .out_of_order;
            instance.core.leave();
            instance.state.store(.ended, .release);
            // Pair: `finish`, which on another thread may store the last
            // answer now. One of the two sees the other, or both do, and a
            // second shutdown changes nothing.
            if (instance.held.load(.seq_cst) == 0) socket_shut(instance);
            return .ok;
        }

        /// End the connection both ways. The descriptor stays open.
        fn socket_shut(instance: *Instance) void {
            assert(instance.socket != -1);
            const shut = std.os.linux.shutdown(instance.socket, std.os.linux.SHUT.RDWR);
            switch (std.os.linux.E.init(shut)) {
                // Not connected: the server's end went already.
                .SUCCESS, .NOTCONN => {},
                .BADF, .NOTSOCK => @panic(panic_socket),
                else => {},
            }
        }

        /// The descriptor an adapter's event loop sleeps on: the
        /// server's socket.
        pub fn wait_descriptor(given: ?*Instance, descriptor: ?*c_int) callconv(.c) Status {
            alive();
            const instance = instance_of(given) orelse return .invalid;
            const out = descriptor orelse return .invalid;
            switch (instance.state.load(.acquire)) {
                .closed, .opened => return .out_of_order,
                .ready, .ended => {},
            }
            if (instance.socket == -1) return .out_of_order;
            out.* = instance.socket;
            return .ok;
        }

        pub fn info_read(given: ?*Instance, out: ?*Info) callconv(.c) Status {
            alive();
            const instance = instance_of(given) orelse return .invalid;
            const info = out orelse return .invalid;
            if (!opened(instance)) return .out_of_order;
            info.* = .{
                .region_size = instance.map.memory.len,
                .process = instance.process,
                .slot_count = @intCast(instance.map.slots.len),
                .role = @intFromEnum(instance.role),
            };
            return .ok;
        }

        pub fn counters_read(given: ?*Instance, out: ?*Counters) callconv(.c) Status {
            alive();
            const instance = instance_of(given) orelse return .invalid;
            const counters = out orelse return .invalid;
            if (!opened(instance)) return .out_of_order;
            counters.* = .{ .yields = instance.yields.load(.monotonic) };
            return .ok;
        }

        /// Wait at most `timeout_ms` for the socket to say something:
        /// `ok`, or `ended` when it closed.
        fn socket_look(instance: *Instance, timeout_ms: u32) Status {
            assert(instance.socket != -1);
            const linux = std.os.linux;
            var fds = [_]posix.pollfd{
                .{ .fd = instance.socket, .events = posix.POLL.IN, .revents = 0 },
            };
            // The system call, once. `std.posix.poll` calls it again with
            // the whole time when a signal interrupts it: under a timer
            // signal shorter than the wait it never returns.
            // The call's own answer is read, not the C library's `errno`,
            // which `std.posix.errno` reads in a program that links one.
            const polled = linux.poll(&fds, fds.len, @intCast(timeout_ms));
            switch (linux.E.init(polled)) {
                .SUCCESS => {},
                // A signal, or no memory for the kernel's table: nothing
                // was learned of the socket, and the caller looks again.
                else => return .ok,
            }
            if (polled == 0) return .ok;
            if (fds[0].revents & posix.POLL.NVAL != 0) @panic(panic_socket);
            var discard: [64]u8 = undefined;
            const flags = posix.MSG.DONTWAIT;
            const received = linux.recvfrom(fds[0].fd, &discard, discard.len, flags, null, null);
            switch (linux.E.init(received)) {
                // The server sends a process nothing on this socket
                // today; what it sent is read and dropped, so that the
                // next wait does not return at once for it.
                .SUCCESS => if (received != 0) return .ok,
                // Nothing to read after all is not an end.
                .AGAIN, .INTR => return .ok,
                .BADF, .NOTSOCK => @panic(panic_socket),
                else => {},
            }
            instance.state.store(.ended, .release);
            return .ended;
        }

        fn opened(instance: *const Instance) bool {
            return instance.state.load(.acquire) != .closed;
        }

        fn refuse(message: Message, comptime fmt: []const u8, args: anytype) Status {
            const bytes = message.bytes orelse return .refused;
            if (message.size == 0) return .refused;
            const buffer = bytes[0..message.size];
            // What does not fit is cut: the words end with a 0 always.
            var stream = std.io.fixedBufferStream(buffer[0 .. buffer.len - 1]);
            stream.writer().print(fmt, args) catch {};
            buffer[stream.pos] = 0;
            return .refused;
        }

        /// Export the library's functions under their C names.
        pub fn exports() void {
            // The core's checks of the shared words are assertions: the
            // library is never built without them.
            if (builtin.mode != .ReleaseSafe and builtin.mode != .Debug) {
                @compileError("the core is built with its checks: ReleaseSafe");
            }
            inline for (exported) |name| {
                @export(&@field(@This(), name), .{ .name = "sidecar_" ++ name });
            }
        }
    };
}

/// Every function of the library, by its name after `sidecar_`: what is
/// exported, and what the header has to declare.
pub const exported = [_][]const u8{
    "about_read",      "open",      "open_region",   "close",   "ready",
    "frame_open",      "take",      "finish",        "stopped", "query",
    "reply",           "collected", "leave",         "wait",    "wait_arm",
    "wait_descriptor", "info_read", "counters_read",
};

/// The longest name of a region: what the server writes in SHM, under
/// 64 bytes (`shm_bus.zig`), and the worker region's suffix.
const region_name_max = 64 + workers_suffix.len;

/// `[len: u32 BE][crc: u32 LE]` before a frame on the socket
/// (`dte/message_bus.zig`).
const message_header_size = 8;

/// Connect to the server's socket, waiting at most `wait_ms` for a place
/// in the listener's queue. A connect that blocks has no end when the
/// queue is full and the server does not accept, so the socket does not
/// block: a full queue is told at once, and tried again a millisecond
/// later until the time is over. It stays so afterwards, which nothing
/// sees: READY is one send into an empty buffer, and every receive is a
/// look (`socket_look`).
fn socket_connect(path: []const u8, wait_ms: u32) !posix.fd_t {
    var address: posix.sockaddr.un = .{ .family = posix.AF.UNIX, .path = undefined };
    if (path.len == 0 or path.len >= address.path.len) return error.PathInvalid;
    @memset(&address.path, 0);
    stdx.copy_disjoint(.exact, u8, address.path[0..path.len], path);
    const flags = posix.SOCK.STREAM | posix.SOCK.CLOEXEC | posix.SOCK.NONBLOCK;
    const fd = try posix.socket(posix.AF.UNIX, flags, 0);
    errdefer posix.close(fd);

    const start_ns = monotonic_ns();
    const wait_ns = @as(u64, wait_ms) * std.time.ns_per_ms;
    while (true) {
        if (posix.connect(fd, @ptrCast(&address), @sizeOf(posix.sockaddr.un))) |_| {
            return fd;
        } else |err| switch (err) {
            error.WouldBlock => {},
            else => return err,
        }
        if (monotonic_ns() -| start_ns >= wait_ns) return error.NotAccepted;
        posix.nanosleep(0, std.time.ns_per_ms);
    }
}

/// The core found its socket closed under it, or no socket any more: the
/// adapter closed the descriptor it was given to poll.
const panic_socket = "the server's socket was closed in this process: the descriptor of " ++
    "sidecar_wait_descriptor is the core's, to poll and never to close";

fn monotonic_ns() u64 {
    const now = posix.clock_gettime(.MONOTONIC) catch unreachable;
    return @as(u64, @intCast(now.sec)) * std.time.ns_per_s + @as(u64, @intCast(now.nsec));
}

/// The library as shipped.
pub const Library = LibraryType(shm_process.Unplanted);

/// When the core stops the process (the server broke rule H: a slot
/// taken from this process before it finished), it says one line and
/// aborts. No stack is walked: the process is some language's runtime,
/// and the line names what happened.
pub fn panic_line(message: []const u8, _: ?usize) noreturn {
    _ = posix.write(2, "kissly core: ") catch 0;
    _ = posix.write(2, message) catch 0;
    _ = posix.write(2, "\n") catch 0;
    posix.abort();
}

pub const panic = std.debug.FullPanic(panic_line);

comptime {
    if (!builtin.is_test and @import("root") == @This()) Library.exports();
}

// =====================================================================
// The header
// =====================================================================

const header_functions =
    \\/* What this library is. Call it before an open and compare with the
    \\   numbers the adapter was generated for. */
    \\void sidecar_about_read(sidecar_about *out);
    \\
    \\/* A sidecar's start: find the region and the socket the server gave
    \\   this process (its environment: SHM, SOCK, FRAMEWORK_ROLE,
    \\   FRAMEWORK_PROCESS), map the region, connect. Before the handlers and
    \\   their libraries load. Then sidecar_ready. The connect waits at most
    \\   five seconds for a server that does not accept, and is then REFUSED.
    \\   OK; REFUSED, the words in options->message; OUT_OF_ORDER: this process
    \\   has a core for that region and process id; BUSY; INVALID. */
    \\sidecar_status sidecar_open(const sidecar_options *options, sidecar_core **out);
    \\
    \\/* For an adapter that keeps the server's socket itself: map the region
    \\   it names, as the process and role it says. The adapter then owns the
    \\   socket: it connects, says READY, and learns that the server ended.
    \\   This core has no socket: sidecar_take is allowed at once,
    \\   sidecar_ready and sidecar_wait_descriptor answer OUT_OF_ORDER,
    \\   sidecar_wait only sleeps and nothing answers ENDED.
    \\   OK; REFUSED, the words in options->message; OUT_OF_ORDER: this process
    \\   has a core for that region and process id (two ids on one region are
    \\   two cores); BUSY; INVALID. */
    \\sidecar_status sidecar_open_region(const sidecar_region_options *options,
    \\                                 sidecar_core **out);
    \\
    \\/* Give a core's place back: its region out of the map, its socket
    \\   closed, its frames gone. The caller promises that no call is running
    \\   on the core on any thread, and that none starts: nothing checks it,
    \\   and a call that is inside the core while it is closed reads memory
    \\   the close gave back. CALLs it holds are not finished: the server
    \\   gives them up as it does those of a process that ended. The pointer
    \\   is dead: a call with it answers OUT_OF_ORDER until a later open is
    \\   given the same place, and from then on it is that core's pointer. A
    \\   ticket of the closed core is NOT_HELD there. A frame of the closed
    \\   core is not: its pointer is INVALID until the new core has made as
    \\   many frames, and from then on names one of the new core's. Keep no
    \\   frame past the close of its core.
    \\   OK; OUT_OF_ORDER: closed already; BUSY; INVALID. */
    \\sidecar_status sidecar_close(sidecar_core *core);
    \\
    \\/* Say READY to the server. Once, after the handlers loaded.
    \\   OK; ENDED; OUT_OF_ORDER: said already, or the core has no socket;
    \\   INVALID. */
    \\sidecar_status sidecar_ready(sidecar_core *core, const sidecar_ready_options *options);
    \\
    \\/* Make a frame of a buffer of the adapter's, size bytes, at least
    \\   SIDECAR_FRAME_MAX: what sidecar_take and sidecar_reply copy into. The
    \\   core keeps how much of the buffer an earlier frame may have left, so
    \\   after every copy the buffer holds that frame and zeros. The adapter
    \\   only reads the buffer, and keeps it where it is until the core is
    \\   closed. A frame is used by one call at a time, and is never freed:
    \\   keep it and use it again.
    \\   OK; INVALID: a null pointer, a size under SIDECAR_FRAME_MAX, bytes that
    \\   are in a frame of this core already, or SIDECAR_FRAMES_MAX frames
    \\   made; BUSY; OUT_OF_ORDER. */
    \\sidecar_status sidecar_frame_open(sidecar_core *core, uint8_t *bytes, uint32_t size,
    \\                                sidecar_frame **out);
    \\
    \\/* The next CALL of this process's, copied into frame. The owning thread.
    \\   The copy replaces what the frame held, a CALL that is not finished
    \\   too, and the core does not know who still reads it: an adapter whose
    \\   handlers read a CALL in its frame after the next take gives each CALL
    \\   that can be held at once a frame of its own.
    \\   OK, with a ticket: the slot is held until sidecar_finish.
    \\   NONE: out->idle_ms is 0, take again at once (the core bounds that
    \\   itself), or over 0: sleep at most that long, by sidecar_wait or by
    \\   sidecar_wait_arm and the descriptor. The adapter never chooses.
    \\   BUSY: another thread is in sidecar_take, or in a call with this frame.
    \\   ENDED; OUT_OF_ORDER; INVALID. */
    \\sidecar_status sidecar_take(sidecar_core *core, sidecar_frame *frame, sidecar_call *out);
    \\
    \\/* Finish the CALL of ticket with answer, which begins
    \\   [tag][the CALL's request id, 8 bytes big-endian]. answer_len 0 is
    \\   "finished with nothing". Any thread.
    \\   A run whose QUERY stands is finished only after the server stopped
    \\   it: then every finish is OK, with nothing too, whatever stands.
    \\   OK; NOT_HELD: nothing was loaded or stored; QUERY_STANDS: a QUERY
    \\   stands and the run was not stopped, nothing was stored, with nothing
    \\   too, the ticket is good; TOO_LONG, NOT_THIS_CALL: finished with
    \\   nothing, the ticket is dead; OUT_OF_ORDER; INVALID. */
    \\sidecar_status sidecar_finish(sidecar_core *core, uint64_t ticket,
    \\                            const uint8_t *answer, uint32_t answer_len);
    \\
    \\/* Whether the server gave the CALL up. No lock. Any thread.
    \\   OK; STOPPED; NOT_HELD; OUT_OF_ORDER; INVALID. */
    \\sidecar_status sidecar_stopped(sidecar_core *core, uint64_t ticket);
    \\
    \\/* A worker's run asks the database: query begins
    \\   [tag][the CALL's request id][query id, 2 bytes big-endian]. Any thread.
    \\   OK; STOPPED; NOT_HELD; QUERY_STANDS; QUERIES_SPENT; TOO_LONG;
    \\   NOT_THIS_CALL; OUT_OF_ORDER: a process of requests has no QUERY;
    \\   INVALID. Nothing is stored unless OK. */
    \\sidecar_status sidecar_query(sidecar_core *core, uint64_t ticket,
    \\                           const uint8_t *query, uint32_t query_len);
    \\
    \\/* One look for the answer to the QUERY that stands, copied into frame.
    \\   Any thread.
    \\   OK, *reply_len its length; WAITING: not yet, wait by sidecar_wait or by
    \\   sidecar_wait_arm, as after NONE, and look again; STOPPED; BROKEN;
    \\   NOT_HELD; NO_QUERY; BUSY: a call with this frame is running;
    \\   OUT_OF_ORDER: a process of requests has no QUERY; INVALID. */
    \\sidecar_status sidecar_reply(sidecar_core *core, uint64_t ticket, sidecar_frame *frame,
    \\                           uint32_t *reply_len);
    \\
    \\/* Whether the server took back the slot finished under ticket, for the
    \\   ticket finished last in its slot. It loads the slot's assignment and
    \\   nothing else of the region. A worker process whose run was stopped
    \\   finishes, waits for OK here, and exits. Any thread.
    \\   OK; WAITING; NOT_HELD; OUT_OF_ORDER; INVALID. */
    \\sidecar_status sidecar_collected(sidecar_core *core, uint64_t ticket);
    \\
    \\/* Say that this process is leaving, before its last sidecar_finish: the
    \\   answer it then finishes with says it is the last, and the server
    \\   gives the process no CALL after it. A worker process that will exit
    \\   after a run that failed calls this, then sidecar_finish with the
    \\   failure, then exits: without it the server may give it the next run
    \\   in the look that takes the failure, and that run ends with the
    \\   process, not started. The server's socket is shut down once every
    \\   CALL held is finished, and the server may kill the process from then
    \\   on.
    \\   From here on sidecar_take and the waits answer ENDED; the calls that
    \\   take a ticket are as before. The owning thread.
    \\   OK; ENDED: the server closed the socket first; OUT_OF_ORDER: before
    \\   sidecar_ready, or the core has no socket; INVALID. */
    \\sidecar_status sidecar_leave(sidecar_core *core);
    \\
    \\/* Sleep at most ms milliseconds (SIDECAR_WAIT_MS_MAX at most), less when
    \\   the server's socket closes or a signal arrives: a signal ends the
    \\   sleep, with OK. It may return at once. With ms 0 it looks
    \\   at the socket and never blocks. Allowed after sidecar_take answered
    \\   NONE and after sidecar_reply answered WAITING. The owning thread.
    \\   OK: look again; ENDED: the server closed the socket, exit;
    \\   OUT_OF_ORDER: before sidecar_ready; INVALID. */
    \\sidecar_status sidecar_wait(sidecar_core *core, uint32_t ms);
    \\
    \\/* For an adapter that sleeps in its own event loop, in place of
    \\   sidecar_wait: whether to sleep, and how long. It never sleeps itself.
    \\   The owning thread.
    \\   WAITING: sleep at most *ms milliseconds, or until the descriptor of
    \\   sidecar_wait_descriptor is readable, then take or reply again.
    \\   OK: do not sleep, take or reply again now.
    \\   ENDED; OUT_OF_ORDER: before sidecar_ready; INVALID.
    \\   The next sidecar_take, sidecar_reply, sidecar_wait or sidecar_wait_arm
    \\   ends what this call began: there is no call to take it back. */
    \\sidecar_status sidecar_wait_arm(sidecar_core *core, uint32_t *ms);
    \\
    \\/* The descriptor a sleep after sidecar_wait_arm ends on: one for the life
    \\   of the core, readable when the sleep should end. The adapter only
    \\   polls it for reading, and never reads, writes or closes it: the core
    \\   aborts the process, with a line, when it finds the descriptor closed.
    \\   Another thread may poll it while the owning thread is in any call.
    \\   OK; OUT_OF_ORDER: before sidecar_ready, or the core has no socket;
    \\   INVALID. */
    \\sidecar_status sidecar_wait_descriptor(sidecar_core *core, int *descriptor);
    \\
    \\/* What a core can tell of itself. Any thread.
    \\   OK; OUT_OF_ORDER; INVALID. */
    \\sidecar_status sidecar_info_read(sidecar_core *core, sidecar_info *out);
    \\
    \\/* What a core counted since it was opened. Any thread.
    \\   OK; OUT_OF_ORDER; INVALID. */
    \\sidecar_status sidecar_counters_read(sidecar_core *core, sidecar_counters *out);
    \\
;

fn header_type(comptime T: type) []const u8 {
    return switch (T) {
        u8 => "uint8_t",
        u32 => "uint32_t",
        u64 => "uint64_t",
        else => @compileError("no C type for " ++ @typeName(T)),
    };
}

fn header_struct(writer: anytype, comptime T: type, comptime name: []const u8) !void {
    try writer.writeAll("typedef struct {\n");
    inline for (@typeInfo(T).@"struct".fields) |field| {
        switch (@typeInfo(field.type)) {
            .array => |array| try writer.print("  {s} {s}[{d}];\n", .{
                comptime header_type(array.child), field.name, array.len,
            }),
            .optional => |optional| {
                const pointer = @typeInfo(optional.child).pointer;
                // Text ended by a 0 is a C string; the rest are bytes.
                const text = pointer.sentinel_ptr != null;
                try writer.print("  {s} *{s};\n", .{
                    if (text) "const char" else comptime header_type(pointer.child),
                    field.name,
                });
            },
            else => try writer.print("  {s} {s};\n", .{
                comptime header_type(field.type), field.name,
            }),
        }
    }
    try writer.print("}} {s};\n\n", .{name});
}

/// The header, from the types above: the statuses and the structures are
/// read off them, so that a field added here is in the header or the
/// test of the committed file fails.
pub fn header_write(writer: anytype) !void {
    try writer.writeAll(
        \\/* The core under every Kissly sidecar. Written by src/sidecar_core.zig
        \\   (zig build vectors writes it again); do not edit.
        \\
        \\   A process has one core for each region it is a process of
        \\   (SIDECAR_CORES_MAX at most open at once: a test that plays every
        \\   process of one server has that many). The core starts no thread,
        \\   never calls back, and keeps nothing of the caller's once a function
        \\   returns but the buffers given to sidecar_frame_open.
        \\
        \\   Threads. Each core has an owning thread, which opens and closes it
        \\   and calls sidecar_ready, sidecar_take, sidecar_leave, sidecar_wait
        \\   and sidecar_wait_arm. The functions that take a ticket are for any
        \\   thread. No function may be called from a signal handler: the thread
        \\   the signal interrupted may hold a slot's lock. A child made by fork
        \\   never uses a core, its parent's or one it would open: it has its
        \\   parent's memory and not its place with the server, and the core
        \\   aborts such a child at its first call, with a line on standard
        \\   error. A program that wants children with cores forks before its
        \\   first open, or starts each child as a program of its own (exec).
        \\
        \\   Link the library once in a process. Two copies of it (two shared
        \\   objects that each hold the archive) know nothing of each other's
        \\   cores: both open the same region as the same process, and both take
        \\   the same CALL. The archive shows the sidecar_ functions and no
        \\   other name, and takes four from the program's C library: environ,
        \\   getauxval, memcpy and memset. A program with no C library gives
        \\   them itself.
        \\
        \\   A ticket names one CALL of one core, from the sidecar_take that gave
        \\   it to the sidecar_finish that ends it. No number is a ticket twice
        \\   in a process: one that is finished, invented, another core's, or
        \\   kept from a core that was closed reaches nothing, NOT_HELD.
        \\
        \\   Every function returns a status, and stores nothing when it
        \\   refuses. Read it as an int: it is one, its values are sidecar_status,
        \\   and a later library may have one more, which an adapter stops at
        \\   as at any status it does not expect. A language whose enum may hold
        \\   no other value than its own (Rust's) declares the functions to
        \\   return an int. An argument that cannot be right is INVALID. The library
        \\   is built with its checks of the shared memory on: if the server
        \\   breaks the protocol (a slot taken from this process before it
        \\   finished), the core writes one line to standard error and aborts
        \\   the process.
        \\
        \\   An adapter's whole loop over these functions, for requests and for
        \\   workers, is serve.c beside this file. In short:
        \\     sidecar_about_read, sidecar_open, sidecar_frame_open (and one more
        \\     for a worker's replies), the handlers loaded, sidecar_ready; then
        \\     again and again sidecar_take, and with a CALL sidecar_finish, with
        \\     NONE sidecar_wait, with ENDED the process's exit.
        \\     A worker's run, between its take and its finish: for each query
        \\     sidecar_query, then sidecar_reply until it is not WAITING, and
        \\     while it is, sidecar_wait_arm and a sleep. STOPPED: sidecar_finish
        \\     with nothing, sidecar_collected until it is not WAITING, exit. */
        \\#ifndef SIDECAR_CORE_H
        \\#define SIDECAR_CORE_H
        \\
        \\#include <stdint.h>
        \\
        \\#ifdef __cplusplus
        \\extern "C" {
        \\#endif
        \\
        \\typedef struct sidecar_core sidecar_core;
        \\typedef struct sidecar_frame sidecar_frame;
        \\
        \\typedef enum {
        \\
    );
    inline for (@typeInfo(Status).@"enum".fields) |field| {
        var upper: [field.name.len]u8 = undefined;
        _ = std.ascii.upperString(&upper, field.name);
        try writer.print("  SIDECAR_{s} = {d},\n", .{ upper, field.value });
    }
    try writer.writeAll("} sidecar_status;\n\n");
    try writer.print("#define SIDECAR_PROTOCOL {d}\n", .{protocol.protocol_version});
    try writer.print("#define SIDECAR_FRAME_MAX {d}\n", .{protocol.frame_max});
    try writer.print("#define SIDECAR_CORES_MAX {d}\n", .{cores_max});
    try writer.print("#define SIDECAR_FRAMES_MAX {d}\n", .{frames_max});
    try writer.print("#define SIDECAR_WAIT_MS_MAX {d}\n", .{wait_ms_max});
    inline for (@typeInfo(protocol.ProcessRole).@"enum".fields) |field| {
        var upper: [field.name.len]u8 = undefined;
        _ = std.ascii.upperString(&upper, field.name);
        try writer.print("#define SIDECAR_ROLE_{s} {d}\n", .{ upper, field.value });
    }
    try writer.writeAll("\n");
    try header_struct(writer, About, "sidecar_about");
    try writer.writeAll(
        \\/* message: the adapter's buffer for the words of a refusal, ended by
        \\   a 0; none with message_size 0. */
        \\
    );
    try header_struct(writer, Options, "sidecar_options");
    try writer.writeAll(
        \\/* region: the region's name under /dev/shm, ended by a 0 (the worker
        \\   region's with its -workers). process: the id the server knows this
        \\   process by. role: SIDECAR_ROLE_REQUESTS or SIDECAR_ROLE_WORKER. */
        \\
    );
    try header_struct(writer, RegionOptions, "sidecar_region_options");
    try writer.writeAll(
        \\/* What READY says of the handlers; the two arrays big-endian. */
        \\
    );
    try header_struct(writer, ReadyOptions, "sidecar_ready_options");
    try header_struct(writer, Info, "sidecar_info");
    try writer.writeAll(
        \\/* yields: the looks that found nothing and gave the processor up, on
        \\   a machine that gives this process one (sidecar_take NONE,
        \\   sidecar_reply WAITING). A process of requests takes until NONE:
        \\   the NONE that ends a round that took a CALL is not such a look. */
        \\
    );
    try header_struct(writer, Counters, "sidecar_counters");
    try writer.writeAll(
        \\/* A CALL taken: the frame's first frame_len bytes, its name and its
        \\   arguments in it at the offsets. slot and assignment are numbers to
        \\   name the CALL by, as the server's lines do; the ticket alone lets a
        \\   call reach its slot. With NONE, idle_ms and nothing else. */
        \\
    );
    try header_struct(writer, Call, "sidecar_call");
    try writer.writeAll(header_functions);
    try writer.writeAll(
        \\
        \\#ifdef __cplusplus
        \\}
        \\#endif
        \\
        \\#endif
        \\
    );
}

// =====================================================================
// Tests
// =====================================================================

test "vector: the core's C header is the committed one" {
    var out = std.ArrayList(u8).init(std.testing.allocator);
    defer out.deinit();

    try header_write(out.writer());
    try @import("dte/vectors.zig").check("packages/core/sidecar_core.h", .text, out.items);
    // Every function the library exports is one the header declares.
    inline for (exported) |name| {
        try std.testing.expect(@hasDecl(Library, name));
        try std.testing.expect(std.mem.indexOf(u8, out.items, " sidecar_" ++ name ++ "(") != null);
    }
    try std.testing.expectEqual(
        exported.len,
        std.mem.count(u8, out.items, "\nsidecar_status sidecar_") + 1,
    );
}

test "Environment: the four names among others" {
    const entries = [_:null]?[*:0]const u8{
        "PATH=/usr/bin",        "SHM=framework-3000",      "FRAMEWORK_ROLE=worker",
        "SOCKET=no",            "SOCK=/data/site.db.sock", "SHMX=no",
        "FRAMEWORK_PROCESS=18", "EMPTY",                   "",
        "SHM",                  "=SHM=no",
    };
    const environment = try Environment.read(&entries);
    try std.testing.expectEqualStrings("framework-3000", environment.shm.slice());
    try std.testing.expectEqualStrings("/data/site.db.sock", environment.sock.slice());
    try std.testing.expectEqualStrings("worker", environment.role.slice());
    try std.testing.expectEqualStrings("18", environment.process.slice());
}

test "Environment: missing, empty, the longest that fits and one byte more" {
    const entries = [_:null]?[*:0]const u8{
        "LONG=" ++ "x" ** 70_000, "SHM=" ++ "n" ** 64,
        "SOCK=" ++ "s" ** 109,    "FRAMEWORK_ROLE=",
    };
    const environment = try Environment.read(&entries);
    try std.testing.expectEqualStrings("n" ** 64, environment.shm.slice());
    try std.testing.expect(environment.sock.state == .too_long);
    try std.testing.expectEqualStrings("", environment.role.slice());
    try std.testing.expect(environment.process.state == .missing);
}

test "Environment: more entries than it reads" {
    const entries = try std.testing.allocator.allocSentinel(
        ?[*:0]const u8,
        environ_entries_max + 1,
        null,
    );
    defer std.testing.allocator.free(entries);

    @memset(entries, "A=b");
    try std.testing.expectError(error.TooMany, Environment.read(entries));
    entries[environ_entries_max] = null;
    _ = try Environment.read(entries);
}

/// A server's side for the library's tests: a worker region and the
/// socket a process connects to.
const TestServer = struct {
    const Workers = @import("dte/worker_dispatch.zig").WorkerDispatchType(2);
    const paths = @import("dte/testing/paths.zig");

    workers: Workers = .{},
    name_buf: [64]u8 = undefined,
    name_len: usize = 0,
    region_buf: [96]u8 = undefined,
    region_len: usize = 0,
    sock_buf: [paths.path_max]u8 = undefined,
    sock_len: usize = 0,
    listener: posix.fd_t = -1,

    fn create(server: *TestServer, comptime tag: []const u8) !void {
        const pid = std.os.linux.getpid();
        const name_text = "sidecar-core-test-" ++ tag ++ "-{d}";
        const name = try std.fmt.bufPrint(&server.name_buf, name_text, .{pid});
        server.name_len = name.len;
        const region_text = "{s}" ++ workers_suffix;
        const made = try std.fmt.bufPrintZ(&server.region_buf, region_text, .{name});
        server.region_len = made.len;
        try server.workers.create(made);
        const sock = paths.temporary(&server.sock_buf, "sidecar_core_" ++ tag, ".sock");
        server.sock_len = sock.len;
        var address: posix.sockaddr.un = .{ .family = posix.AF.UNIX, .path = undefined };
        @memset(&address.path, 0);
        stdx.copy_disjoint(.exact, u8, address.path[0..sock.len], sock);
        server.listener = try posix.socket(posix.AF.UNIX, posix.SOCK.STREAM, 0);
        try posix.bind(server.listener, @ptrCast(&address), @sizeOf(posix.sockaddr.un));
        try posix.listen(server.listener, 4);
    }

    fn destroy(server: *TestServer) void {
        posix.close(server.listener);
        posix.unlink(server.sock_buf[0..server.sock_len]) catch {};
        server.workers.deinit();
        var path_buf: [128]u8 = undefined;
        const path = std.fmt.bufPrintZ(&path_buf, "/{s}", .{server.region()}) catch unreachable;
        _ = std.c.shm_unlink(path.ptr);
    }

    /// The worker region's name, ended by a 0.
    fn region(server: *const TestServer) [:0]const u8 {
        return server.region_buf[0..server.region_len :0];
    }

    fn environment(server: *const TestServer, process: [:0]const u8) Environment {
        var environment_: Environment = .{};
        var name_z: [65]u8 = undefined;
        stdx.copy_disjoint(.inexact, u8, &name_z, server.name_buf[0..server.name_len]);
        name_z[server.name_len] = 0;
        environment_.shm.put(@ptrCast(&name_z));
        var sock_z: [paths.path_max + 1]u8 = undefined;
        stdx.copy_disjoint(.inexact, u8, &sock_z, server.sock_buf[0..server.sock_len]);
        sock_z[server.sock_len] = 0;
        environment_.sock.put(@ptrCast(&sock_z));
        environment_.role.put("worker");
        environment_.process.put(process);
        return environment_;
    }

    fn dispatch(server: *TestServer, index: u8, process: u64) void {
        const timeout_ticks = @import("dte/constants.zig").worker_timeout_max_ticks;
        const timeout = timeout_ticks;
        server.workers.dispatch(index, "w", "{}", .{ .op = 1, .index = 0 }, process, 1, timeout);
    }

    /// A RESULT that names nothing, for the run in slot `index`.
    fn result(server: *const TestServer, index: u8, buffer: *[16]u8) u32 {
        return shm_process.frame_write(
            buffer,
            @intFromEnum(protocol.CallTag.result),
            server.workers.entries[index].request_id,
            &.{ 0, 0, 0 },
        );
    }
};

const test_message: Library.Message = .{ .bytes = null, .size = 0 };

test "library: open, READY, one processor, a worker process's idle rule, the end" {
    const allocator = std.testing.allocator;
    var server: TestServer = .{};
    try server.create("open");
    defer server.destroy();

    // Opened while this thread may run on one processor only.
    const processors = try posix.sched_getaffinity(0);
    var one = std.mem.zeroes(std.os.linux.cpu_set_t);
    for (processors, &one) |word, *word_one| {
        if (word == 0) continue;
        word_one.* = word & (~word +% 1);
        break;
    }
    try std.os.linux.sched_setaffinity(0, &one);
    var opened: ?*Library.Instance = null;
    const environment = server.environment("7");
    const status = Library.open_environment(test_message, &environment, &opened);
    try std.os.linux.sched_setaffinity(0, &processors);
    try std.testing.expectEqual(Status.ok, status);
    const instance = opened.?;
    defer _ = Library.close(instance);

    try std.testing.expect(instance.processor_one);

    var info: Info = undefined;
    try std.testing.expectEqual(Status.ok, Library.info_read(instance, &info));
    try std.testing.expectEqual(@as(u32, 2), info.slot_count);
    try std.testing.expectEqual(@as(u64, 7), info.process);
    try std.testing.expectEqual(@as(u32, @intFromEnum(protocol.ProcessRole.worker)), info.role);
    try std.testing.expectEqual(@as(u64, @sizeOf(TestServer.Workers.Region)), info.region_size);

    const bytes = try allocator.alloc(u8, 2 * protocol.frame_max);
    defer allocator.free(bytes);

    // Before READY: no take, no wait, no descriptor; a frame, yes.
    var frame: ?*Library.FrameSlot = null;
    var call: Call = undefined;
    var ms: u32 = 77;
    var descriptor: c_int = -7;
    const size = protocol.frame_max;
    try std.testing.expectEqual(Status.ok, Library.frame_open(instance, bytes.ptr, size, &frame));
    try std.testing.expectEqual(Status.out_of_order, Library.take(instance, frame, &call));
    try std.testing.expectEqual(Status.out_of_order, Library.wait(instance, 0));
    try std.testing.expectEqual(Status.out_of_order, Library.wait_arm(instance, &ms));
    try std.testing.expectEqual(
        Status.out_of_order,
        Library.wait_descriptor(instance, &descriptor),
    );
    try std.testing.expectEqual(@as(u32, 77), ms);
    try std.testing.expectEqual(@as(c_int, -7), descriptor);

    const handlers: ReadyOptions = .{
        .registry_checksum = 9,
        .handlers_fingerprint = @splat(1),
        .build_digest = @splat(2),
    };
    try std.testing.expectEqual(Status.ok, Library.ready(instance, &handlers));
    try std.testing.expectEqual(Status.out_of_order, Library.ready(instance, &handlers));
    const accepted = try posix.accept(server.listener, null, null, 0);
    var ready_frame: [message_header_size + protocol.ready_frame_size]u8 = undefined;
    try std.testing.expectEqual(ready_frame.len, try posix.read(accepted, &ready_frame));
    const ready = protocol.parse_ready_frame(ready_frame[message_header_size..]).?;
    try std.testing.expectEqual(@as(u64, 7), ready.process);
    try std.testing.expectEqual(protocol.ProcessRole.worker, ready.role);

    // On one processor a look that finds nothing gives the processor
    // up, a take's and a reply's; on more it does not.
    var counters: Counters = undefined;
    try std.testing.expectEqual(Status.none, Library.take(instance, frame, &call));
    try std.testing.expectEqual(Status.ok, Library.counters_read(instance, &counters));
    try std.testing.expectEqual(@as(u64, 1), counters.yields);

    // With a run on, a millisecond, by take and by wait_arm.
    server.dispatch(0, 7);
    try std.testing.expectEqual(Status.ok, Library.take(instance, frame, &call));
    const ticket = call.ticket;
    try std.testing.expectEqual(@as(u32, 0), call.slot);
    try std.testing.expectEqual(server.workers.entries[0].assignment, call.assignment);
    try std.testing.expectEqualStrings("w", bytes[call.name_offset..][0..call.name_len]);

    // Its QUERY stands: a reply that is not there yet gives the
    // processor up as a take does.
    var query_buf: [32]u8 = undefined;
    const query_len = shm_process.frame_write(
        &query_buf,
        @intFromEnum(protocol.CallTag.query),
        call.request_id,
        &.{ 0, 0, 0, 1, 'x', @intFromEnum(protocol.QueryMode.query_all), 0 },
    );
    var reply_frame: ?*Library.FrameSlot = null;
    var reply_len: u32 = 0;
    try std.testing.expectEqual(
        Status.ok,
        Library.frame_open(instance, bytes.ptr + size, size, &reply_frame),
    );
    try std.testing.expectEqual(Status.ok, Library.query(instance, ticket, &query_buf, query_len));
    try std.testing.expectEqual(
        Status.waiting,
        Library.reply(instance, ticket, reply_frame, &reply_len),
    );
    try std.testing.expectEqual(Status.ok, Library.counters_read(instance, &counters));
    try std.testing.expectEqual(@as(u64, 2), counters.yields);
    instance.processor_one = false;
    try std.testing.expectEqual(
        Status.waiting,
        Library.reply(instance, ticket, reply_frame, &reply_len),
    );
    try std.testing.expectEqual(Status.none, Library.take(instance, frame, &call));
    try std.testing.expectEqual(@as(u32, run_wait_ms), call.idle_ms);
    try std.testing.expectEqual(Status.ok, Library.counters_read(instance, &counters));
    try std.testing.expectEqual(@as(u64, 2), counters.yields);
    try std.testing.expectEqual(Status.waiting, Library.wait_arm(instance, &ms));
    try std.testing.expectEqual(@as(u32, run_wait_ms), ms);

    // The run is stopped: finished with nothing. Then at once for ten
    // milliseconds, and a second after its last run, five.
    const entry = &server.workers.entries[0];
    server.workers.stop(entry, 2, 1);
    try std.testing.expectEqual(Status.stopped, Library.stopped(instance, ticket));
    instance.worked_ns.store(0, .monotonic);
    try std.testing.expectEqual(Status.ok, Library.finish(instance, ticket, null, 0));
    try std.testing.expectEqual(Status.waiting, Library.collected(instance, ticket));
    // The finish is its last work. The rest is by the time since then, as
    // this test says it, and not by how long the test has taken: this
    // process may be kept off its processor for ten milliseconds too.
    try std.testing.expect(instance.worked_ns.load(.monotonic) > 0);
    instance.worked_ns.store(monotonic_ns() + std.time.ns_per_hour, .monotonic);
    try std.testing.expectEqual(Status.ok, Library.wait_arm(instance, &ms));
    try std.testing.expectEqual(@as(u32, 0), ms);
    instance.worked_ns.store(monotonic_ns() - 2 * std.time.ns_per_s, .monotonic);
    try std.testing.expectEqual(Status.none, Library.take(instance, frame, &call));
    try std.testing.expectEqual(@as(u32, idle_long_wait_ms), call.idle_ms);
    try std.testing.expectEqual(Status.waiting, Library.wait_arm(instance, &ms));
    try std.testing.expectEqual(@as(u32, idle_long_wait_ms), ms);

    // The descriptor is the one the server's end closes: not readable
    // now, readable then.
    try std.testing.expectEqual(Status.ok, Library.wait_descriptor(instance, &descriptor));
    var fds = [_]posix.pollfd{.{ .fd = descriptor, .events = posix.POLL.IN, .revents = 0 }};
    try std.testing.expectEqual(@as(usize, 0), try posix.poll(&fds, 0));

    // A wait ends when its time has passed, and says so when the
    // server has closed the socket; from then on every take does.
    try std.testing.expectEqual(Status.ok, Library.wait(instance, 1));
    try std.testing.expectEqual(Status.ok, Library.wait(instance, 0));
    posix.close(accepted);
    try std.testing.expectEqual(@as(usize, 1), try posix.poll(&fds, 1_000));
    try std.testing.expectEqual(Status.ended, Library.wait_arm(instance, &ms));
    try std.testing.expectEqual(Status.ended, Library.wait(instance, wait_ms_max));
    try std.testing.expectEqual(Status.ended, Library.take(instance, frame, &call));
    try std.testing.expectEqual(Status.ended, Library.wait(instance, 0));
    try std.testing.expectEqual(Status.ended, Library.ready(instance, &handlers));
    try std.testing.expectEqual(Status.ok, Library.wait_descriptor(instance, &descriptor));
}

test "library: a process that leaves: its answer says so, and the close comes after it" {
    const allocator = std.testing.allocator;
    var server: TestServer = .{};
    try server.create("leave");
    defer server.destroy();

    var opened: ?*Library.Instance = null;
    const environment = server.environment("7");
    const status = Library.open_environment(test_message, &environment, &opened);
    try std.testing.expectEqual(Status.ok, status);
    const instance = opened.?;
    defer _ = Library.close(instance);

    const bytes = try allocator.alloc(u8, protocol.frame_max);
    defer allocator.free(bytes);

    var frame: ?*Library.FrameSlot = null;
    var call: Call = undefined;
    const size = protocol.frame_max;
    try std.testing.expectEqual(Status.ok, Library.frame_open(instance, bytes.ptr, size, &frame));

    // Not before READY: the server does not know the process yet.
    try std.testing.expectEqual(Status.out_of_order, Library.leave(instance));
    try std.testing.expectEqual(Status.invalid, Library.leave(null));
    const handlers: ReadyOptions = .{
        .registry_checksum = 9,
        .handlers_fingerprint = @splat(1),
        .build_digest = @splat(2),
    };
    try std.testing.expectEqual(Status.ok, Library.ready(instance, &handlers));
    const accepted = try posix.accept(server.listener, null, null, 0);
    defer posix.close(accepted);

    var ready_frame: [message_header_size + protocol.ready_frame_size]u8 = undefined;
    try std.testing.expectEqual(ready_frame.len, try posix.read(accepted, &ready_frame));

    // A run is out to it, and the server's end has nothing to read.
    server.dispatch(0, 7);
    try std.testing.expectEqual(Status.ok, Library.take(instance, frame, &call));
    var fds = [_]posix.pollfd{.{ .fd = accepted, .events = posix.POLL.IN, .revents = 0 }};
    try std.testing.expectEqual(@as(usize, 0), try posix.poll(&fds, 0));

    // It leaves: the core takes nothing more, and the server's end has
    // still nothing to read, as the answer is not stored.
    try std.testing.expectEqual(Status.ok, Library.leave(instance));
    try std.testing.expectEqual(@as(usize, 0), try posix.poll(&fds, 0));
    try std.testing.expectEqual(Status.ended, Library.take(instance, frame, &call));
    try std.testing.expectEqual(Status.ended, Library.wait(instance, 0));
    try std.testing.expectEqual(Status.ended, Library.leave(instance));

    // What it holds is finished by its ticket as before, and the
    // server reads it whole.
    var answer: [protocol.frame_max]u8 = undefined;
    const failure: protocol.Failure = .{ .class = .threw, .place = "", .text = "gone" };
    var payload: [protocol.worker_result_payload_max]u8 = undefined;
    const payload_len = protocol.build_worker_result(&payload, .{ .failed = failure });
    const answer_len = shm_process.frame_write(
        &answer,
        @intFromEnum(protocol.CallTag.result),
        call.request_id,
        payload[0..payload_len],
    );
    try std.testing.expectEqual(
        Status.ok,
        Library.finish(instance, call.ticket, &answer, answer_len),
    );
    const storage: TestEmptyStorage = .{};
    server.workers.poll_completions(&storage, 2);
    const entry = server.workers.take_completed().?;
    try std.testing.expectEqualStrings("gone", entry.result_data_slice());
    try std.testing.expect(entry.owner_leaves);

    // The answer stored, the connection is ended.
    try std.testing.expectEqual(@as(usize, 1), try posix.poll(&fds, 0));
    var rest: [8]u8 = undefined;
    try std.testing.expectEqual(@as(usize, 0), try posix.read(accepted, &rest));
}

test "library: a region opened by name has no socket, and is ready at once" {
    const allocator = std.testing.allocator;
    var server: TestServer = .{};
    try server.create("region");
    defer server.destroy();

    var message: [128]u8 = undefined;
    var options: RegionOptions = .{
        .region = server.region().ptr,
        .process = 11,
        .role = @intFromEnum(protocol.ProcessRole.worker),
        .message_size = message.len,
        .message = &message,
    };
    var opened: ?*Library.Instance = null;

    // What cannot be right is invalid, and names nothing.
    var invalid: [5]RegionOptions = @splat(options);
    invalid[0].region = null;
    invalid[1].process = 0;
    invalid[2].role = 0;
    invalid[3].role = 3;
    invalid[4].role = 258;
    for (&invalid) |*bad| {
        try std.testing.expectEqual(Status.invalid, Library.open_region(bad, &opened));
    }
    var unsaid = options;
    unsaid.message = null;
    try std.testing.expectEqual(Status.invalid, Library.open_region(&unsaid, &opened));
    try std.testing.expectEqual(Status.invalid, Library.open_region(null, &opened));
    try std.testing.expectEqual(Status.invalid, Library.open_region(&options, null));
    // What is not there is refused in words.
    for ([_][*:0]const u8{ "", "no/such", "x" ** 73, "sidecar-core-test-no-such-region" }) |name| {
        var bad = options;
        bad.region = name;
        message[0] = 0;
        try std.testing.expectEqual(Status.refused, Library.open_region(&bad, &opened));
        try std.testing.expect(std.mem.startsWith(u8, &message, "kissly core: "));
        // A path is refused as one, and not looked for.
        const path = std.mem.indexOfScalar(u8, std.mem.span(name), '/') != null;
        const said = std.mem.indexOf(u8, &message, "has a / in it") != null;
        try std.testing.expectEqual(path, said);
    }
    try std.testing.expectEqual(@as(?*Library.Instance, null), opened);

    try std.testing.expectEqual(Status.ok, Library.open_region(&options, &opened));
    const instance = opened.?;
    // The same region and process again is refused; another process of
    // the region is another core.
    var second: ?*Library.Instance = null;
    try std.testing.expectEqual(Status.out_of_order, Library.open_region(&options, &second));
    try std.testing.expectEqual(@as(?*Library.Instance, null), second);
    options.process = 12;
    try std.testing.expectEqual(Status.ok, Library.open_region(&options, &second));
    const other = second.?;
    try std.testing.expect(other != instance);

    const bytes = try allocator.alloc(u8, 2 * protocol.frame_max);
    defer allocator.free(bytes);

    const size = protocol.frame_max;
    var frame: ?*Library.FrameSlot = null;
    var frame_other: ?*Library.FrameSlot = null;
    try std.testing.expectEqual(Status.ok, Library.frame_open(instance, bytes.ptr, size, &frame));
    try std.testing.expectEqual(
        Status.ok,
        Library.frame_open(other, bytes.ptr + size, size, &frame_other),
    );

    // No socket: nothing of it, and a wait is a sleep.
    const handlers = std.mem.zeroes(ReadyOptions);
    var descriptor: c_int = -7;
    var ms: u32 = 0;
    var call: Call = undefined;
    try std.testing.expectEqual(Status.out_of_order, Library.ready(instance, &handlers));
    try std.testing.expectEqual(
        Status.out_of_order,
        Library.wait_descriptor(instance, &descriptor),
    );
    try std.testing.expectEqual(Status.ok, Library.wait(instance, 0));
    try std.testing.expectEqual(Status.ok, Library.wait(instance, 1));
    // By when it worked last, and not by how long this test has taken: a
    // processor given to others for ten milliseconds is a sleep's worth.
    instance.worked_ns.store(monotonic_ns() + std.time.ns_per_hour, .monotonic);
    try std.testing.expectEqual(Status.ok, Library.wait_arm(instance, &ms));
    try std.testing.expectEqual(@as(u32, 0), ms);
    instance.worked_ns.store(monotonic_ns() - idle_after_ms * std.time.ns_per_ms, .monotonic);
    try std.testing.expectEqual(Status.waiting, Library.wait_arm(instance, &ms));

    // Each takes its own process's run, at once, and neither the
    // other's; a ticket is good in its own core only.
    server.dispatch(0, 12);
    server.dispatch(1, 11);
    try std.testing.expectEqual(Status.ok, Library.take(instance, frame, &call));
    const ticket = call.ticket;
    try std.testing.expectEqual(@as(u32, 1), call.slot);
    try std.testing.expectEqual(Status.none, Library.take(instance, frame, &call));
    try std.testing.expectEqual(Status.ok, Library.take(other, frame_other, &call));
    const ticket_other = call.ticket;
    try std.testing.expectEqual(@as(u32, 0), call.slot);
    try std.testing.expectEqual(Status.not_held, Library.stopped(other, ticket));
    try std.testing.expectEqual(Status.not_held, Library.finish(other, ticket, null, 0));
    try std.testing.expectEqual(Status.not_held, Library.finish(instance, ticket_other, null, 0));
    // A frame is its core's.
    try std.testing.expectEqual(Status.invalid, Library.take(other, frame, &call));

    var result: [16]u8 = undefined;
    const result_len = server.result(0, &result);
    try std.testing.expectEqual(
        Status.ok,
        Library.finish(other, ticket_other, &result, result_len),
    );

    // Closed: its pointer answers out of order, twice closed too, and
    // its place is the next open's. The ticket the closed core held is
    // no ticket of the core that has its place, though that core's
    // first CALL is in the same slot.
    try std.testing.expectEqual(Status.ok, Library.close(instance));
    try std.testing.expectEqual(Status.out_of_order, Library.close(instance));
    try std.testing.expectEqual(Status.out_of_order, Library.stopped(instance, ticket));
    try std.testing.expectEqual(Status.out_of_order, Library.take(instance, frame, &call));
    var info: Info = undefined;
    try std.testing.expectEqual(Status.out_of_order, Library.info_read(instance, &info));
    options.process = 11;
    var again: ?*Library.Instance = null;
    try std.testing.expectEqual(Status.ok, Library.open_region(&options, &again));
    try std.testing.expectEqual(instance, again.?);
    try std.testing.expectEqual(Status.invalid, Library.take(instance, frame, &call));
    try std.testing.expectEqual(Status.ok, Library.frame_open(instance, bytes.ptr, size, &frame));
    try std.testing.expectEqual(Status.not_held, Library.stopped(instance, ticket));
    try std.testing.expectEqual(Status.not_held, Library.finish(instance, ticket, null, 0));
    try std.testing.expectEqual(Status.not_held, Library.collected(instance, ticket));

    try std.testing.expectEqual(Status.ok, Library.close(instance));
    try std.testing.expectEqual(Status.ok, Library.close(other));
}

test "library: frames, and pointers that are no core's and no frame's" {
    const allocator = std.testing.allocator;
    var server: TestServer = .{};
    try server.create("frames");
    defer server.destroy();

    var options: RegionOptions = .{
        .region = server.region().ptr,
        .process = 21,
        .role = @intFromEnum(protocol.ProcessRole.requests),
        .message_size = 0,
        .message = null,
    };
    var opened: ?*Library.Instance = null;
    try std.testing.expectEqual(Status.ok, Library.open_region(&options, &opened));
    const instance = opened.?;
    defer _ = Library.close(instance);

    const size = protocol.frame_max;
    const bytes = try allocator.alloc(u8, (frames_max + 1) * size + 1);
    defer allocator.free(bytes);

    var frame: ?*Library.FrameSlot = null;
    var call: Call = undefined;
    var len: u32 = 0;
    // Too small, none, and then every frame a core has.
    try std.testing.expectEqual(
        Status.invalid,
        Library.frame_open(instance, bytes.ptr, size - 1, &frame),
    );
    try std.testing.expectEqual(Status.invalid, Library.frame_open(instance, null, size, &frame));
    try std.testing.expectEqual(
        Status.invalid,
        Library.frame_open(instance, bytes.ptr, size, null),
    );
    try std.testing.expectEqual(@as(?*Library.FrameSlot, null), frame);
    var frames: [frames_max]?*Library.FrameSlot = @splat(null);
    for (&frames, 0..) |*made, index| {
        const at = bytes.ptr + index * size;
        try std.testing.expectEqual(Status.ok, Library.frame_open(instance, at, size, made));
    }
    // One more, and bytes that are a frame's already: by one byte at
    // either end, and the same.
    const past = bytes.ptr + frames_max * size;
    try std.testing.expectEqual(Status.invalid, Library.frame_open(instance, past, size, &frame));
    try std.testing.expectEqual(@as(?*Library.FrameSlot, null), frame);
    instance.frames_count.store(1, .monotonic);
    for ([_]usize{ 0, 1, size - 1 }) |offset| {
        try std.testing.expectEqual(
            Status.invalid,
            Library.frame_open(instance, bytes.ptr + offset, size + 1, &frame),
        );
    }
    try std.testing.expectEqual(
        Status.ok,
        Library.frame_open(instance, bytes.ptr + size, size, &frame),
    );
    try std.testing.expectEqual(frames[1], frame);

    // A frame in use by another call is busy; one not made, one inside
    // another, one of no core are invalid.
    frames[0].?.busy.store(true, .monotonic);
    try std.testing.expectEqual(Status.busy, Library.take(instance, frames[0], &call));
    frames[0].?.busy.store(false, .monotonic);
    try std.testing.expectEqual(Status.none, Library.take(instance, frames[0], &call));
    try std.testing.expectEqual(Status.invalid, Library.take(instance, frames[2], &call));
    const inside: *Library.FrameSlot = @ptrFromInt(@intFromPtr(frames[0].?) + 8);
    try std.testing.expectEqual(Status.invalid, Library.take(instance, inside, &call));
    try std.testing.expectEqual(Status.invalid, Library.take(instance, null, &call));
    try std.testing.expectEqual(Status.invalid, Library.take(instance, frames[0], null));
    const stray: *Library.FrameSlot = @ptrCast(@alignCast(bytes.ptr));
    try std.testing.expectEqual(Status.invalid, Library.take(instance, stray, &call));

    // A core that is none of the library's, by a byte or by far.
    const core_inside: *Library.Instance = @ptrFromInt(@intFromPtr(instance) + 8);
    const core_stray: *Library.Instance = @ptrCast(@alignCast(bytes.ptr));
    const core_past: *Library.Instance = @ptrCast(@as([*]Library.Instance, &Library.instances) +
        cores_max);
    for ([_]?*Library.Instance{ null, core_inside, core_stray, core_past }) |core| {
        try std.testing.expectEqual(Status.invalid, Library.take(core, frames[0], &call));
        try std.testing.expectEqual(Status.invalid, Library.finish(core, 1, null, 0));
        try std.testing.expectEqual(Status.invalid, Library.stopped(core, 1));
        try std.testing.expectEqual(Status.invalid, Library.collected(core, 1));
        try std.testing.expectEqual(Status.invalid, Library.wait(core, 0));
        try std.testing.expectEqual(Status.invalid, Library.wait_arm(core, &len));
        try std.testing.expectEqual(Status.invalid, Library.close(core));
        try std.testing.expectEqual(Status.invalid, Library.frame_open(core, past, size, &frame));
    }
    try std.testing.expectEqual(Status.invalid, Library.wait(instance, wait_ms_max + 1));
    try std.testing.expectEqual(Status.invalid, Library.finish(instance, 1, null, 1));
    try std.testing.expectEqual(Status.invalid, Library.wait_arm(instance, null));
    try std.testing.expectEqual(Status.invalid, Library.info_read(instance, null));
    try std.testing.expectEqual(Status.invalid, Library.counters_read(instance, null));

    // A process of requests has no QUERY.
    try std.testing.expectEqual(Status.out_of_order, Library.query(instance, 1, bytes.ptr, 16));
    try std.testing.expectEqual(Status.out_of_order, Library.reply(instance, 1, frames[0], &len));
}

test "library: every place for a core, one more refused, and a place given back" {
    var server: TestServer = .{};
    try server.create("places");
    defer server.destroy();

    var message: [128]u8 = undefined;
    var options: RegionOptions = .{
        .region = server.region().ptr,
        .process = 0,
        .role = @intFromEnum(protocol.ProcessRole.worker),
        .message_size = message.len,
        .message = &message,
    };
    var cores: [cores_max]?*Library.Instance = @splat(null);
    for (&cores, 1..) |*core, process| {
        options.process = process;
        try std.testing.expectEqual(Status.ok, Library.open_region(&options, core));
    }
    defer for (cores) |core| {
        _ = Library.close(core);
    };

    var more: ?*Library.Instance = null;
    options.process = cores_max + 1;
    try std.testing.expectEqual(Status.refused, Library.open_region(&options, &more));
    try std.testing.expect(std.mem.indexOf(u8, &message, "cores open, the most") != null);
    try std.testing.expectEqual(@as(?*Library.Instance, null), more);
    try std.testing.expectEqual(Status.ok, Library.close(cores[5]));
    try std.testing.expectEqual(Status.ok, Library.open_region(&options, &more));
    try std.testing.expectEqual(cores[5], more);
}

test "library: SHM empty, or a path, is refused in words" {
    var server: TestServer = .{};
    try server.create("names");
    defer server.destroy();

    var message: [256]u8 = undefined;
    const words: Library.Message = .{ .bytes = &message, .size = message.len };
    var opened: ?*Library.Instance = null;
    const Case = struct { shm: [:0]const u8, role: [:0]const u8, says: []const u8 };
    for ([_]Case{
        .{ .shm = "", .role = "requests", .says = "SHM is empty" },
        .{ .shm = "", .role = "worker", .says = "SHM is empty" },
        .{ .shm = "../shm/framework-3000", .role = "requests", .says = "with no / in it" },
        .{ .shm = "/", .role = "worker", .says = "with no / in it" },
    }) |case| {
        var environment = server.environment("41");
        environment.shm = .{};
        environment.shm.put(case.shm);
        environment.role = .{};
        environment.role.put(case.role);
        message[0] = 0;
        try std.testing.expectEqual(
            Status.refused,
            Library.open_environment(words, &environment, &opened),
        );
        try std.testing.expect(std.mem.startsWith(u8, &message, "kissly core: "));
        try std.testing.expect(std.mem.indexOf(u8, &message, case.says) != null);
        try std.testing.expectEqual(@as(?*Library.Instance, null), opened);
    }
}

test "library: an open ends, refused in words, when the server takes no connection" {
    var server: TestServer = .{};
    try server.create("connect");
    defer server.destroy();

    // The listener's queue, filled: the next connection has no place.
    var address: posix.sockaddr.un = .{ .family = posix.AF.UNIX, .path = undefined };
    @memset(&address.path, 0);
    const sock = server.sock_buf[0..server.sock_len];
    stdx.copy_disjoint(.exact, u8, address.path[0..sock.len], sock);
    var queued: [16]posix.fd_t = undefined;
    var queued_count: usize = 0;
    defer for (queued[0..queued_count]) |fd| posix.close(fd);

    const full = while (queued_count < queued.len) {
        const fd = try posix.socket(posix.AF.UNIX, posix.SOCK.STREAM | posix.SOCK.NONBLOCK, 0);
        queued[queued_count] = fd;
        queued_count += 1;
        posix.connect(fd, @ptrCast(&address), @sizeOf(posix.sockaddr.un)) catch |err| {
            switch (err) {
                error.WouldBlock => break true,
                else => return err,
            }
        };
    } else false;
    try std.testing.expect(full);

    var message: [256]u8 = undefined;
    const words: Library.Message = .{ .bytes = &message, .size = message.len };
    var opened: ?*Library.Instance = null;
    const opening: Library.Opening = .{
        .name = server.region(),
        .process = 31,
        .role = .worker,
        .sock = sock,
        .sock_wait_ms = 20,
    };
    try std.testing.expectEqual(Status.refused, Library.open_place(words, &opening, &opened));
    try std.testing.expect(std.mem.indexOf(u8, &message, "did not take a connection") != null);
    try std.testing.expect(std.mem.indexOf(u8, &message, "in 20 ms") != null);
    try std.testing.expectEqual(@as(?*Library.Instance, null), opened);

    // The server takes one: there is a place, and the same open is good.
    posix.close(try posix.accept(server.listener, null, null, 0));
    try std.testing.expectEqual(Status.ok, Library.open_place(words, &opening, &opened));
    try std.testing.expectEqual(Status.ok, Library.close(opened));
}

/// Answers each query with no columns and no rows.
const TestEmptyStorage = struct {
    pub const QueryMode = enum { query, query_all };
    raw_fault: protocol.SqlFault = .sql,

    pub fn raw_error(_: anytype) []const u8 {
        return "the test storage refused it";
    }

    pub fn query_raw_worker(
        _: *const TestEmptyStorage,
        _: []const u8,
        _: []const u8,
        _: u8,
        _: QueryMode,
        out: []u8,
    ) ?[]const u8 {
        @memset(out[0..6], 0);
        return out[0..6];
    }
};

test "library: an answer the server did not write whole is BROKEN; a run's queries are spent" {
    const allocator = std.testing.allocator;
    var server: TestServer = .{};
    try server.create("queries");
    defer server.destroy();

    var options: RegionOptions = .{
        .region = server.region().ptr,
        .process = 51,
        .role = @intFromEnum(protocol.ProcessRole.worker),
        .message_size = 0,
        .message = null,
    };
    var opened: ?*Library.Instance = null;
    try std.testing.expectEqual(Status.ok, Library.open_region(&options, &opened));
    const instance = opened.?;
    defer _ = Library.close(instance);

    const size = protocol.frame_max;
    const bytes = try allocator.alloc(u8, 2 * size);
    defer allocator.free(bytes);

    var frame: ?*Library.FrameSlot = null;
    var reply_frame: ?*Library.FrameSlot = null;
    try std.testing.expectEqual(Status.ok, Library.frame_open(instance, bytes.ptr, size, &frame));
    try std.testing.expectEqual(
        Status.ok,
        Library.frame_open(instance, bytes.ptr + size, size, &reply_frame),
    );
    var call: Call = undefined;
    server.dispatch(0, 51);
    try std.testing.expectEqual(Status.ok, Library.take(instance, frame, &call));
    const ticket = call.ticket;

    // The server says one line of the run that asked too much.
    const log_level = std.testing.log_level;
    std.testing.log_level = .err;
    defer std.testing.log_level = log_level;

    const storage: TestEmptyStorage = .{};
    var query_buf: [32]u8 = undefined;
    var reply_len: u32 = 77;
    const exchanges_max = shm_layout.exchanges_max;
    for (0..exchanges_max) |index| {
        const id: u16 = @intCast(index);
        const query_len = shm_process.frame_write(
            &query_buf,
            @intFromEnum(protocol.CallTag.query),
            call.request_id,
            &.{ @intCast(id >> 8), @truncate(id), 0, 1, 'x', 1, 0 },
        );
        try std.testing.expectEqual(
            Status.ok,
            Library.query(instance, ticket, &query_buf, query_len),
        );
        server.workers.poll_completions(&storage, 1);
        if (index == 0) {
            // The first answer, its query id not the QUERY's (its bytes
            // 9 and 10): refused, nothing said of its length, and no
            // second look.
            server.workers.region.?.slots[0].request[10] ^= 1;
            try std.testing.expectEqual(
                Status.broken,
                Library.reply(instance, ticket, reply_frame, &reply_len),
            );
            try std.testing.expectEqual(@as(u32, 77), reply_len);
            try std.testing.expectEqual(
                Status.no_query,
                Library.reply(instance, ticket, reply_frame, &reply_len),
            );
            continue;
        }
        try std.testing.expectEqual(
            Status.ok,
            Library.reply(instance, ticket, reply_frame, &reply_len),
        );
        try std.testing.expect(reply_len >= protocol.query_result_header_size);
    }
    // Every QUERY a run has was handed over: one more is refused, and
    // the run can still finish.
    try std.testing.expectEqual(
        Status.queries_spent,
        Library.query(instance, ticket, &query_buf, 16),
    );
    try std.testing.expectEqual(Status.ok, Library.finish(instance, ticket, null, 0));
}

test "library: a ticket kept across the server's restart reaches nothing of the new server's" {
    const allocator = std.testing.allocator;
    var server: TestServer = .{};
    try server.create("restart");
    var options: RegionOptions = .{
        .region = server.region().ptr,
        .process = 61,
        .role = @intFromEnum(protocol.ProcessRole.worker),
        .message_size = 0,
        .message = null,
    };
    const size = protocol.frame_max;
    const bytes = try allocator.alloc(u8, 2 * size);
    defer allocator.free(bytes);

    var opened: ?*Library.Instance = null;
    var frame: ?*Library.FrameSlot = null;
    var call: Call = undefined;
    try std.testing.expectEqual(Status.ok, Library.open_region(&options, &opened));
    const instance = opened.?;
    try std.testing.expectEqual(Status.ok, Library.frame_open(instance, bytes.ptr, size, &frame));
    server.dispatch(0, 61);
    try std.testing.expectEqual(Status.ok, Library.take(instance, frame, &call));
    const old = call;

    // The server ends and another starts on the same name: a new region,
    // whose first run has the same slot, assignment and request id.
    server.destroy();
    server = .{};
    try server.create("restart");
    defer server.destroy();

    // The process stays: its core of the old region is still open, and
    // must be closed before the region's name can be opened again.
    var again: ?*Library.Instance = null;
    try std.testing.expectEqual(Status.out_of_order, Library.open_region(&options, &again));
    try std.testing.expectEqual(Status.ok, Library.close(instance));
    try std.testing.expectEqual(Status.ok, Library.open_region(&options, &again));
    try std.testing.expectEqual(instance, again.?);
    defer _ = Library.close(instance);

    try std.testing.expectEqual(Status.ok, Library.frame_open(instance, bytes.ptr, size, &frame));
    server.dispatch(0, 61);
    try std.testing.expectEqual(Status.ok, Library.take(instance, frame, &call));
    try std.testing.expectEqual(old.slot, call.slot);
    try std.testing.expectEqual(old.assignment, call.assignment);
    try std.testing.expectEqual(old.request_id, call.request_id);
    try std.testing.expect(old.ticket != call.ticket);

    // The handler of the old server's run, late, with an answer that
    // names the right request id: every call it can make reaches nothing.
    var result: [16]u8 = undefined;
    const result_len = server.result(0, &result);
    var reply_len: u32 = 0;
    const slot = &server.workers.region.?.slots[0];
    const words = slot.header;
    try std.testing.expectEqual(
        Status.not_held,
        Library.finish(instance, old.ticket, &result, result_len),
    );
    try std.testing.expectEqual(Status.not_held, Library.finish(instance, old.ticket, null, 0));
    try std.testing.expectEqual(Status.not_held, Library.stopped(instance, old.ticket));
    try std.testing.expectEqual(Status.not_held, Library.collected(instance, old.ticket));
    try std.testing.expectEqual(
        Status.not_held,
        Library.query(instance, old.ticket, &result, result_len),
    );
    try std.testing.expectEqual(
        Status.not_held,
        Library.reply(instance, old.ticket, frame, &reply_len),
    );
    try std.testing.expectEqual(words, slot.header);

    // The new run's own finish is the one the server reads.
    try std.testing.expectEqual(
        Status.ok,
        Library.finish(instance, call.ticket, &result, result_len),
    );
    const storage: TestEmptyStorage = .{};
    server.workers.poll_completions(&storage, 1);
    try std.testing.expect(server.workers.take_completed() != null);
}

test "library: a close gives the region and the socket back" {
    const linux = std.os.linux;
    var server: TestServer = .{};
    try server.create("close");
    defer server.destroy();

    var opened: ?*Library.Instance = null;
    const environment = server.environment("81");
    try std.testing.expectEqual(
        Status.ok,
        Library.open_environment(test_message, &environment, &opened),
    );
    const instance = opened.?;
    const accepted = try posix.accept(server.listener, null, null, 0);
    defer posix.close(accepted);

    const region = instance.map.memory;
    const socket = instance.socket;
    // A sync that writes nothing asks only whether the pages are mapped.
    const page = std.heap.pageSize();
    try std.testing.expectEqual(
        linux.E.SUCCESS,
        linux.E.init(linux.msync(region.ptr, page, linux.MSF.ASYNC)),
    );
    const flags = linux.fcntl(socket, posix.F.GETFD, 0);
    try std.testing.expectEqual(linux.E.SUCCESS, linux.E.init(flags));

    try std.testing.expectEqual(Status.ok, Library.close(instance));
    // Nothing is mapped where the region was, the descriptor's number is
    // free, and the server reads the end of the connection: no copy of
    // the socket is left open in the process.
    try std.testing.expectEqual(
        linux.E.NOMEM,
        linux.E.init(linux.msync(region.ptr, page, linux.MSF.ASYNC)),
    );
    const flags_closed = linux.fcntl(socket, posix.F.GETFD, 0);
    try std.testing.expectEqual(linux.E.BADF, linux.E.init(flags_closed));
    var byte: [1]u8 = undefined;
    try std.testing.expectEqual(@as(usize, 0), try posix.read(accepted, &byte));
}

test "library: one process id on two regions is two cores, each with its own tickets" {
    const allocator = std.testing.allocator;
    var servers: [2]TestServer = .{ .{}, .{} };
    try servers[0].create("two-a");
    defer servers[0].destroy();

    try servers[1].create("two-b");
    defer servers[1].destroy();

    const size = protocol.frame_max;
    const bytes = try allocator.alloc(u8, 2 * size);
    defer allocator.free(bytes);

    var cores: [2]?*Library.Instance = .{ null, null };
    var calls: [2]Call = undefined;
    for (&servers, &cores, &calls, 0..) |*server, *core, *call, index| {
        const options: RegionOptions = .{
            .region = server.region().ptr,
            .process = 71,
            .role = @intFromEnum(protocol.ProcessRole.worker),
            .message_size = 0,
            .message = null,
        };
        try std.testing.expectEqual(Status.ok, Library.open_region(&options, core));
        var frame: ?*Library.FrameSlot = null;
        const at = bytes.ptr + index * size;
        try std.testing.expectEqual(Status.ok, Library.frame_open(core.*, at, size, &frame));
        server.dispatch(0, 71);
        try std.testing.expectEqual(Status.ok, Library.take(core.*, frame, call));
    }
    defer for (cores) |core| {
        _ = Library.close(core);
    };

    // Both first in their regions: the same slot, assignment and request
    // id, and two tickets, each good in its own core only.
    try std.testing.expect(cores[0] != cores[1]);
    try std.testing.expectEqual(calls[0].assignment, calls[1].assignment);
    try std.testing.expectEqual(calls[0].request_id, calls[1].request_id);
    try std.testing.expect(calls[0].ticket != calls[1].ticket);
    for (cores, calls, [_]Call{ calls[1], calls[0] }) |core, own, other| {
        try std.testing.expectEqual(Status.not_held, Library.finish(core, other.ticket, null, 0));
        try std.testing.expectEqual(Status.ok, Library.finish(core, own.ticket, null, 0));
    }
}

test process_id_parse {
    try std.testing.expectEqual(@as(?u64, 1), process_id_parse("1"));
    try std.testing.expectEqual(
        @as(?u64, std.math.maxInt(u64)),
        process_id_parse("18446744073709551615"),
    );
    for ([_][]const u8{ "", "0", "01", "-1", "+1", "1 ", "0x10", "18446744073709551616" }) |text| {
        try std.testing.expectEqual(@as(?u64, null), process_id_parse(text));
    }
    try std.testing.expectEqual(@as(?u64, null), process_id_parse("1" ** 21));
}

test idle_ms {
    // A request process: at once for ten milliseconds, then one.
    try std.testing.expectEqual(@as(u32, 0), idle_ms(.requests, false, 0));
    try std.testing.expectEqual(@as(u32, 0), idle_ms(.requests, true, 9));
    try std.testing.expectEqual(@as(u32, 1), idle_ms(.requests, false, 10));
    try std.testing.expectEqual(@as(u32, 1), idle_ms(.requests, true, 100_000));
    // A worker process: one while a run is on, whenever it last worked.
    try std.testing.expectEqual(@as(u32, 1), idle_ms(.worker, true, 0));
    try std.testing.expectEqual(@as(u32, 1), idle_ms(.worker, true, 100_000));
    try std.testing.expectEqual(@as(u32, 0), idle_ms(.worker, false, 9));
    try std.testing.expectEqual(@as(u32, 1), idle_ms(.worker, false, 10));
    try std.testing.expectEqual(@as(u32, 1), idle_ms(.worker, false, 999));
    try std.testing.expectEqual(@as(u32, 5), idle_ms(.worker, false, 1_000));
}
