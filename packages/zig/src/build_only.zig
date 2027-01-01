//! What the build writes into the compiled copy of an action, and no
//! developer does: `@import("build_only")`. It is not in `t.`, whose
//! names are every language's (`sdk.zig`).

pub const signal_value = @import("adapter").signal.value;
