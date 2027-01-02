//! A project's two generated files made by the application
//! (`packages/compiler`) in place of the emitters of this program, for
//! `zig build test-compile -- --second=app`: what `KISSLY_COMPILE_WITH=app`
//! asks for (`CompileWith` in cli.zig).
//!
//! The scan is as it is without: it reads the files, refuses what it
//! refuses, and makes the client's files, those the server serves and the
//! tables. The facts it read are sent, and the text of the project file and of
//! the manifest comes back (`compile_orchestrator.zig`). Of those the rest of the
//! build is made, their digests too, before anything is written in
//! `framework/`.
//!
//! A project the application does not take, and one it failed at, is made by
//! the emitters from the start: never a file of each. Which of these it was
//! is no part of the build's files. It is written in a file the caller names,
//! in one line (`compile_compare_app.Said`), and never guessed from them.

const std = @import("std");
const assert = std.debug.assert;

const compile_facts_scan = @import("compile_facts_scan.zig");
const emit = @import("compile").emit;
const facts = @import("compile").facts;
const orchestrator = @import("compile_orchestrator.zig");

const Given = compile_facts_scan.TextsMaker.Given;

/// `operations.json`: a thousand actions, each with a name of some tens of
/// bytes.
const operations_bytes_max = 1024 * 1024;

pub const Way = struct {
    /// Used by the threads that send.
    gpa: std.mem.Allocator,
    http: orchestrator.Http,
    /// From the folder the build runs in.
    said_path: []const u8,

    pub fn init(gpa: std.mem.Allocator, port: u16, said_path: []const u8) Way {
        assert(port > 0);
        assert(said_path.len > 0);
        return .{
            .gpa = gpa,
            .http = orchestrator.Http.init(gpa, port),
            .said_path = said_path,
        };
    }

    pub fn deinit(way: *Way) void {
        way.http.deinit();
    }

    pub fn maker(way: *Way) compile_facts_scan.TextsMaker {
        return .{ .context = way, .make = make };
    }

    fn make(
        context: *anyopaque,
        arena: std.mem.Allocator,
        given: *const Given,
    ) anyerror!?emit.Texts {
        const way: *Way = @ptrCast(@alignCast(context));
        const files = try sources(arena, given);
        const operations = try std.fs.cwd().readFileAlloc(
            arena,
            given.operations_path,
            operations_bytes_max,
        );
        var reader: Reader = .{ .given = given };
        var refused: []const u8 = "";
        const result = orchestrator.build(way.gpa, &.{
            .files = files,
            .zig = given.scan.options.zig,
            .operations = operations,
            .body_max = given.scan.options.body_max,
            .folder = given.out_dir,
            .reader = .{ .context = &reader, .read = Reader.read },
            .sender = way.http.sender(),
        }, &refused) catch |err| {
            const taken = switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                else => |cause| !taken_not(cause),
            };
            try way.say("{s} {s}{s}{s}\n", .{
                if (taken) "failed" else "not_yet",
                @errorName(err),
                if (refused.len > 0) " " else "",
                refused,
            });
            return null;
        };
        defer result.deinit(way.gpa);

        try way.say("made {s} {d} {d} {d}\n", .{
            &result.build, result.named, result.sent, result.known,
        });
        return .{
            .project = try arena.dupe(u8, result.project),
            .manifest = try arena.dupe(u8, result.manifest),
        };
    }

    fn say(way: *const Way, comptime format: []const u8, arguments: anytype) !void {
        const file = try std.fs.cwd().createFile(way.said_path, .{});
        defer file.close();

        try file.writer().print(format, arguments);
    }
};

/// Whether the error names a project the application does not take, as its
/// limits are today. Every other is a fault of the application or of who
/// asks it.
pub fn taken_not(err: orchestrator.Error) bool {
    return switch (err) {
        error.PathRefused,
        error.FileTooLarge,
        error.FactsTooLarge,
        error.TextNotUtf8,
        error.ProjectTooLarge,
        => true,
        error.OutOfMemory => unreachable, // Returned above.
        // The scan refused nothing in the project, so both files can be
        // written of it: `ProjectRefused` is the application's fault.
        error.ProjectRefused,
        error.SendFailed,
        error.ReadFailed,
        error.ThreadsExhausted,
        error.MadeByOther,
        error.PiecesMissing,
        error.FactsDiffer,
        error.FilesMissing,
        error.AnswerUnknown,
        => false,
    };
}

/// The files the scan read code of, in the order of their paths.
fn sources(arena: std.mem.Allocator, given: *const Given) ![]const orchestrator.Source {
    assert(given.files.len == given.scan.sources.len);
    const files = try arena.alloc(orchestrator.Source, given.files.len);
    for (given.files, files) |*file, *source| {
        source.* = .{ .path = file.path, .text = file.content };
    }
    std.mem.sort(orchestrator.Source, files, {}, struct {
        fn less(_: void, a: orchestrator.Source, b: orchestrator.Source) bool {
            return std.mem.lessThan(u8, a.path, b.path);
        }
    }.less);
    return files;
}

/// The facts are read already: by the scan that asks.
const Reader = struct {
    given: *const Given,

    fn read(
        context: *anyopaque,
        arena: std.mem.Allocator,
    ) error{ ReadFailed, OutOfMemory }![]const facts.File {
        const reader: *const Reader = @ptrCast(@alignCast(context));
        return (try compile_facts_scan.project_of_scan(arena, reader.given.scan)).files;
    }
};
