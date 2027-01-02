//! Kissly's SDK for handlers written in Rust: what a Rust project's phases
//! are compiled with, and what answers the server's CALLs.
//!
//! It depends on std alone. Every number of the wire is the server's own,
//! generated from its declarations (`protocol_generated`), and every
//! primitive here is checked against the vectors the server writes
//! (`packages/vectors/`): the CRC-32 of the control socket's frames, the
//! SHA-256 and HMAC the handlers' randomness is drawn with, the draws
//! themselves, and the server's verdict on JSON in each place it goes
//! (`json`).
//!
//! Above them, the data of the wire: a statement's parameters (`value`),
//! row sets and a row read into a struct (`rows`), each CALL decoded
//! (`call`) and each answer encoded (`answer`), a request as a route is
//! given it (`route`), the page a render writes (`items`) and its markup
//! (`html`, `html!`). Every limit a developer's call can pass is refused
//! at that call, as a failure of class `limit` (`failure`).
//!
//! Above those, what a developer's phases are written against: a typed
//! context for each phase (`context`), the three `db` types (`db`), what
//! a phase returns beyond its own types (`outcome`), and the prelude the
//! build puts in scope of each of the project's files. The code the
//! build writes around a project's files calls `__sdk_glue`, which a
//! project's own source does not name.
//!
//! And the loop that runs them: a request process's CALLs answered
//! (`dispatch`: the capture and its check, the one-trip check, handle
//! and render), a worker's runs (`worker_host`), replay's (`replay`),
//! those of a test's steps (`worker_run`),
//! each phase inside the failure boundary (`boundary`).
//!
//! And the program: what the `main` the build writes calls (`program`),
//! which serves a running server through the core under every sidecar
//! (`binding`, the one file with `unsafe`) or answers a pipe's CALLs.

// `unsafe` is refused, but in the modules tidy names
// (`rust_unsafe_files`, src/tidy.zig), each of which lifts this itself;
// there, each block says why it is sound.
#![deny(unsafe_code)]
#![warn(clippy::undocumented_unsafe_blocks)]
// tidy's 70 lines for a Zig function (clippy.toml).
#![warn(clippy::too_many_lines)]

// The failure boundary (4.9) catches a phase's panic and answers its
// CALL with a failure: with `panic = "abort"` every panic, the start's
// probe of the panic hook first, ends the process with no word. The
// build forces unwinding (4.12); this says so to any other build.
#[cfg(panic = "abort")]
compile_error!(
    "kissly needs `panic = \"unwind\"`: a phase's panic fails its CALL and the \
     process answers the next, which an aborting build cannot do (it would end at \
     the first panic, the SDK's own start probe among them)"
);

pub mod answer;
mod binding;
// Written by src/sidecar_core_rust.zig: its form is the generator's,
// and it has every status the core has, of which a process meets some.
#[rustfmt::skip]
#[allow(dead_code)]
mod binding_generated;
mod boundary;
pub mod call;
pub mod context;
pub mod crc;
mod data;
pub mod db;
mod dispatch;
pub mod failure;
mod glue;
pub mod html;
pub mod id;
pub mod items;
pub mod json;
pub mod outcome;
mod program;
// Written by src/dte/rust_constants.zig: its form is the generator's,
// held to tidy's rules for every `.rs` file, and not rustfmt's.
#[rustfmt::skip]
pub mod protocol_generated;
pub mod random;
mod replay;
pub mod route;
pub mod rows;
pub mod sha256;
mod signal;
pub mod value;
pub mod worker;
mod worker_host;
mod worker_run;

// Where a unit test reads the server's vectors from, as the tests of
// tests/ do.
#[cfg(test)]
#[path = "../tests/json/folder.rs"]
mod vectors_folder;

pub use answer::Rows;
pub use call::{CallOrder, Method};
pub use context::{
    HandleCtx, LiveHandleCtx, LivePrefetchCtx, LiveRenderCtx, NoData, PrefetchCtx, RenderCtx,
};
pub use db::{PrefetchDb, WriteDb, Written};
pub use html::Html;
pub use id::Id;
pub use items::Page;
pub use outcome::{Outcome, Routed, Submitted, Worker};
pub use random::Draws;
pub use route::{Body, Request};
pub use worker::{Action, Named, QueryError, RunFailed, Signal, WorkerCtx, WorkerDb};

/// What the build puts in scope of each of a project's files, before
/// the file: the file needs no `use` of the SDK's.
pub mod prelude {
    pub use crate::items::{Given, Place};
    pub use crate::{
        Action, Body, CallOrder, Draws, HandleCtx, Html, Id, LiveHandleCtx, LivePrefetchCtx,
        LiveRenderCtx, Method, Named, NoData, Outcome, Page, PrefetchCtx, PrefetchDb, QueryError,
        RenderCtx, Request, Routed, Rows, RunFailed, Signal, Submitted, Worker, WorkerCtx,
        WorkerDb, WriteDb, Written, html, params,
    };
}

/// What the code the build writes calls (4.7): the readers and writers
/// of a project's types, the plan of its queries, and the functions that
/// hand an action's phases to the SDK. Not for a project's own source.
#[doc(hidden)]
pub mod __sdk_glue {
    pub use crate::boundary::Assertions;
    pub use crate::data::{
        Field, Object, Out, ReadError, field, field_option_with, field_with, field_write,
        field_write_with, map, map_write, object, object_write, option, option_write, vec,
        vec_write,
    };
    pub use crate::dispatch::{Kind, Operation, Process, Table, TableRoute};
    pub use crate::glue::{
        Call, Glue, Key, NoData, Row, Sets, WorkerGlue, action_name, cell, live, many,
        no_data_read, no_data_write, one, request, submitted, worker, worker_name,
    };
    pub use crate::items::page_read;
    pub use crate::json::Value as JsonValue;
    pub use crate::program::{Program, main};
    pub use crate::protocol_generated::QueryMode;
    pub use crate::replay::replay;
    pub use crate::route::Route;
    pub use crate::rows::{CellType, Cells};
    pub use crate::signal::signal_value;
    pub use crate::worker_host::{Ended, Turns, Unserved, WorkerEntry, WorkerProcess, WorkerTable};
}
