// expect: 19: error[E0277]: a worker cannot return `std::result::Result<kissly::Named, std::string:
// A worker's error is the SDK's RunFailed, which `?` makes of any error
// and which keeps the file and line: an error of another type would fail
// the run without saying where.
use kissly::__sdk_glue::{self as glue, Object, ReadError, WorkerGlue};
use kissly::prelude::*;

pub fn sends(_: &WorkerCtx<NoData>, _: &mut WorkerDb) -> Result<Named, String> {
    Err(String::from("no"))
}

fn read(_: &mut Object<'_>) -> Result<NoData, ReadError> {
    Ok(NoData)
}

static SENDS: WorkerGlue<NoData> = WorkerGlue { worker: "sends", timeout_ms: 1, data_read: read };

pub fn handed(call: &mut glue::Call) {
    glue::worker(call, &SENDS, sends);
}
