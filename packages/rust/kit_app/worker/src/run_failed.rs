//! The action of a run of `end_run` that failed.

use kissly::prelude::*;

pub struct Failed {
    pub worker: String,
    pub ended: String,
    pub reason: String,
}

pub struct Prefetched {}

pub enum Status {
    Ok,
}

// [prefetch] .run_failed
pub fn prefetch(_: &PrefetchCtx<Failed>, _: &mut PrefetchDb) -> Prefetched {
    Prefetched {}
}

// [handle] .run_failed
pub fn handle(_: &HandleCtx<Failed, Prefetched>, _: &mut WriteDb) -> Status {
    Status::Ok
}
