//! The server's secrets: the variables of its environment that are for it
//! alone, and the one environment the project's code is started in.
//!
//! The project's code (handlers, workers, the build hook, and every
//! package they import) runs in processes the framework starts, and a
//! process starts with a copy of its parent's environment. With
//! `SECRET_KEY` in it, any package could sign a cookie as any user, or
//! work out the handlers' random values.
//!
//! What is kept back is a list of names, not what is passed on: an
//! application's own variables (its database's address, a key of its
//! own) have names only it knows, so a list of what may pass would break
//! it, and would have to be configured. The server's secrets are few and
//! named here. What such a list risks is a secret nobody added to it, so
//! the list is also how a secret is read: `read` takes a `Secret`, and
//! one that is not here has no name to be read by.
//!
//! What this does not do: a process of the same user may still read the
//! server's environment from the system (`/proc/<pid>/environ`), and a
//! native Zig handler is in the server's own process.

const std = @import("std");
const assert = std.debug.assert;

/// Each secret, by the name of its variable. One more is one more line.
pub const Secret = enum {
    /// Signs the cookies, and seeds the handlers' randomness.
    SECRET_KEY,
};

/// A secret's value, null when the server was not given it. The only way
/// one is read.
pub fn read(secret: Secret) ?[]const u8 {
    return std.posix.getenv(@tagName(secret));
}

/// The environment to start the project's code in: this process's own,
/// without the server's secrets. Every start of that code begins from
/// it; the caller adds what the process is told of its own, and frees it.
pub fn project_environment(allocator: std.mem.Allocator) !std.process.EnvMap {
    var environment = try std.process.getEnvMap(allocator);
    errdefer environment.deinit();

    remove(&environment);
    return environment;
}

fn remove(environment: *std.process.EnvMap) void {
    const count_before = environment.count();
    for (std.enums.values(Secret)) |secret| environment.remove(@tagName(secret));
    for (std.enums.values(Secret)) |secret| assert(environment.get(@tagName(secret)) == null);
    assert(environment.count() <= count_before);
    assert(environment.count() + std.enums.values(Secret).len >= count_before);
}

test "remove: every secret, set or not, and nothing else" {
    var environment = std.process.EnvMap.init(std.testing.allocator);
    defer environment.deinit();

    // Names that hold a secret's, and the application's own.
    const kept = [_][]const u8{ "PATH", "MY_SECRET_KEY", "SECRET_KEY_2", "secret_key", "SECRET" };
    for (kept) |name| try environment.put(name, "kept");

    remove(&environment);
    try std.testing.expectEqual(kept.len, environment.count());

    for (std.enums.values(Secret)) |secret| try environment.put(@tagName(secret), "a secret");
    try std.testing.expectEqual(kept.len + std.enums.values(Secret).len, environment.count());

    remove(&environment);
    try std.testing.expectEqual(kept.len, environment.count());
    for (kept) |name| try std.testing.expectEqualStrings("kept", environment.get(name).?);
}
