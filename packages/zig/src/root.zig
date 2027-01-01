//! The adapter's own parts, for the program that runs a project's
//! actions (`main.zig`), for the module an action imports (`sdk.zig`) and
//! for the tests. An action's file is not given this module and cannot
//! name it.

const assert = @import("std").debug.assert;

pub const AdapterType = @import("adapter.zig").AdapterType;
pub const call = @import("call.zig");
pub const context = @import("context.zig");
pub const encode = @import("encode.zig");
pub const json = @import("json.zig");
pub const memory = @import("memory.zig");
pub const packs = @import("packs.zig");
pub const Page = @import("page.zig").Page;
pub const query = @import("query.zig");
pub const replay_pipe = @import("replay_pipe.zig");
pub const Rows = @import("rows.zig").Rows;
pub const signal = @import("signal.zig");
pub const statement = @import("statement.zig");
pub const storage = @import("storage.zig");
pub const store = @import("store.zig");
pub const worker = @import("worker.zig");
pub const worker_run = @import("worker_run.zig");

/// Which code the actions are, as the build hashed it
/// (`packages/zig/fingerprint.zig`): what both READYs say.
pub const handlers_fingerprint: u128 = @import("fingerprint").handlers_fingerprint;

comptime {
    // 0 is how "unknown" is said.
    assert(handlers_fingerprint != 0);
}
