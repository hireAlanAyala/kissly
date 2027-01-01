//! What the Rust compiler says of a developer's own code, at the
//! developer's own lines: `compiler_said.zig`, for a project in Rust.
//!
//! The compiler is given the package the build wrote
//! (`annotation_rust_glue.zig`): a copy of each file of the project's, with
//! every line where it was, and beside each a file of glue. So its words
//! are of three places:
//!
//! - `src/orders.rs`: the developer's own file and line, as it is.
//! - `src/orders.glue.rs`: a line of the glue, which ends with the place
//!   it was written for. The error is said at that place, without the glue.
//! - `sdk/src/...`: the SDK's. A note that shows a method's declaration
//!   helps and stays; one that names the glue's own calls says nothing a
//!   developer can act on, and goes.
//!
//! Warnings of the developer's code stay. What cargo and the steps of our
//! build say of themselves goes, as in `compiler_said.zig`; and when no
//! error is left that has a place, the fault is ours, and all of it is said.

const std = @import("std");
const testing = std.testing;
const compiler_said = @import("compiler_said.zig");

/// The most of one file of glue that is read. What it bounds: this
/// process's memory. Why this number: far more than a file's glue is.
const glue_size_max = 64 * 1024 * 1024;

pub const Filter = struct {
    arena: std.mem.Allocator,
    /// The package the compiler was given, where its files of glue are.
    package: std.fs.Dir,
    /// What is not the Rust compiler's: our build's, and Zig's own.
    build: compiler_said.Filter,
    /// The message being read, whole lines, which an empty one ends.
    message: std.ArrayListUnmanaged([]const u8) = .empty,
    /// The errors said, each at a place, and what was said: the title and
    /// the place. One field of glue is wrong in up to three lines of it.
    errors: u32 = 0,
    said: std.ArrayListUnmanaged([]const u8) = .empty,
    /// All that came, for a failure none of whose errors has a place.
    whole: std.ArrayListUnmanaged(u8) = .empty,
    /// The line to come is the command that failed.
    command_next: bool = false,

    pub fn init(arena: std.mem.Allocator, package: std.fs.Dir) Filter {
        return .{ .arena = arena, .package = package, .build = .{ .arena = arena } };
    }

    /// Whole lines, as they came, colours and all.
    pub fn lines(filter: *Filter, writer: anytype, text: []const u8) !void {
        if (filter.whole.items.len + text.len <= compiler_said.left_out_max) {
            try filter.whole.appendSlice(filter.arena, text);
        }
        var rest = text;
        while (rest.len > 0) {
            const size = if (std.mem.indexOfScalar(u8, rest, '\n')) |at| at + 1 else rest.len;
            try filter.line(writer, rest[0..size]);
            rest = rest[size..];
        }
    }

    fn line(filter: *Filter, writer: anytype, text: []const u8) !void {
        const plain = try filter.plain_of(text);
        if (filter.command_next) {
            filter.command_next = false;
            return;
        }
        if (message_starts(plain)) {
            try filter.message_end(writer);
            if (command_follows(plain)) {
                filter.command_next = true;
                return;
            }
            return filter.message.append(filter.arena, try filter.arena.dupe(u8, text));
        }
        if (filter.message.items.len > 0) {
            if (plain.len == 0) return filter.message_end(writer);
            return filter.message.append(filter.arena, try filter.arena.dupe(u8, text));
        }
        if (plain.len > 0) try filter.build.lines(writer, text);
    }

    fn plain_of(filter: *Filter, text: []const u8) ![]const u8 {
        const plain = try compiler_said.colours_removed(filter.arena, text);
        return std.mem.trimRight(u8, plain, " \r\n");
    }

    /// Write the message that was read, as the developer is to have it.
    fn message_end(filter: *Filter, writer: anytype) !void {
        const message = filter.message.items;
        defer filter.message.clearRetainingCapacity();

        if (message.len == 0) return;
        const title = try filter.plain_of(message[0]);
        if (cargo_says(title)) return;
        const is_error = std.mem.startsWith(u8, title, "error");
        const place = try filter.message_place(message);
        switch (place) {
            // Ours: said whole when nothing else is (`end`).
            .none => if (is_error) return,
            .generated => return,
            .glue => |mark| {
                // The glue allows itself what the compiler warns of.
                if (!is_error) return;
                if (try filter.said_already(title, mark)) return;
                try writer.print("{s}\n --> {s}\n", .{
                    std.mem.trimRight(u8, message[0], "\r\n"), mark,
                });
                try filter.sections_write(writer, message[1..], .glue);
            },
            .own => |own| {
                if (try filter.said_already(title, own)) return;
                try writer.writeAll(message[0]);
                try filter.sections_write(writer, message[1..], .own);
            },
        }
        if (is_error and place != .none) filter.errors += 1;
        try writer.writeAll("\n");
    }

    fn said_already(filter: *Filter, title: []const u8, place: []const u8) !bool {
        const key = try std.fmt.allocPrint(filter.arena, "{s}\n{s}", .{ title, place });
        for (filter.said.items) |said| if (std.mem.eql(u8, said, key)) return true;
        try filter.said.append(filter.arena, key);
        return false;
    }

    const MessagePlace = union(enum) {
        none,
        /// The developer's file, the SDK's or the compiler's: as written.
        own: []const u8,
        /// A line of glue, and the place at its end.
        glue: []const u8,
        /// The file the build writes of the whole program.
        generated,
    };

    /// Where a message is: its first `-->`.
    fn message_place(filter: *Filter, message: []const []const u8) !MessagePlace {
        for (message[1..]) |text| {
            const plain = try filter.plain_of(text);
            const at = arrow_place(plain) orelse continue;
            if (std.mem.startsWith(u8, at, "src/main.rs:")) return .generated;
            if (std.mem.indexOf(u8, at, glue_ending) == null) return .{ .own = at };
            return .{ .glue = try filter.glue_mark(at) };
        }
        return .none;
    }

    /// `src/orders.glue.rs:14:9` as the place line 14 ends with; the
    /// developer's file alone for a line that has none.
    fn glue_mark(filter: *Filter, at: []const u8) ![]const u8 {
        const name_end = std.mem.indexOf(u8, at, glue_ending).?;
        const own = try std.fmt.allocPrint(filter.arena, "{s}.rs", .{at[0..name_end]});
        var parts = std.mem.splitScalar(u8, at[name_end + glue_ending.len ..], ':');
        const number = std.fmt.parseInt(u32, parts.first(), 10) catch return own;
        const path = at[0 .. name_end + glue_ending.len - 1];
        const glue = filter.package.readFileAlloc(filter.arena, path, glue_size_max) catch
            return own;
        var glue_lines = std.mem.splitScalar(u8, glue, '\n');
        var line_number: u32 = 1;
        while (glue_lines.next()) |text| : (line_number += 1) {
            if (line_number != number) continue;
            const mark = std.mem.lastIndexOf(u8, text, mark_before) orelse return own;
            return text[mark + " // ".len ..];
        }
        return own;
    }

    /// What follows a message's title, in parts: what is under its first
    /// place, then each `note` and `help`. A part that names the glue goes;
    /// so does the first of a message in the glue, which shows its line,
    /// but for the `= note` lines under it.
    fn sections_write(
        filter: *Filter,
        writer: anytype,
        message: []const []const u8,
        first: enum { own, glue },
    ) !void {
        var start: usize = 0;
        var is_first = true;
        while (start < message.len) {
            var past = start + 1;
            while (past < message.len) : (past += 1) {
                if (section_starts(try filter.plain_of(message[past]))) break;
            }
            const section = message[start..past];
            start = past;
            const leading = is_first and !section_starts(try filter.plain_of(section[0]));
            is_first = false;
            if (leading) {
                try filter.leading_write(writer, section, first == .glue);
            } else if (!try filter.names_glue(section)) {
                for (section) |text| try writer.writeAll(text);
            }
        }
    }

    /// The part under a message's first place. Within it, `:::` begins the
    /// lines of another file, and `=` a note of its own.
    fn leading_write(
        filter: *Filter,
        writer: anytype,
        section: []const []const u8,
        of_glue: bool,
    ) !void {
        var kept = !of_glue;
        var note_start: ?usize = null;
        for (section, 0..) |text, index| {
            const plain = std.mem.trimLeft(u8, try filter.plain_of(text), " ");
            if (std.mem.startsWith(u8, plain, "= ")) {
                // To the next note: its text may go on for lines.
                var past = index + 1;
                while (past < section.len) : (past += 1) {
                    const next = std.mem.trimLeft(u8, try filter.plain_of(section[past]), " ");
                    if (std.mem.startsWith(u8, next, "= ")) break;
                }
                kept = !try filter.names_glue(section[index..past]);
                note_start = index;
            } else if (note_start == null and std.mem.startsWith(u8, plain, "::: ")) {
                kept = std.mem.indexOf(u8, plain, glue_ending) == null;
            }
            if (kept) try writer.writeAll(text);
        }
    }

    fn names_glue(filter: *Filter, section: []const []const u8) !bool {
        for (section) |text| {
            const plain = try filter.plain_of(text);
            for ([_][]const u8{ glue_ending, "__sdk", "sdk/src/glue" }) |internal| {
                if (std.mem.indexOf(u8, plain, internal) != null) return true;
            }
        }
        return false;
    }

    /// After the last line: `compiler_said.Filter.end`.
    pub fn end(filter: *Filter, writer: anytype, failed: bool) !void {
        try filter.message_end(writer);
        if (!failed) return;
        // Our own build's, or an error at no place of the developer's.
        if (filter.errors == 0) {
            if (filter.build.errors > 0) return filter.build.end(writer, true);
            return writer.writeAll(filter.whole.items);
        }
        try writer.print("error: the build stopped: {d} {s}, in the words of Rust's compiler\n", .{
            filter.errors,
            if (filter.errors == 1) "error" else "errors",
        });
    }
};

/// What the glue of `src/orders.rs` is called, before its line.
const glue_ending = ".glue.rs:";
/// What a line of glue has before the place it is of
/// (`annotation_rust_glue.zig`, `Mark`).
const mark_before = " // src/";

/// Whether a line begins a message of the compiler's or of cargo's.
fn message_starts(plain: []const u8) bool {
    for ([_][]const u8{ "error", "warning" }) |level| {
        if (!std.mem.startsWith(u8, plain, level)) continue;
        const rest = plain[level.len..];
        if (std.mem.startsWith(u8, rest, ": ") or std.mem.startsWith(u8, rest, "[")) return true;
    }
    return false;
}

/// Our build's own, whose next line is a command of its.
fn command_follows(title: []const u8) bool {
    for ([_][]const u8{
        "error: the following command exited with error code ",
        "error: the following command failed with ",
        "error: the following build command failed with ",
    }) |command| if (std.mem.startsWith(u8, title, command)) return true;
    return false;
}

/// What cargo says of a program it did not get, and the compiler of its
/// own count: the developer is told once, at the end.
fn cargo_says(title: []const u8) bool {
    for ([_][]const u8{
        "error: could not compile ",
        "error: aborting due to ",
        "warning: `actions` (",
        "warning: build failed, waiting for other jobs",
    }) |said| if (std.mem.startsWith(u8, title, said)) return true;
    return false;
}

fn section_starts(plain: []const u8) bool {
    return std.mem.startsWith(u8, plain, "note: ") or std.mem.startsWith(u8, plain, "help: ");
}

/// The place after a line's `-->`.
fn arrow_place(plain: []const u8) ?[]const u8 {
    const text = std.mem.trimLeft(u8, plain, " ");
    const arrow = "--> ";
    if (!std.mem.startsWith(u8, text, arrow)) return null;
    return text[arrow.len..];
}

// =====================================================================
// Tests
// =====================================================================

const test_glue =
    \\// Written by the build from src/a.rs: do not edit.
    \\        tags: glue::field(o, "tags")?, // src/a.rs:5
    \\    glue::field_write(out, "tags", &d.tags); // src/a.rs:5
    \\        super::render, // src/a.rs:40
    \\
;

fn filter_test(text: []const u8, expected: []const u8) !void {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.makePath("src");
    try tmp.dir.writeFile(.{ .sub_path = "src/a.glue.rs", .data = test_glue });
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    var said: std.ArrayListUnmanaged(u8) = .empty;
    var filter: Filter = .init(arena, tmp.dir);
    try filter.lines(said.writer(arena), text);
    try filter.end(said.writer(arena), true);
    try testing.expectEqualStrings(expected, said.items);
}

const after =
    \\error: could not compile `actions` (bin "actions") due to 1 previous error
    \\install
    \\+- install /home/a/app/framework/rust/target/release/actions to actions
    \\   +- cargo build failure
    \\error: the following command exited with error code 101:
    \\sh -c set -eu; ln -sfn "$2" "$3/sdk"; cd "$3"; exec cargo build sh /home/a/core
    \\Build Summary: 9/12 steps succeeded; 1 failed
    \\install transitive failure
    \\+- install /home/a/app/framework/rust/target/release/actions to actions transitive failure
    \\   +- cargo build failure
    \\error: the following build command failed with exit code 1:
    \\/home/a/cache/build /home/a/zig --seed 0xc3bf13f
    \\
;

test "compiler said, Rust: the developer's error, and not cargo or the build it was in" {
    const own =
        \\error[E0609]: no field `nme` on type `NewItem`
        \\  --> src/a.rs:68:17
        \\   |
        \\68 |     if ctx.data.nme.is_empty() {
        \\   |                 ^^^ unknown field
        \\   |
        \\help: a field with a similar name exists
        \\   |
        \\68 -     if ctx.data.nme.is_empty() {
        \\68 +     if ctx.data.name.is_empty() {
        \\   |
        \\
        \\
    ;
    const explain = "For more information about this error, try `rustc --explain E0609`.\n";
    const stopped = "error: the build stopped: 1 error, in the words of Rust's compiler\n";
    try filter_test(own ++ explain ++ after, own ++ explain ++ stopped);
    // A warning of the developer's code is theirs to read, and is no error.
    const warning = "warning: unused variable: `x`\n  --> src/a.rs:9:9\n\n";
    const count = "warning: `actions` (bin \"actions\") generated 1 warning\n";
    try filter_test(warning ++ own ++ count ++ after, warning ++ own ++ stopped);
    // Colours are kept, and hide nothing.
    const coloured = "\x1b[1m\x1b[91merror[E0425]\x1b[0m: cannot find `y`\n" ++
        "  \x1b[94m--> \x1b[0msrc/a.rs:7:1\n\n";
    try filter_test(coloured ++ after, coloured ++ stopped);
}

test "compiler said, Rust: an error in the glue is said at the line it was written for" {
    const bound =
        \\note: required by a bound in `__sdk_glue::field`
        \\  --> sdk/src/data.rs:80:17
        \\   |
        \\80 | pub fn field<T: DataField>(
        \\   |                 ^^^^^^^^^ required by this bound in `field`
        \\
        \\
    ;
    try filter_test(
        \\error[E0277]: a data field cannot be `HashMap<String, i64>`
        \\ --> src/a.glue.rs:2:29
        \\  |
        \\2 |         tags: glue::field(o, "tags")?, // src/a.rs:5
        \\  |               -----------    ^^^^^^ not a data field's type
        \\  |               |
        \\  |               required by a bound introduced by this call
        \\  |
        \\  = help: the trait `DataField` is not implemented for `HashMap<String, i64>`
        \\  = note: a data field is an i64, a String, or a struct of these
        \\  = note: it is asked by `__sdk_glue::field`,
        \\          which the build calls
        \\
    ++ bound ++
        \\error[E0277]: a data field cannot be `HashMap<String, i64>`
        \\ --> src/a.glue.rs:3:36
        \\  |
        \\3 |     glue::field_write(out, "tags", &d.tags); // src/a.rs:5
        \\  |                                    ^^^^^^^ not a data field's type
        \\
    ++ bound ++
        \\error[E0308]: mismatched types
        \\ --> src/a.glue.rs:4:9
        \\  |
        \\4 |         super::render, // src/a.rs:40
        \\  |         ^^^^^^^^^^^^^ expected fn pointer, found fn item
        \\  |
        \\  = note: expected fn pointer `fn(&_, &mut Page)`
        \\                found fn item `fn(&_, &mut Page) -> String {render}`
        \\
        \\error: a line with no place
        \\ --> src/a.glue.rs:1:1
        \\
        \\
    ++ after,
        \\error[E0277]: a data field cannot be `HashMap<String, i64>`
        \\ --> src/a.rs:5
        \\  = help: the trait `DataField` is not implemented for `HashMap<String, i64>`
        \\  = note: a data field is an i64, a String, or a struct of these
        \\
        \\error[E0308]: mismatched types
        \\ --> src/a.rs:40
        \\  = note: expected fn pointer `fn(&_, &mut Page)`
        \\                found fn item `fn(&_, &mut Page) -> String {render}`
        \\
        \\error: a line with no place
        \\ --> src/a.rs
        \\
        \\error: the build stopped: 3 errors, in the words of Rust's compiler
        \\
    );
}

test "compiler said, Rust: a method of the SDK's is shown, and its glue is not" {
    const own =
        \\error[E0308]: mismatched types
        \\   --> src/a.rs:77:9
        \\    |
        \\77  |         1,
        \\    |         ^ expected `&[Value<'_>]`, found integer
        \\    |
        \\note: method defined here
        \\   --> sdk/src/db.rs:273:12
        \\    |
        \\273 |     pub fn execute(&mut self, sql: &'static str, parameters: &[Value<'_>]) {
        \\    |            ^^^^^^^
        \\
    ;
    const glue = "note: required by a bound in `__sdk_glue::cell`\n   --> sdk/src/rows.rs:8:1\n";
    try filter_test(own ++ glue ++ "\n" ++ after, own ++ "\n" ++
        "error: the build stopped: 1 error, in the words of Rust's compiler\n");
}

test "compiler said, Rust: a failure at no place of the developer's is said whole" {
    inline for (.{
        "error: linking with `cc` failed: exit status: 1\n  = note: cc ...\n\n",
        "error[E0428]: the name `a` is defined twice\n --> src/main.rs:9:1\n\n",
    }) |ours| {
        try filter_test(ours ++ after, ours ++ after);
    }
}
