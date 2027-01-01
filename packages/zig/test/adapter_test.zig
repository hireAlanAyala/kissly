//! The Zig adapter's tests (`zig build test-zig-adapter`), over the app
//! in `packages/zig/app/`.

test {
    _ = @import("vectors_test.zig");
    _ = @import("tables_test.zig");
    _ = @import("calls_test.zig");
    _ = @import("names_test.zig");
    _ = @import("cut_test.zig");
    _ = @import("leave_test.zig");
    _ = @import("one_trip_test.zig");
    _ = @import("refusals_test.zig");
    _ = @import("signal_test.zig");
    _ = @import("twice_test.zig");
    _ = @import("pipe_test.zig");
    _ = @import("packs_test.zig");
    _ = @import("worker_test.zig");
    _ = @import("worker_run_test.zig");
}
