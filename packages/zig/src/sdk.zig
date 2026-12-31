//! What an action written in Zig imports, and all it imports:
//! `const t = @import("kissly");`. The Zig sidecar is working, not
//! official: `packages/zig/README.md` says what is missing.
//!
//! A name is here because every language has it, spelled as the language
//! spells it. One more is a decision for all of them, so the names are
//! written down in a test (`names_test.zig`) that another one fails. The
//! adapter's own parts are a module of their own (`root.zig`), which an
//! action is not given.

const adapter = @import("adapter");
const project = @import("project");
const protocol = @import("protocol");
const stdx = @import("stdx");

/// The project's operations and statuses, as the build wrote them.
pub const Operation = project.Operation;
pub const Status = project.Status;

pub const RouteParams = protocol.parse.RouteParams;
pub const Message = adapter.context.Message;
pub const HandleResult = adapter.context.HandleResult;
pub const Session = adapter.context.Session;
pub const RequestContextType = adapter.context.RequestContextType;
pub const HandlerContextType = adapter.context.HandlerContextType;
/// What `ctx.random` is.
pub const Random = adapter.context.Random;

pub const Storage = adapter.storage.Storage;
pub const Db = adapter.storage.Db;
pub const Page = adapter.Page;
pub const BoundedListType = adapter.storage.BoundedListType;
/// `t.Queries(Prefetch)`: what a prefetch returns.
pub const Queries = adapter.storage.QueriesType;
pub const Blob = adapter.statement.Blob;

/// The most bytes of markup one answer may put on the page, in all its
/// pieces together.
pub const page_max = protocol.page_max;

/// 32 lowercase hex digits as an id, or null.
pub const parse_uuid = stdx.parse_uuid;
/// Text into markup, escaped: `t.html.escaped`.
pub const html = struct {
    pub const escaped = protocol.html.escaped;
};
