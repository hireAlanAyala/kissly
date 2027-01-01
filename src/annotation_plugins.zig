//! What holds for a plugin's actions and for no other's. A plugin is a
//! folder, `plugins/<name>/`, copied in by hand; its actions are read, held
//! to every check and wired as the application's are
//! (`annotation_folders.zig`), and nothing is registered.
//!
//! The one rule of its own (owner, 2027-01-01): an action's name begins with
//! its plugin's, `login_ask` in `plugins/login/`, so that a copy takes no
//! name of the application's or of another plugin. The other two refusals
//! here are what that rule needs: a folder whose name can begin an action's,
//! and every action in such a folder.

const std = @import("std");
const assert = std.debug.assert;

const diagnostic = @import("build_diagnostic.zig");
const scanner = @import("annotation_scanner.zig");

const Annotation = scanner.Annotation;

/// Each mistake once: of an action's phases, a folder's files or a file's
/// actions, at the first.
pub fn check(
    diagnostics: *diagnostic.List,
    annotations: []const Annotation,
    plugins_dir: []const u8,
) void {
    for (annotations, 0..) |ann, index| {
        const mistake = mistake_of(plugins_dir, ann) orelse continue;
        const said = for (annotations[0..index]) |earlier| {
            const other = mistake_of(plugins_dir, earlier) orelse continue;
            if (other.kind != mistake.kind) continue;
            if (!std.mem.eql(u8, other.plugin, mistake.plugin)) continue;
            const same = switch (mistake.kind) {
                .plugin_folder_name => true,
                .plugin_apart => earlier.file_index == ann.file_index,
                .plugin_action_name => std.mem.eql(u8, earlier.operation, ann.operation),
                else => unreachable,
            };
            if (same) break true;
        } else false;
        if (said) continue;
        diagnostics.add(diagnostic.make(mistake.kind, ann.file_index, ann.span, .{
            .annotation = ann.span,
            .name = mistake.plugin,
        }));
    }
}

/// What is wrong with where an action is, and the plugin: none for an
/// action in the folder of plugins itself.
const Mistake = struct { kind: diagnostic.Kind, plugin: []const u8 };

fn mistake_of(plugins_dir: []const u8, ann: Annotation) ?Mistake {
    const folder = std.mem.trimRight(u8, plugins_dir, "/");
    assert(folder.len > 0);
    if (!std.mem.startsWith(u8, ann.file, folder)) return null;
    const rest = ann.file[folder.len..];
    if (rest.len == 0 or rest[0] != '/') return null;
    const plugin_end = std.mem.indexOfScalar(u8, rest[1..], '/') orelse
        return .{ .kind = .plugin_apart, .plugin = "" };
    const plugin = rest[1..][0..plugin_end];
    if (!scanner.snake_case_valid(plugin)) {
        return .{ .kind = .plugin_folder_name, .plugin = plugin };
    }
    // Said by what is wrong with the name itself, wherever the action is.
    if (scanner.operation_name_kind(ann.operation) != null) return null;
    if (name_begins(ann.operation, plugin)) return null;
    return .{ .kind = .plugin_action_name, .plugin = plugin };
}

/// `login_ask` of `login`: with the `_`, and something after it.
fn name_begins(operation: []const u8, plugin: []const u8) bool {
    if (!std.mem.startsWith(u8, operation, plugin)) return false;
    const rest = operation[plugin.len..];
    return rest.len > 1 and rest[0] == '_';
}

// =====================================================================
// Tests
// =====================================================================

const testing = std.testing;

/// The refusals of actions, each `.{ path, action }`: a `[cron]`, as it
/// needs no function.
fn test_check(actions: []const [2][]const u8, expected: []const struct { u16, []const u8 }) !void {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();

    var annotations = std.ArrayList(Annotation).init(arena);
    var ignored: diagnostic.List = .{};
    for (actions, 0..) |action, index| {
        const line = "// [cron] .{s}\n// every 1h\n";
        // Each twice, as an action's phases are.
        const source = try std.fmt.allocPrint(arena, line ++ line, .{ action[1], action[1] });
        _ = try scanner.file_scan(
            arena,
            &ignored,
            @intCast(index),
            source,
            action[0],
            &annotations,
        );
    }
    try testing.expectEqual(2 * actions.len, annotations.items.len);

    var diagnostics: diagnostic.List = .{};
    check(&diagnostics, annotations.items, "plugins");
    try testing.expectEqual(expected.len, diagnostics.errors_total);
    for (expected, diagnostics.errors_slice()) |case, found| {
        try testing.expectEqual(case[0], found.file);
        try testing.expectEqualStrings(case[1], @tagName(found.kind));
    }
}

test "plugins: an action's name begins with its plugin's folder's, and `_`" {
    try test_check(&.{
        .{ "src/home.zig", "home" },
        .{ "src/login_page.zig", "login_page" },
        .{ "plugins/login/ask.zig", "login_ask" },
        .{ "plugins/login/mail/send.zig", "login_send" },
        .{ "plugins/login_code/ask.zig", "login_code_ask" },
        .{ "pluginsx/a.zig", "a" },
    }, &.{});
    try test_check(&.{
        .{ "plugins/login/a.zig", "ask" },
        .{ "plugins/login/b.zig", "login" },
        .{ "plugins/login/c.zig", "login_" },
        .{ "plugins/login/d.zig", "loginask" },
        .{ "plugins/login/e.zig", "my_login_ask" },
        .{ "plugins/login_code/f.zig", "login_ask" },
    }, &.{
        .{ 0, "plugin_action_name" }, .{ 1, "plugin_action_name" },
        .{ 2, "plugin_action_name" }, .{ 3, "plugin_action_name" },
        .{ 4, "plugin_action_name" }, .{ 5, "plugin_action_name" },
    });
    // Two files of one action are one mistake; the same name in two plugins
    // is two.
    try test_check(&.{
        .{ "plugins/login/a.zig", "ask" },
        .{ "plugins/login/b.zig", "ask" },
        .{ "plugins/notes/c.zig", "ask" },
    }, &.{ .{ 0, "plugin_action_name" }, .{ 2, "plugin_action_name" } });
}

test "plugins: a folder's name can begin an action's, and every action is in one" {
    try test_check(&.{
        .{ "plugins/sign-in/a.zig", "sign_in_ask" },
        .{ "plugins/sign-in/b.zig", "sign_in_send" },
        .{ "plugins/2fa/c.zig", "fa_ask" },
        .{ "plugins/Login/d.zig", "login_ask" },
        .{ "plugins/e.zig", "e_ask" },
    }, &.{
        .{ 0, "plugin_folder_name" }, .{ 2, "plugin_folder_name" },
        .{ 3, "plugin_folder_name" }, .{ 4, "plugin_apart" },
    });
}
