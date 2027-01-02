//! A project's tables as data: what its project file says, as one value
//! that names no type of the project (`docs/internal/files.md`).
//!
//! The server is to be compiled once and linked with this value. Until
//! then it is made beside the server (`src/tables_object.zig`), and the
//! server still reads the project file through `src/app.zig`.
//!
//! An operation and a status are numbers here, whose names are in the
//! tables. Nothing about the contents is promised by these types: a number
//! may be one no operation has, and a table may be too short. What is
//! promised is what `tables_check.zig` passed, and nothing reads a table
//! before it did.

const files = @import("files.zig");
const migrations = @import("migrations.zig");
const project = @import("project.zig");
const protocol = @import("protocol.zig");

/// An operation, by its number in `operations.json`. Every project has
/// `root`, which stands for no operation.
pub const Operation = enum(protocol.OperationValue) { root = 0, _ };

/// A status, by its number in the project file. Every project has `ok`, and
/// the scanner gives it 1. The number is on no wire and no disk.
pub const Status = enum(u16) { ok = 1, _ };

pub const Route = project.RouteType(Operation);

/// What the project file says of one operation.
pub const OperationSaid = struct {
    /// False for a number no operation has: every other field is then
    /// false or empty.
    exists: bool,
    /// The operation has a Zig handler, compiled into the server. The
    /// others are a sidecar's.
    native: bool,
    /// The operation may write (`Operation.is_mutation` of the file).
    mutation: bool,
    /// The operation is a worker (`Operation.is_worker` of the file).
    worker: bool,
    name: []const u8,
};

/// Every table of a project. "By operation" is an entry for each number up
/// to the highest one, as many as `operations` has, whether or not an
/// operation has the number. `tables_check.zig` holds every field to what
/// is said here, but where a field says that another does.
pub const Tables = struct {
    /// The source of the framework these tables were compiled from, as 32
    /// hex digits. First, because it says whether the rest can be read at
    /// all. Nobody reads or checks it yet: nothing is linked.
    source_id: [32]u8,
    /// The checksum of the operations' numbers and names, as the scanner
    /// made it from `operations.json`. A sidecar states its own in READY.
    registry_checksum: u32,
    /// The digest of the build these tables are of, which a sidecar's READY
    /// must state. Any value is a digest: there is nothing to check.
    build_digest: u128,
    /// The most bytes of a request's body the server reads: the parser's
    /// limit, and a connection's buffer.
    request_body_max: u32,
    /// The most bytes of the body a `route` returns. What a message holds
    /// follows from it, and from whether there is a worker (`body_max` in
    /// `src/app.zig`).
    route_body_max: u32,
    /// By operation: its name, and what kind it is. Read wherever an
    /// operation is told apart or named. The last entry is an operation's.
    operations: []const OperationSaid,
    /// By status number: its name, which is what crosses the wire. Empty for
    /// a number no status has, as for 0.
    status_names: []const []const u8,
    /// Method and pattern to operation, the winner of any two first. The
    /// router reads it. That no two take the same addresses is refused where
    /// the routes' index is made (`route_table.zig`), not by the check.
    routes: []const Route,
    /// By operation: the queries the server runs itself, before it calls the
    /// sidecar. Null where the sidecar declares them, or a Zig handler runs.
    prefetch_specs: []const ?project.PrefetchSpec,
    /// By operation: the names its prefetch returns its queries under, in
    /// order. Read by a CALL's text, not by the pipeline.
    prefetch_keys: []const []const []const u8,
    /// By operation: the statuses its handle may return. A sidecar's answer
    /// is held to them. Empty for a worker, and for an operation whose
    /// handler is gone.
    operation_statuses: []const []const Status,
    /// By operation: whether its page is sent again when what it read
    /// changed. Read where a stream is opened.
    live_operations: []const bool,
    /// By operation: how long a run of the worker may take. Null for what is
    /// no worker.
    worker_timeouts_ms: []const ?u32,
    /// By operation: what the framework submits when a run of the worker
    /// failed. Null for what is no worker.
    worker_failures: []const ?Operation,
    /// By operation: what a run of the worker may submit, in the order of
    /// their numbers. Empty for what is no worker.
    worker_operations: []const []const Operation,
    /// By operation: the time between two runs of the cron. Null for what is
    /// no cron. The crons' schedule is made from it.
    cron_intervals_ms: []const ?u32,
    /// The digest of the browser engine's file, which its address and its
    /// every answer hold. Zero where no page uses the engine, and where
    /// `development_engine` is given.
    engine_build: u128,
    /// By operation: whether a navigation to it is answered with the
    /// engine's document.
    engine_pages: []const bool,
    /// The files the server serves from its own memory, sorted by address.
    /// That each one's bytes give its digest is asked at the start, by
    /// `files.verify`, which hashes them.
    files: []const files.File,
    /// `schema.sql` and the migrations. That each one's bytes give its digest
    /// is asked at the start, by `migrations.digests_verify`.
    schema: migrations.Schema,
    /// A handler or a page packs files: the server takes uploads and needs a
    /// store.
    uses_pack: bool,
    /// A handle deletes packed files: a start is told how long their bytes
    /// are kept.
    uses_pack_delete: bool,
    /// The folder the project's own files are sent from in a build of
    /// `kissly dev`. Null in every other build.
    development_assets: ?[]const u8,
    /// Given in a build of `kissly dev`, whose server learns the engine's
    /// build from the files beside it (`build_learned` in `src/app.zig`):
    /// whether the pages use the engine. Null in every other build, where
    /// `engine_build` says it.
    development_engine: ?bool,
};
