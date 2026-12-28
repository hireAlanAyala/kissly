//! What the build says of a project that is past a limit of its size
//! (`annotation_size.zig`): the words of every such kind, gathered in
//! `build_diagnostic.zig` with the others. The limits and why each is
//! the number it is: `framework/protocol.zig`, "A project's size".

const std = @import("std");
const diagnostic = @import("build_diagnostic.zig");
const parse = @import("framework/parse.zig");
const protocol = @import("framework/protocol.zig");

const Text = diagnostic.Text;
const print = std.fmt.comptimePrint;

fn error_text(title: []const u8, label: []const u8, why: []const u8, help: []const u8) Text {
    return .{ .title = title, .label = label, .why = why, .help = help, .related = "" };
}

pub const texts = .{
    .actions_too_many = error_text(
        print("a project has more than {d} actions", .{protocol.operations_max}),
        "there is no room for `{name}`",
        "every action has a number of its own in `operations.json`, kept for good because " ++
            "saved work names it, so an action that was deleted or renamed counts too; the " ++
            "server matches a request against every route, and is compiled with all of them",
        "let one action serve several cases, told apart by what the request holds, or move " ++
            "a part of the project to a server of its own",
    ),
    .statuses_too_many = error_text(
        print("a project's handlers return more than {d} statuses", .{protocol.statuses_max}),
        "`{name}` is one past the limit",
        "the server is compiled with every status its handlers return and counts the " ++
            "answers of each; `ok`, which every project has, is one of them",
        "let actions share statuses (`not_found`, `invalid`) rather than each its own",
    ),
    .action_statuses_too_many = error_text(
        print("an action returns more than {d} statuses", .{protocol.operation_statuses_max}),
        "one status too many",
        "each status is an outcome the action's [render] has to put in words; `ok`, which " ++
            "every action has, is one of them",
        "return one status for the refusals a person is told the same way, or split the action",
    ),
    .workers_too_many = error_text(
        print("a project has more than {d} workers", .{protocol.workers_max}),
        print("worker {d} and on", .{protocol.workers_max + 1}),
        print("the server keeps room for {d} dispatches of every worker from its start, and " ++
            "is compiled with a table of what each may name", .{protocol.worker_places_max}),
        "let one worker serve several kinds of work, told apart by the body it is given",
    ),
    .cron_queries_too_many = error_text(
        print("a cron's [prefetch] makes more than {d} queries", .{protocol.queries_ahead_max}),
        print("more than {d} queries", .{protocol.queries_ahead_max}),
        "the server runs a cron's queries itself, before it calls the handler, and its room " ++
            "for them is fixed; a request may ask for more, in a second call, which a cron " ++
            "does not have",
        "read what the cron needs with fewer queries, or make a cron for each kind of work",
    ),
    .worker_name_too_long = error_text(
        print("a worker's name is longer than {d} characters", .{protocol.worker_name_max}),
        print("longer than {d} characters", .{protocol.worker_name_max}),
        "a handler's answer names the worker it dispatches, and its room for all of them " ++
            "is counted with this length",
        "give the worker a shorter name, in every handler that dispatches it",
    ),
    .worker_actions_too_many = error_text(
        print("a worker names more than {d} actions", .{protocol.worker_operations_max}),
        "`{name}` is one past the limit",
        "a run ends by naming one action, which is looked for in the list of those the " ++
            "worker may name",
        "name one action for the outcomes it can record the same way, and tell them apart " ++
            "in its body",
    ),
    .route_pattern_too_long = error_text(
        print("a route's path is longer than {d} characters", .{protocol.route_pattern_max}),
        print("longer than {d} characters", .{protocol.route_pattern_max}),
        "a path is taken apart when the server is compiled, and read by people",
        "shorten the path; what a request says beyond where it goes belongs in its query " ++
            "or its body",
    ),
    .route_parameters_too_many = error_text(
        print("a route's path has more than {d} parameters", .{parse.max_route_params}),
        print("more than {d} parameters", .{parse.max_route_params}),
        print("a request's path and query parameters are held in a fixed table of {d}", .{
            parse.max_route_params,
        }),
        "identify the thing by fewer of them, or read the rest from the request body",
    ),
    .query_too_many = error_text(
        "a route has more parameters than a route may",
        print("more than {d}, with those of the path", .{parse.max_route_params}),
        print("a request's path and query parameters are held in a fixed table of {d}", .{
            parse.max_route_params,
        }),
        "read the rest from the request body, or split the route",
    ),
    .prefetch_name_too_long = error_text(
        print("a prefetch names a query with more than {d} characters", .{
            protocol.prefetch_key_max,
        }),
        print("longer than {d} characters", .{protocol.prefetch_key_max}),
        "the length of the name is sent to the server in one byte",
        "give the query a shorter name, here and where the handler reads its rows",
    ),
    .prefetch_name_twice = error_text(
        "a prefetch gives two queries the same name",
        "this name is taken",
        "the handler reads a query's rows by its name, so the rows of one would be lost",
        "give this query a name of its own",
    ),
};
