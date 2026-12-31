//! The adapter's own parts, for the program that runs a project's
//! actions (`main.zig`), for the module an action imports (`sdk.zig`) and
//! for the tests. An action's file is not given this module and cannot
//! name it.

pub const AdapterType = @import("adapter.zig").AdapterType;
pub const context = @import("context.zig");
pub const encode = @import("encode.zig");
pub const json = @import("json.zig");
pub const memory = @import("memory.zig");
pub const Page = @import("page.zig").Page;
pub const replay_pipe = @import("replay_pipe.zig");
pub const Rows = @import("rows.zig").Rows;
pub const statement = @import("statement.zig");
pub const storage = @import("storage.zig");
