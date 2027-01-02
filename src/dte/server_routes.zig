//! The server's routes: which action a request is for, by its method and
//! path alone (`route_table.zig` has the rule).
//!
//! An address is looked up once a request, where the request is admitted
//! (`admit`), and the connection keeps what was found beside who asks.
//! Whatever needs the route after that reads it there (`admitted`): a
//! request dispatched again after a wait, a Zig action's `route`, and each
//! render of a stream. Its parameters are slices of the request's path, in
//! the receive buffer, which does not move while the request is held
//! (`http.Request`), so they live as long as it does.
//!
//! Functions that take the server's own types (`Server.Routes`), as
//! `server_mutations.zig`'s do.

const std = @import("std");
const assert = std.debug.assert;
const constants = @import("constants.zig");
const http = @import("http.zig");
const parse = @import("parse.zig");
const project_shapes = @import("project.zig");
const protocol = @import("protocol.zig");
const route_table = @import("route_table.zig");

pub fn ServerRoutesType(comptime App: type, comptime Server: type) type {
    return struct {
        const Connection = std.meta.Child(@FieldType(Server, "connections"));

        /// What a request matched in the project's route table.
        pub const RouteMatch = struct {
            operation: App.Operation,
            id: u128,
            /// Slices of the request's path.
            path_params: parse.RouteParams,

            fn of(found: *const route_table.Found) RouteMatch {
                return .{
                    .operation = App.routes[found.index].operation,
                    .id = found.id,
                    .path_params = found.params,
                };
            }
        };

        /// The operation a request is for, by its method and path alone
        /// (`route_table.zig`): no handler runs. Null when no route
        /// matches. A pattern with no `:id` gives zero, no id.
        pub fn native_route(method: http.Method, path: []const u8) ?RouteMatch {
            const found = route_find(method, path) orelse return null;
            return RouteMatch.of(&found);
        }

        fn route_find(method: http.Method, path: []const u8) ?route_table.Found {
            return route_table.find(App.routes, method, path_clean(path));
        }

        /// The path without its query string.
        fn path_clean(path: []const u8) []const u8 {
            assert(path.len > 0);
            assert(path[0] == '/');
            return path[0 .. std.mem.indexOfScalar(u8, path, '?') orelse path.len];
        }

        /// Look up the route of a request that is being admitted, and keep
        /// it on its connection.
        pub fn admit(conn: *Connection) ?RouteMatch {
            assert(conn.state == .ready);
            // Just resolved: nothing has dispatched the request.
            assert(conn.identity != null);
            assert(conn.waiting == .none);
            const request = &conn.request.?;
            conn.route = route_find(request.method, request.path);
            return admitted(conn);
        }

        /// The route of a request that was admitted, as it was found then.
        pub fn admitted(conn: *const Connection) ?RouteMatch {
            return RouteMatch.of(admitted_found(conn) orelse return null);
        }

        pub fn admitted_found(conn: *const Connection) ?*const route_table.Found {
            // Set and cleared with it: with none, `route` says nothing.
            assert(conn.identity != null);
            if (constants.verify) {
                const request = &conn.request.?;
                const found = route_find(request.method, request.path);
                assert((found == null) == (conn.route == null));
                if (found) |*fresh| {
                    const kept = &conn.route.?;
                    assert(fresh.index == kept.index);
                    assert(fresh.id == kept.id);
                    assert(fresh.params.len == kept.params.len);
                    for (
                        fresh.params.values[0..fresh.params.len],
                        kept.params.values[0..kept.params.len],
                    ) |value_fresh, value_kept| {
                        // The same bytes of the same buffer.
                        assert(value_fresh.ptr == value_kept.ptr);
                        assert(value_fresh.len == value_kept.len);
                    }
                }
            }
            return if (conn.route) |*route| route else null;
        }

        /// By a route's place: whether its operation is a mutation.
        const mutations: [App.routes.len]bool = made: {
            @setEvalBranchQuota(project_shapes.branches_max);
            var made: [App.routes.len]bool = undefined;
            for (App.routes, &made) |route, *mutation| mutation.* = route.operation.is_mutation();
            break :made made;
        };

        fn method_may_write(comptime method: http.Method) bool {
            @setEvalBranchQuota(project_shapes.branches_max);
            for (App.routes, mutations) |route, mutation| {
                if (mutation and route.method == method) return true;
            }
            return false;
        }

        /// A route of the request's method that its path matches names a
        /// mutation, whatever stands in the place of its `:id`. Which
        /// routes are mutations is known when the server is compiled: a
        /// GET, which the build lets no mutation have, costs nothing here.
        pub fn may_write(method: http.Method, path: []const u8) bool {
            switch (method) {
                inline else => |known| if (comptime !method_may_write(known)) return false,
            }
            var matches: route_table.Matches = undefined;
            matches.start(comptime route_table.index_of(App.routes), method, path_clean(path));
            while (matches.next()) |route| {
                if (mutations[route]) return true;
            }
            return false;
        }

        comptime {
            // Two routes of one method that take the same addresses are
            // refused where the table's index is made.
            @setEvalBranchQuota(project_shapes.branches_max);
            assert(App.routes.len <= protocol.operations_max);
            for (App.routes) |route| {
                // Pair with the scanner, which refuses a [route] on a
                // worker: a request never runs a worker's completion
                // handler, whose input is the worker's result.
                if (route.operation.is_worker()) {
                    @compileError("route " ++ route.pattern ++ " names ." ++
                        App.operation_name(route.operation) ++ ", a worker action");
                }
            }
        }
    };
}
