//! The action a run of `end_run` names.

use kissly::prelude::*;

pub struct Ended {
    pub text: String,
}

pub struct Prefetched {}

pub enum Status {
    Ok,
}

// [prefetch] .run_ended
pub fn prefetch(_: &PrefetchCtx<Ended>, _: &mut PrefetchDb) -> Prefetched {
    Prefetched {}
}

// [handle] .run_ended
pub fn handle(_: &HandleCtx<Ended, Prefetched>, _: &mut WriteDb) -> Status {
    Status::Ok
}
