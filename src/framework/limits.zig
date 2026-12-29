//! The limits a developer can meet, as one table: each names the
//! constant that holds it, says what it bounds in a developer's words
//! and gives the first sentence of why the number is what it is. The
//! reference page of the limits (`reference.zig`, written to
//! docs/guide/reference-limits.md) is this table printed, and the
//! check of the hand-written chapters reads their numbers against it.
//!
//! The values are never written here: an entry takes its value from
//! the constant, so a changed constant changes the page. The whole
//! reasoning stays beside each constant; the sentence here is its
//! first, for someone who writes handlers and not the framework.
//!
//! The limits of the build and of `tiger-web check` are beside theirs,
//! outside the framework (`limits_build.zig`), and are on the same page.
//!
//! A constant cannot be missing: every public number of
//! `protocol.zig`, `constants.zig` and `http.zig` is either in `met`
//! or named in `not_met` (the comptime block at the end). A new
//! limit stops the build until someone says which it is.

const std = @import("std");
const assert = std.debug.assert;

const constants = @import("constants.zig");
const disk = @import("disk.zig");
const failure_record = @import("failure_record.zig");
const files = @import("files.zig");
const first_start = @import("first_start.zig");
const http = @import("http.zig");
const http_response = @import("http_response.zig");
const migrations = @import("migrations.zig");
const pack_admission = @import("pack_admission.zig");
const pack_fields = @import("pack_fields.zig");
const pack_store = @import("pack_store.zig");
const parse = @import("parse.zig");
const protocol = @import("protocol.zig");
const saves = @import("saves.zig");
const stop_wait = @import("stop_wait.zig");

pub const Unit = enum { count, bytes, milliseconds };

/// The sections of the page, in its order.
pub const Group = enum {
    requests,
    pages,
    project,
    files,
    database,
    workers,
    crons,
    live,
    uploads,
    sessions,
    failures,
    tests,

    pub fn title(group: Group) []const u8 {
        return switch (group) {
            .requests => "Requests",
            .pages => "Pages",
            .project => "The size of a project",
            .files => "A project's files",
            .database => "Database",
            .workers => "Workers",
            .crons => "Crons",
            .live => "Live pages",
            .uploads => "Files that people add",
            .sessions => "Sessions",
            .failures => "The failure record",
            .tests => "The tests of `tiger-web check`",
        };
    }
};

pub const Limit = struct {
    group: Group,
    /// The constant, as the code names it.
    name: []const u8,
    value: u64,
    unit: Unit,
    /// What it bounds.
    what: []const u8,
    /// Why the number, or what going past it gets: one sentence.
    why: []const u8,
};

/// An entry whose value is the constant `name` of `source`.
pub fn of(
    comptime group: Group,
    comptime source: type,
    comptime name: []const u8,
    comptime unit: Unit,
    comptime words: struct { what: []const u8, why: []const u8 },
) Limit {
    return .{
        .group = group,
        .name = name,
        .value = @field(source, name),
        .unit = unit,
        .what = words.what,
        .why = words.why,
    };
}

pub const met = [_]Limit{
    // Requests.
    of(.requests, http, "body_max", .bytes, .{
        .what = "A request's body, when the project sets no `body_max`",
        .why = "The default of a project's own limit, which `body_max` in `.tigerweb` sets.",
    }),
    of(.requests, http, "body_max_floor", .bytes, .{
        .what = "The least a project's `body_max` may be",
        .why = "A smaller limit refuses ordinary forms, and is far more likely a slip than a " ++
            "wish.",
    }),
    of(.requests, http, "body_max_ceiling", .bytes, .{
        .what = "The most a project's `body_max` may be",
        .why = "A body's length is two bytes on the wire, so a longer one could not reach a " ++
            "handler.",
    }),
    of(.requests, http, "max_header_size", .bytes, .{
        .what = "A request's line and headers",
        .why = "A request with longer headers is refused, however its bytes arrive, and its " ++
            "sender told so. Nothing sets it.",
    }),
    of(.requests, constants, "refusal_bytes_max", .bytes, .{
        .what = "What a client may still send of a request over a limit and read the page that " ++
            "says so",
        .why = "It is read and dropped; past it the connection is cut, and the browser shows " ++
            "an error of its own.",
    }),
    of(.requests, constants, "refusal_time_max_ms", .milliseconds, .{
        .what = "The time a client has to finish sending a request over a limit and read the " ++
            "page that says so",
        .why = "A connection held longer would be one fewer for everyone else.",
    }),
    of(.requests, constants, "connections_max", .count, .{
        .what = "Connections open at once",
        .why = "Every connection's buffers are allocated when the server starts. When all are " ++
            "taken, the one idle longest is closed for a client that waits; a request being " ++
            "sent or answered never is.",
    }),
    of(.requests, constants, "request_arrival_max_ms", .milliseconds, .{
        .what = "The time a request has to arrive, from its first byte to its last",
        .why = "Past it the connection is closed and nothing has run; a byte now and then " ++
            "would otherwise hold a connection for good.",
    }),
    of(.requests, constants, "connection_idle_max_ms", .milliseconds, .{
        .what = "The time a connection stays open with no request on it",
        .why = "Longer than the proxies in front keep one, so that it is the proxy that ends " ++
            "it, not the server as a request is sent.",
    }),
    of(.requests, constants, "send_progress_bytes_min", .bytes, .{
        .what = "The least a client reads of an answer in every 30 s",
        .why = "A slower one is cut off: about 500 bytes a second, a fifth of the slowest " ++
            "phone networks.",
    }),
    of(.requests, protocol, "sidecar_response_timeout_ms", .milliseconds, .{
        .what = "The time a handler has to answer one call (a route, a prefetch, a handle with " ++
            "its render)",
        .why = "A handler runs synchronously and its process answers one call at a time, so a " ++
            "handler allowed longer would hold every request queued behind it.",
    }),
    of(.requests, constants, "request_deadline_ms", .milliseconds, .{
        .what = "The time a request waits for its turn (a free slot, a sidecar that is " ++
            "starting, the mutation before it) before its last call to a handler",
        .why = "Past it the request is told nothing was applied, and may be sent again; a " ++
            "request that waited longer would be answered after its visitor gave up.",
    }),
    of(.requests, constants, "listen_backlog", .count, .{
        .what = "Callers held while the server starts, or while every connection is taken",
        .why = "As many as there are connections: one more is not refused, and its own " ++
            "machine tries again after a second.",
    }),
    of(.requests, stop_wait, "stop_wait_max_ms", .milliseconds, .{
        .what = "The time a server that is asked to stop (SIGTERM) answers the requests it " ++
            "holds, before it stops",
        .why = "It is the time a handler has to answer one call, so a request whose handler " ++
            "was running gets its answer; a second signal stops the server at once.",
    }),
    of(.requests, stop_wait, "stop_idle_grace_ms", .milliseconds, .{
        .what = "The time a server that is asked to stop still reads a connection kept open " ++
            "with no request on it",
        .why = "A proxy that sends its next request as the server closes gets no answer for " ++
            "it; a request that comes in this time is answered, and its answer ends the " ++
            "connection.",
    }),
    of(.requests, first_start, "first_start_max_ms", .milliseconds, .{
        .what = "The time from a start until your handlers are ready, migrations not counted",
        .why = "Past it the server stops, with what the handlers said: they take up to a " ++
            "second, and ten times that on a cold disk.",
    }),
    of(.requests, first_start, "first_start_said_ms", .milliseconds, .{
        .what = "The same time, after which the log says that your handlers are waited for",
        .why = "Handlers that failed say why at once. These run and are not ready: code that " ++
            "runs as a file loads waits for something.",
    }),
    of(.requests, first_start, "first_start_development_max_ms", .milliseconds, .{
        .what = "The same under `--development`, which then answers, with failure pages",
        .why = "It answers as soon as the handlers failed, too, so that a page says why.",
    }),
    of(.requests, protocol, "frame_max", .bytes, .{
        .what = "One call to a handler (the request and the rows its prefetch read), and one " ++
            "answer (status, writes, dispatches and page)",
        .why = "The query whose rows do not fit fails, and the request with it; an answer over " ++
            "it is refused whole.",
    }),
    of(.requests, protocol, "operation_name_max", .bytes, .{
        .what = "An action's name",
        .why = "The build refuses a longer one, and a worker's failure action is sized to " ++
            "carry the longest.",
    }),

    // Pages.
    .{
        .group = .pages,
        .name = "http_response.page_max",
        .value = http_response.page_max(.large),
        .unit = .bytes,
        .what = "A page a handler renders",
        .why = "A page over a connection's own 64 KiB borrows a 128 KiB buffer; a larger page " ++
            "fills a response the client waits on whole, so paginate.",
    },
    of(.pages, http_response, "stream_page_max", .bytes, .{
        .what = "A live page, as one event of its stream",
        .why = "A stream never borrows a larger buffer: one per stream would be held for the " ++
            "stream's whole life.",
    }),
    of(.pages, protocol, "items_max", .count, .{
        .what = "Pieces a render writes on `page`",
        .why = "A render sends a picture, an instruction or two and a few values.",
    }),
    of(.pages, protocol, "selector_max", .bytes, .{
        .what = "The selector of `page.html(markup, { append: selector })` and `page.remove`",
        .why = "A selector names one element its page marked beforehand, by an id or a class.",
    }),

    // The size of a project. The build refuses a project over one of
    // these at the line that passes it.
    of(.project, protocol, "operations_max", .count, .{
        .what = "Actions of a project: those with a route, workers, their failure actions, " ++
            "crons, and every name since deleted or changed",
        .why = "Four times what one person holds in their head; each has a number in " ++
            "`operations.json` that is never given to another.",
    }),
    of(.project, protocol, "statuses_max", .count, .{
        .what = "Different statuses a project's actions return, with `ok`",
        .why = "As many as the actions, so that every action can have a refusal of its own.",
    }),
    of(.project, protocol, "operation_statuses_max", .count, .{
        .what = "Statuses one action returns, with `ok`",
        .why = "Each is an outcome its render has to put in words.",
    }),
    of(.project, protocol, "route_pattern_max", .bytes, .{
        .what = "The path of a route's `// match`",
        .why = "Longer than an address a person reads.",
    }),
    of(.project, parse, "max_route_params", .count, .{
        .what = "Parameters of one route: those of its path and its `// query` lines together",
        .why = "They are held in a fixed table; more is read from the request's body.",
    }),
    of(.project, protocol, "prefetch_key_max", .bytes, .{
        .what = "The name a prefetch gives one of its queries",
        .why = "Its length is one byte on the wire.",
    }),
    of(.project, migrations, "migrations_max", .count, .{
        .what = "Migrations of a project",
        .why = "One a week for 19 years.",
    }),
    .{
        .group = .project,
        .name = "migrations.file_size_max",
        .value = migrations.file_size_max,
        .unit = .bytes,
        .what = "One migration, or `schema.sql`",
        .why = "A larger one is loading data, which is a worker's to do and not a step of " ++
            "every start.",
    },
    .{
        .group = .project,
        .name = "migrations.total_size_max",
        .value = migrations.total_size_max,
        .unit = .bytes,
        .what = "All migrations and `schema.sql` together",
        .why = "They are compiled into the server.",
    },

    // A project's files.
    of(.files, files, "file_size_max", .bytes, .{
        .what = "One file of a project's `assets/`",
        .why = "What a page should make a browser fetch in one piece; a larger file wants " ++
            "ranges and a server made for files, and the build refuses it by name.",
    }),
    of(.files, files, "files_size_max", .bytes, .{
        .what = "A project's files together, as they are served",
        .why = "The files are compiled into the server and held in its memory; the build " ++
            "refuses a project over it, with the sizes.",
    }),
    of(.files, files, "assets_max", .count, .{
        .what = "The files of a project's `assets/`",
        .why = "A project with more is serving a tree, not a page's files; the build refuses " ++
            "it.",
    }),
    of(.files, files, "path_size_max", .bytes, .{
        .what = "A file's address: `/assets/`, its path, the digest and its extension",
        .why = "A path under `assets/` of 200 bytes is deeper than any tree of a page's files; " ++
            "the build refuses a longer name.",
    }),
    of(.files, files, "assets_directories_max", .count, .{
        .what = "The directories under a project's `assets/`",
        .why = "Room for every file in a directory of its own; the build stops listing past " ++
            "it and names the directory it was listing.",
    }),
    of(.files, files, "assets_entries_max", .count, .{
        .what = "Entries under a project's `assets/`: files, directories, links and hidden " ++
            "files",
        .why = "Room for every file and directory and two hidden files beside each " ++
            "directory; the build stops listing past it and names the directory it was " ++
            "listing.",
    }),

    // Database.
    of(.database, protocol, "queries_max", .count, .{
        .what = "Queries one prefetch declares",
        .why = "A page reads a few things; a prefetch that needs more is a design problem for " ++
            "the handler.",
    }),
    of(.database, protocol, "queries_ahead_max", .count, .{
        .what = "Queries of one prefetch the server runs before it calls the handler",
        .why = "A prefetch with more takes a second call to the handler and works the same; " ++
            "the build lists the requests that do.",
    }),
    of(.database, protocol, "writes_max", .count, .{
        .what = "Writes one handle makes",
        .why = "A handler that needs more is a design problem for the handler, not a cap to " ++
            "raise per project.",
    }),
    of(.database, protocol, "sql_max", .bytes, .{
        .what = "The SQL of one statement",
        .why = "The longest statement a handler writes by hand is far shorter.",
    }),
    of(.database, protocol, "parameters_max", .count, .{
        .what = "Parameters of one statement",
        .why = "The count is one byte on the wire and in the log.",
    }),
    of(.database, protocol, "columns_max", .count, .{
        .what = "Columns of a query's rows",
        .why = "A query of more fails.",
    }),
    of(.database, protocol, "column_name_max", .bytes, .{
        .what = "A column's name in a query's rows",
        .why = "A longer name read from the database fails the query.",
    }),
    of(.database, protocol, "cell_value_max", .bytes, .{
        .what = "One text or blob value, read or written",
        .why = "One limit for reading and writing, so that anything a write stores, a read " ++
            "returns.",
    }),
    of(.database, protocol, "declarations_max", .bytes, .{
        .what = "The queries a prefetch declares when it runs (two trips), encoded: SQL and " ++
            "parameter values",
        .why = "Sixteen queries of the longest SQL, each with a 4,000-character search bound, " ++
            "fit.",
    }),
    of(.database, disk, "free_min", .bytes, .{
        .what = "Free room on the database's disk",
        .why = "With less a start is refused, and the failure record is kept only when this " ++
            "much stays free after it. A running server refuses saves, and answers pages.",
    }),
    of(.database, disk, "free_resume", .bytes, .{
        .what = "Free room at which a running server that had too little saves again",
        .why = "Twice the least, so that a disk that stays about there does not make it " ++
            "stop and go on every second.",
    }),
    of(.database, saves, "clock_ahead_max_ms", .milliseconds, .{
        .what = "How far the last save may be ahead of the clock",
        .why = "Past it one of the two is wrong, and nothing is saved until the clock is " ++
            "set, or a person says that it is right (`start --clock-is-right`).",
    }),

    // Workers.
    of(.workers, protocol, "workers_max", .count, .{
        .what = "Workers in a project",
        .why = "A quarter of its actions; the server runs far fewer at once.",
    }),
    of(.workers, protocol, "worker_operations_max", .count, .{
        .what = "Actions one worker names, its failure action apart",
        .why = "Each is a way its work can turn out, and a provider's reply has a few.",
    }),
    of(.workers, protocol, "dispatches_per_handle_max", .count, .{
        .what = "Workers one handle dispatches",
        .why = "A handle whose dispatches do not fit is refused, nothing applied.",
    }),
    of(.workers, protocol, "submitted_dispatches_max", .count, .{
        .what = "Workers dispatched by the action a worker names, or by its failure " ++
            "action",
        .why = "It takes the worker's place, so it never waits for room; more is a " ++
            "request's or a cron's to dispatch.",
    }),
    of(.workers, protocol, "worker_name_max", .bytes, .{
        .what = "A worker's name",
        .why = "A handler's answer has room for the names it dispatches; the build refuses " ++
            "a longer one.",
    }),
    of(.workers, protocol, "worker_args_max", .bytes, .{
        .what = "What a dispatch gives its worker: a 16-byte id, then its data as JSON",
        .why = "The SDK refuses more at the call, where the server would refuse it at the " ++
            "answer.",
    }),
    of(.workers, protocol, "worker_result_max", .bytes, .{
        .what = "The data a worker gives the action it names",
        .why = "It arrives as that action's body, so the project's `body_max` must hold it.",
    }),
    of(.workers, protocol, "worker_failure_body_max", .bytes, .{
        .what = "The body of a worker's failure action",
        .why = "The framework makes room for it whatever the project's `body_max`, so no " ++
            "setting changes for it.",
    }),
    of(.workers, protocol, "worker_queries_max", .count, .{
        .what = "Queries one worker's run makes",
        .why = "A worker that asks for one more has failed.",
    }),
    of(.workers, protocol, "worker_timeout_min_ms", .milliseconds, .{
        .what = "The least a worker's `// timeout` may be",
        .why = "The smallest the directive can say.",
    }),
    of(.workers, protocol, "worker_timeout_max_ms", .milliseconds, .{
        .what = "The most a worker's `// timeout` may be",
        .why = "A running worker holds one of its places for as long as it runs, and a " ++
            "worker process, which every worker shares.",
    }),
    of(.workers, protocol, "worker_stop_grace_ms", .milliseconds, .{
        .what = "The time a worker past its timeout has to stop before its process is killed",
        .why = "The patience the server has for any answer from handler code, one number.",
    }),
    of(.workers, protocol, "worker_places_max", .count, .{
        .what = "Each worker's places: its dispatches that wait, run, or wait for the action " ++
            "of their end, and the chains that began with one",
        .why = "A request's or a cron's handle that asks for a worker with no place left is " ++
            "refused, nothing applied; one worker's places are never another's.",
    }),
    of(.workers, constants, "held_max", .count, .{
        .what = "Each worker's dispatches held past its places: their failure action was " ++
            "refused, or lost twice, and they wait for new handler code or a restart",
        .why = "A failure action that is broken does not stop its worker at once; past " ++
            "these, held dispatches take its places.",
    }),
    of(.workers, constants, "submitted_lost_max", .count, .{
        .what = "Times an action submitted for a dispatch may be lost (its process closed, " ++
            "its time ran out) before the loss is taken for its own doing",
        .why = "One loss can be an accident of a process many actions share; a second for " ++
            "the same dispatch is not.",
    }),
    of(.workers, protocol, "worker_processes_default", .count, .{
        .what = "Worker processes, when `--workers` is not given",
        .why = "One busy worker runs in 4 of them, and 2 are kept for the others' runs.",
    }),
    of(.workers, protocol, "worker_processes_kept", .count, .{
        .what = "Worker processes the third run of one worker, and each after it, leaves " ++
            "free; the second leaves one",
        .why = "So one worker whose service does not answer, or two, leave a process for " ++
            "the rest.",
    }),
    of(.workers, protocol, "worker_processes_max", .count, .{
        .what = "The most `--workers` may be",
        .why = "Each has its room in the workers' shared memory from the server's start, and " ++
            "is a runtime of the handlers' language.",
    }),

    // Crons.
    of(.crons, protocol, "crons_max", .count, .{
        .what = "Crons in a project",
        .why = "The server runs one cron at a time, so the last of them waits for all the " ++
            "others.",
    }),
    of(.crons, protocol, "cron_interval_min_ms", .milliseconds, .{
        .what = "The least a cron's `// every` may be",
        .why = "The smallest the directive can say.",
    }),
    of(.crons, protocol, "cron_interval_max_ms", .milliseconds, .{
        .what = "The most a cron's `// every` may be",
        .why = "The schedule is not kept across a restart, so a longer interval would promise " ++
            "a period the server does not keep.",
    }),
    of(.crons, protocol, "cron_backoff_max_ms", .milliseconds, .{
        .what = "The longest wait after a cron's run failed, unless its interval is longer",
        .why = "A cron whose cause has passed resumes within minutes, unattended.",
    }),

    // Live pages.
    of(.live, constants, "live_streams_max", .count, .{
        .what = "Live pages open at once",
        .why = "Half the connections, so streams can never shut out the requests the pages " ++
            "themselves make.",
    }),
    of(.live, constants, "live_streams_per_visitor_max", .count, .{
        .what = "Live pages one visitor holds",
        .why = "A browser opens at most 6 connections to a host, and 2 are left for the page's " ++
            "own requests.",
    }),
    of(.live, constants, "live_render_gap_ms", .milliseconds, .{
        .what = "The least time between two renders of one live page",
        .why = "A change is seen within half a second, about as soon as a reader notices.",
    }),
    of(.live, constants, "live_lifetime_ms", .milliseconds, .{
        .what = "How long a live page's stream lasts before the browser opens it again",
        .why = "Places rotate, and the visitor's cookie is read again when it reopens.",
    }),
    of(.live, constants, "live_heartbeat_ms", .milliseconds, .{
        .what = "The longest a live page's stream is silent",
        .why = "Proxies close a connection idle for long; this is half the shortest common " ++
            "idle limit.",
    }),

    // Files that people add.
    .{
        .group = .uploads,
        .name = "pack_store.size_max",
        .value = pack_store.size_max,
        .unit = .bytes,
        .what = "One file",
        .why = "A phone's photograph is 2 to 8 MB and a scanned contract under 10; what is " ++
            "larger is video, which is not offered.",
    },
    .{
        .group = .uploads,
        .name = "pack_download_max",
        .value = pack_store.download_size_max,
        .unit = .bytes,
        .what = "The name a file is saved under, `page.pack(name, { download })`",
        .why = "A file's name is seldom over 60 bytes, and an address carries it.",
    },
    .{
        .group = .uploads,
        .name = "pack_store.pass_ms",
        .value = pack_store.pass_ms,
        .unit = .milliseconds,
        .what = "How long after it was allowed the upload of a file may begin",
        .why = "A phone that lost its network for some minutes may go on; an upload that " ++
            "began in time is let finish.",
    },
    .{
        .group = .uploads,
        .name = "pack_store.claim_ms",
        .value = pack_store.claim_ms,
        .unit = .milliseconds,
        .what = "How long after its upload began a file may be saved for the first time",
        .why = "A file that no action saves by then is nobody's, and may be deleted.",
    },
    .{
        .group = .uploads,
        .name = "pack_fields.fields_max",
        .value = pack_fields.fields_max,
        .unit = .count,
        .what = "Files in one call's data, each a field of it (`ctx.packs`)",
        .why = "A second try of the whole call, with files of the full size, still fits " ++
            "the 256 MiB recommended for one person's hour; more are several calls.",
    },
    .{
        .group = .uploads,
        .name = "pack_fields.deletes_max",
        .value = pack_fields.deletes_max,
        .unit = .count,
        .what = "Files one handle deletes (`pack.delete`)",
        .why = "Fewer than a handle's writes, so one that deletes the files of its rows still " ++
            "writes the rows; more are several actions.",
    },
    .{
        .group = .uploads,
        .name = "server_packs_erase.days_max",
        .value = @import("server_packs_erase.zig").days_max,
        .unit = .count,
        .what = "Days the bytes of a deleted file may be kept (`--pack-delete-days`)",
        .why = "Ten years, past any backup's age; more is never, which is said by not deleting.",
    },
    .{
        .group = .uploads,
        .name = "server_packs_erase.restored_wait_ms",
        .value = @import("server_packs_erase.zig").restored_wait_ms,
        .unit = .milliseconds,
        .what = "How long after `restore` a database erases no file that was added before it",
        .why = "The database it replaced, or the site it is a trial of, may name the file " ++
            "still; a week is when a wrong restore or a trial on the site's bucket is seen.",
    },
    of(.uploads, pack_admission, "visitor_passes_max", .count, .{
        .what = "Files one visitor adds in an hour",
        .why = "Many more than anyone adds by hand; the next is refused, and the page is told " ++
            "how long to wait.",
    }),
    of(.uploads, pack_admission, "person_bytes_min", .bytes, .{
        .what = "The least a start may let one person add in an hour (`--pack-hour-person`)",
        .why = "One file of the largest size; with less it could never be added. How much a " ++
            "person, the site, and those who are not signed in may add is the owner's to " ++
            "say at the start.",
    }),
    of(.uploads, pack_admission, "passes_max", .count, .{
        .what = "Files all visitors add in an hour",
        .why = "It bounds what strangers can have stored and never save.",
    }),
    .{
        .group = .uploads,
        .name = "pack_admission.Limits.recommended.site_bytes",
        .value = pack_admission.Limits.recommended.site_bytes,
        .unit = .bytes,
        .what = "Recommended for what everyone adds in an hour, together (`--pack-hour-site`)",
        .why = "250 photos of 4 MiB. It bounds what you pay to store before a file nobody " ++
            "saved is deleted. The owner says it at the start; nothing is taken when none is.",
    },
    .{
        .group = .uploads,
        .name = "pack_admission.Limits.recommended.person_bytes",
        .value = pack_admission.Limits.recommended.person_bytes,
        .unit = .bytes,
        .what = "Recommended for what one visitor, or one signed-in person, adds in an hour " ++
            "(`--pack-hour-person`)",
        .why = "Sixteen of the largest files, a quarter of the site's.",
    },
    .{
        .group = .uploads,
        .name = "pack_admission.Limits.recommended.strangers_bytes",
        .value = pack_admission.Limits.recommended.strangers_bytes,
        .unit = .bytes,
        .what = "Recommended for what everyone who is not signed in adds in an hour, together " ++
            "(`--pack-hour-strangers`)",
        .why = "Half of the site's: the other half only signed-in people can use. Where " ++
            "nobody signs in, the same as the site's.",
    },
    of(.uploads, pack_admission, "site_bytes_max", .bytes, .{
        .what = "The most a start may let a site take in an hour (`--pack-hour-site`)",
        .why = "As many files as an hour takes, each of the largest size: more could never " ++
            "be added. Those who are not signed in have a part of the hour's files as of its " ++
            "bytes (`--pack-hour-strangers`).",
    }),

    // Sessions.
    of(.sessions, constants, "session_lifetime_ms", .milliseconds, .{
        .what = "How long a sign-in lasts",
        .why = "A month is the longest a stolen copy of the cookie is good for even when no " ++
            "one revokes it.",
    }),
    of(.sessions, constants, "auth_key_length", .bytes, .{
        .what = "The key in `SECRET_KEY`, which signs cookies and seeds handlers' randomness",
        .why = "The server refuses to start with a key of any other length, and, unless it is " ++
            "given `--development`, without one. Handlers and workers are not given it.",
    }),

    // The failure record.
    of(.failures, failure_record, "slots_default", .count, .{
        .what = "Failures kept, when `.tigerweb` says no `failures_max`",
        .why = "The newest are kept; each has its room reserved on the disk at start.",
    }),
    of(.failures, failure_record, "slots_development", .count, .{
        .what = "Records `tiger-web dev` keeps, calls and failures together",
        .why = "Successes share the ring there, so it is larger.",
    }),
    of(.failures, failure_record, "slots_max", .count, .{
        .what = "The most `failures_max` may be",
        .why = "It bounds the scan at start and the disk a server reserves.",
    }),
};

/// The public numbers of the three files that are not limits a
/// developer meets: sizes of the framework's own machinery, layouts,
/// versions, and intervals no handler or flag can reach.
const not_met = [_][]const u8{
    // protocol.zig
    "failure_text_max",
    "failure_place_max",
    "failure_data_max",
    "query_failure_text_max",
    "query_result_failed_max",
    "declined_id_max",
    "route_declined_data_max",
    "worker_failure_reason_max",
    "function_name_max",
    "worker_failure_ended_longest",
    "worker_result_payload_max",
    "protocol_version",
    // constants.zig
    "sidecar_count",
    "worker_dispatches_max",
    "pipeline_slots_max",
    "response_large_buffers_max",
    "session_issued_ahead_max_ms",
    "revocations_cache_max",
    "live_streams_per_visitor_open_max",
    "tick_ms",
    "rtt_multiple",
    "releases_max",
    "multiversion_poll_interval_ms",
    "multiversion_binary_size_max",
    "metrics_interval_ms",
    "mutation_ahead_log_ms",
    "live_rerender_wait_factor",
    "live_rerender_failures_max",
    "live_pause_min_ms",
    "live_pause_max_ms",
    "live_send_max_ms",
    "live_session_window_ms",
    "live_session_changes_max",
    "live_session_retry_ms",
    "live_backoff_min_ms",
    "live_backoff_max_ms",
    "live_overdue_ms",
    "live_refusal_window_ms",
    "live_retry_per_refusal_ms",
    "live_retry_min_ms",
    "live_retry_max_ms",
    "live_refusal_bucket_ms",
    "live_ending_hold_ms",
    "refusal_quiet_max_ms",
    "connection_idle_min_ms",
    "connection_room_per_tick_max",
    "connection_sweep_ms",
    "send_progress_window_ms",
    "live_spread_percent",
    // http.zig
    "request_size_min",
    "send_buf_max",
    "response_large_max",
};

fn met_find(comptime name: []const u8) ?Limit {
    for (met) |limit| {
        if (std.mem.eql(u8, limit.name, name)) return limit;
    }
    return null;
}

fn not_met_has(comptime name: []const u8) bool {
    for (not_met) |other| {
        if (std.mem.eql(u8, other, name)) return true;
    }
    return false;
}

/// Names that are not limits by what they end with: a count of ticks
/// derived from a limit in milliseconds, a size or offset of a layout.
fn derived(comptime name: []const u8) bool {
    return std.mem.endsWith(u8, name, "_ticks") or
        std.mem.endsWith(u8, name, "_size") or
        std.mem.endsWith(u8, name, "_offset");
}

/// Every public number of `source` is in `met` (with the constant's
/// value) or in `not_met`, and in one of them only.
fn classified(comptime source: type, comptime source_name: []const u8) void {
    @setEvalBranchQuota(1_000_000);
    for (@typeInfo(source).@"struct".decls) |declaration| {
        const name = declaration.name;
        const number = switch (@typeInfo(@TypeOf(@field(source, name)))) {
            .int, .comptime_int => true,
            else => false,
        };
        if (!number or derived(name)) continue;
        if (met_find(name)) |limit| {
            if (not_met_has(name)) {
                @compileError(source_name ++ ": " ++ name ++ " is in both `met` and `not_met`");
            }
            if (limit.value != @field(source, name)) {
                @compileError(source_name ++ ": " ++ name ++
                    " is not the value its entry in `met` took");
            }
        } else if (!not_met_has(name)) {
            @compileError(source_name ++ ": " ++ name ++ " is a public number that " ++
                "limits.zig does not name: add it to `met` (a limit a developer can meet, " ++
                "with its words) or to `not_met`");
        }
    }
}

comptime {
    classified(protocol, "protocol.zig");
    classified(constants, "constants.zig");
    classified(http, "http.zig");
    classified(first_start, "first_start.zig");
    classified(stop_wait, "stop_wait.zig");

    // A name in `not_met` is a constant of one of the three files: a
    // constant that is renamed or removed leaves no entry behind.
    for (not_met) |name| {
        if (!@hasDecl(protocol, name) and !@hasDecl(constants, name) and !@hasDecl(http, name)) {
            @compileError("limits.zig: `not_met` names " ++ name ++ ", which no file declares");
        }
    }
    // The page's sections are the table's order.
    var group_last: Group = met[0].group;
    for (met, 0..) |limit, index| {
        assert(@intFromEnum(limit.group) >= @intFromEnum(group_last));
        group_last = limit.group;
        assert(limit.what.len > 0);
        assert(limit.why.len > 0);
        assert(limit.why[limit.why.len - 1] == '.');
        for (met[0..index]) |other| assert(!std.mem.eql(u8, other.name, limit.name));
    }
}

test "limits: a developer's limits are the constants' values" {
    try std.testing.expectEqual(@as(u64, 21), met_find("writes_max").?.value);
    try std.testing.expectEqual(@as(u64, 130_560), met_find("http_response.page_max").?.value);
    try std.testing.expect(met_find("tick_ms") == null);
}
