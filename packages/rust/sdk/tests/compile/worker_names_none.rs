// expect: 7: error[E0599]: no associated function or constant named `none`
// expect: 10: error[E0308]: mismatched types
// A worker's run ends by naming an action, on every path.
use kissly::prelude::*;

pub fn nothing_to_do(_: &WorkerCtx<NoData>, _: &mut WorkerDb) -> Named {
    Named::none()
}

pub fn forgets(_: &WorkerCtx<NoData>, _: &mut WorkerDb) -> Named {}
