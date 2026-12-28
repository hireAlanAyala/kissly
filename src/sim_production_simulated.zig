//! The simulated side of `sim_production.zig`: the server compiled with
//! the example's project (`sim_project.zig`), driven through the steps
//! the production run recorded.
//!
//! Not `sim_sidecar_harness.zig`: that one's project is a changed
//! example (`sim_sidecar_project.zig`), and its sidecar answers what a
//! test says. Here every CALL is answered by the example's handlers.
//!
//! What this driver gives the simulation is what production did: each
//! operation's time and random draw (`tick_give`), when a cron ran
//! (`crons_give`), and how each run of a worker ended (`run_end`).

const std = @import("std");
const assert = std.debug.assert;

const stdx = @import("stdx");
const protocol = @import("framework/protocol.zig");
const sim_production = @import("sim_production.zig");
const sim_project = @import("sim_project.zig");
const sim_records = @import("sim_records.zig");
const Shell = @import("shell.zig");
const Response = sim_production.Response;
const Run = sim_production.Run;
const Script = sim_production.Script;
const Step = sim_production.Step;

const Simulation = sim_project.SimulationType(Simulated);

/// The example's handlers, as `tiger-web replay` runs them.
const handlers_command = "cd " ++ sim_production.project_path ++ " && exec node --import tsx " ++
    "node_modules/tigerweb-node/src/bin/tigerweb-replay.ts";

/// A difference put on this side on purpose, to show it is found.
pub const Plant = union(enum) {
    none,
    /// The handlers' first answer that holds `from` holds `to`.
    answer: struct { from: []const u8, to: []const u8 },
    /// The first run of a worker does not answer.
    outcome,
    /// The last step's clock is a millisecond ahead.
    clock,
    /// Each commit's clock that production left (`Draw.commit_us`) is a
    /// millisecond behind.
    commit_clock,
    /// The last step's reference has another low bit.
    reference,
    /// The database is changed once the server is stopped.
    database: []const u8,
};

pub const Simulated = struct {
    arena: std.mem.Allocator,
    plant: Plant,

    /// What production did in the step under way, and how much of it
    /// was given.
    script: Script,
    draws_given: usize,
    /// The random source as it was set for the next draw: changed, the
    /// draw was made.
    prng_set: ?[4]u64,
    /// The clock for the server's next tick, when that takes an answer
    /// whose commit production's clock stamped (`Draw.commit_us`).
    commit_us: ?i64,
    outcomes_given: usize,
    step_last: bool,

    records: sim_records.Reader,
    log_read: usize,

    /// Play the steps of `production`'s run, and return what the
    /// simulated server did with each.
    pub fn run(
        shell: *Shell,
        db: [:0]const u8,
        production: *const Run,
        plant: Plant,
    ) !Run {
        const arena = shell.arena.allocator();
        var driver: Simulated = .{
            .arena = arena,
            .plant = plant,
            .script = undefined,
            .draws_given = 0,
            .prng_set = null,
            .commit_us = null,
            .outcomes_given = 0,
            .step_last = false,
            .records = try sim_production.records_of(arena, db),
            .log_read = 0,
        };
        // Megabytes: too large for the stack.
        const sim = try arena.create(Simulation);
        const migrated_us = production.migrated_ms * std.time.us_per_ms;
        sim.init(std.testing.allocator, arena, &driver, db, migrated_us, .{
            .lineage = production.lineage,
            .secret_key = sim_production.secret_key,
            .record_slots = sim_production.record_slots,
            .handlers = handlers_command,
        });
        defer sim.stop();

        const steps = try arena.alloc(Step, production.steps.len);
        for (steps, production.steps, 0..) |*done, *recorded, index| {
            errdefer std.debug.print("simulated: step {d}: {}\n", .{ index, recorded.input });
            driver.step_last = index == production.steps.len - 1;
            done.* = try driver.step(sim, recorded);
        }
        sim.stop();
        if (plant == .database) try sim_production.database_change(arena, db, plant.database);
        return .{
            .steps = steps,
            .database = try sim_production.database_dump(arena, db),
            .lineage = production.lineage,
            .migrated_ms = production.migrated_ms,
        };
    }

    fn step(driver: *Simulated, sim: *Simulation, recorded: *const Step) !Step {
        driver.script = try Script.init(driver.arena, recorded);
        driver.draws_given = 0;
        driver.prng_set = null;
        driver.commit_us = null;
        driver.outcomes_given = 0;
        var response: Response = .{};
        switch (recorded.input) {
            .start => |start_input| {
                sim.stop();
                try sim_production.database_change(driver.arena, sim.db, start_input.sql);
                try sim.start();
            },
            .request => |bytes| {
                if (driver.script.time_us) |time_us| sim.clock.now_us = time_us;
                response = try sim.request_run(bytes);
            },
        }
        sim.settle() catch |err| {
            std.debug.print("simulated: {d} of {d} draws, {d} of {d} runs\n", .{
                driver.draws_given,    driver.script.draws.len,
                driver.outcomes_given, driver.script.outcomes.len,
            });
            return err;
        };
        const log_path = try sim.path(".wal");
        const log = try std.fs.cwd().readFileAlloc(driver.arena, log_path, 64 * 1024 * 1024);
        defer driver.log_read = log.len;

        return .{
            .input = recorded.input,
            .response = response,
            .records = try driver.records.read(driver.arena),
            .log = log[driver.log_read..],
        };
    }

    // ----- what the simulation asks its driver -----

    /// Set the server's random source so that its next `int(u128)` is
    /// the one production drew, and the clock to that operation's time.
    ///
    /// The source's next two outputs can be chosen (`prng_state`), not
    /// its next four: of two draws made one after the other, with no
    /// turn of the loop between them, the second is the server's own.
    /// One place makes two: a new visitor, and the reference of the
    /// request that made it (`sim_production.reference_map`).
    pub fn tick_give(driver: *Simulated, sim: *Simulation) void {
        if (driver.prng_set) |set| {
            if (std.meta.eql(set, sim.sm.prng.s)) return;
            driver.prng_set = null;
            driver.draws_given += 1;
        }
        if (driver.draws_given == driver.script.draws.len) return;
        const draw = &driver.script.draws[driver.draws_given];
        var value = draw.value;
        sim.clock.now_us = draw.time_us;
        switch (driver.plant) {
            .clock => if (driver.step_last) {
                sim.clock.now_us += std.time.us_per_ms;
            },
            .reference => value ^= @intFromBool(driver.step_last),
            else => {},
        }
        sim.sm.prng.s = prng_state(value);
        driver.prng_set = sim.sm.prng.s;
    }

    /// A cron is due when production ran it, and only then.
    pub fn crons_give(driver: *Simulated, sim: *Simulation) void {
        const draws = driver.script.draws[driver.draws_given..];
        const due = draws.len > 0 and draws[0].cron;
        for (sim.crons()) |*entry| {
            if (entry.state == .running) continue;
            entry.late_ticks = 0;
            entry.state = if (due) .due else .waiting;
            entry.wait_ticks = if (due) 0 else entry.interval_ticks;
        }
        if (driver.commit_us) |commit_us| sim.clock.now_us = commit_us;
        driver.commit_us = null;
    }

    /// An answer is given: the server takes it in its next tick, by the
    /// clock production took it by. Of two trips, both are taken by the
    /// clock of the second, which commits: the first is stamped nowhere.
    fn commit_give(driver: *Simulated) void {
        // Every CALL answered left a record in production, one of a
        // request `route` turned away too, and each draws its reference.
        assert(driver.draws_given > 0);
        // The operation's reference was the last draw made: a run it
        // dispatches draws its own once this has committed.
        const draw = &driver.script.draws[driver.draws_given - 1];
        driver.commit_us = draw.commit_us orelse return;
        if (driver.plant == .commit_clock) driver.commit_us.? -= std.time.us_per_ms;
    }

    pub fn answer_given(driver: *Simulated, _: []const u8, answer: []u8) !void {
        driver.commit_give();
        if (driver.plant != .answer) return;
        const from = driver.plant.answer.from;
        const to = driver.plant.answer.to;
        assert(from.len == to.len);
        const at = std.mem.indexOf(u8, answer, from) orelse return;
        stdx.copy_disjoint(.exact, u8, answer[at..][0..from.len], to);
        driver.plant = .none;
    }

    /// Each run ends as it did in production, in their order.
    pub fn run_end(
        driver: *Simulated,
        sim: *const Simulation,
        index: usize,
    ) !?sim_project.RunEnd {
        assert(sim.server.worker_dispatch.entries[index].state == .in_flight);
        if (driver.outcomes_given == driver.script.outcomes.len) return error.RunNotInProduction;
        const outcome = &driver.script.outcomes[driver.outcomes_given];
        driver.outcomes_given += 1;
        if (driver.plant == .outcome) {
            driver.plant = .none;
            return .{ .result = .none };
        }
        const result: protocol.WorkerResult = switch (outcome.end) {
            .none => .none,
            .named => |named| .{ .named = .{
                .operation = named.operation,
                .id = named.id,
                .data = outcome.data,
            } },
            .failed => |failed| switch (failed.ended) {
                .threw => .{ .failed = .{ .class = .threw, .text = outcome.failed.?.text() } },
                // It was killed.
                .no_answer => return .{
                    .process_lost = .{
                        .now_us = outcome.failed.?.time_ms * std.time.us_per_ms,
                    },
                },
                .operation_failed => return error.OutcomeNotPlayed,
            },
        };
        return .{ .result = result };
    }
};

/// A state of xoshiro256++ whose next two outputs are the low and then
/// the high half of `value`: what `PRNG.int(u128)` draws. `next`, with
/// its rotations undone.
fn prng_state(value: u128) [4]u64 {
    const first: u64 = @truncate(value);
    const second: u64 = @truncate(value >> 64);
    // s[0] after the first output: free. So is s[2] before it.
    const after: u64 = 0x9e37_79b9_7f4a_7c15;
    const rotr = std.math.rotr;
    const mixed = rotr(u64, rotr(u64, second -% after, 23) -% after, 45);
    const s0 = after ^ mixed;
    const s3 = rotr(u64, first -% s0, 23) -% s0;
    const state = [4]u64{ s0, s3 ^ mixed, after, s3 };
    // Pair: the source itself draws it.
    var prng = stdx.PRNG{ .s = state };
    assert(prng.int(u128) == value);
    return state;
}
