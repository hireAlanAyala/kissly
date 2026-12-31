//! What an action written in Zig imports, and all it imports:
//! `const t = @import("kissly");`. The Zig sidecar is working, not
//! official: `packages/zig/README.md` says what is missing.
//!
//! The end of the file is the adapter's, for the program that runs a
//! project's actions and its tests; an action uses none of it.

const project = @import("project");
const protocol = @import("protocol");
const stdx = @import("stdx");

const context = @import("context.zig");
const statement = @import("statement.zig");
const storage = @import("storage.zig");

/// The project's operations and statuses, as the build wrote them.
pub const Operation = project.Operation;
pub const Status = project.Status;

pub const RouteParams = protocol.parse.RouteParams;
pub const Message = context.Message;
pub const HandleResult = context.HandleResult;
pub const Session = context.Session;
pub const RequestContextType = context.RequestContextType;
pub const HandlerContextType = context.HandlerContextType;

pub const Storage = storage.Storage;
pub const Db = storage.Db;
pub const Page = @import("page.zig").Page;
pub const BoundedListType = storage.BoundedListType;
/// `t.Queries(Prefetch)`: what a prefetch returns.
pub const Queries = storage.QueriesType;
pub const Blob = statement.Blob;

/// 32 lowercase hex digits as an id, or null.
pub const parse_uuid = stdx.parse_uuid;
/// The fields of a request's body: `t.parse.json_string_field`.
pub const parse = @import("body.zig");
/// Text into markup, escaped: `t.html.escaped`.
pub const html = protocol.html;

// =====================================================================
// The adapter's own
// =====================================================================

pub const AdapterType = @import("adapter.zig").AdapterType;
pub const encode = @import("encode.zig");
pub const json = @import("json.zig");
pub const memory = @import("memory.zig");
pub const replay_pipe = @import("replay_pipe.zig");
pub const Rows = @import("rows.zig").Rows;
