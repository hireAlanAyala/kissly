//! What Kissly's build takes from its own application, as one module
//! (`compile_add` in the repository's `build.zig`). The application's
//! actions import the files beside them by their names. One module and not
//! one a file: these files import each other, and Zig takes a file into one
//! module only.

pub const emit = @import("compile_emit.zig");
pub const facts = @import("compile_facts.zig");
pub const files = @import("compile_files.zig");
pub const limits = @import("limits.zig");
pub const parts = @import("parts.zig");
pub const lines = @import("compile_lines.zig");
pub const scan = @import("compile_scan.zig");
pub const take = @import("compile_take.zig");
