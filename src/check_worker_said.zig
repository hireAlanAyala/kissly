//! What `check` says of a worker's own code, once the stand-in has run it
//! (`check_worker_standin.zig`, its `Outcome`): the lines of
//! `workers.txt`, which a person reads and commits, and what fails.
//!
//! Text only: nothing here runs anything, so every word of it is tested
//! on outcomes written by hand.
//!
//! **What fails**, and why no more than this. A false alarm on a right
//! worker is worse than silence, so a failure is only what is wrong
//! whatever the service is:
//!
//! - a worker that **does not stop**: its `// timeout` passed
//!   (`ctx.signal`), and `stop_grace_ms` later, by the machine's clock,
//!   it was still going. A server kills that process.
//! - two tries that send a **different idempotency key**: a field or a
//!   header whose own name says that it is one (`idempotency_marker`),
//!   in a request of the second try that is the first try's request
//!   again (`pairs_make`). Its one purpose is to be the same when the
//!   same thing is tried again.
//!
//! **What is only written down**: everything that needs to know what the
//! service means. Another field that differs between two tries (a new
//! `key` charges twice, a time is honest: nothing here can tell which,
//! and letting one through needs a word of the developer's, which is not
//! built). What was sent (a wrong amount is in plain sight, and nothing
//! knows it is wrong). How each case ended (an empty 200 that ends in
//! `payment_charged` stands out, and so does a refusal that ends as "no
//! answer": whether that is right is the application's to say).
//!
//! **The two tries are compared as sets** (`pairs_make`): requests a
//! worker sends at once arrive in any order, so a request of the second
//! try is matched with the first try's by where it goes and then by what
//! it says, never by when it came. For the same reason the file lists a
//! worker's requests in a fixed order, each once.
//!
//! **The file is the same from run to run and from machine to machine**:
//! a part that differs between two tries is written `<varies>`, the id
//! the worker was given `<id>`, the project's folder and the home folder
//! by a name (`Folders`).
//!
//! **No secret is written**, in the file or on the terminal: a header's
//! value only when its name is on a short list (`headers_plain`), and of
//! an address's and a body's fields not those whose name looks like a
//! secret's (`secret_markers`). The rest is `<kept out>`: a worker run
//! with a real key in its code must not put it in a file that is
//! committed.

const std = @import("std");
const assert = std.debug.assert;

const standin = @import("check_worker_standin.zig");

const Case = standin.Case;
const Request = standin.Request;
const Try = standin.Try;

/// Folders of the machine `check` runs on, which the file names
/// otherwise; empty when not known.
pub const Folders = struct {
    project: []const u8 = "",
    home: []const u8 = "",
    temporary: []const u8 = "",
};

/// The worker that was run, and what it was run with.
pub const Sample = struct {
    worker: []const u8,
    /// `src/charge_payment.ts`.
    file: []const u8,
    /// The action that runs when a run fails (`// failed`).
    failure_action: []const u8,
    /// `tests/cancel_charged.test`.
    place: []const u8,
    /// What it was given, as a test's `given` writes it.
    given: []const u8,
    /// Its id, 32 hex digits.
    id: []const u8,
    /// What it read of the database, in the order it asked: SQL.
    queries: []const []const u8,
    folders: Folders = .{},
    /// The file that holds what it printed.
    printed: []const u8 = "",
};

pub const Section = struct {
    /// The worker's lines of the file, each ended.
    lines: []const u8,
    /// What fails `check`, as it is printed; empty when nothing does.
    failures: []const u8,
    /// What is only said, as it is printed.
    notes: []const u8,
};

/// What stands for a part that differs by itself.
pub const varies = "<varies>";
const id_word = "<id>";
const secret_word = "<kept out>";

/// A field or header is an idempotency key when its name holds this,
/// in any case: `Idempotency-Key`, `idempotency_key`, `idempotencyKey`,
/// `X-Idempotent-Id`. The one name whose meaning does not depend on the
/// service: nothing else that differs between two tries fails.
pub const idempotency_marker = "idempoten";

/// The most bytes of what a worker threw that a line holds. What it
/// bounds: the line. Why this number: an error's first sentence fits,
/// and a whole stack does not belong in a list. The rest is left out,
/// with `...`.
const thrown_shown_max = 160;

/// The most bytes of a body, or of one value, that a line holds: as
/// `thrown_shown_max`, for a request's.
const body_shown_max = 400;

/// Headers that say how a request travels, and nothing of what it asks.
/// Node writes them, and writes them otherwise in another version: they
/// are neither shown nor compared.
const headers_of_transport = [_][]const u8{
    "host",              "connection",      "content-length", "accept",
    "accept-encoding",   "accept-language", "user-agent",     "sec-fetch-mode",
    "transfer-encoding", "keep-alive",      "expect",
};

/// The headers whose value is written: those that say what kind of thing
/// is sent, and no more. Every other header a worker sets is named, and
/// its value kept out: `authorization`, `x-api-key`, `x-shop-token`, and
/// whatever a service calls its own. An idempotency key
/// (`idempotency_marker`) is written too: it is what the file is for.
const headers_plain = [_][]const u8{
    "content-type", "content-encoding", "content-language", "accept-version",
};

/// A field of an address or of a body is kept out when its name holds
/// one of these, in any case, and is no idempotency key. Wide on
/// purpose: a value kept out by mistake costs a look at the code, one
/// written by mistake is a key in a repository.
const secret_markers = [_][]const u8{
    "key",        "token",   "secret",  "password", "passwd", "auth",
    "signature",  "bearer",  "card",    "cvc",      "cvv",    "cookie",
    "credential", "session", "private",
};

/// How much of a value may be other than the id it was given for the
/// value to be written whatever its name: `key: "<id>"`, `"ch_<id>"`,
/// `"<id>-fee"`. The id is the test's, and no secret; this many bytes
/// beside it are a prefix or a suffix, and too few for a key.
const beside_id_max = 12;

const Place = enum { query, header, body };

/// One thing a request says: a part of its address, a header, a field of
/// its body.
const Field = struct {
    place: Place,
    /// `month`, `content-type`, `items[0].id`; `body` for a body that
    /// has no fields.
    name: []const u8,
    /// As it is written when nothing is kept out: for a body's JSON, the
    /// JSON.
    value: []const u8,
    /// What is compared when it is not `value`: bytes that are not
    /// written.
    raw: ?[]const u8 = null,
    /// `value` is JSON: a string's quotes are kept around `<varies>`.
    json: bool = false,

    fn same(a: *const Field, b: *const Field) bool {
        return std.mem.eql(u8, a.raw orelse a.value, b.raw orelse b.value);
    }
};

/// A request, read: where it goes, and what it says piece by piece.
const Parts = struct {
    request: *const Request,
    /// `POST http://bank.example/charges`: without what follows `?`.
    place: []const u8,
    fields: []const Field,

    fn field(parts: *const Parts, place: Place, name: []const u8) ?*const Field {
        for (parts.fields) |*found| {
            if (found.place == place and std.mem.eql(u8, found.name, name)) return found;
        }
        return null;
    }
};

/// A field that two tries sent with different values.
const Difference = struct {
    /// Of the first try's request, or the second's when only it has one.
    place: []const u8,
    field: Field,
    /// The second try's; null when it sent no such field.
    second: ?Field,
    /// The first try sent no such field: `field` is the second's.
    first_missing: bool = false,
    /// The second try's request is the first's again, and no guess.
    certain: bool,
};

/// What a request's lines are written with.
const Shown = struct {
    arena: std.mem.Allocator,
    id: []const u8,
    /// The fields of this request that differ, and how.
    differences: []const Difference,

    fn difference(shown: *const Shown, place: Place, name: []const u8) ?*const Difference {
        for (shown.differences) |*found| {
            if (found.field.place != place) continue;
            if (std.mem.eql(u8, found.field.name, name)) return found;
        }
        return null;
    }
};

pub fn section_make(
    arena: std.mem.Allocator,
    sample: *const Sample,
    outcome: *const standin.Outcome,
) !Section {
    assert(outcome.refusal == null);
    assert(sample.id.len == 32);
    var lines: std.ArrayListUnmanaged(u8) = .empty;
    var failures: std.ArrayListUnmanaged(u8) = .empty;
    var notes: std.ArrayListUnmanaged(u8) = .empty;
    const out = lines.writer(arena);
    const worker = sample.worker;

    try out.print("{s}  ran  as {s} gave it  {s}\n", .{ worker, sample.place, sample.given });
    for (sample.queries) |sql| {
        try out.print("{s}  read  {s}\n", .{ worker, try one_line(arena, sql) });
    }

    if (outcome.load_failed) |why| {
        const first = try one_line(arena, std.mem.sliceTo(why, '\n'));
        try out.print("{s}  not run  its process did not load the project: {s}\n", .{
            worker, try cut_short(arena, first, thrown_shown_max),
        });
        try notes.writer(arena).print("note: {s}: its own code was not run: the process that " ++
            "runs it did not load the project\n  = cause: {s}\n", .{ worker, first });
        return finished(arena, sample, lines.items, "", notes.items);
    }
    assert(outcome.cases.len > 0);
    assert(outcome.cases.len <= Case.all.len);
    for (outcome.cases) |*run| {
        assert(run.tries.len > 0);
        assert(run.tries.len <= standin.tries_count);
    }

    var sent: Sent = .{ .arena = arena, .sample = sample };
    for (outcome.cases) |*run| try sent.case(run);
    try sent.write(out);
    try cases_write(arena, out, sample, outcome.cases);
    try asides_write(out, worker, outcome.cases);
    try sent.tries_write(out);
    try sent.say(&failures, &notes);
    try hung_say(arena, sample, outcome.cases, &failures);
    // Where it is and not the lines: a worker that prints what it sends
    // would put a secret on the terminal.
    if (outcome.printed_lines > 0) try notes.writer(arena).print(
        "note: {s} printed {d} {s} when its own code was run: {s}\n",
        .{
            worker,
            outcome.printed_lines,
            if (outcome.printed_lines == 1) "line" else "lines",
            sample.printed,
        },
    );
    return finished(arena, sample, lines.items, failures.items, notes.items);
}

/// The texts as they are kept: the id and the machine's folders by name.
fn finished(
    arena: std.mem.Allocator,
    sample: *const Sample,
    lines: []const u8,
    failures: []const u8,
    notes: []const u8,
) !Section {
    var texts = [_][]const u8{ lines, failures, notes };
    const folders = &sample.folders;
    // The longest first: a project is in a home folder.
    var named = [_]struct { folder: []const u8, word: []const u8 }{
        .{ .folder = folders.project, .word = "<project>" },
        .{ .folder = folders.temporary, .word = "<tmp>" },
        .{ .folder = folders.home, .word = "<home>" },
    };
    std.mem.sort(@TypeOf(named[0]), &named, {}, struct {
        fn before(_: void, a: @TypeOf(named[0]), b: @TypeOf(named[0])) bool {
            return a.folder.len > b.folder.len;
        }
    }.before);
    for (&texts) |*text| {
        text.* = try std.mem.replaceOwned(u8, arena, text.*, sample.id, id_word);
        for (named) |one| {
            // `/` alone, or none: nothing to name.
            if (one.folder.len < 2) continue;
            if (std.mem.eql(u8, one.word, "<project>")) {
                // A file of the project is named from its top, as a
                // person names it.
                const inside = try std.mem.concat(arena, u8, &.{ one.folder, "/" });
                text.* = try std.mem.replaceOwned(u8, arena, text.*, inside, "");
            }
            text.* = try std.mem.replaceOwned(u8, arena, text.*, one.folder, one.word);
        }
    }
    return .{ .lines = texts[0], .failures = texts[1], .notes = texts[2] };
}

/// The lines of a worker that no test ends.
pub fn section_unended(arena: std.mem.Allocator, worker: []const u8) ![]const u8 {
    return std.fmt.allocPrint(arena, "{s}  not run  no test ends it, so there is no data " ++
        "to run it with\n", .{worker});
}

// --- What was sent, and what two tries sent ---

/// Every request of a worker's runs, compared between the two tries and
/// written once.
const Sent = struct {
    arena: std.mem.Allocator,
    sample: *const Sample,
    /// A request's lines, as one text: each once, whichever case sent it.
    blocks: std.ArrayListUnmanaged([]const u8) = .empty,
    /// Each field that differs, once: the first case that shows it.
    differences: std.ArrayListUnmanaged(Difference) = .empty,
    /// `POST http://bank.example/charges`, of requests only one try sent.
    only_first: std.ArrayListUnmanaged([]const u8) = .empty,
    only_second: std.ArrayListUnmanaged([]const u8) = .empty,
    /// A request that the cases answer was sent, by either try.
    answered: bool = false,
    compared: bool = false,

    fn case(sent: *Sent, run: *const standin.CaseRun) !void {
        const arena = sent.arena;
        const first = try parts_of(arena, run.tries[0].requests);
        for (run.tries[0].requests) |*request| {
            if (request.kind != .http) {
                try sent.block_add(try other_line(arena, sent.sample, request));
            }
        }
        if (first.len > 0) sent.answered = true;
        if (run.tries.len == 1) {
            for (first) |*parts| try sent.block_add(try sent.block_of(parts, &.{}));
            return;
        }
        sent.compared = true;
        const second = try parts_of(arena, run.tries[1].requests);
        if (second.len > 0) sent.answered = true;
        const pairs = try pairs_make(arena, first, second);
        for (pairs) |pair| {
            const a = if (pair.first) |index| &first[index] else {
                try name_add(arena, &sent.only_second, second[pair.second.?].place);
                continue;
            };
            const b = if (pair.second) |index| &second[index] else {
                try name_add(arena, &sent.only_first, a.place);
                try sent.block_add(try sent.block_of(a, &.{}));
                continue;
            };
            const found = try differences_of(arena, a, b, pair.certain);
            try sent.block_add(try sent.block_of(a, found));
            for (found) |difference| {
                const known = for (sent.differences.items) |*one| {
                    if (one.field.place != difference.field.place) continue;
                    if (!std.mem.eql(u8, one.place, difference.place)) continue;
                    if (!std.mem.eql(u8, one.field.name, difference.field.name)) continue;
                    // A guess does not hide what is certain.
                    if (difference.certain and !one.certain) one.* = difference;
                    break true;
                } else false;
                if (!known) try sent.differences.append(arena, difference);
            }
        }
    }

    fn block_add(sent: *Sent, block: []const u8) !void {
        try name_add(sent.arena, &sent.blocks, block);
    }

    /// The lines of one request, with what differs between the tries.
    fn block_of(sent: *Sent, parts: *const Parts, differences: []const Difference) ![]const u8 {
        const arena = sent.arena;
        const worker = sent.sample.worker;
        const shown: Shown = .{ .arena = arena, .id = sent.sample.id, .differences = differences };
        var text: std.ArrayListUnmanaged(u8) = .empty;
        const out = text.writer(arena);
        try out.print("{s}  sent  {s}", .{ worker, parts.place });
        var count: u32 = 0;
        for (parts.fields) |*field| {
            if (field.place != .query) continue;
            try out.print("{s}{s}", .{ if (count == 0) "?" else "&", field.name });
            // `?list`, with no `=`.
            if (field.raw == null) try out.print("={s}", .{try value_shown(&shown, field)});
            count += 1;
        }
        try out.writeByte('\n');
        for (parts.fields) |*field| {
            if (field.place != .header) continue;
            try out.print("{s}  sent    {s}: {s}\n", .{
                worker, field.name, try value_shown(&shown, field),
            });
        }
        const request = parts.request;
        if (request.body_bytes > 0) {
            const body = try body_shown(&shown, parts);
            try out.print("{s}  sent    {s}\n", .{
                worker, try cut_short(arena, body, body_shown_max),
            });
        }
        return text.items;
    }

    fn write(sent: *Sent, out: anytype) !void {
        if (sent.blocks.items.len == 0) {
            try out.print("{s}  sent  nothing\n", .{sent.sample.worker});
            return;
        }
        // One order, whatever order they came in.
        std.mem.sort([]const u8, sent.blocks.items, {}, text_before);
        for (sent.blocks.items) |block| try out.writeAll(block);
    }

    fn tries_write(sent: *Sent, out: anytype) !void {
        const worker = sent.sample.worker;
        if (!sent.compared or !sent.answered) return;
        const arena = sent.arena;
        var said: std.ArrayListUnmanaged([]const u8) = .empty;
        for (sent.differences.items) |*difference| {
            try said.append(arena, try std.fmt.allocPrint(arena, "differ in  {s}", .{
                try difference_label(arena, difference),
            }));
        }
        for (sent.only_first.items) |place| {
            try said.append(arena, try std.fmt.allocPrint(arena, "only the first sent  {s}", .{
                place,
            }));
        }
        for (sent.only_second.items) |place| {
            try said.append(arena, try std.fmt.allocPrint(arena, "only the second sent  {s}", .{
                place,
            }));
        }
        if (said.items.len == 0) {
            try out.print("{s}  two tries  sent the same\n", .{worker});
            return;
        }
        std.mem.sort([]const u8, said.items, {}, text_before);
        for (said.items) |text| try out.print("{s}  two tries  {s}\n", .{ worker, text });
    }

    /// The terminal's part: what fails, and what is only noted.
    fn say(
        sent: *Sent,
        failures: *std.ArrayListUnmanaged(u8),
        notes: *std.ArrayListUnmanaged(u8),
    ) !void {
        const arena = sent.arena;
        const sample = sent.sample;
        var noted = false;
        for (sent.differences.items) |*difference| {
            const label = try difference_label(arena, difference);
            const values = try difference_values(arena, sample.id, difference);
            if (difference.certain and idempotency_named(&difference.field)) {
                try failures.writer(arena).print("failed: {s}: two tries of the same job sent " ++
                    "a different `{s}`\n" ++
                    " --> {s}\n" ++
                    "  = sent: {s}\n" ++
                    "  = first try: {s}\n" ++
                    "  = second try: {s}\n" ++
                    "  = why: the service tells a second try from a new job by this value " ++
                    "alone: a new one at each try, and the card is charged twice\n" ++
                    "  = help: settle it in the action that asks for the worker, save it in " ++
                    "the row, and pass it in the worker's data: `worker.{s}(id, {{ key }})`\n", .{
                    sample.worker, difference.field.name, sample.file,   label,
                    values.first,  values.second,         sample.worker,
                });
                continue;
            }
            if (!noted) try notes.writer(arena).print("note: {s}: two tries of the same job " ++
                "did not send the same. A key that is new at each try charges twice; a time " ++
                "is honest\n" ++
                " --> {s}\n", .{ sample.worker, sample.file });
            noted = true;
            try notes.writer(arena).print("  = {s}: {s}, then {s}\n", .{
                label, values.first, values.second,
            });
        }
    }
};

fn text_before(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.lessThan(u8, a, b);
}

fn name_add(
    arena: std.mem.Allocator,
    names: *std.ArrayListUnmanaged([]const u8),
    name: []const u8,
) !void {
    for (names.items) |known| if (std.mem.eql(u8, known, name)) return;
    try names.append(arena, name);
}

/// A request that is no HTTP request the cases answer, on its line.
fn other_line(
    arena: std.mem.Allocator,
    sample: *const Sample,
    request: *const Request,
) ![]const u8 {
    const worker = sample.worker;
    const place = try place_of(arena, request);
    return switch (request.kind) {
        .http => unreachable,
        .tls => std.fmt.allocPrint(arena, "{s}  sent  a secret connection (https) to {s}, " ++
            "which the stand-in cannot answer\n", .{ worker, place }),
        .unread => if (request.bytes == 0)
            std.fmt.allocPrint(arena, "{s}  sent  nothing to {s}: it connected, and waited " ++
                "for the service to speak first\n", .{ worker, place })
        else
            std.fmt.allocPrint(arena, "{s}  sent  {d} bytes to {s} that are no HTTP " ++
                "request\n", .{ worker, request.bytes, place }),
        .long => std.fmt.allocPrint(arena, "{s}  sent  {s} {s}, with a body of more than " ++
            "{d} MiB: not read to its end, and the connection cut\n", .{
            worker,                                request.method,
            try address_of(arena, request, false), standin.body_size_max / (1024 * 1024),
        }),
    };
}

/// `http://bank.example/charges`: the name the request was for, and
/// where `connect` went when it gave none. Without what follows `?`
/// unless `whole`; without a user and password, which are a secret.
fn address_of(arena: std.mem.Allocator, request: *const Request, whole: bool) ![]const u8 {
    assert(request.kind == .http or request.kind == .long);
    var target = request.target;
    // A request to a proxy names the whole address.
    if (std.mem.indexOf(u8, target, "://")) |scheme| {
        const rest = target[scheme + 3 ..];
        const path = std.mem.indexOfScalar(u8, rest, '/') orelse rest.len;
        target = rest[path..];
    }
    if (!whole) target = std.mem.sliceTo(target, '?');
    const host = if (request.host.len > 0) request.host else try place_of(arena, request);
    const named = if (std.mem.lastIndexOfScalar(u8, host, '@')) |at| host[at + 1 ..] else host;
    return std.fmt.allocPrint(arena, "http://{s}{s}", .{ named, target });
}

/// `api.bank.example:443`, or the address when no name was said.
fn place_of(arena: std.mem.Allocator, request: *const Request) ![]const u8 {
    const named = request.kind == .tls and request.host.len > 0;
    const host = if (named) request.host else request.address;
    if (host.len == 0) return "an address not known";
    if (std.mem.indexOfScalar(u8, host, ':') != null) {
        return std.fmt.allocPrint(arena, "[{s}]:{d}", .{ host, request.port });
    }
    return std.fmt.allocPrint(arena, "{s}:{d}", .{ host, request.port });
}

fn listed(names: []const []const u8, name: []const u8) bool {
    for (names) |one| if (std.mem.eql(u8, one, name)) return true;
    return false;
}

fn idempotency_named(field: *const Field) bool {
    return std.ascii.indexOfIgnoreCase(field.name, idempotency_marker) != null;
}

/// Whether a field's value is kept out of what is written.
fn kept_out(id: []const u8, field: *const Field) bool {
    if (idempotency_named(field)) return false;
    const secret = switch (field.place) {
        .header => !listed(&headers_plain, field.name),
        .query, .body => for (secret_markers) |marker| {
            if (std.ascii.indexOfIgnoreCase(field.name, marker) != null) break true;
        } else false,
    };
    if (!secret) return false;
    return !mostly_id(id, field.value);
}

/// The value is the id the worker was given, with at most a few bytes
/// beside it (`beside_id_max`).
fn mostly_id(id: []const u8, value: []const u8) bool {
    const count = std.mem.count(u8, value, id);
    if (count == 0) return false;
    return value.len - count * id.len <= beside_id_max;
}

/// A field's value as it is written: kept out, with the part that the
/// second try sent otherwise as `<varies>`, or as it was sent.
fn value_shown(shown: *const Shown, field: *const Field) ![]const u8 {
    const arena = shown.arena;
    const difference = shown.difference(field.place, field.name);
    const second: ?*const Field = if (difference) |found|
        (if (found.second) |*other| other else null)
    else
        null;
    const hidden = kept_out(shown.id, field) or
        (if (second) |other| kept_out(shown.id, other) else false);
    // That it differs is no secret; what it is, is.
    if (hidden and difference != null) return varied(field.json);
    if (hidden) return if (field.json) "\"" ++ secret_word ++ "\"" else secret_word;
    if (difference == null) return field.value;
    const other = second orelse return varied(field.json);
    if (field.raw != null or other.raw != null) return varied(field.json);
    if (!field.json) return varies_text(arena, field.value, other.value);
    // Two strings: what they hold is compared, and not how it is quoted.
    const a = json_string(arena, field.value) orelse return varied(true);
    const b = json_string(arena, other.value) orelse return varied(true);
    return std.json.stringifyAlloc(arena, try varies_text(arena, a, b), .{});
}

fn varied(json: bool) []const u8 {
    return if (json) "\"" ++ varies ++ "\"" else varies;
}

fn json_string(arena: std.mem.Allocator, text: []const u8) ?[]const u8 {
    if (text.len < 2 or text[0] != '"') return null;
    return std.json.parseFromSliceLeaky([]const u8, arena, text, .{}) catch null;
}

/// `a`, with the part where `b` differs as `<varies>`: what the two
/// begin with and end with alike is kept, back to the edge of a word,
/// so that two random values never show a letter they share by chance.
fn varies_text(arena: std.mem.Allocator, a: []const u8, b: []const u8) ![]const u8 {
    if (std.mem.eql(u8, a, b)) return a;
    const shorter = @min(a.len, b.len);
    var before: usize = 0;
    while (before < shorter and a[before] == b[before]) before += 1;
    var after: usize = 0;
    while (after < shorter - before and a[a.len - 1 - after] == b[b.len - 1 - after]) after += 1;
    while (before > 0 and in_word(a[before - 1])) before -= 1;
    while (after > 0 and in_word(a[a.len - after])) after -= 1;
    return std.mem.concat(arena, u8, &.{ a[0..before], varies, a[a.len - after ..] });
}

/// A letter, a digit, or a byte of a character past ASCII (never cut).
fn in_word(byte: u8) bool {
    return std.ascii.isAlphanumeric(byte) or byte >= 0x80;
}

/// Both values of a difference, for the terminal: kept out as in the
/// file.
fn difference_values(
    arena: std.mem.Allocator,
    id: []const u8,
    difference: *const Difference,
) !struct { first: []const u8, second: []const u8 } {
    const nothing = "nothing";
    const one: ?*const Field = if (difference.first_missing) null else &difference.field;
    const two: ?*const Field = if (difference.first_missing)
        &difference.field
    else if (difference.second) |*other|
        other
    else
        null;
    var hidden = false;
    for ([_]?*const Field{ one, two }) |field| {
        if (field) |found| hidden = hidden or kept_out(id, found);
    }
    var texts: [2][]const u8 = undefined;
    for ([_]?*const Field{ one, two }, &texts) |field, *text| {
        const found = field orelse {
            text.* = nothing;
            continue;
        };
        text.* = if (hidden)
            secret_word
        else
            try cut_short(arena, try one_line(arena, found.value), body_shown_max);
    }
    return .{ .first = texts[0], .second = texts[1] };
}

/// `POST http://bank.example/charges  key`.
fn difference_label(arena: std.mem.Allocator, difference: *const Difference) ![]const u8 {
    const name = difference.field.name;
    return switch (difference.field.place) {
        .query => std.fmt.allocPrint(arena, "{s}  ?{s}", .{ difference.place, name }),
        .header => std.fmt.allocPrint(arena, "{s}  the header {s}", .{ difference.place, name }),
        .body => std.fmt.allocPrint(arena, "{s}  {s}", .{ difference.place, name }),
    };
}

// --- Two tries, as sets ---

const Pair = struct {
    first: ?usize,
    second: ?usize,
    /// The second is the first's request again: alike, of one key, or
    /// the only one that goes there. Else it is the nearest, a guess.
    certain: bool = true,
};

/// Match each request of the first try with one of the second, whatever
/// order they came in:
///
/// 1. two that say the same;
/// 2. two that go to the same place with the same idempotency key;
/// 3. of what is left for a place: the one request of each try, or two
///    that say the same but for their keys;
/// 4. the nearest by what they say, which is a guess (`Pair.certain`): a
///    key that differs there is written, and fails nothing.
///
/// What has no match was sent by one try only.
fn pairs_make(arena: std.mem.Allocator, first: []const Parts, second: []const Parts) ![]Pair {
    var pairs: std.ArrayListUnmanaged(Pair) = .empty;
    const taken_first = try arena.alloc(bool, first.len);
    const taken_second = try arena.alloc(bool, second.len);
    @memset(taken_first, false);
    @memset(taken_second, false);
    const Step = enum { alike, key, but_keys, nearest };
    for ([_]Step{ .alike, .key, .but_keys, .nearest }) |step| {
        for (first, 0..) |*a, i| {
            if (taken_first[i]) continue;
            var found: ?usize = null;
            var found_score: usize = 0;
            var candidates: usize = 0;
            for (second, 0..) |*b, j| {
                if (taken_second[j] or !std.mem.eql(u8, a.place, b.place)) continue;
                candidates += 1;
                const score = alike_count(a, b);
                const matches = switch (step) {
                    .alike => score.differing == 0,
                    .key => score.keys_same > 0 and score.keys_differing == 0,
                    .but_keys => score.differing == score.keys_differing,
                    .nearest => true,
                };
                if (!matches) continue;
                if (found == null or score.same > found_score) {
                    found = j;
                    found_score = score.same;
                }
            }
            if (step == .but_keys and found == null and candidates == 1) {
                var others: usize = 0;
                for (first, 0..) |*other, k| {
                    if (!taken_first[k] and std.mem.eql(u8, other.place, a.place)) others += 1;
                }
                // One request of each try goes there.
                if (others == 1) found = for (second, 0..) |*b, j| {
                    if (!taken_second[j] and std.mem.eql(u8, a.place, b.place)) break j;
                } else unreachable;
            }
            const j = found orelse continue;
            taken_first[i] = true;
            taken_second[j] = true;
            try pairs.append(arena, .{ .first = i, .second = j, .certain = step != .nearest });
        }
    }
    for (taken_first, 0..) |taken, i| {
        if (!taken) try pairs.append(arena, .{ .first = i, .second = null });
    }
    for (taken_second, 0..) |taken, j| {
        if (!taken) try pairs.append(arena, .{ .first = null, .second = j });
    }
    return pairs.items;
}

const Alike = struct {
    same: usize = 0,
    differing: usize = 0,
    keys_same: usize = 0,
    keys_differing: usize = 0,
};

fn alike_count(a: *const Parts, b: *const Parts) Alike {
    var count: Alike = .{};
    for (a.fields) |*field| {
        const key = idempotency_named(field);
        const other = b.field(field.place, field.name);
        const same = if (other) |found| field.same(found) else false;
        if (same) count.same += 1 else count.differing += 1;
        if (key and same) count.keys_same += 1;
        if (key and !same) count.keys_differing += 1;
    }
    for (b.fields) |*field| {
        if (a.field(field.place, field.name) != null) continue;
        count.differing += 1;
        if (idempotency_named(field)) count.keys_differing += 1;
    }
    return count;
}

fn differences_of(
    arena: std.mem.Allocator,
    a: *const Parts,
    b: *const Parts,
    certain: bool,
) ![]const Difference {
    var differences: std.ArrayListUnmanaged(Difference) = .empty;
    for (a.fields) |*field| {
        const other = b.field(field.place, field.name);
        if (other) |found| if (field.same(found)) continue;
        try differences.append(arena, .{
            .place = a.place,
            .field = field.*,
            .second = if (other) |found| found.* else null,
            .certain = certain,
        });
    }
    // What only the second try sent.
    for (b.fields) |*field| {
        if (a.field(field.place, field.name) != null) continue;
        try differences.append(arena, .{
            .place = a.place,
            .field = field.*,
            .second = null,
            .first_missing = true,
            .certain = certain,
        });
    }
    return differences.items;
}

// --- A request, piece by piece ---

fn parts_of(arena: std.mem.Allocator, requests: []const Request) ![]const Parts {
    var parts: std.ArrayListUnmanaged(Parts) = .empty;
    for (requests) |*request| {
        if (request.kind != .http) continue;
        try parts.append(arena, .{
            .request = request,
            .place = try std.fmt.allocPrint(arena, "{s} {s}", .{
                request.method, try address_of(arena, request, false),
            }),
            .fields = try fields_of(arena, request),
        });
    }
    return parts.items;
}

/// What a request says: each part of its address after `?`, each header
/// that is its own, and each field of its body. A name that comes more
/// than once is one field, of all its values in their order.
fn fields_of(arena: std.mem.Allocator, request: *const Request) ![]const Field {
    var fields: std.ArrayListUnmanaged(Field) = .empty;
    if (std.mem.indexOfScalar(u8, request.target, '?')) |mark| {
        try pairs_fields(arena, .query, request.target[mark + 1 ..], &fields);
    }
    const body = body_kind(arena, request);
    for (request.headers) |header| {
        if (listed(&headers_of_transport, header.name)) continue;
        // The line between a form's parts is new at each request, and
        // says nothing.
        const form = body == .multipart and std.mem.eql(u8, header.name, "content-type");
        const value = if (form) "multipart/form-data" else try one_line(arena, header.value);
        try field_add(arena, &fields, .{ .place = .header, .name = header.name, .value = value });
    }
    if (request.body_bytes == 0) return fields.items;
    switch (body) {
        .json => |value| {
            var path: std.ArrayListUnmanaged(u8) = .empty;
            try json_fields(arena, value, &path, &fields);
        },
        .form => try pairs_fields(arena, .body, request.body, &fields),
        .multipart => |boundary| try multipart_fields(arena, request.body, boundary, &fields),
        .text => try fields.append(arena, .{
            .place = .body,
            .name = "body",
            .value = try one_line(arena, request.body),
        }),
        .bytes => try fields.append(arena, .{
            .place = .body,
            .name = "body",
            .value = try std.fmt.allocPrint(arena, "<{d} bytes, not text>", .{request.body_bytes}),
            .raw = request.body,
        }),
        .cut => try fields.append(arena, .{
            .place = .body,
            .name = "body",
            .value = try std.fmt.allocPrint(arena, "<{d} bytes>", .{request.body_bytes}),
            // Its first bytes and its length: what is known of it.
            .raw = try std.fmt.allocPrint(arena, "{d} {s}", .{ request.body_bytes, request.body }),
        }),
    }
    return fields.items;
}

/// Add a field; one of the same name is given this value too.
fn field_add(
    arena: std.mem.Allocator,
    fields: *std.ArrayListUnmanaged(Field),
    field: Field,
) !void {
    for (fields.items) |*known| {
        if (known.place != field.place or !std.mem.eql(u8, known.name, field.name)) continue;
        known.value = try std.mem.concat(arena, u8, &.{ known.value, ", ", field.value });
        return;
    }
    try fields.append(arena, field);
}

/// `a=1&b=2`: of an address, and of a form.
fn pairs_fields(
    arena: std.mem.Allocator,
    place: Place,
    text: []const u8,
    fields: *std.ArrayListUnmanaged(Field),
) !void {
    var pairs = std.mem.tokenizeScalar(u8, text, '&');
    while (pairs.next()) |pair| {
        const name = std.mem.sliceTo(pair, '=');
        if (name.len == pair.len) {
            // A name alone: said by `raw`, and never shown with `=`.
            try field_add(arena, fields, .{ .place = place, .name = name, .value = "", .raw = "" });
            continue;
        }
        try field_add(arena, fields, .{
            .place = place,
            .name = try one_line(arena, name),
            .value = try one_line(arena, pair[name.len + 1 ..]),
        });
    }
}

const Body = union(enum) {
    json: std.json.Value,
    form,
    /// The line between its parts.
    multipart: []const u8,
    text,
    /// Not text: a picture, a file.
    bytes,
    /// Longer than what was kept of it (`standin.body_kept_max`).
    cut,
};

fn body_kind(arena: std.mem.Allocator, request: *const Request) Body {
    if (request.body_bytes > request.body.len) return .cut;
    const kind = for (request.headers) |header| {
        if (std.mem.eql(u8, header.name, "content-type")) break header.value;
    } else "";
    if (std.ascii.indexOfIgnoreCase(kind, "x-www-form-urlencoded") != null) return .form;
    if (std.ascii.indexOfIgnoreCase(kind, "multipart/form-data") != null) {
        if (std.ascii.indexOfIgnoreCase(kind, "boundary=")) |at| {
            const rest = kind[at + "boundary=".len ..];
            const boundary = std.mem.trim(u8, std.mem.sliceTo(rest, ';'), " \"");
            if (boundary.len > 0) return .{ .multipart = boundary };
        }
    }
    if (!is_text(request.body)) return .bytes;
    // Whatever it says it is: most bodies are JSON, and say so or not.
    // Numbers stay as they were written: 39.98, and not 3.998e1.
    const value = std.json.parseFromSliceLeaky(std.json.Value, arena, request.body, .{
        .parse_numbers = false,
    }) catch return .text;
    return switch (value) {
        .object, .array => .{ .json = value },
        else => .text,
    };
}

/// Text a person can read: UTF-8, and no byte that steers a terminal.
fn is_text(bytes: []const u8) bool {
    if (!std.unicode.utf8ValidateSlice(bytes)) return false;
    for (bytes) |byte| switch (byte) {
        '\t', '\n', '\r' => {},
        0...8, 11, 12, 14...31, 127 => return false,
        else => {},
    };
    return true;
}

fn json_fields(
    arena: std.mem.Allocator,
    value: std.json.Value,
    path: *std.ArrayListUnmanaged(u8),
    fields: *std.ArrayListUnmanaged(Field),
) !void {
    switch (value) {
        .object => |object| {
            var entries = object.iterator();
            while (entries.next()) |entry| {
                const length = path.items.len;
                if (length > 0) try path.append(arena, '.');
                try path.appendSlice(arena, entry.key_ptr.*);
                try json_fields(arena, entry.value_ptr.*, path, fields);
                path.shrinkRetainingCapacity(length);
            }
        },
        .array => |array| for (array.items, 0..) |item, at| {
            const length = path.items.len;
            try path.writer(arena).print("[{d}]", .{at});
            try json_fields(arena, item, path, fields);
            path.shrinkRetainingCapacity(length);
        },
        else => try fields.append(arena, .{
            .place = .body,
            .name = try arena.dupe(u8, path.items),
            .value = try std.json.stringifyAlloc(arena, value, .{}),
            .json = true,
        }),
    }
}

/// The parts of a form sent as `multipart/form-data` (RFC 7578): each
/// part's name, and its text, or of a file its name and length.
fn multipart_fields(
    arena: std.mem.Allocator,
    body: []const u8,
    boundary: []const u8,
    fields: *std.ArrayListUnmanaged(Field),
) !void {
    const line = try std.mem.concat(arena, u8, &.{ "--", boundary });
    var parts = std.mem.splitSequence(u8, body, line);
    // Before the first line there is nothing; after the last, `--`.
    _ = parts.next();
    while (parts.next()) |part| {
        if (std.mem.startsWith(u8, part, "--")) break;
        const head_end = std.mem.indexOf(u8, part, "\r\n\r\n") orelse continue;
        const head = part[0..head_end];
        const content = std.mem.trimRight(u8, part[head_end + 4 ..], "\r\n");
        const name = quoted_after(head, " name=\"") orelse continue;
        const raw = try std.mem.concat(arena, u8, &.{ head, "\n", content });
        const value = if (quoted_after(head, "filename=\"")) |file|
            try std.fmt.allocPrint(arena, "<file {s}, {d} bytes>", .{ file, content.len })
        else if (is_text(content))
            try one_line(arena, content)
        else
            try std.fmt.allocPrint(arena, "<{d} bytes, not text>", .{content.len});
        const whole = std.mem.eql(u8, value, content);
        try field_add(arena, fields, .{
            .place = .body,
            .name = try one_line(arena, name),
            .value = value,
            .raw = if (whole) null else raw,
        });
    }
}

fn quoted_after(text: []const u8, before: []const u8) ?[]const u8 {
    const at = std.mem.indexOf(u8, text, before) orelse return null;
    const rest = text[at + before.len ..];
    return rest[0 .. std.mem.indexOfScalar(u8, rest, '"') orelse return null];
}

/// The body on one line.
fn body_shown(shown: *const Shown, parts: *const Parts) ![]const u8 {
    const arena = shown.arena;
    const request = parts.request;
    var text: std.ArrayListUnmanaged(u8) = .empty;
    const writer = text.writer(arena);
    const kind = body_kind(arena, request);
    switch (kind) {
        .json => |value| {
            var path: std.ArrayListUnmanaged(u8) = .empty;
            try json_write(shown, writer, value, &path, parts);
        },
        .form, .multipart => {
            if (kind == .multipart) try writer.writeAll("form: ");
            var count: u32 = 0;
            for (parts.fields) |*field| {
                if (field.place != .body) continue;
                if (count > 0) try writer.writeAll(if (kind == .form) "&" else "; ");
                try writer.print("{s}={s}", .{ field.name, try value_shown(shown, field) });
                count += 1;
            }
        },
        .text, .bytes, .cut => {
            const field = parts.field(.body, "body").?;
            try writer.writeAll(try value_shown(shown, field));
        },
    }
    return text.items;
}

/// JSON as a test writes it: a space after each colon and comma.
fn json_write(
    shown: *const Shown,
    writer: anytype,
    value: std.json.Value,
    path: *std.ArrayListUnmanaged(u8),
    parts: *const Parts,
) !void {
    const arena = shown.arena;
    switch (value) {
        .object => |object| {
            try writer.writeByte('{');
            var entries = object.iterator();
            var count: u32 = 0;
            while (entries.next()) |entry| : (count += 1) {
                if (count > 0) try writer.writeAll(", ");
                try std.json.stringify(entry.key_ptr.*, .{}, writer);
                try writer.writeAll(": ");
                const length = path.items.len;
                if (length > 0) try path.append(arena, '.');
                try path.appendSlice(arena, entry.key_ptr.*);
                try json_write(shown, writer, entry.value_ptr.*, path, parts);
                path.shrinkRetainingCapacity(length);
            }
            try writer.writeByte('}');
        },
        .array => |array| {
            try writer.writeByte('[');
            for (array.items, 0..) |item, at| {
                if (at > 0) try writer.writeAll(", ");
                const length = path.items.len;
                try path.writer(arena).print("[{d}]", .{at});
                try json_write(shown, writer, item, path, parts);
                path.shrinkRetainingCapacity(length);
            }
            try writer.writeByte(']');
        },
        else => try writer.writeAll(try value_shown(shown, parts.field(.body, path.items).?)),
    }
}

// --- How each case ended ---

fn cases_write(
    arena: std.mem.Allocator,
    out: anytype,
    sample: *const Sample,
    cases: []const standin.CaseRun,
) !void {
    const worker = sample.worker;
    const first = &cases[0].tries[0];
    var answered = false;
    var secret = false;
    for (first.requests) |*request| {
        answered = answered or request.kind == .http;
        secret = secret or request.kind == .tls;
    }
    if (!answered) {
        // No request that a case answers: no case differs from another.
        const label = if (first.requests.len == 0) "asked nothing" else "not answered";
        try out.print("{s}  {s}  -> {s}\n", .{
            worker, label, try ending_of_tries(arena, sample, cases[0].tries),
        });
        if (secret) try out.print("{s}  not run  against an answer: the stand-in cannot " ++
            "answer https, so every case would end as this one\n", .{worker});
        return;
    }
    for (cases) |*run| {
        try out.print("{s}  {s}  -> {s}", .{
            worker, run.case.words(), try ending_of_tries(arena, sample, run.tries),
        });
        const count = run.tries[0].requests.len + run.tries[0].requests_more;
        if (count != 1) {
            try out.print(", after {d} {s}", .{ count, plural(count, "request", "requests") });
        }
        try out.writeByte('\n');
    }
    if (cases.len < Case.all.len) {
        try out.print("{s}  not run  the cases after it: the run above did not end\n", .{worker});
    }
}

/// What is true of the runs and is no request and no end: said once.
fn asides_write(out: anytype, worker: []const u8, cases: []const standin.CaseRun) !void {
    var asked_file = false;
    var read_only = false;
    var more: u32 = 0;
    var refused: u32 = 0;
    for (cases) |*run| {
        for (run.tries) |*tried| {
            asked_file = asked_file or tried.asked_file;
            more = @max(more, tried.requests_more);
            refused = @max(refused, tried.connections_refused);
            switch (tried.ending) {
                .threw => |threw| {
                    read_only = read_only or std.mem.indexOf(u8, threw.text, "EROFS") != null;
                },
                else => {},
            }
        }
    }
    if (more > 0) try out.print("{s}  sent  {d} more in one run than the {d} that are " ++
        "written down\n", .{ worker, more, standin.requests_max });
    if (refused > 0) try out.print("{s}  sent  on more than {d} connections at once: {d} " ++
        "more were cut, which no service did\n", .{ worker, standin.connections_max, refused });
    if (asked_file) try out.print("{s}  asked  for a file, which a run here is not given\n", .{
        worker,
    });
    if (read_only) try out.print("{s}  wrote  to a file, which a run here may not: every " ++
        "file is read-only for it, but those under the folder for files of the moment " ++
        "(TMPDIR, /tmp)\n", .{worker});
}

fn ending_of_tries(
    arena: std.mem.Allocator,
    sample: *const Sample,
    tries: []const Try,
) ![]const u8 {
    const one = try ending_words(arena, sample, &tries[0], null);
    if (tries.len == 1) return one;
    const two = try ending_words(arena, sample, &tries[1], null);
    if (std.mem.eql(u8, one, two)) return one;
    // The same end, with words that differ: a time, a reference.
    const a = tries[0].ending;
    const b = tries[1].ending;
    const alike = !tries[0].signalled and !tries[1].signalled and
        std.meta.activeTag(a) == std.meta.activeTag(b);
    if (alike and a == .named and std.mem.eql(u8, a.named.action, b.named.action)) {
        const data = try data_varying(arena, sample.id, a.named.data, b.named.data);
        return std.fmt.allocPrint(arena, "{s} {s}", .{ a.named.action, data });
    }
    if (alike and a == .threw) return ending_words(arena, sample, &tries[0], &tries[1]);
    return std.fmt.allocPrint(arena, "{s}; the second try: {s}", .{ one, two });
}

/// How a run ended. With `other`, a run that threw too: what the two
/// threw differently is `<varies>`.
fn ending_words(
    arena: std.mem.Allocator,
    sample: *const Sample,
    tried: *const Try,
    other: ?*const Try,
) ![]const u8 {
    const failure = sample.failure_action;
    switch (tried.ending) {
        .hung => return std.fmt.allocPrint(arena, "DID NOT STOP: its timeout passed, and {d} " ++
            "seconds later it was still running", .{standin.stop_grace_ms / std.time.ms_per_s}),
        .unended => return std.fmt.allocPrint(arena, "did not end in {d} seconds by the " ++
            "machine's clock, working or waiting for what a run's clock does not reach (a " ++
            "child process, a socket's own limit): stopped, and not judged", .{
            standin.run_limit_ms / std.time.ms_per_s,
        }),
        .lost => return std.fmt.allocPrint(arena, "its process ended: `{s}` runs, told " ++
            "\"no_answer\"", .{failure}),
        .named, .threw => {},
    }
    // A server takes nothing from a run whose time is up.
    if (tried.signalled) return std.fmt.allocPrint(arena, "stopped when its timeout passed: " ++
        "`{s}` runs, told \"no_answer\"", .{failure});
    return switch (tried.ending) {
        .named => |named| std.fmt.allocPrint(arena, "{s} {s}", .{
            named.action, try data_varying(arena, sample.id, named.data, named.data),
        }),
        .threw => |threw| threw: {
            var text = try cut_short(arena, try one_line(arena, threw.text), thrown_shown_max);
            if (other) |second| {
                const second_text = try one_line(arena, second.ending.threw.text);
                text = try varies_text(
                    arena,
                    text,
                    try cut_short(arena, second_text, thrown_shown_max),
                );
            }
            break :threw std.fmt.allocPrint(arena, "threw \"{s}\": `{s}` runs, told \"threw\"", .{
                text, failure,
            });
        },
        .hung, .unended, .lost => unreachable,
    };
}

/// The data a run named, as a test writes JSON, with each field that the
/// second try named otherwise as `<varies>`; as it is when it is no JSON.
fn data_varying(
    arena: std.mem.Allocator,
    id: []const u8,
    a: []const u8,
    b: []const u8,
) ![]const u8 {
    const requests = [_]Request{
        .{ .kind = .http, .address = "", .port = 0, .body = a, .body_bytes = a.len },
        .{ .kind = .http, .address = "", .port = 0, .body = b, .body_bytes = b.len },
    };
    if (a.len == 0) return "";
    const parts = try parts_of(arena, &requests);
    const differences = try differences_of(arena, &parts[0], &parts[1], true);
    const shown: Shown = .{ .arena = arena, .id = id, .differences = differences };
    return cut_short(arena, try body_shown(&shown, &parts[0]), body_shown_max);
}

fn hung_say(
    arena: std.mem.Allocator,
    sample: *const Sample,
    cases: []const standin.CaseRun,
    failures: *std.ArrayListUnmanaged(u8),
) !void {
    const Hung = struct { case: Case, tried: *const Try };
    const hung: Hung = found: for (cases) |*run| {
        for (run.tries) |*tried| {
            if (tried.ending == .hung) break :found .{ .case = run.case, .tried = tried };
        }
    } else return;
    const tried = hung.tried;
    // Pair: a run hangs only after its timeout passed (`Standin.run`).
    assert(tried.signalled);
    const writer = failures.writer(arena);
    const grace_s = standin.stop_grace_ms / std.time.ms_per_s;
    try writer.print("failed: {s}: it does not stop when its timeout has passed\n" ++
        " --> {s}\n" ++
        "  = when: the service gave {s}\n" ++
        "  = then: its timeout passed (`ctx.signal`), and {d} seconds later it was still " ++
        "running\n", .{
        sample.worker,
        sample.file,
        switch (hung.case) {
            .cut => "a cut connection",
            .no_answer => "no answer",
            .status_500 => "a 500",
            .status_400 => "a 400",
            .status_402 => "a 402",
            .empty_200 => "an empty 200",
        },
        grace_s,
    });
    // What it did after its timeout, as far as it was seen.
    if (tried.waited_ms) |waited_ms| {
        try writer.print("  = after its timeout: it began a wait of {d} ms\n", .{waited_ms});
    }
    if (tried.requests_after > 0) {
        try writer.print("  = after its timeout: it sent {d} {s}\n", .{
            tried.requests_after, plural(tried.requests_after, "request", "requests"),
        });
    }
    if (tried.owed) {
        try writer.writeAll("  = to the end: a request of it still waited for its answer\n");
    }
    try writer.writeAll("  = why: a server kills the process of such a run, and until then " ++
        "the worker holds one of its 16 places: a service that is down stops every job " ++
        "behind it\n");
    if (tried.owed) {
        try writer.writeAll("  = help: give `ctx.signal` to what waits: " ++
            "`fetch(url, { signal: ctx.signal })`\n");
    }
    if (tried.waited_ms != null or tried.requests_after > 0) {
        try writer.writeAll("  = help: do not wait or try again once `ctx.signal.aborted`: " ++
            "leave the loop, and let a wait end with the signal, " ++
            "`await setTimeout(ms, undefined, { signal: ctx.signal })` of " ++
            "\"node:timers/promises\"\n");
    } else if (!tried.owed) {
        try writer.writeAll("  = help: whatever it waits for must end when `ctx.signal` " ++
            "says so: give it the signal, or listen for its `abort`\n");
    }
}

// --- Words ---

fn plural(count: usize, one: []const u8, many: []const u8) []const u8 {
    return if (count == 1) one else many;
}

/// On one line, and safe to print: each run of spaces and line ends is
/// one space, and a byte that steers a terminal or is no text is `?`.
fn one_line(arena: std.mem.Allocator, text: []const u8) ![]const u8 {
    var line: std.ArrayListUnmanaged(u8) = .empty;
    const valid = std.unicode.utf8ValidateSlice(text);
    var words = std.mem.tokenizeAny(u8, text, " \t\r\n");
    while (words.next()) |word| {
        if (line.items.len > 0) try line.append(arena, ' ');
        for (word) |byte| {
            const plain = byte >= 0x20 and byte != 0x7f and (valid or byte < 0x80);
            try line.append(arena, if (plain) byte else '?');
        }
    }
    return line.items;
}

/// At most `max` bytes, cut between two characters, with `...` when cut.
fn cut_short(arena: std.mem.Allocator, text: []const u8, max: usize) ![]const u8 {
    if (text.len <= max) return text;
    var end = max;
    // Not in the middle of a character: its later bytes begin 10.
    while (end > 0 and text[end] & 0xc0 == 0x80) end -= 1;
    return std.fmt.allocPrint(arena, "{s}...", .{text[0..end]});
}

comptime {
    assert(std.mem.indexOf(u8, "Idempotency-Key", "dempoten") != null);
    assert(std.ascii.indexOfIgnoreCase("Idempotency-Key", idempotency_marker) != null);
    assert(std.ascii.indexOfIgnoreCase("idempotent_id", idempotency_marker) != null);
    // A plain `key` is not one by its name: it may be the service's own.
    assert(std.ascii.indexOfIgnoreCase("key", idempotency_marker) == null);
    // What marks a value as written is never a secret's name.
    for (secret_markers) |marker| {
        assert(std.ascii.indexOfIgnoreCase(idempotency_marker, marker) == null);
        assert(std.ascii.indexOfIgnoreCase(marker, idempotency_marker) == null);
    }
    for (headers_plain) |name| {
        for (name) |byte| assert(!std.ascii.isUpper(byte));
    }
}

// --- Tests ---

const testing = std.testing;

const test_sample: Sample = .{
    .worker = "take_payment",
    .file = "src/take_payment.ts",
    .failure_action = "job_failed",
    .place = "tests/a_day_before.test",
    .given = "{\"card\": \"tok\", \"pence\": 2000}",
    .id = "0123456789abcdef0123456789abcdef",
    .queries = &.{"SELECT state\n  FROM bookings WHERE id = ?1"},
};

fn test_request(target: []const u8, body: []const u8, extra: []const standin.Header) Request {
    return .{
        .kind = .http,
        .address = "127.0.0.1",
        .port = 21801,
        .host = "127.0.0.1:21801",
        .method = "POST",
        .target = target,
        .headers = extra,
        .body = body,
        .body_bytes = body.len,
    };
}

fn test_charge(body: []const u8, extra: []const standin.Header) Request {
    return test_request("/charges", body, extra);
}

const test_headers = [_]standin.Header{
    .{ .name = "host", .value = "127.0.0.1:21801" },
    .{ .name = "content-type", .value = "application/json" },
    .{ .name = "user-agent", .value = "node" },
};

const test_body = "{\"key\":\"0123456789abcdef0123456789abcdef\",\"pence\":2000}";

fn test_threw(requests: []const Request, text: []const u8) Try {
    return .{ .requests = requests, .ending = .{ .threw = .{ .text = text } } };
}

/// A worker that is right: the same request at each try, and a run that
/// ends whatever the service does.
fn test_right(arena: std.mem.Allocator) ![]const standin.CaseRun {
    const requests = try arena.dupe(Request, &.{test_charge(test_body, &test_headers)});
    var cases: std.ArrayListUnmanaged(standin.CaseRun) = .empty;
    for (Case.all) |case| {
        const tried: Try = switch (case) {
            .cut => test_threw(requests, "fetch failed"),
            .no_answer => .{
                .requests = requests,
                .ending = .{ .threw = .{ .text = "This operation was aborted" } },
                .signalled = true,
            },
            .status_402 => .{ .requests = requests, .ending = .{ .named = .{
                .action = "payment_refused",
                .data = "{\"reason\":\"The bank said no.\"}",
            } } },
            else => test_threw(requests, "the card company answered an error"),
        };
        const tries = try arena.dupe(Try, &.{ tried, tried });
        try cases.append(arena, .{ .case = case, .tries = tries });
    }
    return cases.items;
}

/// One case, in which the two tries sent `first` and `second`.
fn test_two(
    arena: std.mem.Allocator,
    first: []const Request,
    second: []const Request,
) !Section {
    const tries = [_]Try{ test_threw(first, "no"), test_threw(second, "no") };
    return section_make(arena, &test_sample, &.{
        .cases = &.{.{ .case = .cut, .tries = &tries }},
    });
}

fn test_has(text: []const u8, part: []const u8) !void {
    if (std.mem.indexOf(u8, text, part) != null) return;
    std.debug.print("\nnot found: {s}\nin:\n{s}\n", .{ part, text });
    return error.TestExpectedPart;
}

fn test_has_not(text: []const u8, part: []const u8) !void {
    if (std.mem.indexOf(u8, text, part) == null) return;
    std.debug.print("\nfound: {s}\nin:\n{s}\n", .{ part, text });
    return error.TestUnexpectedPart;
}

test "section_make: a worker that is right fails nothing, and its lines say what it did" {
    var arena_instance = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_instance.deinit();

    const arena = arena_instance.allocator();
    const section = try section_make(arena, &test_sample, &.{ .cases = try test_right(arena) });
    try testing.expectEqualStrings("", section.failures);
    try testing.expectEqualStrings("", section.notes);
    try testing.expectEqualStrings(
        "take_payment  ran  as tests/a_day_before.test gave it  {\"card\": \"tok\", " ++
            "\"pence\": 2000}\n" ++
            "take_payment  read  SELECT state FROM bookings WHERE id = ?1\n" ++
            "take_payment  sent  POST http://127.0.0.1:21801/charges\n" ++
            "take_payment  sent    content-type: application/json\n" ++
            "take_payment  sent    {\"key\": \"<id>\", \"pence\": 2000}\n" ++
            "take_payment  connection cut  -> threw \"fetch failed\": `job_failed` runs, " ++
            "told \"threw\"\n" ++
            "take_payment  no answer  -> stopped when its timeout passed: `job_failed` " ++
            "runs, told \"no_answer\"\n" ++
            "take_payment  500  -> threw \"the card company answered an error\": " ++
            "`job_failed` runs, told \"threw\"\n" ++
            "take_payment  400  -> threw \"the card company answered an error\": " ++
            "`job_failed` runs, told \"threw\"\n" ++
            "take_payment  402  -> payment_refused {\"reason\": \"The bank said no.\"}\n" ++
            "take_payment  empty 200  -> threw \"the card company answered an error\": " ++
            "`job_failed` runs, told \"threw\"\n" ++
            "take_payment  two tries  sent the same\n" ++
            "",
        section.lines,
    );
}

test "section_make: a worker that does not stop fails, and what it did after is said" {
    var arena_instance = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_instance.deinit();

    const arena = arena_instance.allocator();
    const cases = try arena.dupe(standin.CaseRun, try test_right(arena));
    const requests = cases[1].tries[0].requests;
    cases[1].tries = try arena.dupe(Try, &.{.{
        .requests = requests,
        .ending = .hung,
        .signalled = true,
        .owed = true,
    }});
    const section = try section_make(arena, &test_sample, &.{ .cases = cases });
    try testing.expectEqualStrings(
        "failed: take_payment: it does not stop when its timeout has passed\n" ++
            " --> src/take_payment.ts\n" ++
            "  = when: the service gave no answer\n" ++
            "  = then: its timeout passed (`ctx.signal`), and 5 seconds later it was still " ++
            "running\n" ++
            "  = to the end: a request of it still waited for its answer\n" ++
            "  = why: a server kills the process of such a run, and until then the " ++
            "worker holds one of its 16 places: a service that is down stops every job " ++
            "behind it\n" ++
            "  = help: give `ctx.signal` to what waits: `fetch(url, { signal: ctx.signal " ++
            "})`\n" ++
            "",
        section.failures,
    );
    try test_has(section.lines, "take_payment  no answer  -> DID NOT STOP: its timeout " ++
        "passed, and 5 seconds later it was still running\n");

    // It gave the signal to its request, and went on to wait and try again.
    cases[1].tries = try arena.dupe(Try, &.{.{
        .requests = requests,
        .ending = .hung,
        .signalled = true,
        .waited_ms = 1000,
        .requests_after = 2,
    }});
    const waited = try section_make(arena, &test_sample, &.{ .cases = cases });
    try test_has(waited.failures, "  = after its timeout: it began a wait of 1000 ms\n" ++
        "  = after its timeout: it sent 2 requests\n");
    try test_has(waited.failures, "  = help: do not wait or try again once " ++
        "`ctx.signal.aborted`");
    try test_has_not(waited.failures, "give `ctx.signal` to what waits");

    // Stopped by `check` after ten real seconds: said, and no failure.
    cases[1].tries = try arena.dupe(Try, &.{.{ .requests = requests, .ending = .unended }});
    const unended = try section_make(arena, &test_sample, &.{ .cases = cases[0..2] });
    try testing.expectEqualStrings("", unended.failures);
    try test_has(unended.lines, "take_payment  no answer  -> did not end in 10 seconds by the " ++
        "machine's clock");
}

test "section_make: a key that is new at each try is said to differ, and never written" {
    var arena_instance = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_instance.deinit();

    const arena = arena_instance.allocator();
    const section = try test_two(
        arena,
        &.{test_charge("{\"key\":\"aaaa\",\"ref\":\"r-1\",\"pence\":2000}", &test_headers)},
        &.{test_charge("{\"key\":\"bbbb\",\"ref\":\"r-2\",\"pence\":2000}", &test_headers)},
    );
    // Not known to be a mistake: `key` may be anything.
    try testing.expectEqualStrings("", section.failures);
    try testing.expectEqualStrings(
        "note: take_payment: two tries of the same job did not send the same. A key " ++
            "that is new at each try charges twice; a time is honest\n" ++
            " --> src/take_payment.ts\n" ++
            "  = POST http://127.0.0.1:21801/charges  key: <kept out>, then <kept out>\n" ++
            "  = POST http://127.0.0.1:21801/charges  ref: \"r-1\", then \"r-2\"\n" ++
            "",
        section.notes,
    );
    try test_has(section.lines, "take_payment  sent    {\"key\": \"<varies>\", \"ref\": " ++
        "\"r-<varies>\", \"pence\": 2000}\n");
    try test_has(section.lines, "take_payment  two tries  differ in  " ++
        "POST http://127.0.0.1:21801/charges  key\n");
    // The file holds neither value: it is the same after the next run.
    try test_has_not(section.lines, "aaaa");
    try test_has_not(section.lines, "bbbb");
}

test "section_make: an idempotency key that is new at each try fails, as a header and as a field" {
    var arena_instance = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_instance.deinit();

    const arena = arena_instance.allocator();
    const first = [_]standin.Header{.{ .name = "idempotency-key", .value = "k-1" }};
    const second = [_]standin.Header{.{ .name = "idempotency-key", .value = "k-2" }};
    const section = try test_two(
        arena,
        &.{test_charge("amount=2000", &first)},
        &.{test_charge("amount=2000", &second)},
    );
    try testing.expectEqualStrings(
        "failed: take_payment: two tries of the same job sent a different " ++
            "`idempotency-key`\n" ++
            " --> src/take_payment.ts\n" ++
            "  = sent: POST http://127.0.0.1:21801/charges  the header idempotency-key\n" ++
            "  = first try: k-1\n" ++
            "  = second try: k-2\n" ++
            "  = why: the service tells a second try from a new job by this value alone: " ++
            "a new one at each try, and the card is charged twice\n" ++
            "  = help: settle it in the action that asks for the worker, save it in the " ++
            "row, and pass it in the worker's data: `worker.take_payment(id, { key })`\n" ++
            "",
        section.failures,
    );
    try testing.expectEqualStrings("", section.notes);
    try test_has(section.lines, "idempotency-key: k-<varies>\n");

    const field = try test_two(
        arena,
        &.{test_charge("{\"charge\":{\"idempotencyKey\":\"k-1\",\"at\":1}}", &.{})},
        &.{test_charge("{\"charge\":{\"idempotencyKey\":\"k-2\",\"at\":2}}", &.{})},
    );
    try test_has(field.failures, "a different `charge.idempotencyKey`\n");
    // The time beside it is honest: said, and no failure.
    try test_has_not(field.failures, "charge.at");
    try test_has(field.notes, "charge.at: 1, then 2\n");
}

test "section_make: requests sent at once are compared as sets, whatever order they came in" {
    var arena_instance = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_instance.deinit();

    const arena = arena_instance.allocator();
    const fee = [_]standin.Header{.{ .name = "idempotency-key", .value = "job-fee" }};
    const tax = [_]standin.Header{.{ .name = "idempotency-key", .value = "job-tax" }};
    const ticket = [_]standin.Header{.{ .name = "idempotency-key", .value = "job-ticket" }};
    // The same three, in another order; the bodies are alike.
    const same = try test_two(
        arena,
        &.{ test_charge("{}", &fee), test_charge("{}", &tax), test_charge("{}", &ticket) },
        &.{ test_charge("{}", &ticket), test_charge("{}", &fee), test_charge("{}", &tax) },
    );
    try testing.expectEqualStrings("", same.failures);
    try testing.expectEqualStrings("", same.notes);
    try test_has(same.lines, "take_payment  two tries  sent the same\n");
    // One order in the file, whichever came first.
    const turned = try test_two(
        arena,
        &.{ test_charge("{}", &ticket), test_charge("{}", &tax), test_charge("{}", &fee) },
        &.{ test_charge("{}", &fee), test_charge("{}", &tax), test_charge("{}", &ticket) },
    );
    try testing.expectEqualStrings(same.lines, turned.lines);

    // Two at once, each with a key that is new at each try: what they say
    // is alike but for the keys, so each is a request again, and fails.
    const one = [_]standin.Header{.{ .name = "idempotency-key", .value = "r1" }};
    const two = [_]standin.Header{.{ .name = "idempotency-key", .value = "r2" }};
    const three = [_]standin.Header{.{ .name = "idempotency-key", .value = "r3" }};
    const four = [_]standin.Header{.{ .name = "idempotency-key", .value = "r4" }};
    const random = try test_two(
        arena,
        &.{ test_charge("{\"line\":\"fee\"}", &one), test_charge("{\"line\":\"tax\"}", &two) },
        &.{ test_charge("{\"line\":\"tax\"}", &three), test_charge("{\"line\":\"fee\"}", &four) },
    );
    try test_has(random.failures, "sent a different `idempotency-key`\n");
    try test_has(random.failures, "  = first try: r1\n  = second try: r4\n");

    // In doubt: other lines with other keys. Written, and no failure.
    const other = try test_two(
        arena,
        &.{ test_charge("{\"line\":\"fee\"}", &fee), test_charge("{\"line\":\"tax\"}", &tax) },
        &.{
            test_charge("{\"line\":\"post\"}", &one),
            test_charge("{\"line\":\"gift\"}", &two),
        },
    );
    try testing.expectEqualStrings("", other.failures);
    try test_has(other.notes, "the header idempotency-key: job-fee, then r1\n");

    // One try sent more.
    const more = try test_two(
        arena,
        &.{test_charge("{}", &fee)},
        &.{ test_charge("{}", &fee), test_request("/refunds", "{}", &.{}) },
    );
    try testing.expectEqualStrings("", more.failures);
    try test_has(more.lines, "take_payment  two tries  only the second sent  " ++
        "POST http://127.0.0.1:21801/refunds\n");
}

test "section_make: what may be a secret is named, and its value kept out" {
    var arena_instance = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_instance.deinit();

    const arena = arena_instance.allocator();
    const headers = [_]standin.Header{
        .{ .name = "authorization", .value = "Bearer FAKE_BEARER" },
        .{ .name = "x-shop-token", .value = "FAKE_SHOP" },
        .{ .name = "stripe-account", .value = "FAKE_ACCOUNT" },
        .{ .name = "content-type", .value = "application/json" },
        .{ .name = "idempotency-key", .value = "job-7" },
    };
    var request = test_request(
        "/charges?api_key=FAKE_IN_URL&month=2026-01",
        "{\"client_secret\":\"FAKE_SECRET\",\"card\":{\"number\":\"FAKE_CARD\"}," ++
            "\"password\":\"FAKE_PASSWORD\",\"pence\":2000," ++
            "\"key\":\"ch_0123456789abcdef0123456789abcdef\"}",
        &headers,
    );
    request.host = "user:FAKE_USERINFO@pay.example";
    var second = request;
    second.headers = &.{
        .{ .name = "authorization", .value = "Bearer FAKE_OTHER" },
        .{ .name = "x-shop-token", .value = "FAKE_SHOP" },
        .{ .name = "stripe-account", .value = "FAKE_ACCOUNT" },
        .{ .name = "content-type", .value = "application/json" },
        .{ .name = "idempotency-key", .value = "job-7" },
    };
    const section = try test_two(arena, &.{request}, &.{second});
    try test_has(
        section.lines,
        "take_payment  sent  POST http://pay.example/charges?api_key=<kept out>&month=2026-01\n" ++
            "take_payment  sent    authorization: <varies>\n" ++
            "take_payment  sent    x-shop-token: <kept out>\n" ++
            "take_payment  sent    stripe-account: <kept out>\n" ++
            "take_payment  sent    content-type: application/json\n" ++
            "take_payment  sent    idempotency-key: job-7\n" ++
            "take_payment  sent    {\"client_secret\": \"<kept out>\", \"card\": {\"number\": " ++
            "\"<kept out>\"}, \"password\": \"<kept out>\", \"pence\": 2000, \"key\": " ++
            "\"ch_<id>\"}\n",
    );
    // On the terminal too.
    try test_has(section.notes, "the header authorization: <kept out>, then <kept out>\n");
    for ([_][]const u8{ section.lines, section.notes, section.failures }) |text| {
        try test_has_not(text, "FAKE_");
    }

    // A form's fields, and the parts of one sent as `multipart/form-data`.
    const form = [_]standin.Header{
        .{ .name = "content-type", .value = "application/x-www-form-urlencoded" },
    };
    const plain = try test_two(
        arena,
        &.{test_charge("amount=2000&access_token=FAKE_TOKEN", &form)},
        &.{test_charge("amount=2000&access_token=FAKE_TOKEN", &form)},
    );
    try test_has(plain.lines, "take_payment  sent    amount=2000&access_token=<kept out>\n");
    try test_has_not(plain.lines, "FAKE_");
}

test "section_make: a body is written as it was sent, or by its length" {
    var arena_instance = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_instance.deinit();

    const arena = arena_instance.allocator();
    // Amounts as they were sent.
    const numbers = "{\"amount\":39.98,\"big\":12345678901234567890,\"rate\":0.1,\"n\":1e3}";
    const amounts = try test_two(
        arena,
        &.{test_charge(numbers, &.{})},
        &.{test_charge(numbers, &.{})},
    );
    try test_has(amounts.lines, "take_payment  sent    {\"amount\": 39.98, \"big\": " ++
        "12345678901234567890, \"rate\": 0.1, \"n\": 1e3}\n");

    // Bytes that are no text, and one of them that would colour a terminal.
    const png = [_]u8{ 137, 80, 78, 71, 0, 1, 2, 255, 27, 91, 51, 49, 109 };
    var other = png;
    other[5] = 9;
    const bytes = try test_two(
        arena,
        &.{test_charge(&png, &.{})},
        &.{test_charge(&png, &.{})},
    );
    try test_has(bytes.lines, "take_payment  sent    <13 bytes, not text>\n");
    try test_has(bytes.lines, "two tries  sent the same\n");
    const changed = try test_two(
        arena,
        &.{test_charge(&png, &.{})},
        &.{test_charge(&other, &.{})},
    );
    try test_has(changed.lines, "take_payment  sent    <varies>\n");
    try test_has_not(changed.notes, "\x1b");

    // A body longer than what was kept of it: its length, and none of it.
    var long = test_charge("x" ** 64, &.{});
    long.body_bytes = 100_000;
    const cut = try test_two(arena, &.{long}, &.{long});
    try test_has(cut.lines, "take_payment  sent    <100000 bytes>\n");

    // A form in parts: the line between them is new at each request.
    const first_type = [_]standin.Header{
        .{ .name = "content-type", .value = "multipart/form-data; boundary=----b0123" },
    };
    const second_type = [_]standin.Header{
        .{ .name = "content-type", .value = "multipart/form-data; boundary=----b9876" },
    };
    const parts_first = "------b0123\r\nContent-Disposition: form-data; name=\"cents\"\r\n\r\n" ++
        "1250\r\n------b0123\r\nContent-Disposition: form-data; name=\"file\"; " ++
        "filename=\"a.txt\"\r\nContent-Type: application/octet-stream\r\n\r\nhello\r\n" ++
        "------b0123--\r\n";
    const parts_second = try std.mem.replaceOwned(u8, arena, parts_first, "b0123", "b9876");
    const multipart = try test_two(
        arena,
        &.{test_charge(parts_first, &first_type)},
        &.{test_charge(parts_second, &second_type)},
    );
    try test_has(multipart.lines, "take_payment  sent    content-type: multipart/form-data\n" ++
        "take_payment  sent    form: cents=1250; file=<file a.txt, 5 bytes>\n");
    try test_has(multipart.lines, "two tries  sent the same\n");

    // A name that comes more than once is one field, of a list.
    const form = [_]standin.Header{
        .{ .name = "content-type", .value = "application/x-www-form-urlencoded" },
    };
    const repeated = try test_two(
        arena,
        &.{test_charge("amount=1&expand[]=customer&expand[]=invoice", &form)},
        &.{test_charge("amount=1&expand[]=customer&expand[]=invoice", &form)},
    );
    try test_has(repeated.lines, "sent    amount=1&expand[]=customer, invoice\n");
    try test_has(repeated.lines, "two tries  sent the same\n");
    const reordered = try test_two(
        arena,
        &.{test_charge("amount=1&expand[]=customer&expand[]=invoice", &form)},
        &.{test_charge("amount=1&expand[]=invoice&expand[]=customer", &form)},
    );
    try test_has(reordered.lines, "two tries  differ in  POST http://127.0.0.1:21801/charges  " ++
        "expand[]\n");
}

test "section_make: what is no request the cases answer is said as what it was" {
    var arena_instance = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_instance.deinit();

    const arena = arena_instance.allocator();
    const greeting: Request = .{ .kind = .unread, .address = "192.0.2.1", .port = 25 };
    const mail = try test_two(arena, &.{greeting}, &.{greeting});
    try test_has(mail.lines, "take_payment  sent  nothing to 192.0.2.1:25: it connected, and " ++
        "waited for the service to speak first\n" ++
        "take_payment  not answered  -> ");

    var long = test_request("/upload", "", &.{});
    long.kind = .long;
    const upload = try test_two(arena, &.{long}, &.{long});
    try test_has(upload.lines, "take_payment  sent  POST http://127.0.0.1:21801/upload, with " ++
        "a body of more than 16 MiB: not read to its end, and the connection cut\n");

    // More connections at once than are held, and a file it may not write.
    var many = test_threw(&.{test_charge("{}", &.{})}, "EROFS: read-only file system, unlink");
    many.connections_refused = 3;
    many.requests_more = 2;
    const section = try section_make(arena, &test_sample, &.{
        .cases = &.{.{ .case = .cut, .tries = &.{ many, many } }},
    });
    try testing.expectEqualStrings("", section.failures);
    try test_has(section.lines, "take_payment  sent  2 more in one run than the 64 that are " ++
        "written down\n" ++
        "take_payment  sent  on more than 128 connections at once: 3 more were cut, which " ++
        "no service did\n" ++
        "take_payment  wrote  to a file, which a run here may not: every file is " ++
        "read-only for it, but those under the folder for files of the moment (TMPDIR, " ++
        "/tmp)\n");
}

test "section_make: a worker that asks nothing, one that asks https, one that did not load" {
    var arena_instance = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_instance.deinit();

    const arena = arena_instance.allocator();
    const named: Try = .{ .requests = &.{}, .ending = .{ .named = .{
        .action = "payment_charged",
        .data = "{\"charge_id\":\"ch_0123456789abcdef0123456789abcdef\"}",
    } } };
    const nothing = try section_make(arena, &test_sample, &.{
        .cases = &.{.{ .case = .cut, .tries = &.{ named, named } }},
    });
    try testing.expectEqualStrings("", nothing.failures);
    try testing.expectEqualStrings("", nothing.notes);
    try testing.expect(std.mem.endsWith(u8, nothing.lines,
        \\take_payment  sent  nothing
        \\take_payment  asked nothing  -> payment_charged {"charge_id": "ch_<id>"}
        \\
    ));

    var sample = test_sample;
    sample.printed = "framework/check/workers/take_payment.printed";
    const printed = try section_make(arena, &sample, &.{
        .cases = &.{.{ .case = .cut, .tries = &.{ named, named } }},
        .printed_lines = 1,
    });
    try testing.expectEqualStrings("note: take_payment printed 1 line when its own code was " ++
        "run: framework/check/workers/take_payment.printed\n", printed.notes);
    try testing.expectEqualStrings(nothing.lines, printed.lines);

    const secret: Request = .{
        .kind = .tls,
        .address = "192.0.2.1",
        .port = 443,
        .host = "api.bank.example",
    };
    const refused = test_threw(&.{secret}, "fetch failed");
    const https = try section_make(arena, &test_sample, &.{
        .cases = &.{.{ .case = .cut, .tries = &.{ refused, refused } }},
    });
    try testing.expectEqualStrings("", https.failures);
    try testing.expect(std.mem.endsWith(u8, https.lines, "" ++
        "take_payment  sent  a secret connection (https) to api.bank.example:443, " ++
        "which the stand-in cannot answer\n" ++
        "take_payment  not answered  -> threw \"fetch failed\": `job_failed` runs, " ++
        "told \"threw\"\n" ++
        "take_payment  not run  against an answer: the stand-in cannot answer https, " ++
        "so every case would end as this one\n" ++
        ""));

    const unloaded = try section_make(arena, &test_sample, &.{
        .load_failed = "Cannot find module './lib/bank.ts'\n    at one\n    at two",
    });
    try testing.expectEqualStrings("", unloaded.failures);
    try testing.expectEqualStrings(
        \\note: take_payment: its own code was not run: the process that runs it did not load the project
        \\  = cause: Cannot find module './lib/bank.ts'
        \\
    , unloaded.notes);
}

test "section_make: the machine's folders are named, and are the same on another machine" {
    var arena_instance = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_instance.deinit();

    const arena = arena_instance.allocator();
    var sample = test_sample;
    sample.folders = .{
        .project = "/home/ann/shop",
        .home = "/home/ann",
        .temporary = "/var/tmp/ann",
    };
    const body = "{\"cwd\":\"/home/ann/shop\",\"home\":\"/home/ann\",\"tmp\":\"/var/tmp/ann/x\"}";
    const tried = test_threw(
        &.{test_charge(body, &.{})},
        "ENOENT: no such file or directory, open '/home/ann/shop/receipts/7'",
    );
    const section = try section_make(arena, &sample, &.{
        .cases = &.{.{ .case = .cut, .tries = &.{ tried, tried } }},
    });
    try test_has(section.lines, "{\"cwd\": \"<project>\", \"home\": \"<home>\", \"tmp\": " ++
        "\"<tmp>/x\"}\n");
    try test_has(section.lines, "open 'receipts/7'\"");
    try test_has_not(section.lines, "ann");
}

test "ending_of_tries: the same end with words that differ, and two ends that differ" {
    var arena_instance = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_instance.deinit();

    const arena = arena_instance.allocator();
    const one: Try = .{ .requests = &.{}, .ending = .{ .named = .{
        .action = "mail_sent",
        .data = "{\"at\":1,\"to\":\"ann\"}",
    } } };
    var two = one;
    two.ending.named.data = "{\"at\":2,\"to\":\"ann\"}";
    try testing.expectEqualStrings(
        "mail_sent {\"at\": \"<varies>\", \"to\": \"ann\"}",
        try ending_of_tries(arena, &test_sample, &.{ one, two }),
    );
    const none = test_threw(&.{}, "returned without naming an action");
    try testing.expectEqualStrings(
        "mail_sent {\"at\": 1, \"to\": \"ann\"}; the second try: " ++
            "threw \"returned without naming an action\": `job_failed` runs, told \"threw\"",
        try ending_of_tries(arena, &test_sample, &.{ one, none }),
    );
    // What two tries threw, with a time in it: one line, not two.
    try testing.expectEqualStrings(
        "threw \"answered 200 at <varies>\": `job_failed` runs, told \"threw\"",
        try ending_of_tries(arena, &test_sample, &.{
            test_threw(&.{}, "answered 200 at 1767225600000"),
            test_threw(&.{}, "answered 200 at 1767225601000"),
        }),
    );
}

test "varies_text: the part that differs, to the edge of a word" {
    var arena_instance = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_instance.deinit();

    const arena = arena_instance.allocator();
    const cases = [_][3][]const u8{
        .{ "same", "same", "same" },
        .{ "at 1767225600000 ms", "at 1767225601000 ms", "at <varies> ms" },
        // Two random values that begin and end alike by chance.
        .{ "a1b2c3", "a9z8c3", "<varies>" },
        .{ "job-a1b2", "job-a9b2", "job-<varies>" },
        .{ "Bearer t1", "Bearer t22", "Bearer <varies>" },
        .{ "abc", "abcdef", "<varies>" },
        .{ "x-1", "x-1-2", "x-<varies>" },
        .{ "é1", "é2", "<varies>" },
        .{ "", "x", "<varies>" },
    };
    for (cases) |case| {
        try testing.expectEqualStrings(case[2], try varies_text(arena, case[0], case[1]));
    }
}

test "one_line, cut_short: on one line, safe to print, never in the middle of a character" {
    var arena_instance = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_instance.deinit();

    const arena = arena_instance.allocator();
    try testing.expectEqualStrings("a b c", try one_line(arena, " a\r\n\tb  c\n"));
    try testing.expectEqualStrings("red ?[31m", try one_line(arena, "red \x1b[31m"));
    try testing.expectEqualStrings("caf?? x", try one_line(arena, "caf\xc3\xff x"));
    try testing.expectEqualStrings("abc", try cut_short(arena, "abc", 3));
    try testing.expectEqualStrings("ab...", try cut_short(arena, "abc", 2));
    // "é" is two bytes.
    try testing.expectEqualStrings("a...", try cut_short(arena, "aé", 2));
}
