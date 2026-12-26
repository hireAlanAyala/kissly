// expect: 11: error[E0639]: cannot create non-exhaustive struct using struct expression
// expect: 25: error[E0639]: cannot create non-exhaustive struct using struct expression
// expect: 40: error[E0639]: cannot create non-exhaustive struct using struct expression
// expect: 56: error[E0639]: cannot create non-exhaustive struct using struct expression
// expect: 67: error[E0639]: cannot create non-exhaustive struct using struct expression
// expect: 79: error[E0639]: cannot create non-exhaustive struct using struct expression
// Only the SDK makes a context, of any phase: each is non_exhaustive.
use kissly::prelude::*;

pub fn prefetch(random: Draws) -> PrefetchCtx<NoData> {
    PrefetchCtx {
        action: "a",
        id: None,
        data: NoData,
        now: 1,
        now_us: 1000,
        visitor: None,
        user: None,
        random,
        dispatch: None,
    }
}

pub fn handle(random: Draws) -> HandleCtx<NoData, ()> {
    HandleCtx {
        action: "a",
        id: None,
        data: NoData,
        prefetched: (),
        now: 1,
        now_us: 1000,
        visitor: None,
        user: None,
        random,
        dispatch: None,
    }
}

pub fn render(random: Draws) -> RenderCtx<NoData, (), ()> {
    RenderCtx {
        action: "a",
        id: None,
        data: NoData,
        prefetched: (),
        status: (),
        now: 1,
        now_us: 1000,
        visitor: None,
        user: None,
        random,
        dispatch: None,
    }
}

pub fn live_prefetch() -> LivePrefetchCtx<NoData> {
    LivePrefetchCtx {
        action: "a",
        id: None,
        data: NoData,
        visitor: None,
        user: None,
        dispatch: None,
    }
}

pub fn live_handle() -> LiveHandleCtx<NoData, ()> {
    LiveHandleCtx {
        action: "a",
        id: None,
        data: NoData,
        prefetched: (),
        visitor: None,
        user: None,
        dispatch: None,
    }
}

pub fn live_render() -> LiveRenderCtx<NoData, (), ()> {
    LiveRenderCtx {
        action: "a",
        id: None,
        data: NoData,
        prefetched: (),
        status: (),
        visitor: None,
        user: None,
        dispatch: None,
    }
}
