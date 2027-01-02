//! The projects `compile_compare.zig` builds two ways: the one list.
//!
//! Each is a few steps that make it in an empty folder, as the tests of
//! that project make it. None keeps the files of an earlier build: each is
//! built from nothing.
//!
//! What is in the repository and in no sample fails the run
//! (`folders_check`): a new example cannot be forgotten.

const std = @import("std");
const assert = std.debug.assert;

const diagnostic = @import("build_diagnostic.zig");
const tree = @import("compile_compare_tree.zig");
const mistakes_typescript = @import("project_tests_mistakes.zig");
const mistakes_zig = @import("project_tests_zig_mistakes.zig");
const protocol = @import("dte/protocol.zig");
const size = @import("project_tests_size.zig");
const size_zig = @import("project_tests_zig_size.zig");

pub const Language = enum { ts, zig, rust };

/// What is done in the sample's folder, in order.
pub const Step = union(enum) {
    /// The project `kissly new` makes, with TypeScript's packages.
    new: Language,
    /// The same with no application in it: where the gaps' and the
    /// examples' own goes, as `src/scripts/gaps.sh` does it.
    new_empty: Language,
    /// A folder of the repository laid over a folder of the project.
    copy: struct { from: []const u8, to: []const u8 = "." },
    /// A file, whole.
    write: struct { path: []const u8, text: []const u8 },
    /// The first `from` in a file changed to `to`.
    edit: struct { path: []const u8, from: []const u8, to: []const u8 },
    /// A file's text put at another's end.
    append: struct { path: []const u8, to: []const u8 },
    /// A file's lines ended as an editor on Windows ends them.
    lines_windows: []const u8,
    /// `schema.sql` as the first migration, when there is none.
    migration_first,
    delete: []const u8,
    /// Made, empty.
    folder: []const u8,
    /// Written by the code that writes it for its own test.
    actions_1000,
    actions_40_zig,
    /// An action of as many queries as one may have, each given as many values
    /// as one may be.
    action_most_values,
};

pub const Sample = struct {
    name: []const u8,
    steps: []const Step,
    /// The error the build refuses it with. Null: it is built.
    refused: ?diagnostic.Kind = null,
    /// Not built by `kissly build` but scanned with these arguments, as
    /// this repository's own build scans it.
    scan: ?[]const []const u8 = null,
};

/// A project of this repository has no `.framework` when it is laid over
/// a new project, or made by a test.
const version_file: Step = .{ .write = .{
    .path = ".framework",
    .text = "version = 0.1.0\n",
} };

/// Folders that hold a `schema.sql` or an `operations.json` and are no
/// sample by themselves.
const folders_refused = [_]struct { folder: []const u8, why: []const u8 }{};

const examples_typescript = [_][]const u8{
    "examples/first-app",
    "examples/files",
    "examples/one-part",
    "examples/recipes/ask-dont-trust",
    "examples/recipes/chaining-actions",
    "examples/recipes/keep-old-promises",
    "examples/recipes/one-source-of-truth",
};

/// The most cases in `gaps/`, or versions of one: some tens in all, and a
/// folder of thousands is no list of cases.
const gaps_max = 256;

pub const largest = "generated/1000-actions";

/// Every sample. The largest first: it takes as long as tens of others,
/// and started last it would be waited for alone.
pub fn samples_make(arena: std.mem.Allocator) ![]const Sample {
    var samples = std.ArrayList(Sample).init(arena);
    try samples.append(.{ .name = largest, .steps = &.{
        .{ .new = .ts }, .actions_1000,
    } });
    try samples.append(.{ .name = "generated/40-actions-zig", .steps = &.{
        version_file, .actions_40_zig,
    } });
    try samples.append(.{ .name = "generated/1-action-of-most-values", .steps = &.{
        .{ .copy = .{ .from = "examples/first-app-zig" } }, version_file, .action_most_values,
    } });
    try examples_add(&samples);
    for (std.enums.values(Language)) |language| try samples.append(.{
        .name = try std.fmt.allocPrint(arena, "templates/{s}", .{@tagName(language)}),
        .steps = try arena.dupe(Step, &.{.{ .new = language }}),
    });
    try kit_apps_add(&samples);
    try testdata_add(&samples);
    try gaps_add(arena, &samples);
    try mistakes_add(arena, &samples);
    return samples.items;
}

fn examples_add(samples: *std.ArrayList(Sample)) !void {
    const arena = samples.allocator;
    try samples.append(.{ .name = "examples/ecommerce-ts", .steps = &.{
        .{ .copy = .{ .from = "examples/ecommerce-ts" } },
    } });
    for (examples_typescript) |folder| try samples.append(.{
        .name = folder,
        .steps = try arena.dupe(Step, &.{
            .{ .new_empty = .ts },
            .{ .copy = .{ .from = folder } },
            .migration_first,
        }),
    });
    // Written over the new project, as the guide's first page does it.
    try samples.append(.{ .name = "examples/first-feature", .steps = &.{
        .{ .new = .ts }, .{ .copy = .{ .from = "examples/first-feature" } },
    } });
    try samples.append(.{ .name = "examples/first-app-zig", .steps = &.{
        .{ .copy = .{ .from = "examples/first-app-zig" } }, version_file,
    } });
    // The compiler's own application: what it is to build first is itself. It
    // has its `.framework`, which its limits rest on.
    try samples.append(.{ .name = "packages/compiler", .steps = &.{
        .{ .copy = .{ .from = "packages/compiler" } },
    } });
    // As `ci -- scan` scans it (build.zig), and from nothing.
    const shop = "examples/ecommerce-zig";
    try samples.append(.{
        .name = shop,
        .steps = &.{
            .{ .copy = .{ .from = shop, .to = shop } },
            .{ .delete = shop ++ "/generated/project.generated.zig" },
            .{ .delete = shop ++ "/generated/manifest.json" },
            .{ .delete = shop ++ "/generated/schema" },
        },
        .scan = &.{
            shop ++ "/handlers/",
            "--project-zig=" ++ shop ++ "/generated/project.generated.zig",
            "--manifest=" ++ shop ++ "/generated/manifest.json",
            "--registry=" ++ shop ++ "/generated/operations.json",
            "--schema=" ++ shop ++ "/storage",
            "--registry-check",
        },
    });
    // The Zig adapter's application has no schema: its tests give it rows.
    try samples.append(.{
        .name = "packages/zig/app",
        .steps = &.{
            .{ .copy = .{ .from = "packages/zig/app" } },
            .{ .folder = "framework" },
        },
        .scan = &.{
            "src",
            "--zig=process",
            "--registry=operations.json",
            "--project-zig=framework/project.generated.zig",
            "--manifest=framework/manifest.json",
            "--actions-zig=framework/actions.generated.zig",
            "--registry-check",
        },
    });
}

/// The adapter kit's application in each language, scanned as the kit
/// scans it (`kit_pipe.zig`): `kissly build` refuses it, as its pages give
/// values to signals that none of them has.
fn kit_apps_add(samples: *std.ArrayList(Sample)) !void {
    const arena = samples.allocator;
    const scan = [_][]const u8{
        "src",
        "--registry=operations.json",
        "--registry-check",
        "--manifest=framework/manifest.json",
        "--project-zig=framework/project.generated.zig",
        "--schema=.",
    };
    for (std.enums.values(Language)) |language| {
        const folder = try std.fmt.allocPrint(arena, "packages/{s}/kit_app", .{@tagName(language)});
        const own: []const []const u8 = switch (language) {
            .ts => &.{},
            .zig => &.{ "--zig=process", "--actions-zig=framework/actions.generated.zig" },
            .rust => &.{"--actions-rust=framework/rust"},
        };
        try samples.append(.{
            .name = folder,
            .steps = try arena.dupe(Step, &.{
                .{ .copy = .{ .from = "packages/kit/app" } },
                .{ .copy = .{
                    .from = try std.fmt.allocPrint(arena, "{s}/src", .{folder}),
                    .to = "src",
                } },
                .{ .folder = "framework" },
            }),
            .scan = try std.mem.concat(arena, []const u8, &.{ &scan, own }),
        });
    }
}

fn testdata_add(samples: *std.ArrayList(Sample)) !void {
    const testdata = "src/testdata/";
    try samples.append(.{ .name = testdata ++ "zig_workers", .steps = &.{
        .{ .copy = .{ .from = testdata ++ "zig_workers" } }, version_file,
    } });
    try samples.append(.{ .name = testdata ++ "rust_workers", .steps = &.{
        .{ .new = .rust }, .{ .copy = .{ .from = testdata ++ "rust_workers" } },
    } });
    try samples.append(.{ .name = testdata ++ "rust_forms", .steps = &.{
        .{ .copy = .{ .from = testdata ++ "rust_forms" } },
        version_file,
        .{ .lines_windows = "src/list_items.rs" },
    } });
    try samples.append(.{ .name = testdata ++ "adapter_replay", .steps = &.{
        .{ .new_empty = .ts },
        .{ .copy = .{ .from = "examples/first-app" } },
        .{ .copy = .{ .from = testdata ++ "adapter_replay" } },
        .{ .append = .{ .path = "migrations/0004_add_photos.sql", .to = "schema.sql" } },
    } });
    try samples.append(.{ .name = testdata ++ "plugin_hello", .steps = &.{
        .{ .copy = .{ .from = "examples/first-app-zig" } },
        version_file,
        .{ .copy = .{ .from = testdata ++ "plugin_hello/hello", .to = "plugins/hello" } },
        .{ .copy = .{ .from = testdata ++ "plugin_hello/hello", .to = "hello_read" } },
        .{ .append = .{ .path = "hello_read/tables.sql", .to = "migrations/0004_hello.sql" } },
        .{ .append = .{ .path = "hello_read/tables.sql", .to = "schema.sql" } },
        .{ .delete = "hello_read" },
        .{ .write = .{
            .path = "plugins/hello/yours.zig",
            .text = "pub const heading = \"Guests\";\n",
        } },
    } });
}

/// Every case of `gaps/` that has an application: as it is, and with each
/// version laid over it.
fn gaps_add(arena: std.mem.Allocator, samples: *std.ArrayList(Sample)) !void {
    var gaps = try std.fs.cwd().openDir("gaps", .{ .iterate = true });
    defer gaps.close();

    const entries = try tree.entries_read(arena, gaps);
    var count: u32 = 0;
    for (entries) |entry| {
        const case = std.fs.path.dirname(entry.path) orelse continue;
        if (entry.kind != .directory or std.mem.indexOfScalar(u8, case, '/') != null) continue;
        if (count == gaps_max) return error.GapsTooMany;
        count += 1;
        const folder = try std.fmt.allocPrint(arena, "gaps/{s}", .{entry.path});
        const app = try std.fmt.allocPrint(arena, "gaps/{s}/app", .{case});
        var steps = std.ArrayList(Step).init(arena);
        try steps.append(.{ .new_empty = .ts });
        try steps.append(.{ .copy = .{ .from = app } });
        if (!std.mem.eql(u8, folder, app)) try steps.append(.{ .copy = .{ .from = folder } });
        try steps.append(.migration_first);
        try samples.append(.{ .name = folder, .steps = steps.items });
    }
    if (count == 0) return error.GapsNotFound;
}

/// Every mistake the project tests give the real build, in the project
/// they make it in.
fn mistakes_add(arena: std.mem.Allocator, samples: *std.ArrayList(Sample)) !void {
    for (mistakes_typescript.mistakes_all, 0..) |mistake, index| {
        var steps = std.ArrayList(Step).init(arena);
        try steps.append(.{ .new = .ts });
        if (std.mem.eql(u8, mistake.path, mistakes_typescript.note)) {
            try steps.append(.{ .write = .{
                .path = mistake.path,
                .text = mistakes_typescript.worker_file,
            } });
        }
        try steps.append(if (mistake.from.len == 0) .{ .write = .{
            .path = mistake.path,
            .text = mistake.to,
        } } else .{ .edit = .{ .path = mistake.path, .from = mistake.from, .to = mistake.to } });
        try samples.append(.{
            .name = try std.fmt.allocPrint(arena, "mistakes/ts/{d:0>2}-{s}", .{
                index + 1, @tagName(mistake.kind),
            }),
            .steps = steps.items,
            .refused = mistake.kind,
        });
    }
    for (mistakes_zig.mistakes, 0..) |mistake, index| try samples.append(.{
        .name = try std.fmt.allocPrint(arena, "mistakes/zig/{d:0>2}-{s}", .{
            index + 1, @tagName(mistake.kind),
        }),
        .steps = try arena.dupe(Step, &.{
            .{ .copy = .{ .from = "src/testdata/zig_workers" } },
            version_file,
            .{ .edit = .{ .path = mistake.path, .from = mistake.from, .to = mistake.to } },
        }),
        .refused = mistake.kind,
    });
}

/// The projects `kissly new` made, one of each language, that samples are
/// made from.
pub const Bases = std.EnumArray(Language, std.fs.Dir);

/// What an earlier build left in a folder of the repository, and the
/// packages a person installed there.
const built = [_][]const u8{ "framework", "node_modules" };

/// Make the sample in `project`, an empty folder.
pub fn prepare(
    arena: std.mem.Allocator,
    sample: *const Sample,
    bases: *const Bases,
    project: std.fs.Dir,
) !void {
    for (sample.steps) |step| try step_take(arena, step, bases, project);
    if (sample.scan != null) return;
    if (project.access("package.json", .{})) |_| {
        try packages_link(arena, bases.get(.ts), project);
    } else |err| switch (err) {
        error.FileNotFound => {},
        else => return err,
    }
}

fn step_take(arena: std.mem.Allocator, step: Step, bases: *const Bases, project: std.fs.Dir) !void {
    switch (step) {
        .new => |language| try tree.copy(arena, bases.get(language), project, &built),
        .new_empty => |language| try tree.copy(arena, bases.get(language), project, &(built ++ .{
            "src", "schema.sql", "migrations",
        })),
        .copy => |folder| {
            var from = try std.fs.cwd().openDir(folder.from, .{ .iterate = true });
            defer from.close();

            var to = try project.makeOpenPath(folder.to, .{});
            defer to.close();

            try tree.copy(arena, from, to, &built);
        },
        .write => |file| {
            if (std.fs.path.dirname(file.path)) |folder| try project.makePath(folder);
            try project.writeFile(.{ .sub_path = file.path, .data = file.text });
        },
        .edit => |edit| {
            const before = try file_read(arena, project, edit.path);
            const at = std.mem.indexOf(u8, before, edit.from) orelse return error.EditTextNotFound;
            const after = try std.mem.concat(arena, u8, &.{
                before[0..at], edit.to, before[at + edit.from.len ..],
            });
            try project.writeFile(.{ .sub_path = edit.path, .data = after });
        },
        .append => |append| {
            const added = try file_read(arena, project, append.path);
            const before = file_read(arena, project, append.to) catch |err| switch (err) {
                error.FileNotFound => "",
                else => return err,
            };
            try project.writeFile(.{
                .sub_path = append.to,
                .data = try std.mem.concat(arena, u8, &.{ before, added }),
            });
        },
        .lines_windows => |path| {
            const before = try file_read(arena, project, path);
            const after = try std.mem.replaceOwned(u8, arena, before, "\n", "\r\n");
            try project.writeFile(.{ .sub_path = path, .data = after });
        },
        .migration_first => {
            project.makeDir("migrations") catch |err| switch (err) {
                // The application has its own.
                error.PathAlreadyExists => return,
                else => return err,
            };
            try project.copyFile("schema.sql", project, "migrations/0001_initial.sql", .{});
        },
        .delete => |path| {
            _ = try project.statFile(path);
            try project.deleteTree(path);
        },
        .folder => |path| try project.makeDir(path),
        .actions_1000 => try size.project_write(arena, project),
        .actions_40_zig => try size_zig.project_write(arena, project),
        .action_most_values => try most_values_write(arena, project),
    }
}

/// An action that reads the same item in every query, and says its id as often
/// as SQL can be given a value: near the most facts that one prefetch has. The
/// application has room for it (`limits.part_bytes_max`).
fn most_values_write(arena: std.mem.Allocator, project: std.fs.Dir) !void {
    var text = std.ArrayList(u8).init(arena);
    const writer = text.writer();
    try writer.writeAll("const t = @import(\"kissly\");\n\n" ++
        "pub const Status = enum { ok };\nconst Row = struct { name: []const u8 };\n" ++
        "pub const Prefetch = struct {\n");
    for (0..protocol.queries_max) |query| try writer.print("    rows_{d}: ?Row,\n", .{query});
    try writer.writeAll("};\npub const Data = struct {};\n" ++
        "pub const Request = t.RequestContext(Data);\n" ++
        "pub const Context = t.HandlerContext(Prefetch, Data, Status);\n\n" ++
        "// [route] .read_most\n// match GET /most/:id\n" ++
        "pub fn route(params: t.RouteParams, _: []const u8) ?t.Message {\n" ++
        "    return t.Message.init(.read_most, params.get(\"id\"), Data{});\n}\n\n" ++
        "// [prefetch] .read_most\n" ++
        "pub fn prefetch(ctx: Request, storage: *t.Storage) t.Queries(Prefetch) {\n" ++
        "    return .{\n");
    for (0..protocol.queries_max) |query| {
        try writer.print("        .rows_{d} = storage.query(Row, \"" ++
            "SELECT name FROM items WHERE id IN (", .{query});
        for (1..protocol.parameters_max + 1) |value| {
            try writer.print("{s}?{d}", .{ if (value == 1) "" else ", ", value });
        }
        try writer.writeAll(")\", .{ ctx.id");
        for (1..protocol.parameters_max) |_| try writer.writeAll(", ctx.id");
        try writer.writeAll(" }),\n");
    }
    try writer.writeAll("    };\n}\n\n" ++
        "// [handle] .read_most\npub fn handle(_: Context, _: *t.Db) t.HandleResult {\n" ++
        "    return .{ .status = .ok };\n}\n\n" ++
        "// [render] .read_most\npub fn render(_: Context, page: *t.Page) void {\n" ++
        "    page.html(\"<p>read</p>\", .{});\n}\n");
    try project.writeFile(.{ .sub_path = "src/read_most.zig", .data = text.items });
}

fn file_read(arena: std.mem.Allocator, project: std.fs.Dir, path: []const u8) ![]const u8 {
    return project.readFileAlloc(arena, path, tree.file_size_max);
}

/// The packages npm installed once, as a link for each: a sample's own
/// copy is 38 MB, and a run makes hundreds. Kissly's own is the project's
/// (`framework/node`, which the build writes), as npm links it. npm's list
/// is copied, and last: with an older one the build installs them again.
fn packages_link(arena: std.mem.Allocator, base: std.fs.Dir, project: std.fs.Dir) !void {
    var packages = try base.openDir("node_modules", .{ .iterate = true });
    defer packages.close();

    try project.makeDir("node_modules");
    const from = try packages.realpathAlloc(arena, ".");
    var linked: u32 = 0;
    var iterator = packages.iterate();
    while (try iterator.next()) |entry| {
        const path = try std.fmt.allocPrint(arena, "node_modules/{s}", .{entry.name});
        switch (entry.kind) {
            .directory => {
                try project.symLink(try std.fs.path.join(arena, &.{ from, entry.name }), path, .{});
                linked += 1;
            },
            .sym_link => {
                var buffer: [std.fs.max_path_bytes]u8 = undefined;
                try project.symLink(try packages.readLink(entry.name, &buffer), path, .{});
            },
            .file => {},
            else => return error.EntryOfOtherKind,
        }
    }
    assert(linked > 0);
    const list = ".package-lock.json";
    try project.writeFile(.{
        .sub_path = "node_modules/" ++ list,
        .data = try packages.readFileAlloc(arena, list, tree.file_size_max),
    });
}

/// Every folder of the repository that holds a project's tables or its
/// actions' numbers is in a sample, or is refused above with a reason.
/// `files` is git's list, a path a line. Returns how many are in none.
pub fn folders_check(files: []const u8, samples: []const Sample, writer: anytype) !u32 {
    var missing: u32 = 0;
    var seen: u32 = 0;
    var lines = std.mem.tokenizeScalar(u8, files, '\n');
    while (lines.next()) |path| {
        const name = std.fs.path.basename(path);
        if (!std.mem.eql(u8, name, "schema.sql") and !std.mem.eql(u8, name, "operations.json")) {
            continue;
        }
        const folder = std.fs.path.dirname(path) orelse continue;
        seen += 1;
        const refused = for (folders_refused) |entry| {
            if (std.mem.eql(u8, folder, entry.folder)) break true;
        } else false;
        if (refused or folder_sampled(folder, samples)) continue;
        try writer.print("test-compile: {s} is in no sample: add it to " ++
            "src/compile_compare_samples.zig, or to `folders_refused` with the reason\n", .{
            folder,
        });
        missing += 1;
    }
    // Git's list was read: the examples alone have more.
    assert(seen > examples_typescript.len);
    return missing;
}

fn folder_sampled(folder: []const u8, samples: []const Sample) bool {
    for (samples) |sample| for (sample.steps) |step| {
        const from = switch (step) {
            .copy => |copy| copy.from,
            .new => |language| switch (language) {
                inline else => |tag| "templates/" ++ @tagName(tag),
            },
            else => continue,
        };
        if (std.mem.startsWith(u8, folder, from) and
            (folder.len == from.len or folder[from.len] == '/')) return true;
    };
    return false;
}
