//! The server's sidecar processes: who may pair, who ended, and whose
//! kill it asks. The part (`SidecarProcessesType`, `Server.processes`)
//! owns that state and decides those three; it is given no server, so
//! it can touch nothing else. What a decision then costs the server, its
//! slots of shared memory and the connection itself, is carried out by
//! the functions after it, which take the server (`Server.Processes`);
//! ending the pipeline slots of a process that went is the pipeline's
//! (`sidecar_on_close` in `server.zig`).
//!
//! The server's owner (main.zig) tells it of each process its
//! supervisor starts and reaps (`supervised_started`,
//! `supervised_reaped`): an id, a role and a process group. A READY is
//! paired only if the process it names is one of those and the kernel
//! puts its connection's peer in that process's group
//! (`sidecar_ready_attested`), so that a kill of the group reaches it;
//! a server whose owner supervises nothing pairs no worker process. A
//! connection given up on (`terminate_sidecar_connection`), a worker
//! process that did not stop its run within the grace
//! (`sidecar_kill_ask`), one whose run did not end cleanly
//! (`worker_process_replace`) and one whose connection closed with no
//! word of the server's (`sidecar_process_closed`) have their kill
//! recorded, by the process's id, once a connection
//! (`sidecar_kill_record`); so has every one at a restart of them all
//! (`sidecars_restart`). The server makes no syscall to kill, and names
//! no pid: its owner takes each kill (`Server.sidecar_kill_take`; `tick`
//! checks that every one was taken), and its supervisor signals that
//! process's group while it has not reaped it
//! (`Supervisor.kill_process`).

const std = @import("std");
const assert = std.debug.assert;
const constants = @import("constants.zig");
const marks = @import("marks.zig");
const protocol = @import("protocol.zig");
// The server's scope: these lines are the server's, wherever they are.
const log = marks.wrap_log(std.log.scoped(.server));

/// A sidecar process the server's owner started and supervises, as it
/// told the server (`supervised_started`): from its start to its reap.
pub const Supervised = struct {
    /// The id it was started with (`FRAMEWORK_PROCESS`), which it says
    /// in READY.
    id: u64,
    role: protocol.ProcessRole,
    /// Its process group: its own pid, which no other process can take
    /// while its supervisor has not reaped it.
    group: std.posix.pid_t,
};

/// The sidecar processes the server's owner supervises, one place for
/// each of the supervisor's (`Supervisor.processes`, by index), and
/// whether it supervises any (`enabled`: `start` of a project with
/// handlers in TypeScript, but with `--sidecar`).
pub fn SupervisedTableType(comptime places_max: u8) type {
    return struct {
        const Table = @This();

        enabled: bool = false,
        places: [places_max]?Supervised = .{@as(?Supervised, null)} ** places_max,

        /// The process with id `id`, if one is started and not reaped.
        pub fn of_id(table: *const Table, id: u64) ?Supervised {
            assert(id != 0);
            for (table.places) |place| {
                const process = place orelse continue;
                if (process.id == id) return process;
            }
            return null;
        }

        pub fn invariants(table: *const Table) void {
            for (table.places, 0..) |place, index| {
                const process = place orelse continue;
                assert(table.enabled);
                assert(process.id != 0);
                assert(process.group > 0);
                for (table.places[index + 1 ..]) |other_place| {
                    const other = other_place orelse continue;
                    assert(other.id != process.id);
                    assert(other.group != process.group);
                }
            }
        }
    };
}

/// Per-sidecar-connection transport state. One channel per sidecar
/// Unix-socket connection; lives in `SidecarProcesses.channels` (a
/// plain fixed-size array). Sidecar dispatch records its binding on
/// `slot.channel`; native dispatch leaves `slot.channel` null.
///
/// `ready` reflects READY-handshake state: set true on a valid READY
/// frame, cleared on close. Sidecar dispatch refuses channels with
/// `ready == false`.
///
/// A channel is not an exclusive resource. One sidecar process polls
/// every SHM slot, so it has as many requests in flight as there are
/// pipeline slots; each of those slots names the same channel. What
/// `slot.channel` records is whose death cancels the request
/// (`sidecar_on_close`), not a lock.
///
/// Design history (recorded so we don't relitigate):
///
/// The slot/channel split (57c5b82) first modelled the channel as a
/// pool resource held by one slot at a time, with an invariant that
/// at most one slot held any channel. With `sidecar_count = 1` that
/// put one request in flight to the sidecar whatever the slot count:
/// 35k req/s became 6k at 64 connections, found only on 2026-12-04
/// because no gate measures the sidecar path. Before the split, slot
/// `i` was pinned to connection `i % sidecar_count`, several slots to
/// a connection; the split kept the pinning out and lost the
/// cardinality with it.
///
/// A parallel busy bitset (`IOPSType`, then the `ClientSessions`
/// shape) was tried and dropped: `slot.channel` already says which
/// slots a channel serves. The slot pool is the single source of
/// truth; the channel array carries only persistent connection state.
///
/// Spreading requests over several sidecar processes needs each
/// process to know which SHM slots are its own, which the protocol
/// does not say yet (`protocol.zig`, READY). Until then the first
/// ready channel carries everything and any other is a standby.
pub const SidecarChannel = struct {
    ready: bool = false,
    /// The sidecar process on this connection, by the id it gave in
    /// READY (the one its supervisor started it with, checked against
    /// the kernel: `sidecar_ready_attested`); 0 while not
    /// ready. A worker is given to a process by this id, the id is what
    /// tells the server which workers a connection that closed took
    /// with it, and its kill is asked by it (`SidecarProcesses.kills`).
    process: u64 = 0,
    /// The code that process answers with, as its READY said; 0 for
    /// unknown. Copied into each record of a CALL it answered
    /// (`server_failures.zig`); kept past the close until the slots
    /// that held the channel are recorded (`sidecar_on_close`).
    handlers_fingerprint: u128 = 0,
    /// What the process runs, as its READY said: requests (handlers,
    /// in a pipeline slot: `ready_channel`), or one worker's run at a
    /// time (`Workers.worker_channels_idle`). Never both: killing a
    /// worker process to stop its run must stop nothing else.
    role: @import("protocol.zig").ProcessRole = .requests,
    /// This connection's process was asked killed (`sidecar_kill_record`),
    /// once, whoever ended the connection: the server, which asks as it
    /// gives up on it (`terminate_sidecar_connection`), or the bus on its
    /// own (`sidecar_on_close`). Never while ready.
    kill_asked: bool = false,
    /// This connection's process was reaped before its close was read
    /// (`supervised_reaped`). The channel stays as it was until
    /// the close, so a CALL may still go to it, and no reap of it is to
    /// come: what it holds then is given back at the close
    /// (`sidecar_reaped_closed`).
    reaped: bool = false,
};

/// What starts a process of a TypeScript project's handlers, in the
/// project's folder, before the name of the shared memory and the
/// socket's path: `node` itself, and no process around it. What it loads
/// is the JavaScript the build made; with the option a stack says the
/// TypeScript's own file and line.
pub const command_typescript = [_][]const u8{
    "node", "--enable-source-maps", sidecar_script_typescript,
};

/// The program it names: the framework's package, which every build
/// writes there (`cli.zig`, `package_dir`).
pub const sidecar_script_typescript = "framework/node/js/bin/framework-sidecar.js";

/// The list of where each write of those handlers is written, in the copy
/// of them that runs (`run_dir_default`, src/annotation_client.zig).
pub const write_places_path = "framework/run/" ++ @import("write_places.zig").file_name;

/// What the kernel says of a connection's peer, read at accept: the
/// process that connected (`IO.peer_pid`) and its group
/// (`IO.peer_group`), null where it names none.
pub const Peer = struct {
    group: ?std.posix.pid_t,
    pid: ?std.posix.pid_t,
};

/// A sidecar process to kill, by the id it paired with, and why: how its
/// supervisor counts its exit (`Supervisor.Process.KillReason`).
pub const SidecarKill = struct {
    process: u64,
    cause: Cause,

    pub const Cause = enum {
        /// Its connection closed with no word of the server's.
        closed,
        /// It broke the protocol, or said that it leaves.
        violation,
        /// A call or a run of it did not end in time.
        late,
        /// Every process is replaced (`sidecars_restart`).
        restart,
    };
};

/// A paired process whose connection closed, for the server to end its
/// work (`sidecar_process_closed`).
pub const Ended = struct {
    process: u64,
    role: protocol.ProcessRole,
    /// It was reaped before its close was read: what it holds is given
    /// back once its work is ended (`Processes.sidecar_reaped_closed`).
    reaped: bool,
    /// Its request slots are to be held, before its work is ended, until
    /// its reap (`Processes.sidecar_process_gone`). False for a worker
    /// process, and for one whose slots are held since its kill.
    slots_hold: bool,
};

/// The server's sidecar processes, as it knows them: which it was told
/// of, which paired, and whose kill it asks. It decides from what it is
/// given, a READY and what the kernel says of its sender, a close, a
/// process given up on, and names what follows; it is given no server,
/// so it ends no slot, holds no shared memory and closes no connection.
/// The server's, `Server.processes`.
pub fn SidecarProcessesType(comptime options: struct {
    /// One channel for each connection of the control socket.
    connections_max: u8,
    /// Of each role, the most that are ready at once.
    requests_max: u8,
    workers_max: u8,
    /// What a READY must state: the checksum of the compiled-in
    /// operations, and the build the server was compiled from.
    registry_checksum: u32,
    build_digest: u128,
}) type {
    comptime assert(options.requests_max > 0);
    comptime assert(options.requests_max + options.workers_max <= options.connections_max);
    return struct {
        const SidecarProcesses = @This();
        pub const connections_max = options.connections_max;

        /// Per-sidecar-connection transport state. Plain fixed-size
        /// array; `channels[i]` corresponds to
        /// `sidecar_bus.connections[i]`. The slots a channel serves
        /// are those whose `slot.channel` points at it. Freshness
        /// invariants are enforced in `server.invariants()` under
        /// `constants.verify`. See the `SidecarChannel` declaration
        /// for the design-journey notes.
        channels: [connections_max]SidecarChannel =
            .{@as(SidecarChannel, .{})} ** connections_max,

        /// The build a READY must state: the one the server was compiled
        /// from, for its whole life; but under `kissly dev`
        /// (`Server.Changes.build_learn`). All that are paired are of it.
        build_digest: u128 = options.build_digest,

        /// The sidecar processes the server gave up on for cause (no
        /// answer in time, an answer that breaks the protocol, a worker
        /// process that did not stop a run: `Processes.sidecar_kill_ask`),
        /// by the id each paired with, indexed by connection. The server
        /// only records them (`terminate_sidecar_connection`): it makes no
        /// syscall to kill, and names no pid. Whoever runs the server
        /// takes them (`sidecar_kill_take`), and its supervisor kills
        /// (main.zig; the simulation's harness, against a simulated OS).
        ///
        /// At most one per connection (`SidecarChannel.kill_asked`): the
        /// server asks as it gives up on one, and a worker process's
        /// close asks if the server had not. Its index is accepted
        /// again only in `tick`, which asserts that every kill was
        /// taken since the last. No worker run is sent while one waits
        /// (`Workers.dispatch_pending_workers`).
        kills: [connections_max]?SidecarKill = .{@as(?SidecarKill, null)} ** connections_max,

        /// The sidecar processes its owner supervises, as it told the
        /// server (`supervised_started`): who may pair
        /// (`sidecar_ready_attested`).
        supervised: SupervisedTableType(connections_max) = .{},

        /// The server's owner supervises its sidecar processes
        /// (main.zig, before the first is started): from now on a
        /// process pairs only if it is one of them
        /// (`sidecar_ready_attested`), and its kill is asked when it is
        /// given up on.
        pub fn supervised_enable(processes: *SidecarProcesses) void {
            assert(!processes.supervised.enabled);
            for (processes.supervised.places) |place| assert(place == null);
            for (&processes.channels) |*channel| assert(!channel.ready);
            processes.supervised.enabled = true;
        }

        /// The supervisor started `process`, its `index`th: told before
        /// the server runs again (`supervision.zig`).
        pub fn supervised_started(
            processes: *SidecarProcesses,
            index: u8,
            process: Supervised,
        ) void {
            assert(processes.supervised.enabled);
            assert(index < connections_max);
            assert(processes.supervised.places[index] == null);
            assert(process.id != 0);
            assert(process.group > 0);
            // A new id: no channel names it (a channel's process is one
            // the table held when it paired, and ids are not given
            // twice by a supervisor that remembers each place's last).
            for (&processes.channels) |*channel| assert(channel.process != process.id);
            processes.supervised.places[index] = process;
            processes.supervised.invariants();
        }

        /// The supervisor reaped its `index`th process: it is forgotten,
        /// and a channel paired with it marked (`SidecarChannel.reaped`).
        /// Its id, for the server to give back what it held.
        fn supervised_reaped(processes: *SidecarProcesses, index: u8) u64 {
            assert(processes.supervised.enabled);
            assert(index < connections_max);
            const process = processes.supervised.places[index].?;
            processes.supervised.places[index] = null;
            var channels: u8 = 0;
            for (&processes.channels) |*channel| {
                if (channel.process != process.id) continue;
                assert(!channel.reaped);
                channel.reaped = true;
                channels += 1;
            }
            // Pair: a process pairs on one connection (`sidecar_ready_attested`).
            assert(channels <= 1);
            return process.id;
        }

        /// The READY on `connection_index` is of this protocol version:
        /// pair its process, or say why not. `not_child` is a refusal no
        /// restart of the process changes (`sidecar_ready_child`).
        fn sidecar_ready_take(
            processes: *SidecarProcesses,
            connection_index: u8,
            ready: protocol.ReadyPayload,
            peer: Peer,
        ) enum { paired, refused, not_child } {
            if (processes.sidecar_ready_refused(connection_index, ready, peer)) return .refused;
            if (!processes.sidecar_ready_child(connection_index, ready, peer)) return .not_child;
            processes.channels[connection_index] = .{
                .ready = true,
                .process = ready.process,
                .handlers_fingerprint = ready.handlers_fingerprint,
                .role = ready.role,
            };
            assert(processes.channels[connection_index].ready);
            // Pair with `sidecar_ready_attested`: a process its
            // supervisor started, from that process's group.
            if (processes.supervised.enabled) {
                const process = processes.supervised.of_id(ready.process).?;
                assert(process.group == peer.group.?);
                assert(process.group == peer.pid.?);
            }
            return .paired;
        }

        /// Whether a READY of this protocol version is refused, having said why
        /// in the log: another registry, another build, a process id that is
        /// none or taken, a process the server did not start or could not
        /// kill (`sidecar_ready_attested`), or one more process
        /// than its role may have.
        fn sidecar_ready_refused(
            processes: *const SidecarProcesses,
            connection_index: u8,
            ready: protocol.ReadyPayload,
            peer: Peer,
        ) bool {
            assert(connection_index < connections_max);
            assert(!processes.channels[connection_index].ready);
            assert(ready.version == protocol.protocol_version);
            // Operations cross the wire as numbers. A sidecar numbered
            // from another registry would have every one misread, so it
            // must never be marked ready. Warn, not err: the server keeps
            // running and recovers as soon as a matching sidecar pairs.
            if (ready.registry_checksum != options.registry_checksum) {
                log.mark.warn("sidecar: operation registry mismatch on slot {d}: " ++
                    "this binary was built with registry checksum 0x{x:0>8}, " ++
                    "the sidecar with 0x{x:0>8}. Refusing to pair; requests " ++
                    "are answered that nothing was applied. Rebuild the project " ++
                    "against this binary.", .{
                    connection_index,
                    options.registry_checksum,
                    ready.registry_checksum,
                });
                return true;
            }
            // The same operations, another build: the routes, the queries the
            // server runs itself, the prefetch names or the functions bound may
            // differ, and nothing later would say so.
            if (ready.build_digest != processes.build_digest) {
                log.mark.warn("sidecar: build mismatch on slot {d}: this server is of " ++
                    "build {x:0>32}, the sidecar's generated table of build {x:0>32}. " ++
                    "Refusing to pair; requests are answered that nothing was " ++
                    "applied. Build the project again (kissly build) and start " ++
                    "the server it builds.", .{
                    connection_index,
                    processes.build_digest,
                    ready.build_digest,
                });
                return true;
            }
            // The id is how the server tells its sidecar processes
            // apart. One that is no id, or another's, would have two
            // processes answer to one name.
            if (!processes.sidecar_process_distinct(ready.process)) {
                log.mark.warn("sidecar: slot {d} gave the process id 0x{x}, which is none " ++
                    "or another sidecar's. Refusing to pair", .{
                    connection_index,
                    ready.process,
                });
                return true;
            }
            if (!processes.sidecar_ready_attested(connection_index, ready, peer)) return true;
            // Each role has its own connections: a process past its
            // role's most would take one the other role is owed.
            const role_max: u8 = switch (ready.role) {
                .requests => options.requests_max,
                .worker => options.workers_max,
            };
            if (processes.sidecar_role_ready_count(ready.role) >= role_max) {
                log.mark.warn("sidecar: slot {d}: a {s} process, and {d} are ready already, " ++
                    "the most. Refusing to pair", .{
                    connection_index,
                    @tagName(ready.role),
                    role_max,
                });
                return true;
            }
            return false;
        }

        /// How many ready processes have `role`.
        fn sidecar_role_ready_count(
            processes: *const SidecarProcesses,
            role: @FieldType(SidecarChannel, "role"),
        ) u8 {
            var count: u8 = 0;
            for (&processes.channels) |*channel| {
                if (channel.ready and channel.role == role) count += 1;
            }
            assert(count <= connections_max);
            return count;
        }

        fn sidecar_process_distinct(processes: *const SidecarProcesses, process: u64) bool {
            if (process == 0) return false;
            for (&processes.channels) |*channel| {
                if (channel.process == process) return false;
            }
            return true;
        }

        /// Whether the READY on `connection_index` may pair, having said
        /// why not in the log. A server that supervises its processes
        /// pairs only one it started and has not reaped, by the id the
        /// READY gives, with that process's role, and only from a
        /// connection whose peer the kernel puts in that process's group
        /// (`IO.peer_group`, read at accept). The group's number is that
        /// process's own until its supervisor reaps it, and the server
        /// forgets the process before then (`supervised_reaped`): a peer
        /// read in it runs in it, and the kill of the group reaches it.
        /// What the id alone cannot prove (every process a sidecar starts
        /// inherits it), the group does; what the group alone cannot
        /// tell (which of the supervisor's processes it is), the id does.
        /// Refused: an id never given or reaped, a role that is not the
        /// process's, a peer in another group (one that left its group,
        /// one in another pid namespace: `docker run`), or one the
        /// kernel names no group for.
        ///
        /// A server that supervises nothing (`--sidecar` without `--`)
        /// pairs a request process unchecked, and kills none: whoever
        /// started it ends it. It pairs no worker process: the close of
        /// one frees its run's slot, which is right only for a process
        /// that is gone, and only a kill could make it so (I7, I8).
        fn sidecar_ready_attested(
            processes: *const SidecarProcesses,
            connection_index: u8,
            ready: protocol.ReadyPayload,
            peer: Peer,
        ) bool {
            assert(connection_index < connections_max);
            assert(ready.process != 0);
            if (!processes.supervised.enabled) {
                switch (ready.role) {
                    .requests => return true,
                    .worker => {
                        log.mark.warn("sidecar: slot {d}: a worker process, and this server " ++
                            "started no sidecar process (--sidecar without --): one it " ++
                            "could not kill if a run of it did not stop. Refusing to pair", .{
                            connection_index,
                        });
                        return false;
                    },
                }
            }
            const process = processes.supervised.of_id(ready.process) orelse {
                log.mark.warn("sidecar: slot {d} gave the process id 0x{x}, which is no " ++
                    "process this server started and runs. Refusing to pair", .{
                    connection_index,
                    ready.process,
                });
                return false;
            };
            if (process.role != ready.role) {
                log.mark.warn("sidecar: slot {d}: process 0x{x} says it is a {s} process, and " ++
                    "it was started as a {s} process. Refusing to pair", .{
                    connection_index,
                    ready.process,
                    @tagName(ready.role),
                    @tagName(process.role),
                });
                return false;
            }
            const peer_group = peer.group orelse {
                log.mark.warn("sidecar: slot {d}: the kernel gave no process group for its " ++
                    "connection: a process the server could not kill. Refusing to pair", .{
                    connection_index,
                });
                return false;
            };
            if (peer_group != process.group) {
                log.mark.warn("sidecar: slot {d}: process 0x{x} connected from process group " ++
                    "{d}, and the process with that id runs in group {d}: a kill of it would " ++
                    "not reach this one. Refusing to pair", .{
                    connection_index,
                    ready.process,
                    peer_group,
                    process.group,
                });
                return false;
            }
            return true;
        }

        /// Contract clause P9: the READY on `connection_index`, which
        /// `sidecar_ready_attested` let through, comes from the process
        /// the supervisor started itself, and not from one that process
        /// started. The peer's pid, as the kernel recorded it at the
        /// connect (`IO.peer_pid`), must be the child's: `group`, the
        /// pid `fork` returned, which no other process can have while
        /// the child is not reaped, and the server forgets the child
        /// before then (`supervised_reaped`). The reap is the server's
        /// one proof that a process runs no more, and it proves the
        /// death of the child alone: a wrapper's child (`sh -c` that
        /// forks, `npx`) would map the region and still run when the
        /// wrapper is reaped. A server that supervises nothing has no
        /// child to compare with.
        ///
        /// Not caught: a process that forks after it connected, before
        /// or after its READY, and leaves the mapping to its child.
        /// Linux records the connecting process, macOS the last to use
        /// the socket, so the two may answer differently for it; either
        /// way it is a wrong adapter, which P9 forbids and nothing here
        /// can see.
        fn sidecar_ready_child(
            processes: *const SidecarProcesses,
            connection_index: u8,
            ready: protocol.ReadyPayload,
            peer: Peer,
        ) bool {
            assert(connection_index < connections_max);
            if (!processes.supervised.enabled) return true;
            // Pair: `sidecar_ready_attested` found it, from its group.
            const process = processes.supervised.of_id(ready.process).?;
            assert(peer.group.? == process.group);
            // A group is read from a pid: none without one.
            const peer_pid = peer.pid.?;
            if (peer_pid == process.group) return true;
            log.mark.err("sidecar: slot {d}: process 0x{x} connected as pid {d}, and the " ++
                "process this server started with that id is pid {d}: a process it started " ++
                "holds the connection. The handler process must be the process the server " ++
                "starts, with nothing around it: the `node` of the PATH is a program or a " ++
                "script that starts another one. Put Node.js's own `node` first in the PATH " ++
                "(`node -p process.execPath` says where it is). The server stops", .{
                connection_index,
                ready.process,
                peer_pid,
                process.group,
            });
            return false;
        }

        /// The connection of the process on `connection_index`, paired,
        /// has closed, and the close is about to end what was out to it:
        /// a worker's run (`Workers.workers_of_ended_process`), a
        /// request's CALL (the cancels in `sidecar_on_close`). Its slots
        /// of shared memory are given to no one else until its reap
        /// (`sidecar_process_gone`, `WorkerDispatch.end_lost`): a process
        /// whose function still runs would read and write them. And a
        /// process that is not reaped holds them for as long as it runs,
        /// so its kill is asked here, which bounds that by a SIGKILL and
        /// a reap, if the server did not ask it as it ended the
        /// connection itself (`terminate_sidecar_connection`). Any other
        /// close is: one the bus made on its own (a frame it could not
        /// read: `crc_error`, `oversized`, `empty`, `buffer_full`), a socket
        /// error, or the end of the socket, which the SDK closes only as
        /// it exits, but which proves nothing of a process that stays
        /// (another process holding its socket, a function that closed
        /// it). The kill is taken before the server runs again
        /// (main.zig), and no worker's run is sent until it is
        /// (`Workers.dispatch_pending_workers`). A server that
        /// supervises nothing kills nothing: a request process's slots
        /// are quarantined then.
        ///
        /// What ended, for the server to end its work, or null for a
        /// connection that never paired, which had none. The channel is
        /// free from here on, but for the fingerprint
        /// (`sidecar_close_end`).
        pub fn sidecar_process_closed(processes: *SidecarProcesses, connection_index: u8) ?Ended {
            assert(connection_index < connections_max);
            const channel = &processes.channels[connection_index];
            // Not ready, no process; its fingerprint kept until the
            // slots that held it are recorded, as answered by that code.
            defer channel.* = .{ .handlers_fingerprint = channel.handlers_fingerprint };

            if (channel.process == 0) {
                assert(!channel.reaped);
                assert(!channel.kill_asked);
                return null;
            }
            return .{
                .process = channel.process,
                .role = channel.role,
                .reaped = channel.reaped,
                .slots_hold = processes.sidecar_closed_kill(connection_index),
            };
        }

        /// The slots that held the closed channel are recorded.
        pub fn sidecar_close_end(processes: *SidecarProcesses, connection_index: u8) void {
            const channel = &processes.channels[connection_index];
            assert(channel.process == 0);
            channel.handlers_fingerprint = 0;
        }

        /// Ask the kill of the process whose connection closed, unless
        /// it was asked, or this server kills none. Whether its request
        /// slots are to be held from now (`Ended.slots_hold`).
        fn sidecar_closed_kill(processes: *SidecarProcesses, connection_index: u8) bool {
            const channel = &processes.channels[connection_index];
            assert(channel.process != 0);
            if (!processes.supervised.enabled) {
                // Pair: a worker process is paired only by a server that
                // supervises it (`sidecar_ready_attested`).
                assert(channel.role == .requests);
                assert(!channel.kill_asked);
                return true;
            }
            if (channel.kill_asked) {
                // Pair: the server gave up on it, and it is not ready.
                assert(!channel.ready);
                return false;
            }
            log.mark.info("sidecar: {s} process 0x{x} on slot {d}: its connection closed " ++
                "with no word of the server's: it is killed, so that nothing of its work " ++
                "runs on", .{ @tagName(channel.role), channel.process, connection_index });
            return processes.sidecar_kill_record(connection_index, .closed);
        }

        /// Record the kill of the process on `connection_index`, by the
        /// id it paired with, for whoever runs the server to take
        /// (`sidecar_kill_take`). Once per connection (`kill_asked`).
        /// True for a request process, whose slots are to be held from
        /// now until its reap.
        fn sidecar_kill_record(
            processes: *SidecarProcesses,
            connection_index: u8,
            cause: SidecarKill.Cause,
        ) bool {
            assert(connection_index < connections_max);
            assert(processes.supervised.enabled);
            const channel = &processes.channels[connection_index];
            assert(!channel.kill_asked);
            assert(channel.process != 0);
            // Pair with `tick`: a kill of the connection that held this
            // index before was taken before the index was accepted again.
            assert(processes.kills[connection_index] == null);
            processes.kills[connection_index] = .{ .process = channel.process, .cause = cause };
            channel.kill_asked = true;
            return channel.role == .requests;
        }

        /// `Server.sidecar_kill_waits`.
        pub fn sidecar_kill_waits(processes: *const SidecarProcesses) bool {
            for (processes.kills) |kill| {
                if (kill != null) return true;
            }
            return false;
        }

        /// `Server.sidecar_kill_take`.
        pub fn sidecar_kill_take(processes: *SidecarProcesses) ?SidecarKill {
            for (&processes.kills) |*kill| {
                const taken = kill.* orelse continue;
                assert(taken.process != 0);
                assert(processes.supervised.enabled);
                kill.* = null;
                return taken;
            }
            return null;
        }

        /// The server gives up on the process of a connection
        /// (`terminate_sidecar_connection`): it is not ready from now
        /// on, and its kill is asked, if it was not. Whether its request
        /// slots are to be held from now until its reap.
        fn sidecar_give_up(
            processes: *SidecarProcesses,
            connection_index: u8,
            cause: SidecarKill.Cause,
        ) bool {
            assert(connection_index < connections_max);
            const channel = &processes.channels[connection_index];
            defer channel.ready = false;

            // Asked once for a connection. One the bus is terminating on
            // its own (a frame it could not read) is asked here too: it
            // still has its process, which the close forgets.
            if (channel.kill_asked or channel.process == 0) return false;
            if (processes.supervised.enabled) {
                return processes.sidecar_kill_record(connection_index, cause);
            }
            // Pair: a worker process is paired only by a server
            // that supervises it (`sidecar_ready_attested`).
            assert(channel.role == .requests);
            log.mark.warn("sidecar: connection {d} is given up on; this server did " ++
                "not start its process, so none is killed", .{connection_index});
            return false;
        }

        /// The connection whose paired process is `process`, if any.
        pub fn channel_of_process(processes: *const SidecarProcesses, process: u64) ?u8 {
            assert(process != 0);
            for (&processes.channels, 0..) |*channel, index| {
                if (channel.process == process) return @intCast(index);
            }
            return null;
        }

        /// The sidecar bus connection a channel belongs to: channel i
        /// is connection i (`sidecar_on_close`, READY). Not the slot's
        /// index: any slot can name any channel.
        pub fn channel_index(
            processes: *const SidecarProcesses,
            channel: *const SidecarChannel,
        ) u8 {
            const base = @intFromPtr(&processes.channels[0]);
            const addr = @intFromPtr(channel);
            const offset = addr - base;
            assert(offset % @sizeOf(SidecarChannel) == 0); // aligned to channel boundary
            const idx = offset / @sizeOf(SidecarChannel);
            assert(idx < connections_max);
            return @intCast(idx);
        }

        pub fn invariants(processes: *const SidecarProcesses) void {
            processes.supervised.invariants();
            for (&processes.channels) |*channel| {
                // A process given up on is not given work.
                if (channel.kill_asked) assert(!channel.ready);
                // A worker process is paired only by a server that
                // supervises it (`sidecar_ready_attested`).
                if (channel.role == .worker and channel.process != 0) {
                    assert(processes.supervised.enabled);
                }
                if (channel.kill_asked) assert(processes.supervised.enabled);
            }
        }
    };
}

pub fn ServerProcessesType(comptime Server: type) type {
    return struct {
        const Workers = Server.Workers;
        const sidecar_connections_max =
            @FieldType(Server, "processes").connections_max;

        /// One tick of a server that was started and whose tables are
        /// not the project's yet: it pairs the processes of its handlers,
        /// and does nothing else. Its owner (main.zig) ticks it so until
        /// one is ready, and applies the migrations only then: a start
        /// whose handlers do not load has changed no table
        /// (`docs/internal/decision-start-order.md`). No caller is
        /// accepted, no worker and no cron started, and the storage is
        /// not asked anything: its statements are made after the
        /// migrations. The first `tick` goes on from this one's count,
        /// which is what the supervisor's waits and the crons' are
        /// counted in.
        pub fn start_tick(server: *Server) void {
            assert(server.sidecar_bus_wired);
            assert(!server.accepting);
            assert(server.stop == null);
            // As `tick`: what it queues is the kernel's when it ends.
            defer server.io.submit_queued();
            // Pair with `sidecar_kill_take`, as in `tick`.
            assert(!server.processes.sidecar_kill_waits());
            // Nothing was dispatched: no slot is in use.
            if (constants.verify) {
                for (server.pipeline_slots) |*slot| assert(slot.stage == .idle);
            }
            server.tick_count +%= 1;
            server.shm_bus.ticks_set(server.tick_count);
            server.time.tick();
            server.cron_schedule.advance(server.tick_count);
            server.sidecar_bus.tick_connections();
            server.sidecar_bus.tick_accept();
        }

        /// The supervisor reaped its `index`th process, having killed its
        /// group: told before the server runs again, so that no READY is
        /// checked against a group whose number may be another's now. A
        /// channel paired with it stays until its close is read: the
        /// kill the server asks for it then signals nothing
        /// (`Supervisor.kill_process`), as its group was killed already.
        ///
        /// The reap proves the process ran nothing more (it is the one
        /// that maps the regions: P9, `sidecar_ready_child`), so what it
        /// held in shared memory, a request slot or a worker's run, is
        /// given back now, or as soon as the server stops waiting on it
        /// (`ShmBus.process_reaped`, `WorkerDispatch.process_reaped`).
        ///
        /// A channel paired with it stays ready until its close is read,
        /// so a CALL may still go to it (a request routed to it, a
        /// worker's run, the second round trip of a request whose first
        /// it answered): it is marked (`SidecarChannel.reaped`), and
        /// what was given it after the reap is given back at the close
        /// (`sidecar_reaped_closed`).
        pub fn supervised_reaped(server: *Server, index: u8) void {
            const process = server.processes.supervised_reaped(index);
            server.shm_bus.process_reaped(process);
            server.worker_dispatch.process_reaped(process);
        }

        /// The connection `connection_index` has closed, or is about to be
        /// ended for what none of these answers did (a CALL past its limit,
        /// a restart): the answers its process stored whole (`done = g`)
        /// are taken, as the next look would have taken them, before the
        /// rest of its work is ended. What a taken answer wakes goes to
        /// another process: this one is not ready from here on. A request
        /// whose next step is a second CALL is ended with the rest.
        pub fn sidecar_answers_take(server: *Server, connection_index: u8) void {
            const channel = &server.processes.channels[connection_index];
            channel.ready = false;
            if (channel.process == 0) return;
            for (server.pipeline_slots, 0..) |*slot, index| {
                if (slot.channel != channel) continue;
                switch (slot.stage) {
                    .handle_pending, .route_prefetch_pending => {},
                    else => continue,
                }
                server.shm_bus.check_response(@intCast(index));
            }
        }

        /// The connection of `process`, reaped before its close was read
        /// (`supervised_reaped`), has closed: what was given it since its
        /// reap, a request's CALL or a worker's run, ended with the close
        /// and held for it (`sidecar_process_gone`, `WorkerDispatch.end_lost`),
        /// is given back now. The reap proved it gone, and no other is
        /// to come.
        pub fn sidecar_reaped_closed(server: *Server, process: u64) void {
            assert(server.processes.supervised.enabled);
            assert(process != 0);
            server.shm_bus.process_reaped(process);
            server.worker_dispatch.process_reaped(process);
        }

        /// READY handshake for one connection. Each connection validates
        /// independently. Every refusal is an operating error (a sidecar
        /// that does not belong to this binary), so it is handled: the
        /// channel stays not ready, the connection is terminated, and
        /// requests get the failure page (nothing applied) until a
        /// matching sidecar pairs.
        pub fn sidecar_on_ready_frame(
            server: *Server,
            connection_index: u8,
            frame: []const u8,
        ) void {
            assert(connection_index < sidecar_connections_max);
            assert(!server.processes.channels[connection_index].ready);

            const ready = protocol.parse_ready_frame(frame) orelse {
                log.warn(
                    "sidecar: invalid READY frame on slot {d}, terminating",
                    .{connection_index},
                );
                server.sidecar_bus.terminate_connection(connection_index);
                return;
            };
            if (ready.version != protocol.protocol_version) {
                log.mark.warn("sidecar: version mismatch: expected {d}, got {d}", .{
                    protocol.protocol_version, ready.version,
                });
                server.sidecar_bus.terminate_connection(connection_index);
                return;
            }
            Server.Changes.build_learn(server);
            const connection = &server.sidecar_bus.connections[connection_index];
            const peer: Peer = .{ .group = connection.peer_group, .pid = connection.peer_pid };
            switch (server.processes.sidecar_ready_take(connection_index, ready, peer)) {
                .paired => {},
                .refused => {
                    server.sidecar_bus.terminate_connection(connection_index);
                    return;
                },
                // Not a transient: the launch line wraps the process, and
                // every process it starts would be refused the same way.
                .not_child => {
                    stop_ask(server, .sidecar_not_child);
                    server.sidecar_bus.terminate_connection(connection_index);
                    return;
                },
            }
            assert(server.processes.channels[connection_index].ready);
            // A worker process is idle until given a run: it holds no
            // entry from a process that had its id before (ids are
            // distinct among the ready, and a close frees its entries).
            if (ready.role == .worker) assert(server.worker_dispatch.idle(ready.process));
            // Other code may record what the old could not.
            if (ready.role == .requests) {
                Workers.held_release(server, ready.handlers_fingerprint);
                server.live.streams.handlers_paired(ready.handlers_fingerprint);
            }
            log.debug("sidecar: slot {d} ready (role={s}, version={d}, registry=0x{x:0>8}, " ++
                "process=0x{x}, build={x:0>32}, handlers={x:0>32})", .{
                connection_index,
                @tagName(ready.role),
                ready.version,
                ready.registry_checksum,
                ready.process,
                ready.build_digest,
                ready.handlers_fingerprint,
            });
        }

        /// The server cannot go on serving correctly, for `reason`, which
        /// was said where it was found: it stops (`Server.stop`). The
        /// first reason is kept.
        pub fn stop_ask(server: *Server, reason: Server.Stop) void {
            if (server.stop == null) server.stop = reason;
            assert(server.stop != null);
        }

        /// The request process `process` is gone: its connection ended,
        /// or its kill was asked. Each request slot whose CALL is out to
        /// it is held until it is reaped (`ShmBus.process_gone`). A
        /// server that supervises nothing sees no reap: such a slot is
        /// quarantined, never given out again while it runs
        /// (`slots_quarantined`).
        pub fn sidecar_process_gone(server: *Server, process: u64) void {
            assert(process != 0);
            slots_quarantined(server, process, server.shm_bus.process_gone(process));
        }

        /// The RESULT just read from request slot `slot_index` broke the
        /// protocol: the server gives up on `process`, which wrote it
        /// (`terminate_sidecar_connection`). The slot, which the read
        /// gave back (`ShmBus.check_response` frees it before the
        /// server judges the answer), is held for it again until its
        /// reap (`ShmBus.answer_hold`): a process that wrote one answer
        /// it should not have may write the slot again, and a CALL given
        /// it would be read by it. Before any waiting request is given
        /// the slot.
        pub fn sidecar_answer_violated(server: *Server, slot_index: u8, process: u64) void {
            assert(process != 0);
            server.shm_bus.answer_hold(slot_index, process);
            var held = ShmSlots.initEmpty();
            held.set(slot_index);
            slots_quarantined(server, process, held);
        }

        /// A set of request slots of shared memory.
        const ShmSlots = @FieldType(Server, "shm_bus").Slots;

        /// The slots `held` were held just now for `process`. A server
        /// that supervises nothing sees no reap: each is quarantined,
        /// never given out again while it runs, and said once. When no
        /// slot is left, the server stops: one with no slot serves
        /// nothing, and stopping is the bounded and visible form of that.
        fn slots_quarantined(server: *Server, process: u64, held: ShmSlots) void {
            if (server.processes.supervised.enabled or held.count() == 0) return;
            const bus = &server.shm_bus;
            const slots_count = @FieldType(Server, "shm_bus").slot_count;
            const quarantined = bus.slots_gone_count();
            assert(quarantined >= held.count());
            var slots = held.iterator(.{});
            while (slots.next()) |index| {
                assert(bus.owners[index] == process);
                assert(bus.owner_states[index] == .gone);
                log.mark.warn("sidecar: request slot {d} is quarantined: its CALL was out " ++
                    "to process 0x{x}, which is gone, and this server did not start it " ++
                    "(--sidecar), so it cannot see it end. The slot is not " ++
                    "used again while this server runs ({d} of {d} quarantined). Start " ++
                    "the server without --sidecar, and it starts its own processes and " ++
                    "has the slots back when one ends", .{
                    index, process, quarantined, slots_count,
                });
            }
            if (quarantined < slots_count) return;
            log.mark.err("sidecar: every request slot is quarantined ({d}): the server " ++
                "has none to serve with. The server stops", .{slots_count});
            stop_ask(server, .slots_quarantined);
        }

        /// How many of the slots (one index for a pipeline slot and its
        /// bus slot) are `channel`'s: a request bound to it (its pipeline
        /// slot not idle, whether or not a CALL is out now), or a bus
        /// slot its process holds (`ShmBus.owners`). Both, counted once:
        /// a request between its round trips (its prefetch answered, its
        /// handle not yet sent, for the length of one dispatch) holds no
        /// bus slot and will send its next CALL on its channel; a CALL
        /// given up (its client gone) has left its pipeline slot and
        /// holds its bus slot until the process finishes it (rule H).
        /// Counting either alone would make a process look idler than it
        /// is, and a slow one whose clients left would end up holding
        /// every slot.
        pub fn channel_load(server: *const Server, channel: *const SidecarChannel) u32 {
            assert(channel.process != 0);
            comptime assert(Server.pipeline_slots_max ==
                @FieldType(Server, "shm_bus").slot_count);
            var count: u32 = 0;
            for (server.pipeline_slots, server.shm_bus.owners) |*slot, owner| {
                const bound = slot.stage != .idle and slot.channel == channel;
                if (bound or owner == channel.process) count += 1;
            }
            assert(count <= Server.pipeline_slots_max);
            return count;
        }

        /// A server that supervises nothing: the slots whose gone
        /// process has since stored `done` for their CALL come back
        /// (`ShmBus.gone_finished`), and are no longer quarantined. A
        /// load of `done` per quarantined slot, on each poll.
        pub fn slots_finished_after_gone(server: *Server) void {
            assert(!server.processes.supervised.enabled);
            const bus = &server.shm_bus;
            if (bus.slots_gone_count() == 0) return;
            var back = bus.gone_finished();
            var slots = back.iterator(.{});
            while (slots.next()) |index| {
                assert(bus.owner_states[index] != .gone);
                log.mark.info("sidecar: request slot {d} is back: the process its CALL was out " ++
                    "to finished it after it was gone ({d} still quarantined)", .{
                    index, bus.slots_gone_count(),
                });
            }
        }

        /// Give up on a live sidecar for cause (a response timeout, a
        /// protocol violation): its process is to be killed, and its
        /// connection is terminated. Not ready from now on, so no new
        /// work is given to a process that is going; on_close fires (at
        /// once or later) and recovers any slots holding the channel.
        ///
        /// The kill is asked for before the close. A healthy sidecar
        /// would exit on the close alone; one stuck in a synchronous
        /// loop never sees it. It is asked by the id the process paired
        /// with: a connection that has not paired names no process the
        /// server could ask for, and holds no work (it is the
        /// supervisor's to replace at a restart: `Supervisor.restart`).
        ///
        /// A READY refused does not come here: that sidecar is healthy
        /// and exits when its socket closes.
        pub fn terminate_sidecar_connection(
            server: *Server,
            connection_idx: u8,
            cause: SidecarKill.Cause,
        ) void {
            // Of a close, the server is told (`sidecar_process_closed`).
            assert(cause != .closed);
            assert(server.sidecar_bus_wired);
            assert(connection_idx < sidecar_connections_max);
            const process = server.processes.channels[connection_idx].process;
            if (server.processes.sidecar_give_up(connection_idx, cause)) {
                sidecar_process_gone(server, process);
            }
            server.sidecar_bus.terminate_connection(connection_idx);
        }

        /// Every sidecar process is replaced by one started now, from
        /// the code on the disk: the admin socket's `sidecars-restart`
        /// (`kissly dev`, after a handler changed). Each connection
        /// not yet closed is given up on, as one is for cause
        /// (`terminate_sidecar_connection`): not ready from now on, so
        /// that no CALL goes to the code being replaced, and its
        /// process's kill asked, once. What a process held comes to
        /// what it comes to at any process's end, at its close, read in
        /// the IO after this (`sidecar_on_close`): a request waiting on
        /// it is answered the failure page, nothing applied; a worker's
        /// run ends `no_answer` and its failure operation is submitted,
        /// to a request process started in its place; an operation a
        /// run submitted is sent again, a counted loss
        /// (`Workers.submitted_let_go`). No worker's run is run again,
        /// and none is sent until the kills are taken
        /// (`Workers.dispatch_pending_workers`). The processes that
        /// hold no paired connection (still starting, or waiting to be
        /// started again) are the supervisor's to replace
        /// (`Supervisor.restart`, in main.zig). How many connections
        /// were given up on.
        pub fn sidecars_restart(server: *Server) u8 {
            assert(server.sidecar_bus_wired);
            assert(server.processes.supervised.enabled);
            // All of them first, so that what a taken answer wakes is sent to
            // no process about to be ended.
            for (&server.processes.channels) |*channel| channel.ready = false;
            for (0..server.processes.channels.len) |index| {
                sidecar_answers_take(server, @intCast(index));
            }
            var count: u8 = 0;
            const connections = &server.sidecar_bus.connections;
            for (connections, &server.processes.channels, 0..) |*connection, *channel, index| {
                if (connection.state == .closed) continue;
                const paired = channel.process != 0;
                terminate_sidecar_connection(server, @intCast(index), .restart);
                assert(connection.state != .connected);
                // Pair: every process that paired is to be killed.
                if (paired) assert(channel.kill_asked);
                count += 1;
            }
            for (&server.processes.channels) |*channel| assert(!channel.ready);
            log.mark.info("sidecar: restart asked: {d} connections given up on, their processes " ++
                "killed", .{count});
            return count;
        }

        /// The worker process `process` did not stop its run within the
        /// grace (`Workers.check_worker_deadlines`): it is killed, and
        /// its connection terminated, so that its close frees the run's
        /// entry (`Workers.workers_of_ended_process`). Asked once for a
        /// process (I9): its entry is marked (`stop_overdue`), and a
        /// connection's kill is asked once (`SidecarChannel.kill_asked`),
        /// its close asking none after this.
        pub fn sidecar_kill_ask(server: *Server, process: u64) void {
            assert(server.sidecar_bus_wired);
            assert(process != 0);
            for (&server.processes.channels, 0..) |*channel, index| {
                if (channel.process != process) continue;
                // Pair: a close resets the channel and frees the
                // process's entries, so the one that is stopping names
                // a process still connected and ready.
                assert(channel.ready);
                assert(channel.role == .worker);
                terminate_sidecar_connection(server, @intCast(index), .late);
                assert(!channel.ready);
                assert(channel.kill_asked);
                return;
            }
            unreachable;
        }

        /// The worker process `process` is given no other run: its
        /// last did not end cleanly (its answer broke the protocol, so
        /// its SDK cannot vouch for itself, or the server ended it: a
        /// deadline, a query past the most, and its function may still
        /// run). A run that failed, of any class (it threw, an
        /// assertion, a limit, a CALL its SDK could not read), is not
        /// one: its process takes the next run (the adapters' contract,
        /// 2.7). Its connection is ended
        /// and its kill asked, as for one given up on
        /// (`terminate_sidecar_connection`); whoever started it starts
        /// a fresh one (the supervisor: `supervisor.zig`). One already
        /// being given up on is going already. Called once its entry is
        /// released, so it is idle: nothing of a run is lost with it.
        pub fn worker_process_replace(
            server: *Server,
            process: u64,
            cause: SidecarKill.Cause,
        ) void {
            assert(server.sidecar_bus_wired);
            assert(process != 0);
            assert(server.worker_dispatch.idle(process));
            for (&server.processes.channels, 0..) |*channel, index| {
                if (channel.process != process) continue;
                // Pair: a close resets the channel, and comes between
                // polls (`sidecar_on_close`), while the entry of this
                // process was released in the poll that took it.
                assert(channel.role == .worker);
                if (channel.ready) {
                    log.mark.info("sidecar: worker process 0x{x}: its run did not end " ++
                        "cleanly: it is replaced before it runs another", .{process});
                    terminate_sidecar_connection(server, @intCast(index), cause);
                }
                assert(!channel.ready);
                return;
            }
            unreachable;
        }
    };
}

const TestProcesses = SidecarProcessesType(.{
    .connections_max = 3,
    .requests_max = 1,
    .workers_max = 2,
    .registry_checksum = 7,
    .build_digest = 9,
});

fn test_ready(process: u64, role: protocol.ProcessRole) protocol.ReadyPayload {
    return .{
        .version = protocol.protocol_version,
        .registry_checksum = 7,
        .process = process,
        .handlers_fingerprint = 5,
        .build_digest = 9,
        .role = role,
    };
}

test "processes: only a process started, from its own group and itself, is paired" {
    const testing = std.testing;
    var processes: TestProcesses = .{};
    processes.supervised_enable();
    processes.supervised_started(0, .{ .id = 11, .role = .requests, .group = 100 });
    processes.supervised_started(1, .{ .id = 12, .role = .worker, .group = 200 });
    const peer: Peer = .{ .group = 100, .pid = 100 };

    var other_build = test_ready(11, .requests);
    other_build.build_digest = 8;
    var other_registry = test_ready(11, .requests);
    other_registry.registry_checksum = 6;
    const refused = [_]struct { protocol.ReadyPayload, Peer }{
        .{ other_build, peer },
        .{ other_registry, peer },
        // No id, one never given, another role, another's group, none.
        .{ test_ready(0, .requests), peer },
        .{ test_ready(13, .requests), peer },
        .{ test_ready(11, .worker), peer },
        .{ test_ready(12, .worker), peer },
        .{ test_ready(11, .requests), .{ .group = null, .pid = null } },
    };
    for (refused) |case| {
        const taken = processes.sidecar_ready_take(0, case[0], case[1]);
        try testing.expect(taken == .refused);
    }
    const child: Peer = .{ .group = 100, .pid = 101 };
    const not_child = marks.check("a process it started holds the connection");
    try testing.expect(processes.sidecar_ready_take(0, test_ready(11, .requests), child) ==
        .not_child);
    try not_child.expect_hit();
    try testing.expectEqual(@as(?u8, null), processes.channel_of_process(11));

    try testing.expect(processes.sidecar_ready_take(2, test_ready(11, .requests), peer) == .paired);
    try testing.expectEqual(@as(?u8, 2), processes.channel_of_process(11));
    // Its id is taken now.
    try testing.expect(processes.sidecar_ready_take(0, test_ready(11, .requests), peer) ==
        .refused);
    processes.invariants();
}

test "processes: a kill names the process of its connection, and is asked once" {
    const testing = std.testing;
    var processes: TestProcesses = .{};
    processes.supervised_enable();
    const roles = [_]protocol.ProcessRole{ .requests, .worker, .worker };
    for (roles, 0..) |role, place| {
        const index: u8 = @intCast(place);
        const group = 100 + @as(std.posix.pid_t, index);
        const id = 11 + @as(u64, index);
        processes.supervised_started(index, .{ .id = id, .role = role, .group = group });
        // Connection and place are not one: paired in reverse.
        const taken = processes.sidecar_ready_take(
            2 - index,
            test_ready(id, role),
            .{ .group = group, .pid = group },
        );
        try testing.expect(taken == .paired);
    }

    // Given up on: asked now, and its slots held; not asked at its close.
    try testing.expect(processes.sidecar_give_up(2, .late));
    try testing.expect(!processes.sidecar_give_up(2, .late));
    try testing.expect(!processes.channels[2].ready);
    try testing.expectEqual(
        SidecarKill{ .process = 11, .cause = .late },
        processes.sidecar_kill_take().?,
    );
    try testing.expect(!processes.sidecar_kill_waits());
    const given_up = processes.sidecar_process_closed(2).?;
    try testing.expectEqual(Ended{
        .process = 11,
        .role = .requests,
        .reaped = false,
        .slots_hold = false,
    }, given_up);
    try testing.expect(!processes.sidecar_kill_waits());
    // The code that answered is known until its slots are recorded.
    try testing.expectEqual(@as(u128, 5), processes.channels[2].handlers_fingerprint);
    processes.sidecar_close_end(2);
    try testing.expectEqual(SidecarChannel{}, processes.channels[2]);

    // Closed with no word of the server's: asked at the close. A worker
    // process holds no request slot.
    const closed = processes.sidecar_process_closed(0).?;
    try testing.expectEqual(@as(u64, 13), closed.process);
    try testing.expect(!closed.slots_hold);
    try testing.expectEqual(
        SidecarKill{ .process = 13, .cause = .closed },
        processes.sidecar_kill_take().?,
    );
    processes.sidecar_close_end(0);
    // One that never paired had nothing, and names nobody to kill.
    try testing.expectEqual(@as(?Ended, null), processes.sidecar_process_closed(0));
    processes.sidecar_close_end(0);
    try testing.expect(!processes.sidecar_give_up(0, .late));
    try testing.expect(!processes.sidecar_kill_waits());

    // Reaped before its close is read: the close says so.
    try testing.expectEqual(@as(u64, 12), processes.supervised_reaped(1));
    try testing.expect(processes.sidecar_process_closed(1).?.reaped);
    processes.sidecar_close_end(1);
    processes.invariants();
}
