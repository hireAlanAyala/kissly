//! The server's side of its sidecar processes: who may pair, and whose
//! kill it asks. Its owner (main.zig) tells it of each process its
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
//! no pid: its owner takes each kill (`Server.sidecar_kill_take`, in
//! `server.zig`, with `sidecar_kill_waits` and `tick`'s check that
//! every kill was taken), and its supervisor signals that process's
//! group while it has not reaped it (`Supervisor.kill_process`). It
//! owns those two decisions, who may pair and whose kill is asked;
//! ending the slots of a process that went is the pipeline's
//! (`sidecar_on_close` in `server.zig`). Functions that take the server
//! (`Server.Processes`).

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
    /// The id it was started with (`TIGERWEB_PROCESS`), which it says
    /// in READY.
    id: u64,
    role: protocol.ProcessRole,
    /// Its process group: its own pid, which no other process can take
    /// while its supervisor has not reaped it.
    group: std.posix.pid_t,
};

/// The sidecar processes the server's owner supervises, one place for
/// each of the supervisor's (`Supervisor.processes`, by index), and
/// whether it supervises any (`enabled`: `start ... -- <command>`, and
/// `tiger-web dev`).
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
/// Unix-socket connection; lives in `Server.sidecar_channels` (a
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
    /// with it, and its kill is asked by it (`sidecar_kills`).
    process: u64 = 0,
    /// The code that process answers with, as its READY said; 0 for
    /// unknown. Copied into each record of a CALL it answered
    /// (`server_failures.zig`); kept past the close until the slots
    /// that held the channel are recorded (`sidecar_on_close`).
    handlers_fingerprint: u128 = 0,
    /// What the process runs, as its READY said: requests (handlers,
    /// in a pipeline slot: `ready_channel`), or one worker's run at a
    /// time (`Workers.worker_channel_idle`). Never both: killing a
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

pub fn ServerProcessesType(comptime App: type, comptime Server: type) type {
    return struct {
        const Workers = Server.Workers;
        const sidecar_connections_max =
            @typeInfo(@FieldType(Server, "sidecar_channels")).array.len;

        comptime {
            assert(@typeInfo(@FieldType(@FieldType(Server, "supervised"), "places")).array.len ==
                sidecar_connections_max);
        }

        /// The server's owner supervises its sidecar processes
        /// (main.zig, before the first is started): from now on a
        /// process pairs only if it is one of them
        /// (`sidecar_ready_attested`), and its kill is asked when it is
        /// given up on.
        pub fn supervised_enable(server: *Server) void {
            assert(!server.supervised.enabled);
            for (server.supervised.places) |place| assert(place == null);
            for (&server.sidecar_channels) |*channel| assert(!channel.ready);
            server.supervised.enabled = true;
        }

        /// The supervisor started `process`, its `index`th: told before
        /// the server runs again (`supervision.zig`).
        pub fn supervised_started(server: *Server, index: u8, process: Supervised) void {
            assert(server.supervised.enabled);
            assert(index < sidecar_connections_max);
            assert(server.supervised.places[index] == null);
            assert(process.id != 0);
            assert(process.group > 0);
            // A new id: no channel names it (a channel's process is one
            // the table held when it paired, and ids are not given
            // twice by a supervisor that remembers each place's last).
            for (&server.sidecar_channels) |*channel| assert(channel.process != process.id);
            server.supervised.places[index] = process;
            server.supervised.invariants();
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
            assert(server.supervised.enabled);
            assert(index < sidecar_connections_max);
            const process = server.supervised.places[index].?;
            server.supervised.places[index] = null;
            server.shm_bus.process_reaped(process.id);
            server.worker_dispatch.process_reaped(process.id);
            var channels: u8 = 0;
            for (&server.sidecar_channels) |*channel| {
                if (channel.process != process.id) continue;
                assert(!channel.reaped);
                channel.reaped = true;
                channels += 1;
            }
            // Pair: a process pairs on one connection (`sidecar_ready_attested`).
            assert(channels <= 1);
        }

        /// The connection of `process`, reaped before its close was read
        /// (`supervised_reaped`), has closed: what was given it since its
        /// reap, a request's CALL or a worker's run, ended with the close
        /// and held for it (`sidecar_process_gone`, `WorkerDispatch.end_lost`),
        /// is given back now. The reap proved it gone, and no other is
        /// to come.
        pub fn sidecar_reaped_closed(server: *Server, process: u64) void {
            assert(server.supervised.enabled);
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
            assert(!server.sidecar_channels[connection_index].ready);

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
            if (sidecar_ready_refused(server, connection_index, ready)) {
                server.sidecar_bus.terminate_connection(connection_index);
                return;
            }
            // Not a transient: the launch line wraps the process, and
            // every process it starts would be refused the same way.
            if (!sidecar_ready_child(server, connection_index, ready)) {
                stop_ask(server, .sidecar_not_child);
                server.sidecar_bus.terminate_connection(connection_index);
                return;
            }
            server.sidecar_channels[connection_index] = .{
                .ready = true,
                .process = ready.process,
                .handlers_fingerprint = ready.handlers_fingerprint,
                .role = ready.role,
            };
            assert(server.sidecar_channels[connection_index].ready);
            // Pair with `sidecar_ready_attested`: a process
            // its supervisor started, from that process's group.
            if (server.supervised.enabled) {
                const process = server.supervised.of_id(ready.process).?;
                const connection = &server.sidecar_bus.connections[connection_index];
                assert(process.group == connection.peer_group.?);
                assert(process.group == connection.peer_pid.?);
            }
            // A worker process is idle until given a run: it holds no
            // entry from a process that had its id before (ids are
            // distinct among the ready, and a close frees its entries).
            if (ready.role == .worker) assert(server.worker_dispatch.idle(ready.process));
            // Other code may record what the old could not.
            if (ready.role == .requests) Workers.held_release(server, ready.handlers_fingerprint);
            log.info("sidecar: slot {d} ready (role={s}, version={d}, registry=0x{x:0>8}, " ++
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

        /// Whether a READY of this protocol version is refused, having said why
        /// in the log: another registry, another build, a process id that is
        /// none or taken, a process the server did not start or could not
        /// kill (`sidecar_ready_attested`), or one more process
        /// than its role may have.
        fn sidecar_ready_refused(
            server: *const Server,
            connection_index: u8,
            ready: protocol.ReadyPayload,
        ) bool {
            assert(connection_index < sidecar_connections_max);
            assert(!server.sidecar_channels[connection_index].ready);
            assert(ready.version == protocol.protocol_version);
            // Derived from the compiled-in enum: there is no second list
            // of operations that could disagree with the one dispatched on.
            const registry_checksum_expected = comptime protocol.registry_checksum(App.Operation);

            // Operations cross the wire as numbers. A sidecar numbered
            // from another registry would have every one misread, so it
            // must never be marked ready. Warn, not err: the server keeps
            // running and recovers as soon as a matching sidecar pairs.
            if (ready.registry_checksum != registry_checksum_expected) {
                log.mark.warn("sidecar: operation registry mismatch on slot {d}: " ++
                    "this binary was built with registry checksum 0x{x:0>8}, " ++
                    "the sidecar with 0x{x:0>8}. Refusing to pair; requests " ++
                    "are answered that nothing was applied. Rebuild the project " ++
                    "against this binary.", .{
                    connection_index,
                    registry_checksum_expected,
                    ready.registry_checksum,
                });
                return true;
            }
            // The same operations, another build: the routes, the queries the
            // server runs itself, the prefetch names or the functions bound may
            // differ, and nothing later would say so.
            if (ready.build_digest != App.build_digest) {
                log.mark.warn("sidecar: build mismatch on slot {d}: this server is of " ++
                    "build {x:0>32}, the sidecar's generated table of build {x:0>32}. " ++
                    "Refusing to pair; requests are answered that nothing was " ++
                    "applied. Build the project again (tiger-web build) and start " ++
                    "the server it builds.", .{
                    connection_index,
                    App.build_digest,
                    ready.build_digest,
                });
                return true;
            }
            // The id is how the server tells its sidecar processes
            // apart. One that is no id, or another's, would have two
            // processes answer to one name.
            if (!sidecar_process_distinct(server, ready.process)) {
                log.mark.warn("sidecar: slot {d} gave the process id 0x{x}, which is none " ++
                    "or another sidecar's. Refusing to pair", .{
                    connection_index,
                    ready.process,
                });
                return true;
            }
            if (!sidecar_ready_attested(server, connection_index, ready)) return true;
            // Each role has its own connections: a process past its
            // role's most would take one the other role is owed.
            const role_max: u8 = switch (ready.role) {
                .requests => App.sidecar_count,
                .worker => constants.worker_processes_max,
            };
            if (sidecar_role_ready_count(server, ready.role) >= role_max) {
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
            server: *const Server,
            role: @FieldType(SidecarChannel, "role"),
        ) u8 {
            var count: u8 = 0;
            for (&server.sidecar_channels) |*channel| {
                if (channel.ready and channel.role == role) count += 1;
            }
            assert(count <= sidecar_connections_max);
            return count;
        }

        fn sidecar_process_distinct(server: *const Server, process: u64) bool {
            if (process == 0) return false;
            for (&server.sidecar_channels) |*channel| {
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
        pub fn sidecar_ready_attested(
            server: *const Server,
            connection_index: u8,
            ready: protocol.ReadyPayload,
        ) bool {
            assert(connection_index < sidecar_connections_max);
            assert(ready.process != 0);
            if (!server.supervised.enabled) {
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
            const process = server.supervised.of_id(ready.process) orelse {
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
            const peer_group = server.sidecar_bus.connections[connection_index].peer_group orelse {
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
        pub fn sidecar_ready_child(
            server: *const Server,
            connection_index: u8,
            ready: protocol.ReadyPayload,
        ) bool {
            assert(connection_index < sidecar_connections_max);
            if (!server.supervised.enabled) return true;
            // Pair: `sidecar_ready_attested` found it, from its group.
            const process = server.supervised.of_id(ready.process).?;
            const connection = &server.sidecar_bus.connections[connection_index];
            assert(connection.peer_group.? == process.group);
            // A group is read from a pid: none without one.
            const peer_pid = connection.peer_pid.?;
            if (peer_pid == process.group) return true;
            log.mark.err("sidecar: slot {d}: process 0x{x} connected as pid {d}, and the " ++
                "process this server started with that id is pid {d}: a process it started " ++
                "holds the connection. The handler process must be the process the server " ++
                "starts, with nothing around it (an `sh -c` that does not exec, npx): " ++
                "begin its start line with exec. For a TypeScript project: " ++
                start_line_typescript ++ " (where sh is dash, as on Debian and Ubuntu, " ++
                "`sh -c 'node ...'` forks, and where it is bash, as on macOS, it does not, so " ++
                "a line without exec can work on one machine and not on another). The " ++
                "server stops", .{ connection_index, ready.process, peer_pid, process.group });
            return false;
        }

        /// What a TypeScript project's `.tigerweb` says to start its
        /// processes with (`templates/ts/dot-tigerweb`): `node` itself,
        /// with the TypeScript loader in it, and no process around it.
        pub const start_line_typescript = "exec node --import tsx " ++
            "node_modules/tigerweb-node/src/bin/tigerweb-sidecar.ts $SHM $SOCK";

        /// The server cannot go on serving correctly, for `reason`, which
        /// was said where it was found: it stops (`Server.stop`). The
        /// first reason is kept.
        pub fn stop_ask(server: *Server, reason: Server.Stop) void {
            if (server.stop == null) server.stop = reason;
            assert(server.stop != null);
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
        /// read: `crc_error`, `oversized`, `buffer_full`), a socket
        /// error, or the end of the socket, which the SDK closes only as
        /// it exits, but which proves nothing of a process that stays
        /// (another process holding its socket, a function that closed
        /// it). The kill is taken before the server runs again
        /// (main.zig), and no worker's run is sent until it is
        /// (`Workers.dispatch_pending_workers`). A server that
        /// supervises nothing kills nothing: a request process's slots
        /// are quarantined then.
        pub fn sidecar_process_closed(server: *Server, connection_index: u8) void {
            assert(server.sidecar_bus.connections[connection_index].state == .closed);
            const channel = &server.sidecar_channels[connection_index];
            assert(channel.process != 0);
            if (!server.supervised.enabled) {
                // Pair: a worker process is paired only by a server that
                // supervises it (`sidecar_ready_attested`).
                assert(channel.role == .requests);
                assert(!channel.kill_asked);
                return sidecar_process_gone(server, channel.process);
            }
            if (channel.kill_asked) {
                // Pair: the server gave up on it, and it is not ready.
                assert(!channel.ready);
                return;
            }
            log.mark.info("sidecar: {s} process 0x{x} on slot {d}: its connection closed " ++
                "with no word of the server's: it is killed, so that nothing of its work " ++
                "runs on", .{ @tagName(channel.role), channel.process, connection_index });
            sidecar_kill_record(server, connection_index);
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
            if (server.supervised.enabled or held.count() == 0) return;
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
                    "(--sidecar without --), so it cannot see it end. The slot is not " ++
                    "used again while this server runs ({d} of {d} quarantined). Start " ++
                    "the server with its sidecar's command after -- to have slots back " ++
                    "when a process ends", .{ index, process, quarantined, slots_count });
            }
            if (quarantined < slots_count) return;
            log.mark.err("sidecar: every request slot is quarantined ({d}): the server " ++
                "has none to serve with. The server stops", .{slots_count});
            stop_ask(server, .slots_quarantined);
        }

        /// The connection whose paired process is `process`, if any.
        pub fn channel_of_process(server: *const Server, process: u64) ?u8 {
            assert(process != 0);
            for (&server.sidecar_channels, 0..) |*channel, index| {
                if (channel.process == process) return @intCast(index);
            }
            return null;
        }

        /// The sidecar bus connection a channel belongs to: channel i
        /// is connection i (`sidecar_on_close`, READY). Not the slot's
        /// index: any slot can name any channel.
        pub fn channel_index(server: *const Server, channel: *const SidecarChannel) u8 {
            const base = @intFromPtr(&server.sidecar_channels[0]);
            const addr = @intFromPtr(channel);
            const offset = addr - base;
            assert(offset % @sizeOf(SidecarChannel) == 0); // aligned to channel boundary
            const idx = offset / @sizeOf(SidecarChannel);
            assert(idx < sidecar_connections_max);
            return @intCast(idx);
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
            assert(!server.supervised.enabled);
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

        /// Record the kill of the process on `connection_index`, by the
        /// id it paired with, for whoever runs the server to take
        /// (`sidecar_kill_take`). Once per connection (`kill_asked`).
        /// A request process's slots are held from now until its reap.
        fn sidecar_kill_record(server: *Server, connection_index: u8) void {
            assert(connection_index < sidecar_connections_max);
            assert(server.supervised.enabled);
            const channel = &server.sidecar_channels[connection_index];
            assert(!channel.kill_asked);
            assert(channel.process != 0);
            if (channel.role == .requests) sidecar_process_gone(server, channel.process);
            // Pair with `tick`: a kill of the connection that held this
            // index before was taken before the index was accepted again.
            assert(server.sidecar_kills[connection_index] == null);
            server.sidecar_kills[connection_index] = channel.process;
            channel.kill_asked = true;
        }

        /// `Server.sidecar_kill_waits`.
        pub fn sidecar_kill_waits(server: *const Server) bool {
            for (server.sidecar_kills) |kill| {
                if (kill != null) return true;
            }
            return false;
        }

        /// `Server.sidecar_kill_take`.
        pub fn sidecar_kill_take(server: *Server) ?u64 {
            for (&server.sidecar_kills) |*kill| {
                const process = kill.* orelse continue;
                assert(process != 0);
                assert(server.supervised.enabled);
                kill.* = null;
                return process;
            }
            return null;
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
        pub fn terminate_sidecar_connection(server: *Server, connection_idx: u8) void {
            assert(server.sidecar_bus_wired);
            assert(connection_idx < sidecar_connections_max);
            const channel = &server.sidecar_channels[connection_idx];
            // Asked once for a connection. One the bus is terminating on
            // its own (a frame it could not read) is asked here too: it
            // still has its process, which the close forgets.
            if (!channel.kill_asked and channel.process != 0) {
                if (server.supervised.enabled) {
                    sidecar_kill_record(server, connection_idx);
                } else {
                    // Pair: a worker process is paired only by a server
                    // that supervises it (`sidecar_ready_attested`).
                    assert(channel.role == .requests);
                    log.mark.warn("sidecar: connection {d} is given up on; this server did " ++
                        "not start its process, so none is killed", .{connection_idx});
                }
            }
            channel.ready = false;
            server.sidecar_bus.terminate_connection(connection_idx);
        }

        /// Every sidecar process is replaced by one started now, from
        /// the code on the disk: the admin socket's `sidecars-restart`
        /// (`tiger-web dev`, after a handler changed). Each connection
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
            assert(server.supervised.enabled);
            var count: u8 = 0;
            const connections = &server.sidecar_bus.connections;
            for (connections, &server.sidecar_channels, 0..) |*connection, *channel, index| {
                if (connection.state == .closed) continue;
                const paired = channel.process != 0;
                terminate_sidecar_connection(server, @intCast(index));
                assert(connection.state != .connected);
                // Pair: every process that paired is to be killed.
                if (paired) assert(channel.kill_asked);
                count += 1;
            }
            for (&server.sidecar_channels) |*channel| assert(!channel.ready);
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
            for (&server.sidecar_channels, 0..) |*channel, index| {
                if (channel.process != process) continue;
                // Pair: a close resets the channel and frees the
                // process's entries, so the one that is stopping names
                // a process still connected and ready.
                assert(channel.ready);
                assert(channel.role == .worker);
                terminate_sidecar_connection(server, @intCast(index));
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
        pub fn worker_process_replace(server: *Server, process: u64) void {
            assert(server.sidecar_bus_wired);
            assert(process != 0);
            assert(server.worker_dispatch.idle(process));
            for (&server.sidecar_channels, 0..) |*channel, index| {
                if (channel.process != process) continue;
                // Pair: a close resets the channel, and comes between
                // polls (`sidecar_on_close`), while the entry of this
                // process was released in the poll that took it.
                assert(channel.role == .worker);
                if (channel.ready) {
                    log.mark.info("sidecar: worker process 0x{x}: its run did not end " ++
                        "cleanly: it is replaced before it runs another", .{process});
                    terminate_sidecar_connection(server, @intCast(index));
                }
                assert(!channel.ready);
                return;
            }
            unreachable;
        }
    };
}
