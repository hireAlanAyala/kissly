//! A project's tables as data: what its project file says, as one value
//! that names no type of the project (`docs/internal/files.md`), and the one
//! symbol by which a program finds the value it is linked with (`get`).
//!
//! The value is an object of its own, compiled apart from
//! `src/tables_object.zig` and linked to every program that has a project
//! (`project_add` in `build_project.zig`). The framework is to be compiled
//! once, with no project; until then `src/app.zig` also reads the project
//! file when it is compiled.
//!
//! `Tables` is an ordinary struct, whose layout is the compiler's choice. It
//! is the same in the two objects because one compiler makes both from one
//! source, for one machine and in one mode. The source id stands for that: it
//! is in the symbol's name, so objects of two sources do not link, and it is
//! in the value, where `verify` reads it.
//!
//! An operation and a status are numbers here, whose names are in the
//! tables. Nothing about the contents is promised by these types: a number
//! may be one no operation has, and a table may be too short. What is
//! promised is what `tables_check.zig` passed, and nothing reads a table
//! before it did.

const std = @import("std");
const assert = std.debug.assert;
const build_options = @import("build_options");

const files = @import("files.zig");
const migrations = @import("migrations.zig");
const project = @import("project.zig");
const protocol = @import("protocol.zig");

/// The framework's source, as 32 hex digits: what the CLI that builds a
/// user's project says it is. In the repository's own builds it is 32 zeros:
/// one build makes both objects from the one source there is, so there is
/// nothing to tell apart.
pub const source_id: [32]u8 = build_options.framework_source_id;

comptime {
    for (source_id) |digit| {
        assert(std.ascii.isHex(digit));
        assert(!std.ascii.isUpper(digit));
    }
}

/// What `src/tables_object.zig` gives the value under.
pub const symbol_name = "framework_tables_" ++ source_id;

/// A pointer to the value and not the value: only a type whose layout the C
/// ABI fixes can be a symbol's own. Nothing but `get` may name this. A program
/// with no project has no such symbol, and the linker asks for what is named.
const linked = @extern(*const *const Tables, .{ .name = symbol_name });

/// The tables this program is linked with. Nothing of them may be read before
/// `verify` and then `tables_check.check` passed.
pub fn get() *const Tables {
    return linked.*;
}

pub const SourceError = error{TablesOfAnotherSource};

/// Whether the linked tables are of this framework's source: before this
/// nobody knows that their fields are where this source reads them.
pub fn verify() SourceError!void {
    return verify_source(get());
}

/// `verify`, of tables that are given.
pub fn verify_source(tables: *const Tables) SourceError!void {
    if (!std.mem.eql(u8, &tables.source_id, &source_id)) return error.TablesOfAnotherSource;
}

/// An operation, by its number in `operations.json`. Every project has
/// `root`, which stands for no operation.
pub const Operation = enum(protocol.OperationValue) {
    root = 0,
    _,

    /// The operation may write. An operation with no handler in the scan is
    /// taken for one that does.
    pub fn is_mutation(operation: Operation) bool {
        return operation.said().mutation;
    }

    /// The operation is a worker: it is run for a dispatch, never for a
    /// request.
    pub fn is_worker(operation: Operation) bool {
        return operation.said().worker;
    }

    /// What the linked tables say of the operation. The compiler takes any
    /// number for an operation, so a number that is none's is caught here: a
    /// number that was read from a frame, a log or a file is asked for first
    /// (`operation_from_value` in `src/app.zig`).
    pub fn said(operation: Operation) *const OperationSaid {
        const operations = get().operations;
        const value = @intFromEnum(operation);
        assert(value < operations.len);
        assert(operations[value].exists);
        return &operations[value];
    }
};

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
    /// The source of the framework these tables were compiled from
    /// (`source_id` above). It says whether the rest can be read at all, so it
    /// is at the start of the value whatever the other fields are: a layout
    /// puts what is aligned most first, and of those the first declared.
    source_id: [32]u8 align(16),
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

    comptime {
        assert(@offsetOf(Tables, "source_id") == 0);
    }
};
