//! The search of a page's markup for a control byte, for the native addon
//! (`controlHeld`, shm.c): the server's own search and its own set
//! (src/dte/control_bytes.zig), so the call that writes markup and the
//! server that takes it refuse the same.

const control_bytes = @import("control_bytes");

/// Whether the `length` bytes at `bytes` hold a control byte markup may not.
export fn markup_control_held(bytes: [*]const u8, length: usize) bool {
    return control_bytes.find(bytes[0..length], control_bytes.markup) != null;
}
