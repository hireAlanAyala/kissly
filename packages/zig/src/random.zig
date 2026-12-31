//! `ctx.random`: an operation's randomness, drawn by name from the
//! CALL's seed. The values are the server's own derivation
//! (`src/dte/handler_random.zig`, docs/internal/decision-handler-random.md),
//! which asserts on a name or a number it has no value for. An action
//! gives those here, and one of its requests must not end the process
//! that holds the others', so each is checked first and refused.

const protocol = @import("protocol");

const memory = @import("memory.zig");

const derivation = protocol.handler_random;

pub const Random = struct {
    seed: derivation.Seed,

    /// What a refused `id` gives: an id is never zero, and what the phase
    /// still does with it is thrown away with its request.
    const id_refused = 1;

    /// An id of 128 bits, never zero: the same one for the same name in
    /// every phase of an operation.
    pub fn id(random: *const Random, name: []const u8) u128 {
        if (!name_check("id", name)) return id_refused;
        return random.derived().id(name);
    }

    /// A whole number from 0 up to `bound`, which it never is.
    pub fn int(random: *const Random, name: []const u8, bound: u64) u32 {
        if (!name_check("int", name)) return 0;
        if (bound < 1 or bound > derivation.int_bound_max) {
            memory.refuse(.limit, "ctx.random.int: its bound is {d}; it is 1 to {d} " ++
                "(int_bound_max)", .{ bound, derivation.int_bound_max });
            return 0;
        }
        return random.derived().int(name, bound);
    }

    /// Fill `target` with the bytes of `name`. Zeros when it is refused.
    pub fn bytes(random: *const Random, name: []const u8, target: []u8) void {
        @memset(target, 0);
        if (!name_check("bytes", name)) return;
        if (target.len < 1 or target.len > derivation.bytes_max) {
            return memory.refuse(.limit, "ctx.random.bytes: {d} bytes are asked for; one name " ++
                "gives 1 to {d} (bytes_max)", .{ target.len, derivation.bytes_max });
        }
        random.derived().bytes(name, target);
    }

    fn derived(random: *const Random) derivation.HandlerRandom {
        return .{ .seed = random.seed };
    }

    fn name_check(comptime call: []const u8, name: []const u8) bool {
        if (name.len >= 1 and name.len <= derivation.name_max) return true;
        memory.refuse(.limit, "ctx.random." ++ call ++ ": the name is {d} bytes; it is 1 to {d} " ++
            "(name_max)", .{ name.len, derivation.name_max });
        return false;
    }
};
