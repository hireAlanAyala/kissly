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
const protocol = @import("protocol");

pub const RouteParams = adapter.context.RouteParams;
pub const Message = adapter.context.Message;
pub const HandleResult = adapter.context.HandleResult;
pub const Session = adapter.context.Session;
pub const RequestContext = adapter.context.RequestContextType;
pub const HandlerContext = adapter.context.HandlerContextType;

pub const WorkerContext = adapter.context.WorkerContextType;
/// What a worker reads the database by.
pub const ReadDb = adapter.worker.ReadDb;
/// `t.worker.<name>(id, data)`: a handle dispatches a worker.
pub const worker = adapter.worker.workers;
/// `t.action.<name>(id, data)`: a worker names the action its run ends in.
pub const action = adapter.worker.named;
// The three names of packed files, in this one place.
pub const pack = adapter.packs.pack_bytes;
pub const unpack = adapter.packs.unpack;
pub const pack_delete = adapter.packs.pack_delete;

pub const Storage = adapter.storage.Storage;
pub const Db = adapter.storage.Db;
pub const Page = adapter.Page;
/// `t.Queries(Prefetch)`: what a prefetch returns.
pub const Queries = adapter.storage.QueriesType;
pub const Blob = adapter.statement.Blob;

/// The most bytes of markup one answer may put on the page, in all its
/// pieces together.
pub const page_max = protocol.page_max;

/// Text into markup, escaped: `t.html.escaped`.
pub const html = struct {
    pub const escaped = protocol.html.escaped;
};
