//! The tests of what a handler names that nobody has
//! (`client_unknown.zig`), through the client's build: each mistake is
//! refused with its place, and each way a page may mean what it says is
//! let through. The second list is the longer: a refusal that is wrong
//! stops an application that works.

const std = @import("std");
const testing = std.testing;

const client_assets = @import("client_assets.zig");
const client_build = @import("client_build.zig");
const diagnostic = @import("build_diagnostic.zig");

const Kind = diagnostic.Kind;

const Case = struct {
    /// The page's markup, in a template literal of `src/page.ts`.
    markup: []const u8,
    /// What `src/other.ts`, another page's file, holds.
    other: []const u8 = "",
    /// `assets/app.js`, which no page need name.
    script: []const u8 = "",
};

fn case_build(arena: std.mem.Allocator, case: *const Case) !diagnostic.List {
    var refusals = std.ArrayList(client_assets.Refusal).init(arena);
    const table = try client_assets.build(arena, &.{
        .{ .name = "app.js", .bytes = case.script, .size = case.script.len },
    }, &refusals);
    try testing.expectEqual(0, refusals.items.len);
    const sources = [_][]const u8{ case.markup, case.other };
    var files: [2]diagnostic.File = undefined;
    for (sources, [_][]const u8{ "src/page.ts", "src/other.ts" }, &files) |markup, path, *file| {
        file.* = .{ .path = path, .content = try std.fmt.allocPrint(
            arena,
            "export function render(ctx, page) {{\n  page.html(`<div>{s}</div>`, {{}});\n}}\n",
            .{markup},
        ) };
    }
    var list: diagnostic.List = .{};
    _ = try client_build.build(arena, &list, .{
        .files = &files,
        .sources = &.{ 0, 1 },
        .operations = &.{.{
            .name = "save_note",
            .method = "POST",
            .path = "/notes",
            .params = &.{},
            .live = false,
            .read = false,
        }},
        .renders = &.{},
        .development = false,
        .assets = &table,
    });
    return list;
}

const script = "<script type=\"kissly\">";

test "client unknown: a button that calls a function nothing has is refused, at the call" {
    const cases = [_]struct { case: Case, name: []const u8, help: ?[]const u8 = null }{
        // The mistake: `onclick="svae()"` was built, and the button did
        // nothing.
        .{
            .case = .{ .markup = script ++ "function save() {}</script>" ++
                "<button onclick=\"svae()\">Save</button>" },
            .name = "svae",
            .help = "did you mean `save`?",
        },
        .{ .case = .{ .markup = "<button onclick=\"save()\">save</button>" }, .name = "save" },
        .{
            .case = .{ .markup = "<button onclick=\"if (n) { save(1); }\">x</button>" },
            .name = "save",
        },
        .{ .case = .{
            .markup = "<button onclick=\"later(() => save())\">x</button>",
            .script = "function later(f) { f(); }",
        }, .name = "save" },
        // An element's own method is no bare name here.
        .{
            .case = .{ .markup = "<dialog onclick=\"close(); showModal()\"></dialog>" },
            .name = "showModal",
        },
        // Another file's scripts are its own pages'.
        .{
            .case = .{
                .markup = "<button onclick=\"save()\">x</button>",
                .other = script ++ "function save() {}</script>",
            },
            .name = "save",
            .help = "src/other.ts has a `save`, for the pages written in that file alone",
        },
        // Nor is a name that only begins as one of a file.
        .{ .case = .{
            .markup = "<button onclick=\"save()\">x</button>",
            .script = "function saved() {} const autosave = 1; const $save = 2;",
        }, .name = "save" },
    };
    for (&cases) |*expected| {
        errdefer std.debug.print("{s}\n", .{expected.case.markup});
        var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena_state.deinit();

        const list = try case_build(arena_state.allocator(), &expected.case);
        const errors = list.errors_slice();
        try testing.expectEqual(1, errors.len);
        try testing.expectEqual(Kind.client_function_unknown, errors[0].kind);
        try testing.expectEqualStrings(expected.name, errors[0].name.slice());
        try testing.expectEqual(0, errors[0].file);
        try testing.expectEqual(expected.name.len, errors[0].span.end - errors[0].span.start);
        try testing.expectEqual(expected.help == null, errors[0].help_code == null);
        if (expected.help) |help| try testing.expectEqualStrings(help, errors[0].help_code.?);
    }
}

test "client unknown: a misspelt event is refused, at its name" {
    const cases = [_][3][]const u8{
        .{ "<button onclik=\"action.save_note(null, {})\">x</button>", "clik", "click" },
        .{ "<form onsumbit=\"return false\"></form>", "sumbit", "submit" },
        .{ "<input oninptu=\"this.title = this.value\">", "inptu", "input" },
        .{ "<input onchanged=\"this.title = this.value\">", "changed", "change" },
    };
    for (&cases) |*case| {
        errdefer std.debug.print("{s}\n", .{case[0]});
        var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena_state.deinit();

        const arena = arena_state.allocator();
        const list = try case_build(arena, &.{ .markup = case[0] });
        const errors = list.errors_slice();
        try testing.expectEqual(1, errors.len);
        try testing.expectEqual(Kind.client_event_unknown, errors[0].kind);
        try testing.expectEqualStrings(case[1], errors[0].name.slice());
        try testing.expectEqual("on".len + case[1].len, errors[0].span.end - errors[0].span.start);
        try testing.expectEqualStrings(
            try std.fmt.allocPrint(arena, "did you mean `on{s}`?", .{case[2]}),
            errors[0].help_code.?,
        );
    }
}

test "client unknown: what the build cannot be sure of is let through" {
    const save = "<button onclick=\"save()\">x</button>";
    const clik = "<button onclik=\"action.save_note(null, {})\">x</button>";
    const cases = [_]Case{
        // The page's own function, the handler's own, a parameter.
        .{ .markup = script ++ "function save() {}</script>" ++ save },
        .{ .markup = "<button onclick=\"const save = () => 1; save()\">x</button>" },
        .{ .markup = "<button onclick=\"function save() {} save()\">x</button>" },
        .{ .markup = "<button onclick=\"[1].forEach((save) => save())\">x</button>" },
        // The browser's, and the engine's.
        .{ .markup = "<button onclick=\"confirm('Sure?'); setTimeout(print, 1)\">x</button>" },
        .{ .markup = "<button onclick=\"this.title = String(parseInt('7'))\">x</button>" },
        .{ .markup = "<button onclick=\"structuredClone({}); event.preventDefault()\">x</button>" },
        .{ .markup = "<input type=\"file\" onchange=\"action.save_note(null, " ++
            "{ f: pack(this.files[0], { public: false }) })\">" },
        // A method, and the way out that the help names.
        .{ .markup = "<button onclick=\"this.save(); window.save()\">x</button>" },
        .{ .markup = "<button onclick=\"window.save()\">x</button>" },
        // Defined by a file of assets/, in any of the ways there are.
        .{ .markup = save, .script = "function save() {}" },
        .{ .markup = save, .script = "window.save = () => 1;" },
        .{ .markup = save, .script = "Object.assign(window, { save() {} });" },
        .{ .markup = save, .script = "globalThis['save'] = f;" },
        .{ .markup = save, .script = "for (const n of ['load','save']) window[n] = f;" },
        // Or by client code, of any page.
        .{ .markup = save, .other = script ++ "function a() { window.save = a; }</script>" },
        .{ .markup = save, .other = "<p onclick=\"window['save'] = f\">x</p>" },
        .{ .markup = save, .other = "<p onclick=\"Object.assign(window, { save: 1 })\">x</p>" },
        .{ .markup = "<button onclick=\"if (typeof save === 'function') save()\">x</button>" },
        .{ .markup = "<button onclick=\"try { save() } catch { this.title = 'no' }\">x</button>" },
        // By a script that is no file of the project's: something before
        // the server may answer with it.
        .{ .markup = "<script src=\"/shared/menu.js\"></script>" ++ save },
        .{ .markup = save, .other = "<script src=\"https://a.example/b.js\"></script>" },
        .{ .markup = "<script src=\"/shared/menu.js\"></script>" ++ clik },
        // Every event of a browser, and one of somebody's own.
        .{ .markup = "<button onclick=\"this.title = 1\" ondblclick=\"this.id = 'b'\"></button>" },
        .{ .markup = "<video onplaying=\"this.id = 1\" ontimeupdate=\"this.id = 2\"></video>" },
        .{ .markup = "<my-cart oncartadded=\"action.save_note(null, {})\"></my-cart>" },
        // One that may be sent by a script.
        .{ .markup = clik, .script = "el.dispatchEvent(new CustomEvent('clik'))" },
        .{ .markup = clik, .other = "<p onclick=\"this.dispatchEvent(new Event(this.id))\">x</p>" },
    };
    for (&cases) |*case| {
        errdefer std.debug.print("{s}\n{s}\n{s}\n", .{ case.markup, case.other, case.script });
        var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena_state.deinit();

        const list = try case_build(arena_state.allocator(), case);
        for (list.errors_slice()) |found| std.debug.print("{s}\n", .{@tagName(found.kind)});
        try testing.expectEqual(0, list.errors_slice().len);
    }
}

test "client unknown: beside another error, neither is said" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    // The function is in the script that is refused.
    const list = try case_build(arena_state.allocator(), &.{
        .markup = "<script>function save() {}</script><button onclick=\"save()\">x</button>",
    });
    try testing.expectEqual(1, list.errors_slice().len);
    try testing.expectEqual(Kind.client_inline_script, list.errors_slice()[0].kind);
}
