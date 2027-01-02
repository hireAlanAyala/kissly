//! How a worker's run ends: by the action it names. A run that names none
//! cannot be written: `Named` is what a worker returns, and only an action
//! makes one.

use kissly::prelude::*;

use crate::action;
use crate::run_ended::Ended;

pub struct Given {
    pub at: String,
    pub text: String,
}

// [worker] .end_run
// timeout 30s
// failed .run_failed
pub fn end_run(ctx: &WorkerCtx<Given>, _: &mut WorkerDb) -> Named {
    assert!(!ctx.data.at.is_empty());
    Named::action(action::run_ended, ctx.id, Ended { text: ctx.data.text.clone() })
}
