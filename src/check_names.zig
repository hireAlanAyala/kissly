//! The names of the project a test is of, for the help of a line that is
//! not understood. What reads a test's text (`check_steps.zig`) knows no
//! project, and its help is read by somebody who then writes what it
//! says: `-> create_item ok`, their own action, and not one of another
//! shop. Without a project (the parser's tests, its fuzzers) the help
//! names those of the guide's shop.
//!
//! Only help is made from these. What a test may name is held to the
//! project by `check_before.zig`, once every line is understood.

const std = @import("std");

const check_steps = @import("check_steps.zig");
const http = @import("dte/http.zig");
const project_shapes = @import("dte/project.zig");
const route_table = @import("dte/route_table.zig");

const Error = error{OutOfMemory};

/// An action as a `->` names it, with one of the statuses it answers,
/// and all of them: `create_item`, `ok`, `name_missing, ok`.
pub const Answer = struct { action: []const u8, status: []const u8, statuses: []const u8 };

/// A worker with an action it names, null when it names none, and the
/// one a failed run of it runs.
pub const Worker = struct { name: []const u8, action: ?[]const u8, failure: Answer };

pub const Names = struct {
    /// What the action a request reaches answers. Null when no action
    /// has the path. A `$name` in it is any id.
    reached: *const fn (std.mem.Allocator, http.Method, []const u8) Error!?Answer,
    /// Any action of a page's own, one that writes where there is one.
    any: *const fn (std.mem.Allocator) Error!?Answer,
    /// The worker of this name, or null.
    worker: *const fn (std.mem.Allocator, []const u8) Error!?Worker,
    /// The project's workers, by name, commas between. Empty: none.
    workers: *const fn (std.mem.Allocator) Error![]const u8,
};

/// `Project` as `check_before.BeforeType` takes it.
pub fn of(comptime Project: type) *const Names {
    const Made = struct {
        const Operation = Project.Operation;

        const names: Names = .{
            .reached = reached,
            .any = any,
            .worker = worker,
            .workers = workers,
        };

        fn answer(arena: std.mem.Allocator, operation: Operation) Error!Answer {
            const statuses = Project.operation_statuses[@intFromEnum(operation)];
            var list: std.ArrayListUnmanaged(u8) = .empty;
            // Any of them is what to write: `ok`, where it is one.
            var status: []const u8 = "ok";
            for (statuses, 0..) |value, index| {
                if (index > 0) try list.appendSlice(arena, ", ");
                try list.appendSlice(arena, Project.status_name(value));
                if (index == 0) status = Project.status_name(value);
            }
            for (statuses) |value| {
                if (std.mem.eql(u8, Project.status_name(value), "ok")) status = "ok";
            }
            return .{
                .action = Project.operation_name(operation),
                .status = status,
                .statuses = list.items,
            };
        }

        fn reached(arena: std.mem.Allocator, method: http.Method, text: []const u8) Error!?Answer {
            const id = "f" ** 32;
            var path: std.ArrayListUnmanaged(u8) = .empty;
            var pos: usize = 0;
            while (check_steps.name_next(text, pos)) |name| {
                try path.appendSlice(arena, text[pos..name.start]);
                try path.appendSlice(arena, id);
                pos = name.end;
            }
            try path.appendSlice(arena, text[pos..]);
            const end = std.mem.indexOfScalar(u8, path.items, '?') orelse path.items.len;
            @setEvalBranchQuota(project_shapes.branches_max);
            const found = route_table.find(Project.routes, method, path.items[0..end]) orelse
                return null;
            return try answer(arena, Project.routes[found.index].operation);
        }

        fn any(arena: std.mem.Allocator) Error!?Answer {
            for (Project.routes) |route| {
                if (route.method != .get) return try answer(arena, route.operation);
            }
            if (Project.routes.len == 0) return null;
            return try answer(arena, Project.routes[0].operation);
        }

        fn worker(arena: std.mem.Allocator, name: []const u8) Error!?Worker {
            const operation = Project.operation_from_name(name) orelse
                return null;
            if (!operation.is_worker()) return null;
            const index = @intFromEnum(operation);
            const named = Project.worker_operations[index];
            return .{
                .name = Project.operation_name(operation),
                .action = if (named.len > 0) Project.operation_name(named[0]) else null,
                .failure = try answer(arena, Project.worker_failures[index].?),
            };
        }

        fn workers(arena: std.mem.Allocator) Error![]const u8 {
            var list: std.ArrayListUnmanaged(u8) = .empty;
            var operations = Project.operations();
            while (operations.next()) |operation| {
                if (!operation.is_worker()) continue;
                if (list.items.len > 0) try list.appendSlice(arena, ", ");
                try list.appendSlice(arena, Project.operation_name(operation));
            }
            return list.items;
        }
    };
    return &Made.names;
}
