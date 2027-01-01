//! What a render writes its answer on: `page`, its second parameter. Each
//! call adds a piece to one ordered list, and the browser applies the
//! list in the order it was written
//! (docs/internal/decision-render-writes-to-page.md). The rules are the
//! TypeScript SDK's (`packages/ts/src/items.ts`), and each is checked at
//! the call: what the server would refuse fails the request in the
//! render's name, nothing of it applied.
//!
//! A piece is `[kind: u8][len: u32 BE][bytes]`, one after another in
//! `memory.page` as they are written.

const std = @import("std");
const assert = std.debug.assert;
const stdx = @import("stdx");
const protocol = @import("protocol");

const json = @import("json.zig");
const memory = @import("memory.zig");
const packs = @import("packs.zig");

const wire = protocol.wire;
const ItemKind = wire.ItemKind;

pub const Page = struct {
    count: u8 = 0,
    /// The bytes of its markup, held to `page_max`.
    markup_size: u32 = 0,
    markup_any: bool = false,
    document: bool = false,
    /// It answers with a file, which is the whole answer.
    file: bool = false,

    /// Markup. `.{}` puts it where its own elements' ids say; a whole
    /// document is the only markup of its page. With one of `.append`,
    /// `.prepend`, `.before` and `.after`, a selector, it is put there
    /// beside the one element the selector names.
    pub fn html(page: *Page, markup: []const u8, place: anytype) void {
        const kind = comptime place_kind(@TypeOf(place));
        const document = document_is(markup);
        if (document and kind != .html) {
            return memory.refuse(.threw, "page.html: a whole document is not placed: " ++
                "`page.html(document, .{{}})` is the page", .{});
        }
        if (page.document or (document and page.markup_any)) {
            return memory.refuse(.threw, "page.html: a whole document is the only markup of " ++
                "its page, and this page has other markup", .{});
        }
        if (!std.unicode.utf8ValidateSlice(markup)) {
            return memory.refuse(.threw, "page.html: the markup is not UTF-8", .{});
        }
        if (protocol.control_bytes.find(markup, protocol.control_bytes.markup)) |index| {
            return memory.refuse(.threw, "page.html: the markup holds the control character " ++
                "0x{x:0>2} at {d}; only a tab, a line feed and a carriage return may be in it", .{
                markup[index], index,
            });
        }
        if (markup.len > protocol.page_max - page.markup_size) {
            return memory.refuse(.limit, "page.html: the page's markup would be {d} bytes; the " ++
                "most a response carries is {d} (page_max)", .{
                page.markup_size + markup.len, protocol.page_max,
            });
        }
        const selector: []const u8 = if (kind == .html) "" else @field(place, @tagName(kind));
        if (kind != .html and !selector_check("page.html", selector)) return;
        const start = page.piece_begin("page.html", kind) orelse return;
        if (kind != .html) {
            append(selector);
            append("\n");
        }
        append(markup);
        page.piece_end(start);
        page.markup_size += @intCast(markup.len);
        page.markup_any = true;
        page.document = document;
    }

    /// The one element `selector` names, taken away.
    pub fn remove(page: *Page, selector: []const u8) void {
        if (!selector_check("page.remove", selector)) return;
        const start = page.piece_begin("page.remove", .remove) orelse return;
        append(selector);
        page.piece_end(start);
    }

    /// New values for signals, by name: `.{ .count = 3 }`. An id, `ctx.id`,
    /// is its 32 hex digits as text, as in every language. A value of the
    /// type `u128` is an id: a count is never one.
    pub fn sig(page: *Page, values: anytype) void {
        comptime signals_check(@TypeOf(values));
        inline for (@typeInfo(@TypeOf(values)).@"struct".fields) |field| {
            if (field.type == ?u128 and @field(values, field.name) == null) {
                return memory.refuse(.threw, "page.sig's values: `{s}` is null; a signal is a " ++
                    "bool, a number, text or an id", .{field.name});
            }
        }
        page.json_piece("page.sig", .signals, values);
    }

    /// JavaScript the browser runs at its turn, with the values it reads
    /// by name. The code is fixed when the action is compiled: a value of
    /// the request goes in `values`, `.{}` when there is none.
    pub fn run(page: *Page, comptime code: []const u8, values: anytype) void {
        comptime struct_check("page.run", @TypeOf(values));
        page.json_piece("page.run", .js, .{ .code = code, .values = values });
    }

    /// A packed file, as the row holds its name: the browser is sent to
    /// it, and nothing else is on the page. `.{}` shows it; `.{ .download
    /// = "payslip.pdf" }` has it saved under that name.
    pub fn pack(page: *Page, name: []const u8, shown: anytype) void {
        if (memory.refused() != null) return;
        const download = download_read(shown) orelse return;
        if (packs.shape(name, false) == null) {
            return memory.refuse(.threw, "page.pack: name is no file's name; it is what a " ++
                "row holds of a packed file (/engine-pack/...). Where a row may have no " ++
                "file, ask that first and write something else on the page", .{});
        }
        if (page.count > 0) {
            return memory.refuse(.threw, "page.pack: a file is the whole answer, and this " ++
                "page has other pieces", .{});
        }
        const start = page.piece_begin("page.pack", .pack) orelse return;
        append(name);
        append("\n");
        append(download);
        page.piece_end(start);
        page.file = true;
    }

    fn json_piece(
        page: *Page,
        comptime call: []const u8,
        comptime kind: ItemKind,
        values: anytype,
    ) void {
        const start = page.piece_begin(call, kind) orelse return;
        var writer: json.Writer = .{
            .audience = .browser,
            .buffer = memory.page[memory.page_used..],
            .what = call ++ "'s values",
        };
        const written = writer.value(values, "values", 0);
        // What was written of a value that was refused is cleared too.
        memory.page_used += writer.used;
        written catch return;
        page.piece_end(start);
    }

    /// Where the piece begins, or null when it is refused.
    fn piece_begin(page: *const Page, call: []const u8, kind: ItemKind) ?u32 {
        assert(page.count <= wire.items_max);
        if (memory.refused() != null) return null;
        if (page.file) {
            memory.refuse(.threw, "{s}: this page answers with a file (page.pack), which is " ++
                "the whole answer", .{call});
            return null;
        }
        if (page.count == wire.items_max) {
            memory.refuse(.limit, "{s}: a render writes at most {d} pieces (items_max)", .{
                call, wire.items_max,
            });
            return null;
        }
        const start = memory.page_used;
        // The length's place, written when it is known.
        append(&.{ @intFromEnum(kind), 0, 0, 0, 0 });
        return start;
    }

    fn piece_end(page: *Page, start: u32) void {
        if (memory.refused() != null) return;
        const header_end = start + wire.item_header_size;
        assert(memory.page_used >= header_end);
        const size = memory.page_used - header_end;
        std.mem.writeInt(u32, memory.page[start + 1 ..][0..4], size, .big);
        page.count += 1;
    }
};

fn append(bytes: []const u8) void {
    if (memory.refused() != null) return;
    if (bytes.len > memory.page_size - memory.page_used) {
        return memory.refuse(.limit, "the page's pieces are more than the {d} bytes an answer " ++
            "holds (frame_max)", .{memory.page_size});
    }
    stdx.copy_disjoint(.exact, u8, memory.page[memory.page_used..][0..bytes.len], bytes);
    memory.page_used += @intCast(bytes.len);
}

const shown_words = "`.{}`, or `.{ .download = \"payslip.pdf\" }`";

/// The name to save a file under, or empty: a file's name and not a path,
/// as the server holds it to (`pack_store.download_check`). Null when it
/// was refused.
fn download_read(shown: anytype) ?[]const u8 {
    comptime {
        const info = @typeInfo(@TypeOf(shown));
        if (info != .@"struct") @compileError("page.pack(name, shown): shown is " ++ shown_words);
        const fields = info.@"struct".fields;
        if (fields.len > 1 or
            (fields.len == 1 and !std.mem.eql(u8, fields[0].name, "download")) or
            (fields.len == 1 and !text_is(fields[0].type)))
        {
            @compileError("page.pack(name, shown): shown is " ++ shown_words);
        }
    }
    if (@typeInfo(@TypeOf(shown)).@"struct".fields.len == 0) return "";
    const download: []const u8 = shown.download;
    if (download.len == 0) {
        memory.refuse(.threw, "page.pack: download is empty; it is the name the file is " ++
            "saved under, or left out for a file that is shown", .{});
    } else if (download.len > protocol.pack_limits.download_max) {
        memory.refuse(.limit, "page.pack: download is {d} bytes; the most is {d} " ++
            "(pack_download_max)", .{ download.len, protocol.pack_limits.download_max });
    } else if (!std.unicode.utf8ValidateSlice(download)) {
        memory.refuse(.threw, "page.pack: download is not UTF-8", .{});
    } else for (download) |byte| switch (byte) {
        0...31, 127, '/', '\\' => {
            memory.refuse(.threw, "page.pack: download is \"{s}\"; a file's name holds no " ++
                "slash and no control character", .{download});
            break;
        },
        else => {},
    };
    return if (memory.refused() == null) download else null;
}

const place_words = "`.{}`, or one of `.{ .append = selector }`, `.{ .prepend = selector }`, " ++
    "`.{ .before = selector }` and `.{ .after = selector }`";

fn place_kind(comptime Place: type) ItemKind {
    if (@typeInfo(Place) != .@"struct") {
        @compileError("page.html(markup, place): place is " ++ place_words);
    }
    const fields = @typeInfo(Place).@"struct".fields;
    if (fields.len == 0) return .html;
    const kind = std.meta.stringToEnum(ItemKind, fields[0].name);
    if (fields.len > 1 or kind == null or !kind.?.places()) {
        @compileError("page.html(markup, place): place is " ++ place_words);
    }
    return kind.?;
}

fn struct_check(comptime call: []const u8, comptime Values: type) void {
    const info = @typeInfo(Values);
    if (info != .@"struct" or (info.@"struct".is_tuple and info.@"struct".fields.len > 0)) {
        @compileError(call ++ ": the values are given by name, `.{ .count = 3 }`; this is " ++
            @typeName(Values));
    }
}

pub fn text_is(comptime Given: type) bool {
    return switch (@typeInfo(Given)) {
        .pointer => |info| (info.size == .slice and info.child == u8) or
            (info.size == .one and @typeInfo(info.child) == .array and
                @typeInfo(info.child).array.child == u8),
        else => false,
    };
}

/// Whether a signal holds a value of the type: a bool, a number, text, or
/// an id. An id that is null is refused when it is given.
pub fn signal_is(comptime Given: type) bool {
    return Given == ?u128 or text_is(Given) or switch (@typeInfo(Given)) {
        .bool, .int, .comptime_int, .float, .comptime_float => true,
        else => false,
    };
}

fn signals_check(comptime Values: type) void {
    struct_check("page.sig", Values);
    for (@typeInfo(Values).@"struct".fields) |field| {
        if (!signal_is(field.type)) @compileError("page.sig: `" ++ field.name ++ "` is a " ++
            @typeName(field.type) ++ "; a signal is a bool, a number, text or an id");
    }
}

/// What is wrong with a selector is refused; whether it names one element
/// is the browser's to find.
fn selector_check(call: []const u8, selector: []const u8) bool {
    if (selector.len == 0) {
        memory.refuse(.threw, "{s}: the selector is empty; it names the one element to " ++
            "change", .{call});
    } else if (selector.len > wire.selector_max) {
        memory.refuse(.limit, "{s}: the selector is {d} bytes; the most is {d} " ++
            "(selector_max)", .{ call, selector.len, wire.selector_max });
    } else if (!std.unicode.utf8ValidateSlice(selector)) {
        memory.refuse(.threw, "{s}: the selector is not UTF-8", .{call});
    } else if (protocol.control_bytes.find(selector, .{ .allowed = "" })) |index| {
        memory.refuse(.threw, "{s}: the selector holds the control character 0x{x:0>2} at " ++
            "{d}; it holds none", .{ call, selector[index], index });
    }
    return memory.refused() == null;
}

/// Markup that is a whole document: it begins, after white space, with
/// `<!doctype` or `<html`, in any case.
fn document_is(markup: []const u8) bool {
    const text = std.mem.trimLeft(u8, markup, &std.ascii.whitespace);
    return std.ascii.startsWithIgnoreCase(text, "<!doctype") or
        std.ascii.startsWithIgnoreCase(text, "<html");
}
