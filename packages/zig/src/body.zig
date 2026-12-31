//! `t.parse`: the fields of a request's body, as a route reads them. The
//! readers are the server's (`src/dte/parse.zig`), which take any body and
//! assert that the field has a name: that is the action's to give, so it
//! is checked here and refused.

const protocol = @import("protocol");

const memory = @import("memory.zig");

const readers = protocol.parse;

/// The text of the field, its escapes read, in `out`. Null when it is
/// not there, is no text, or is longer than `out`.
pub fn json_string_field(body: []const u8, field: []const u8, out: []u8) ?[]const u8 {
    if (!field_check("json_string_field", field)) return null;
    return readers.json_string_field(body, field, out);
}

/// The field's whole number, or null when it is not there or is none.
pub fn json_u32_field(body: []const u8, field: []const u8) ?u32 {
    if (!field_check("json_u32_field", field)) return null;
    return readers.json_u32_field(body, field);
}

/// The field's true or false, or null when it is not there or is neither.
pub fn json_bool_field(body: []const u8, field: []const u8) ?bool {
    if (!field_check("json_bool_field", field)) return null;
    return readers.json_bool_field(body, field);
}

fn field_check(comptime call: []const u8, field: []const u8) bool {
    if (field.len > 0) return true;
    memory.refuse(.threw, "t.parse." ++ call ++ ": the field's name is empty", .{});
    return false;
}
