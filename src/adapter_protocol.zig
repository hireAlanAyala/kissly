//! What an adapter written in Zig takes from the server: the functions
//! that read a CALL, the limits, and the types both sides share. The root
//! of a module of its own, `protocol`, because a file belongs to one
//! module and these belong to `src/dte/`.
//!
//! What is here only reads. An adapter writes its answers with code of
//! its own, held to `packages/vectors`: one that wrote them with the
//! server's functions would agree with the server whatever either said.

const http_response = @import("dte/http_response.zig");
const project = @import("dte/project.zig");

pub const wire = @import("dte/protocol.zig");
pub const http = @import("dte/http.zig");
pub const html = @import("dte/html.zig");
pub const parse = @import("dte/parse.zig");
pub const control_bytes = @import("dte/control_bytes.zig");
pub const handler_random = @import("dte/handler_random.zig");
pub const query_string = @import("dte/query_string.zig");
pub const route_table = @import("dte/route_table.zig");

pub const RouteType = project.RouteType;

/// The most bytes of markup one answer carries.
pub const page_max = http_response.answer_page_max;
/// Packed files: the most of them a call's data names, the most a handle
/// deletes, and the most bytes of a name and of the name one is saved
/// under.
pub const pack_fields_max = @import("dte/pack_fields.zig").fields_max;
pub const pack_deletes_max = @import("dte/pack_fields.zig").deletes_max;
pub const pack_name_max = @import("dte/pack_name.zig").name_size_max;
pub const pack_download_max = @import("dte/pack_store.zig").download_size_max;
/// The deepest the JSON of a render's item may nest.
pub const json_depth_max = @import("dte/json_validate.zig").depth_max;
