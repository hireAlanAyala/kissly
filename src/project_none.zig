//! The project of a framework that is compiled with none: what `native.zig`
//! needs of one to compile, and nothing a project has.
//!
//! The module `project` of the framework's object (`framework_add` in
//! `build_project.zig`). Every project of a user is linked with that one
//! object, so no file of a project may be among what it is compiled from.
//! What the server knows of its project it reads in the tables it is linked
//! with (`dte/tables.zig`), and the handlers below are none: tables that
//! name a Zig handler are refused at the start (`differs` in `native.zig`).

/// `root` alone, which stands for no operation.
pub const Operation = enum(u16) {
    root = 0,

    pub fn is_mutation(operation: Operation) bool {
        return operation != .root;
    }

    pub fn is_worker(operation: Operation) bool {
        return operation != .root;
    }
};

/// `ok` alone, which every project has.
pub const Status = enum(u16) { ok = 1 };

/// No Zig handler is compiled in.
pub const handlers = struct {};

/// By operation: no worker.
pub const worker_timeouts_ms = [_]?u32{null};
