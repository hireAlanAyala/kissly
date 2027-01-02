//! A build is ended: every file it said it is made of is named, and each was
//! read by the Kissly the build is of. From here on it is shown, and takes
//! nothing more.

const std = @import("std");
const assert = std.debug.assert;
const t = @import("kissly");

const facts = @import("compile_facts.zig");

pub const Status = enum {
    ok,
    exists,
    build_unknown,
    made_by_other,
    names_short,
    files_missing,
};

const BuildRow = struct { build: i64, made_by: i64, files: u32, sealed: bool, named: u32 };
/// Of the files the build named, those nobody has read as it reads them.
const UnreadRow = struct { count: u32 };

pub const Prefetch = struct { build: ?BuildRow, unread: ?UnreadRow };
pub const Data = struct {};

pub const Request = t.RequestContext(Data);
pub const Context = t.HandlerContext(Prefetch, Data, Status);

// [route] .seal_build
// match POST /builds/:id/seal
pub fn route(params: t.RouteParams, _: []const u8) ?t.Message {
    return t.Message.init(.seal_build, params.get("id"), Data{});
}

// A name that begins with `:` is another input of the build, and no file.

// [prefetch] .seal_build
pub fn prefetch(ctx: Request, storage: *t.Storage) t.Queries(Prefetch) {
    return .{
        .build = storage.query(
            BuildRow,
            "SELECT build, made_by, files, sealed, (SELECT count(*) FROM named " ++
                "WHERE named.build = builds.build AND substr(path, 1, 1) <> ':') AS named " ++
                "FROM builds WHERE id = ?1",
            .{ctx.id},
        ),
        .unread = storage.query(
            UnreadRow,
            "SELECT count(*) AS count FROM builds JOIN named ON named.build = builds.build " ++
                "WHERE builds.id = ?1 AND substr(named.path, 1, 1) <> ':' AND NOT EXISTS (" ++
                "SELECT 1 FROM files WHERE files.path = named.path " ++
                "AND files.text_hash = named.text_hash " ++
                "AND files.made_by = builds.made_by AND files.zig = builds.zig)",
            .{ctx.id},
        ),
    };
}

// [handle] .seal_build
pub fn handle(ctx: Context, db: *t.Db) t.HandleResult {
    const build = ctx.prefetched.build orelse return .{ .status = .build_unknown };
    // `start_build` gives a number from 1 on, and `name_files` takes no more
    // files than the build said it has.
    assert(build.build > 0);
    assert(build.named <= build.files);
    const unread = ctx.prefetched.unread.?.count;
    assert(unread <= build.named);
    // The same request again, whose answer was lost. What it asked for holds,
    // and no action takes a row away.
    if (build.sealed) {
        assert(build.named == build.files);
        assert(unread == 0);
        return .{ .status = .exists };
    }
    // A build begun before this Kissly was put in the other's place.
    if (build.made_by != facts.made_by()) return .{ .status = .made_by_other };
    // Rule 8: a build ends with every file it said it has, named and read.
    if (build.named < build.files) return .{ .status = .names_short };
    if (unread > 0) return .{ .status = .files_missing };

    assert(build.named == build.files);
    assert(unread == 0);
    assert(build.made_by == facts.made_by());
    // Rule 2: the one row that is ever changed, once and from 0 to 1. It is
    // the last write of a build: every action that writes asks for 0.
    db.execute(
        "UPDATE builds SET sealed = 1 WHERE id = ?1 AND sealed = 0",
        .{ctx.id},
        .{ .rows = 1 },
    );
    return .{ .status = .ok };
}

// [render] .seal_build
pub fn render(ctx: Context, page: *t.Page) void {
    page.html(switch (ctx.status) {
        .ok => "<p id=\"answer\">ok</p>",
        .exists => "<p id=\"answer\">exists</p>",
        .build_unknown => "<p id=\"answer\">build_unknown</p>",
        .made_by_other => "<p id=\"answer\">made_by_other</p>",
        .names_short => "<p id=\"answer\">names_short</p>",
        .files_missing => "<p id=\"answer\">files_missing</p>",
    }, .{});
}
