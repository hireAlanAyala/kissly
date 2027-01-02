//! The adapter kit's forms: the rule list (`packages/kit/rules.json`), what an
//! adapter says of itself (`adapter.json`), the digest of an adapter's folder,
//! the damage done to a vector file, and the report. Nothing here starts a
//! process: `kit_runner.zig` does. Nothing here imports the server: the kit is
//! given folders and judges an adapter from outside
//! (`docs/plans/adapter-kit.md`).
//!
//! Everything is allocated from one arena that lives as long as the run.

const std = @import("std");
const stdx = @import("stdx");
const assert = std.debug.assert;

/// The number an `adapter.json` and the rule list must both state. It rises
/// when a form here changes its meaning.
pub const kit_number = 1;

pub const adapter_name = "adapter.json";

/// Where the kit keeps the reports it made itself, by the adapter's name: in
/// the kit's folder, never in the adapter's. A report that arrives with an
/// adapter is its author's word, and counts for nothing.
pub const reports_folder = "reports";

/// One file is read whole into memory. The largest vector file is under
/// 150 KiB; an adapter's source file over this is a mistake.
pub const file_size_max = 16 * 1024 * 1024;

pub const Kind = enum { checked, declared };

/// A rule the kit checks is of one of two classes, shown apart: a missing
/// benchmark must never look like a wrong answer.
pub const Class = enum { correctness, quality };

pub const Rule = struct {
    id: []const u8,
    kind: Kind,
    rule: []const u8,
    /// A checked rule: its class.
    class: ?Class = null,
    /// A checked rule: what is planted against its test.
    planted: ?[]const u8 = null,
    /// A checked rule: whether the kit has its test today.
    tested: ?bool = null,
    /// A checked rule without its test: what the kit still owes.
    owed: ?[]const u8 = null,
};

/// A fault only an adapter's author can plant, because no pipe shows it.
pub const Fault = struct {
    name: []const u8,
    what: []const u8,
    rule: []const u8,
};

/// A vector file every adapter reads, and the values in it that are a
/// case's: the paths of the leaves the kit may change (`[]` for an array's
/// elements; a path that ends in `/` is every leaf under it). A file that is
/// not JSON has none: any byte of it is a case's.
pub const VectorFile = struct {
    file: []const u8,
    cases: []const []const u8,
};

pub const Rules = struct {
    kit: u32,
    vectors: []const VectorFile,
    faults: []const Fault,
    rules: []const Rule,

    pub fn find(rules: *const Rules, id: []const u8) ?*const Rule {
        for (rules.rules) |*rule| {
            if (std.mem.eql(u8, rule.id, id)) return rule;
        }
        return null;
    }

    pub fn count(rules: *const Rules, kind: Kind) u32 {
        var total: u32 = 0;
        for (rules.rules) |rule| total += @intFromBool(rule.kind == kind);
        return total;
    }

    pub fn vector(rules: *const Rules, file: []const u8) ?*const VectorFile {
        for (rules.vectors) |*one| {
            if (std.mem.eql(u8, one.file, file)) return one;
        }
        return null;
    }
};

pub const Answer = struct {
    answer: enum { enforced, partly, no },
    /// With `partly`: the one line on what is not enforced.
    not: ?[]const u8 = null,
};

pub const Commands = struct {
    serve: []const u8,
    replay: []const u8,
    worker: []const u8,
    benchmark: []const u8,
};

pub const App = struct {
    folder: []const u8,
    /// The flags the build's scanner takes for this language, beside the
    /// kit's own (`scan_flags_own`): where its generated files go, as
    /// `--actions-zig=$KIT_BUILD/actions.generated.zig`. The kit names no
    /// language, so a flag left out here is one the scan is not given.
    scan: []const []const u8 = &.{},
    build: []const u8,
    replay: []const u8,
    /// The app started as a server starts it, which gives it `SHM`,
    /// `SOCK`, `FRAMEWORK_ROLE` and `FRAMEWORK_PROCESS`. Empty: not
    /// written yet, and the rules asked that way are NOT MET.
    serve: []const u8 = "",
    /// The worker of the app's folder `worker`, run by itself as `kissly
    /// check` runs one: a command a line in, an answer a line out.
    /// Empty: the adapter runs no workers (`absent` says why), or
    /// `says-worker` is NOT MET.
    worker: []const u8 = "",
};

/// What the kit itself gives the scanner, the same for every language
/// (`kit_pipe.zig`, `copy_scan`): an adapter that could give them again
/// could have another folder read than the one that is asked.
pub const scan_flags_own = [_][]const u8{
    "--registry", "--registry-check", "--manifest", "--project-zig", "--schema",
};

/// Why a flag of `app.scan` cannot be given, or null. It goes into a
/// command, in double quotes, so that `$KIT_BUILD` is read there: nothing
/// else of the shell's may be in it.
fn scan_flag_refusal(flag: []const u8) ?[]const u8 {
    if (!std.mem.startsWith(u8, flag, "--")) return "does not begin with --";
    for (flag) |char| {
        const plain = std.ascii.isAlphanumeric(char) or
            std.mem.indexOfScalar(u8, "-_./=$", char) != null;
        if (!plain) return "has a character that is no letter, digit or one of -_./=$";
    }
    const name = flag[0 .. std.mem.indexOfScalar(u8, flag, '=') orelse flag.len];
    for (scan_flags_own) |own| {
        if (std.mem.eql(u8, name, own)) return "is one the kit gives";
    }
    return null;
}

/// One text of one file, changed: a fault planted in a copy.
pub const Replace = struct {
    file: []const u8,
    find: []const u8,
    replace: []const u8,
};

pub const Adapter = struct {
    kit: u32,
    name: []const u8,
    state: enum { active, stopped },
    language: []const u8,
    /// The number the language's releases are told apart by, as
    /// `version_read` finds it in what `version_command` prints.
    version_oldest: u32,
    version_command: []const u8,
    /// 1 when the language's numbers are of one type, 2 when a whole number
    /// and a float are two. Only an adapter of 1 may pass over the vector
    /// rows marked "one number type" (`skips_of`).
    number_types: u32,
    endings: []const []const u8,
    hand_off: enum { core, own },
    built: []const []const u8,
    commands: Commands,
    /// The adapter's copy of the kit's app (`packages/kit/app`): the folder
    /// that holds its `src/`, the command that builds it once the kit has
    /// scanned it, and the command that answers CALLs over replay's pipe.
    /// Both run in a copy of the folder, with `KIT_ORIGIN` the adapter's
    /// own folder and `KIT_BUILD` the folder of the build's files, beside
    /// `src/`. No replay command: no app, with the reason in `absent`.
    app: App,
    absent: std.json.ArrayHashMap([]const u8),
    /// What the build or the language's compiler refuses, of what the kit
    /// would ask: a rule's id (one of `refusable`), and how the kit can
    /// see it refused.
    refused: std.json.ArrayHashMap(Refused) = .{},
    vectors: std.json.ArrayHashMap([]const u8),
    declared: std.json.ArrayHashMap(Answer),
};

/// How the adapter shows that an action the kit would ask about cannot be
/// written in its language: one text of one file of its copy of the kit's
/// app, changed so that the action says nothing there, and the message the
/// build or the compiler must give. The kit makes the change in a copy and
/// builds it: it counts when the build fails and says the message. An
/// author's word alone is not evidence: with no entry the rule is asked,
/// and with an entry the build takes, it is NOT MET.
pub const Refused = struct {
    file: []const u8,
    find: []const u8,
    replace: []const u8,
    message: []const u8,
};

/// The rules whose test a build or a compiler can make impossible to
/// write: a lifecycle that says nothing by having no return or no call, a
/// status of no characters, an error passed up, a worker that names none.
pub const refusable = [_][]const u8{
    "says-route",  "says-handle", "says-status", "says-render", "says-error",
    "says-worker",
};

/// A JSON file read into `T`, strictly: a field `T` does not have, a field
/// missing that has no default, or a value of another type is an error, said
/// with the file's line. Null with the words in `refusal`.
pub fn json_read(
    comptime T: type,
    arena: std.mem.Allocator,
    name: []const u8,
    bytes: []const u8,
    refusal: *[]const u8,
) ?T {
    var scanner = std.json.Scanner.initCompleteInput(arena, bytes);
    var diagnostics: std.json.Diagnostics = .{};
    scanner.enableDiagnostics(&diagnostics);
    return std.json.parseFromTokenSourceLeaky(T, arena, &scanner, .{
        .duplicate_field_behavior = .@"error",
        .ignore_unknown_fields = false,
        .allocate = .alloc_always,
    }) catch |err| {
        refusal.* = std.fmt.allocPrint(arena, "{s}: line {d}: {s}", .{
            name,
            diagnostics.getLine(),
            switch (err) {
                error.UnknownField => "a field the form does not have",
                error.MissingField => "a field of the form is missing (none has a default)",
                error.DuplicateField => "a field is given twice",
                error.InvalidEnumTag => "a word the form does not know",
                else => @errorName(err),
            },
        }) catch @panic("out of memory");
        return null;
    };
}

/// The rule list is ours: a list that breaks its own form is a bug of the
/// kit, said and stopped on.
pub fn rules_check(rules: *const Rules) void {
    assert(rules.kit == kit_number);
    assert(rules.vectors.len > 0);
    assert(rules.count(.checked) > 0);
    assert(rules.count(.declared) > 0);
    for (rules.vectors, 0..) |one, index| {
        assert(one.file.len > 0);
        for (rules.vectors[0..index]) |before| assert(!std.mem.eql(u8, before.file, one.file));
        // A JSON file names its cases; any other has none to name.
        assert(std.mem.endsWith(u8, one.file, ".json") == (one.cases.len > 0));
    }
    for (rules.rules, 0..) |rule, index| {
        assert(rule.id.len > 0);
        assert(rule.id.len <= id_width);
        assert(rule.rule.len > 0);
        for (rules.rules[0..index]) |before| assert(!std.mem.eql(u8, before.id, rule.id));
        switch (rule.kind) {
            .checked => {
                assert(rule.class != null);
                assert(rule.planted != null);
                assert(rule.tested != null);
                // A rule the kit does not test says what is owed, and one
                // it tests owes nothing.
                assert(rule.tested.? == (rule.owed == null));
            },
            .declared => {
                assert(rule.class == null);
                assert(rule.planted == null);
                assert(rule.tested == null);
                assert(rule.owed == null);
            },
        }
    }
    for (rules.faults) |fault| {
        const rule = rules.find(fault.rule).?;
        assert(rule.kind == .checked);
    }
}

/// What an `adapter.json` may not say, in words; null when it may be run.
/// Its form was checked by `json_read`: this is what the form cannot hold.
pub fn adapter_refusal(
    arena: std.mem.Allocator,
    adapter: *const Adapter,
    rules: *const Rules,
) ?[]const u8 {
    if (adapter.kit != rules.kit) {
        return print(arena, "it is written for kit {d}, and this is kit {d}", .{
            adapter.kit, rules.kit,
        });
    }
    if (adapter.name.len == 0 or adapter.name.len > 32) {
        return "its name is empty or over 32 letters";
    }
    for (adapter.name) |char| {
        if (!std.ascii.isLower(char) and !std.ascii.isDigit(char) and char != '-') {
            return "its name has a letter that is not a small letter, a digit or -";
        }
    }
    if (adapter.version_command.len == 0) return "version_command is empty";
    if (adapter.number_types != 1 and adapter.number_types != 2) {
        return "number_types is neither 1 nor 2";
    }
    if (adapter.endings.len == 0) return "endings is empty";

    inline for (@typeInfo(Commands).@"struct".fields) |field| {
        const command: []const u8 = @field(adapter.commands, field.name);
        const reason = adapter.absent.map.get(field.name);
        if (command.len == 0 and reason == null) {
            return "the command `" ++ field.name ++
                "` is empty, and `absent` gives no reason for it";
        }
        if (command.len > 0 and reason != null) {
            return "`absent` names the command `" ++ field.name ++ "`, which is given";
        }
        if (reason) |words| {
            if (words.len == 0) return "the reason `" ++ field.name ++ "` is absent is empty";
        }
    }
    const app_reason = adapter.absent.map.get("app");
    if (adapter.app.replay.len == 0) {
        if (app_reason == null) return "`app` has no replay command, and `absent` gives no reason";
        if (app_reason.?.len == 0) return "the reason `app` is absent is empty";
        if (adapter.app.folder.len > 0 or adapter.app.build.len > 0) {
            return "`app` has a folder or a build command and no replay command";
        }
    } else {
        if (app_reason != null) return "`absent` names `app`, which is given";
        if (adapter.app.folder.len == 0) return "`app` has a replay command and no folder";
        if (std.fs.path.isAbsolute(adapter.app.folder)) return "`app`'s folder is not relative";
    }
    for (adapter.app.scan) |flag| {
        const why = scan_flag_refusal(flag) orelse continue;
        return print(arena, "`app`'s scan flag `{s}` {s}", .{ flag, why });
    }
    for (adapter.absent.map.keys()) |name| {
        // `leave_behind`: the one action of the kit's app a language may be
        // unable to write (packages/kit/app/app.json, `leaves`).
        var known = std.mem.eql(u8, name, "app") or std.mem.eql(u8, name, "leave_behind");
        inline for (@typeInfo(Commands).@"struct".fields) |field| {
            known = known or std.mem.eql(u8, name, field.name);
        }
        if (!known) return print(arena, "`absent` names `{s}`, which is no command", .{name});
    }
    for (adapter.refused.map.keys(), adapter.refused.map.values()) |id, proof| {
        const known = for (refusable) |rule| {
            if (std.mem.eql(u8, id, rule)) break true;
        } else false;
        if (!known) {
            return print(arena, "`refused` names `{s}`, no rule a build can refuse", .{id});
        }
        if (proof.file.len == 0 or proof.find.len == 0) {
            return print(arena, "`refused` `{s}` names no text of a file to change", .{id});
        }
        if (std.mem.eql(u8, proof.find, proof.replace)) {
            return print(arena, "`refused` `{s}` changes nothing", .{id});
        }
        if (proof.message.len == 0) {
            return print(arena, "`refused` `{s}` gives no message of the build", .{id});
        }
    }

    // A file the adapter does not read yet has no entry, and the report
    // says so. An entry for a file nobody requires is a misspelling.
    for (adapter.vectors.map.keys(), adapter.vectors.map.values()) |file, command| {
        if (rules.vector(file) == null) {
            return print(arena, "`vectors` names {s}, which the kit does not require", .{file});
        }
        if (command.len == 0) {
            return print(arena, "the command that reads {s} is empty", .{file});
        }
    }

    for (rules.rules) |rule| {
        if (rule.kind != .declared) continue;
        const answer = adapter.declared.map.get(rule.id) orelse {
            return print(arena, "the declared rule `{s}` has no answer ({s})", .{
                rule.id, rule.rule,
            });
        };
        const line_given = answer.not != null and answer.not.?.len > 0;
        if (answer.answer == .partly and !line_given) {
            return print(arena, "`{s}` is answered `partly` with no line on what is not", .{
                rule.id,
            });
        }
        if (answer.answer == .enforced and line_given) {
            return print(arena, "`{s}` is answered `enforced` and has a line on what is not", .{
                rule.id,
            });
        }
    }
    for (adapter.declared.map.keys()) |id| {
        const rule = rules.find(id);
        if (rule == null or rule.?.kind != .declared) {
            return print(arena, "`declared` answers `{s}`, which is no declared rule", .{id});
        }
    }

    // The one declared answer the form itself can contradict.
    if (adapter.hand_off == .own) {
        if (adapter.declared.map.get("one-core")) |answer| {
            if (answer.answer != .no) {
                return "its hand-off is its own, and it does not answer `one-core` with `no`";
            }
        }
    }
    return null;
}

fn print(arena: std.mem.Allocator, comptime format: []const u8, args: anytype) []const u8 {
    return std.fmt.allocPrint(arena, format, args) catch @panic("out of memory");
}

/// The first version number in what a version command printed: `v22.23.4`
/// is 22, and `0.14.1` is 14 (a language still at 0 counts by its second
/// number). Null when there is none.
pub fn version_read(output: []const u8) ?u32 {
    var index: usize = 0;
    while (index < output.len and !std.ascii.isDigit(output[index])) index += 1;
    var end = index;
    while (end < output.len and std.ascii.isDigit(output[end])) end += 1;
    if (end == index) return null;
    const first = std.fmt.parseInt(u32, output[index..end], 10) catch return null;
    if (first != 0) return first;
    if (end == output.len or output[end] != '.') return 0;

    const second_start = end + 1;
    var second_end = second_start;
    while (second_end < output.len and std.ascii.isDigit(output[second_end])) second_end += 1;
    if (second_end == second_start) return 0;
    return std.fmt.parseInt(u32, output[second_start..second_end], 10) catch null;
}

/// A benchmark's figures: the lines of the form `<name> = <number> ns`.
pub fn figures_count(output: []const u8) u32 {
    var total: u32 = 0;
    var lines = std.mem.splitScalar(u8, output, '\n');
    while (lines.next()) |line_raw| {
        const line = std.mem.trim(u8, line_raw, " \t\r");
        if (!std.mem.endsWith(u8, line, " ns")) continue;
        const equals = std.mem.indexOf(u8, line, " = ") orelse continue;
        if (equals == 0) continue;
        const number = line[equals + 3 .. line.len - 3];
        if (number.len == 0) continue;
        _ = std.fmt.parseFloat(f64, number) catch continue;
        total += 1;
    }
    return total;
}

/// One leaf of a JSON text: where its bytes are, and its path.
const Leaf = struct {
    start: u32,
    end: u32,
    kind: enum { string, number, boolean, null },
    path: []const u8,
    /// The `skip` of the innermost object that holds the leaf and has one:
    /// the vectors' own mark on a row some languages may pass over.
    skip: []const u8 = "",
};

/// The marks an adapter may pass over (`skip` in a vector's row). A row
/// marked otherwise, or not at all, is passed over by nobody: one of its
/// values is changed like any other, and a command that passes then has
/// not read it.
pub const skip_one_number_type = "one number type";
pub const skip_not_the_one_writing = "not the one writing";

pub fn skips_of(adapter: *const Adapter) []const []const u8 {
    return switch (adapter.number_types) {
        1 => &.{ skip_not_the_one_writing, skip_one_number_type },
        2 => &.{skip_not_the_one_writing},
        else => unreachable,
    };
}

fn skip_among(skips: []const []const u8, skip: []const u8) bool {
    if (skip.len == 0) return false;
    for (skips) |allowed| {
        if (std.mem.eql(u8, allowed, skip)) return true;
    }
    return false;
}

/// How many rows of a vector file are marked with one of `skips`.
pub fn skips_count(arena: std.mem.Allocator, original: []const u8, skips: []const []const u8) !u32 {
    var leaves: Leaves = .{ .arena = arena, .text = original };
    try leaves.value();
    var count: u32 = 0;
    for (leaves.found.items) |leaf| {
        if (leaf.kind != .string) continue;
        if (!std.mem.eql(u8, std.fs.path.basename(leaf.path), "skip")) continue;
        if (skip_among(skips, original[leaf.start + 1 .. leaf.end - 1])) count += 1;
    }
    return count;
}

/// Every leaf of a JSON text with its path: an object's key is a part of
/// the path, an array's elements are `[]`. The text is one the server wrote
/// and `std.json` has taken: this reads only where each value lies.
const Leaves = struct {
    arena: std.mem.Allocator,
    text: []const u8,
    at: u32 = 0,
    path: std.ArrayListUnmanaged(u8) = .empty,
    found: std.ArrayListUnmanaged(Leaf) = .empty,

    fn value(leaves: *Leaves) !void {
        leaves.blank();
        const start = leaves.at;
        switch (leaves.text[leaves.at]) {
            '{' => {
                leaves.at += 1;
                const first = leaves.found.items.len;
                var skip: []const u8 = "";
                while (true) {
                    leaves.blank();
                    if (leaves.text[leaves.at] == '}') break;
                    if (leaves.text[leaves.at] == ',') leaves.at += 1;
                    leaves.blank();
                    const key_start = leaves.at + 1;
                    leaves.string_skip();
                    const key = leaves.text[key_start .. leaves.at - 1];
                    leaves.blank();
                    assert(leaves.text[leaves.at] == ':');
                    leaves.at += 1;
                    const length = leaves.path.items.len;
                    if (length > 0) try leaves.path.append(leaves.arena, '/');
                    try leaves.path.appendSlice(leaves.arena, key);
                    const value_first = leaves.found.items.len;
                    try leaves.value();
                    leaves.path.shrinkRetainingCapacity(length);
                    if (std.mem.eql(u8, key, "skip") and
                        leaves.found.items.len == value_first + 1 and
                        leaves.found.items[value_first].kind == .string)
                    {
                        const marked = leaves.found.items[value_first];
                        skip = leaves.text[marked.start + 1 .. marked.end - 1];
                    }
                }
                for (leaves.found.items[first..]) |*found| {
                    if (found.skip.len == 0) found.skip = skip;
                }
                leaves.at += 1;
            },
            '[' => {
                leaves.at += 1;
                while (true) {
                    leaves.blank();
                    if (leaves.text[leaves.at] == ']') break;
                    if (leaves.text[leaves.at] == ',') leaves.at += 1;
                    const length = leaves.path.items.len;
                    if (length > 0) try leaves.path.append(leaves.arena, '/');
                    try leaves.path.appendSlice(leaves.arena, "[]");
                    try leaves.value();
                    leaves.path.shrinkRetainingCapacity(length);
                }
                leaves.at += 1;
            },
            '"' => {
                leaves.string_skip();
                try leaves.leaf(start, .string);
            },
            't', 'f' => {
                leaves.at += if (leaves.text[leaves.at] == 't') 4 else 5;
                try leaves.leaf(start, .boolean);
            },
            'n' => {
                leaves.at += 4;
                try leaves.leaf(start, .null);
            },
            else => {
                const number = "+-.eE0123456789";
                while (std.mem.indexOfScalar(u8, number, leaves.text[leaves.at]) != null) {
                    leaves.at += 1;
                }
                assert(leaves.at > start);
                try leaves.leaf(start, .number);
            },
        }
    }

    fn leaf(leaves: *Leaves, start: u32, kind: @FieldType(Leaf, "kind")) !void {
        try leaves.found.append(leaves.arena, .{
            .start = start,
            .end = leaves.at,
            .kind = kind,
            .path = try leaves.arena.dupe(u8, leaves.path.items),
        });
    }

    fn blank(leaves: *Leaves) void {
        while (std.ascii.isWhitespace(leaves.text[leaves.at])) leaves.at += 1;
    }

    /// From a string's opening quote to after its closing one.
    fn string_skip(leaves: *Leaves) void {
        assert(leaves.text[leaves.at] == '"');
        leaves.at += 1;
        while (leaves.text[leaves.at] != '"') {
            leaves.at += if (leaves.text[leaves.at] == '\\') 2 else 1;
        }
        leaves.at += 1;
    }
};

fn case_path(cases: []const []const u8, path: []const u8) bool {
    for (cases) |case| {
        if (std.mem.endsWith(u8, case, "/")) {
            if (std.mem.startsWith(u8, path, case)) return true;
        } else if (std.mem.eql(u8, case, path)) return true;
    }
    return false;
}

pub const Damage = struct {
    /// The file with one case's value changed.
    bytes: []const u8,
    /// Where, for the words of a failure: the path, and which of its leaves.
    place: []const u8,
};

/// A vector file with one value of one case changed, chosen by `seed`, so
/// that an adapter that decodes the case and compares cannot pass. A JSON
/// file stays JSON of the same shape: a string keeps its length and has one
/// letter or digit turned into its neighbour (a hex digit stays one), a
/// number has one digit turned, a boolean is the other. So a reader that
/// only parses the file, or holds it to a checksum of its own, is not
/// counted as having noticed. Any other file has one bit of one byte turned.
/// A row the vectors mark with one of `skips` is left as it is.
pub fn damage(
    arena: std.mem.Allocator,
    vector: *const VectorFile,
    original: []const u8,
    skips: []const []const u8,
    seed: u64,
) !Damage {
    assert(original.len > 0);
    var prng = stdx.PRNG.from_seed(seed);
    if (vector.cases.len == 0) {
        const bytes = try arena.dupe(u8, original);
        const index = prng.index(bytes);
        bytes[index] ^= @as(u8, 1) << prng.int(u3);
        return .{ .bytes = bytes, .place = try std.fmt.allocPrint(arena, "byte {d}", .{index}) };
    }

    var leaves: Leaves = .{ .arena = arena, .text = original };
    try leaves.value();
    var cases: std.ArrayListUnmanaged(Leaf) = .empty;
    for (leaves.found.items) |leaf| {
        if (leaf.kind == .null) continue;
        if (skip_among(skips, leaf.skip)) continue;
        if (case_path(vector.cases, leaf.path)) try cases.append(arena, leaf);
    }
    // The rule list names paths this file does not have: the list is stale.
    if (cases.items.len == 0) return error.NoCaseInTheFile;

    // A leaf with nothing to turn (an empty string) is passed over.
    for (0..64) |_| {
        const index = prng.index(cases.items);
        const leaf = cases.items[index];
        const before = original[leaf.start..leaf.end];
        const after = try arena.dupe(u8, before);
        const replacement: []const u8 = switch (leaf.kind) {
            .boolean => if (before[0] == 't') "false" else "true",
            .number, .string => turned: {
                const turned = value_turn(after, leaf.kind == .number, &prng) orelse continue;
                assert(turned);
                break :turned after;
            },
            .null => unreachable,
        };
        assert(!std.mem.eql(u8, before, replacement));
        return .{
            .bytes = try std.mem.concat(arena, u8, &.{
                original[0..leaf.start], replacement, original[leaf.end..],
            }),
            .place = try std.fmt.allocPrint(arena, "{s} ({d} of {d}): {s} for {s}", .{
                leaf.path,
                index + 1,
                cases.items.len,
                replacement[0..@min(replacement.len, 40)],
                before[0..@min(before.len, 40)],
            }),
        };
    }
    return error.NoCaseInTheFile;
}

fn turns(byte: u8, digits_only: bool) bool {
    // A number's `e` is its exponent's mark, not a letter of a value.
    return if (digits_only) std.ascii.isDigit(byte) else std.ascii.isAlphanumeric(byte);
}

/// One letter or digit of a string or number turned, chosen by `random`.
/// Null when it has none.
fn value_turn(text: []u8, digits_only: bool, prng: *stdx.PRNG) ?bool {
    var places: u32 = 0;
    var index: usize = 0;
    while (index < text.len) : (index += 1) {
        // An escape keeps its letter; `\u` keeps its four digits.
        if (text[index] == '\\') {
            index += if (text[index + 1] == 'u') 5 else 1;
            continue;
        }
        places += @intFromBool(turns(text[index], digits_only));
    }
    if (places == 0) return null;

    var chosen = prng.int_inclusive(u32, places - 1);
    index = 0;
    while (index < text.len) : (index += 1) {
        if (text[index] == '\\') {
            index += if (text[index + 1] == 'u') 5 else 1;
            continue;
        }
        if (!turns(text[index], digits_only)) continue;
        if (chosen == 0) {
            text[index] = switch (text[index]) {
                // No number gains a leading zero: nothing turns into 0.
                '0' => '1',
                '9' => '8',
                '1', '3', '5', '7' => text[index] + 1,
                '2', '4', '6', '8' => text[index] - 1,
                // `a` and `A` are odd, their neighbours `b` and `B` even.
                else => if (text[index] % 2 == 1) text[index] + 1 else text[index] - 1,
            };
            return true;
        }
        chosen -= 1;
    }
    unreachable;
}

/// SHA-256 over an adapter's folder: every file's path, length and bytes, in
/// the order of the paths, but what `built` names (the folders the adapter's
/// own build makes). One byte changed anywhere else and the digest is
/// another.
pub fn digest(
    arena: std.mem.Allocator,
    folder: std.fs.Dir,
    built: []const []const u8,
) ![std.crypto.hash.sha2.Sha256.digest_length]u8 {
    var paths = std.ArrayList([]const u8).init(arena);
    var walker = try folder.walk(arena);
    while (try walker.next()) |entry| {
        if (entry.kind == .directory) continue;
        if (path_under(built, entry.path)) continue;
        // A link is followed nowhere: its presence is a difference the
        // digest must not hide, and its target is outside the folder's bytes.
        if (entry.kind != .file) return error.NotAPlainFile;
        try paths.append(try arena.dupe(u8, entry.path));
    }
    std.mem.sort([]const u8, paths.items, {}, struct {
        fn less(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.lessThan(u8, a, b);
        }
    }.less);

    var hash = std.crypto.hash.sha2.Sha256.init(.{});
    var length: [8]u8 = undefined;
    for (paths.items) |path| {
        const bytes = try folder.readFileAlloc(arena, path, file_size_max);
        std.mem.writeInt(u64, &length, path.len, .little);
        hash.update(&length);
        hash.update(path);
        std.mem.writeInt(u64, &length, bytes.len, .little);
        hash.update(&length);
        hash.update(bytes);
    }
    return hash.finalResult();
}

fn path_under(folders: []const []const u8, path: []const u8) bool {
    for (folders) |folder| {
        if (!std.mem.startsWith(u8, path, folder)) continue;
        if (path.len == folder.len) return true;
        if (path[folder.len] == std.fs.path.sep) return true;
    }
    return false;
}

/// - `met`, `not_met`: the kit ran its test.
/// - `not_checked`: the kit has no test for the rule yet. The kit's fault,
///   never the adapter's.
/// - `declared`: the kit did not ask, on the author's word that the language
///   cannot write what the test needs. An author's word is not evidence, so
///   it is never `met`.
/// - `refused`: the kit did not ask, because the action the test needs
///   cannot be written: the kit wrote it in a copy as the adapter says
///   (`Adapter.refused`), and the build or the compiler refused it with the
///   message given. Neither met nor not checked.
/// - `not_run`: the kit has the test and this run left it out.
pub const Verdict = enum { met, not_met, not_checked, declared, refused, not_run };

/// What the kit found for one of the rules it checks.
pub const Finding = struct {
    verdict: Verdict,
    /// One line: what was counted, or why not.
    words: []const u8,
};

/// The rule `one-list`, from what the check of the one list wrote of an
/// SDK (`src/scripts/surface_check.ts --kit=<directory>`): `kit: calls
/// <n>`, then a line for each call that is not the list's. That check
/// reads an SDK by its language's own compiler, so nothing here is the
/// adapter's word. An exception the repository keeps is a difference
/// like any other: the report is where a user sees it.
pub fn surface_finding(arena: std.mem.Allocator, output: []const u8) !Finding {
    var calls: ?u32 = null;
    var differences: u32 = 0;
    var said = std.ArrayList(u8).init(arena);
    var lines = std.mem.splitScalar(u8, output, '\n');
    while (lines.next()) |line| {
        if (!std.mem.startsWith(u8, line, "kit: ")) continue;
        const rest = line["kit: ".len..];
        if (std.mem.startsWith(u8, rest, "no reader")) {
            return .{
                .verdict = .not_checked,
                .words = "the check of the one list has no reader for this language yet " ++
                    "(src/scripts/surface_check.ts)",
            };
        }
        if (std.mem.startsWith(u8, rest, "calls ")) {
            calls = std.fmt.parseInt(u32, rest["calls ".len..], 10) catch null;
            continue;
        }
        if (differences > 0) try said.appendSlice("; ");
        try said.appendSlice(rest);
        differences += 1;
    }
    // A check that read nothing found nothing wrong.
    const count = calls orelse return .{
        .verdict = .not_met,
        .words = "the check of the one list said nothing of it",
    };
    if (count == 0) return .{ .verdict = .not_met, .words = "the check read no call of it" };
    if (differences > 0) {
        return .{ .verdict = .not_met, .words = try std.fmt.allocPrint(
            arena,
            "{d} of what it gives a developer is not the one list's: {s}",
            .{ differences, said.items },
        ) };
    }
    return .{ .verdict = .met, .words = try std.fmt.allocPrint(
        arena,
        "its {d} calls are the one list's, each with the list's arguments",
        .{count},
    ) };
}

test "kit: the one list's check is read, and one that read nothing is not met" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();

    try testing.expectEqual(.met, (try surface_finding(arena, "kit: calls 20\n")).verdict);
    const extra = try surface_finding(arena, "noise\nkit: calls 20\nkit: extra a.b(c)\n");
    try testing.expectEqual(.not_met, extra.verdict);
    try testing.expect(std.mem.indexOf(u8, extra.words, "extra a.b(c)") != null);
    try testing.expectEqual(.not_met, (try surface_finding(arena, "kit: calls 0\n")).verdict);
    try testing.expectEqual(.not_met, (try surface_finding(arena, "")).verdict);
    try testing.expectEqual(.not_met, (try surface_finding(arena, "kit: extra a.b()\n")).verdict);
    try testing.expectEqual(
        .not_checked,
        (try surface_finding(arena, "kit: no reader for some\n")).verdict,
    );
}

/// What a run found for an adapter: one finding for each checked rule, in
/// the rule list's order.
pub const Findings = struct {
    protocol: u32,
    checked: []const Finding,
};

/// The widest rule id, and so the report's first column.
const id_width = 14;
const column = "{s:<" ++ std.fmt.comptimePrint("{d}", .{id_width + 2}) ++ "}";

/// A rule's line of a report that was written: its verdict and words.
/// Null when the report has no such line, or one that cannot be read.
pub fn report_finding(report: []const u8, id: []const u8) ?Finding {
    var lines = std.mem.splitScalar(u8, report, '\n');
    while (lines.next()) |line| {
        const id_column = id_width + 2;
        const verdict_column = 13;
        if (line.len < id_column + verdict_column) continue;
        if (!std.mem.eql(u8, std.mem.trimRight(u8, line[0..id_column], " "), id)) continue;
        const word = std.mem.trimRight(u8, line[id_column..][0..verdict_column], " ");
        const words = line[id_column + verdict_column ..];
        if (words.len == 0) return null;
        const verdicts = [_]struct { []const u8, Verdict }{
            .{ "met", .met },                 .{ "NOT MET", .not_met },
            .{ "NOT CHECKED", .not_checked }, .{ "declared", .declared },
            .{ "refused", .refused },         .{ "not run", .not_run },
        };
        for (verdicts) |verdict| {
            if (!std.mem.eql(u8, word, verdict[0])) continue;
            return .{ .verdict = verdict[1], .words = words };
        }
        return null;
    }
    return null;
}

test "kit: a rule's line is read back from a report" {
    const report = "adapter kit 1\nmemory          met          60000 requests: flat\n" ++
        "sleeps          NOT MET      it never rests\nodd             perhaps      words\n";
    const memory = report_finding(report, "memory").?;
    try std.testing.expectEqual(Verdict.met, memory.verdict);
    try std.testing.expectEqualStrings("60000 requests: flat", memory.words);
    try std.testing.expectEqual(Verdict.not_met, report_finding(report, "sleeps").?.verdict);
    try std.testing.expect(report_finding(report, "odd") == null);
    try std.testing.expect(report_finding(report, "wakes") == null);
}

/// The report: the same bytes for the same adapter, kit and vectors on any
/// machine, with no time, version of the language, seed or digest in it, so
/// that the copy the repository keeps changes only when what the adapter
/// meets does. Plain, and for us: the report a user is shown comes later.
pub fn report_write(
    arena: std.mem.Allocator,
    rules: *const Rules,
    adapter: *const Adapter,
    findings: *const Findings,
) []const u8 {
    assert(findings.checked.len == rules.count(.checked));
    var text = std.ArrayList(u8).init(arena);
    report_write_to(text.writer(), rules, adapter, findings) catch @panic("out of memory");
    return text.items;
}

fn report_write_to(
    writer: anytype,
    rules: *const Rules,
    adapter: *const Adapter,
    findings: *const Findings,
) !void {
    try writer.print("adapter kit {d}, protocol {d}\n", .{ rules.kit, findings.protocol });
    try writer.print(column ++ "{s}, hand-off: {s}\n", .{
        "adapter",
        adapter.name,
        switch (adapter.hand_off) {
            .core => "the shared core",
            .own => "ITS OWN, which nothing here checks",
        },
    });
    try writer.print(
        column ++ "{s} {d}, declared by the author; checked only by a run on it\n",
        .{ "oldest version", adapter.language, adapter.version_oldest },
    );

    var counts = std.EnumArray(Class, std.EnumArray(Verdict, u32)).initFill(
        std.EnumArray(Verdict, u32).initFill(0),
    );
    for (std.enums.values(Class)) |class| {
        try writer.print("\n{s}, checked by the kit\n", .{@tagName(class)});
        var index: u32 = 0;
        for (rules.rules) |rule| {
            if (rule.kind != .checked) continue;
            const finding = findings.checked[index];
            index += 1;
            if (rule.class.? != class) continue;
            counts.getPtr(class).getPtr(finding.verdict).* += 1;
            try writer.print(column ++ "{s:<13}{s}\n", .{
                rule.id,
                switch (finding.verdict) {
                    .met => "met",
                    .not_met => "NOT MET",
                    .not_checked => "NOT CHECKED",
                    .declared => "declared",
                    .refused => "refused",
                    .not_run => "not run",
                },
                finding.words,
            });
        }
        assert(index == findings.checked.len);
    }

    var enforced: u32 = 0;
    var partly: u32 = 0;
    var no: u32 = 0;
    try writer.writeAll("\ndeclared by the author, checked by nobody\n");
    for (rules.rules) |rule| {
        if (rule.kind != .declared) continue;
        const answer = adapter.declared.map.get(rule.id).?;
        switch (answer.answer) {
            .enforced => enforced += 1,
            .partly => partly += 1,
            .no => no += 1,
        }
        try writer.print(column ++ "{s}", .{
            rule.id,
            switch (answer.answer) {
                .enforced => "enforced",
                .partly => "partly",
                .no => "NO",
            },
        });
        if (answer.not) |line| {
            if (line.len > 0) try writer.print(": {s}", .{line});
        }
        try writer.writeAll("\n");
    }

    try writer.writeAll("\n");
    for (std.enums.values(Class)) |class| {
        const of = counts.get(class);
        try writer.print(
            "{s}: {d} met, {d} NOT MET, {d} NOT CHECKED (the kit has no test yet), " ++
                "{d} declared, {d} not run\n",
            .{
                @tagName(class),
                of.get(.met),
                of.get(.not_met),
                of.get(.not_checked),
                of.get(.declared),
                of.get(.not_run),
            },
        );
    }
    // An outcome of its own, in no count above: neither met nor not checked.
    var refused: u32 = 0;
    for (std.enums.values(Class)) |class| refused += counts.get(class).get(.refused);
    try writer.print("the build or the compiler refuses, as the kit saw: {d}\n", .{refused});
    try writer.print("declared by the author: {d} enforced, {d} partly, {d} no\n", .{
        enforced, partly, no,
    });
}

const testing = std.testing;

test "kit: version_read" {
    try testing.expectEqual(@as(?u32, 22), version_read("v22.23.4\n"));
    try testing.expectEqual(@as(?u32, 14), version_read("0.14.1\n"));
    try testing.expectEqual(@as(?u32, 1), version_read("rustc 1.84.0 (9fc6b4312 2025-01-07)"));
    try testing.expectEqual(@as(?u32, 0), version_read("0"));
    try testing.expectEqual(@as(?u32, null), version_read("no number"));
    try testing.expectEqual(@as(?u32, null), version_read(""));
}

test "kit: figures_count" {
    try testing.expectEqual(@as(u32, 0), figures_count(""));
    try testing.expectEqual(@as(u32, 0), figures_count("bench: OK (smoke)\n"));
    try testing.expectEqual(@as(u32, 0), figures_count("x = fast ns\n = 3 ns\n"));
    try testing.expectEqual(@as(u32, 2), figures_count(
        "bridge_node_take_small = 812 ns\nnoise\n  bridge_node_answer_small = 40.5 ns\n",
    ));
}

test "kit: damage changes one value of one case, and the file stays JSON of its shape" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();

    const original =
        \\{ "_comment": "not a case 1",
        \\  "cases": [ { "name": "one", "hex": "0a1f", "ok": true, "n": 190, "e": 1.5e3 },
        \\             { "name": "two\"\u0041", "hex": "", "ok": false, "n": -0, "e": null } ],
        \\  "limits": { "a_max": 9, "deep": { "b_max": 10 } } }
    ;
    const vector: VectorFile = .{
        .file = "x.json",
        .cases = &.{ "cases/[]/hex", "cases/[]/ok", "cases/[]/n", "cases/[]/e", "limits/" },
    };
    const Shape = struct {
        _comment: []const u8,
        cases: []const struct { name: []const u8, hex: []const u8, ok: bool, n: i64, e: ?f64 },
        limits: struct { a_max: u32, deep: struct { b_max: u32 } },
    };
    const before = try std.json.parseFromSliceLeaky(Shape, arena, original, .{});

    var places = std.StringHashMap(void).init(arena);
    for (0..400) |seed| {
        const damaged = try damage(arena, &vector, original, &.{}, seed);
        try testing.expect(!std.mem.eql(u8, damaged.bytes, original));
        // It parses to the same shape, and what is no case's is untouched.
        const after = try std.json.parseFromSliceLeaky(Shape, arena, damaged.bytes, .{});
        try testing.expectEqualStrings(before._comment, after._comment);
        var differing: u32 = 0;
        for (before.cases, after.cases) |a, b| {
            try testing.expectEqualStrings(a.name, b.name);
            try testing.expectEqual(a.hex.len, b.hex.len);
            differing += @intFromBool(!std.mem.eql(u8, a.hex, b.hex));
            differing += @intFromBool(a.ok != b.ok);
            differing += @intFromBool(a.n != b.n);
            differing += @intFromBool(a.e != b.e);
        }
        differing += @intFromBool(before.limits.a_max != after.limits.a_max);
        differing += @intFromBool(before.limits.deep.b_max != after.limits.deep.b_max);
        // Exactly one value, never two.
        try testing.expectEqual(@as(u32, 1), differing);
        try places.put(damaged.place[0..std.mem.indexOfScalar(u8, damaged.place, ':').?], {});
    }
    // Every leaf that is a case's is reached, but the empty string and the
    // null, which have nothing to turn: 4 + 2 of the cases, 2 of the limits.
    try testing.expectEqual(@as(u32, 8), places.count());

    // The same seed, the same damage.
    const first = try damage(arena, &vector, original, &.{}, 7);
    const again = try damage(arena, &vector, original, &.{}, 7);
    try testing.expectEqualStrings(first.bytes, again.bytes);

    // Paths the file does not have: the rule list is stale, and says so.
    const stale: VectorFile = .{ .file = "x.json", .cases = &.{"cases/[]/hexx"} };
    try testing.expectError(error.NoCaseInTheFile, damage(arena, &stale, original, &.{}, 1));
}

test "kit: damage turns one bit of a file that is not JSON" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();

    const original = [_]u8{0} ** 64;
    const vector: VectorFile = .{ .file = "rows.bin", .cases = &.{} };
    for (0..100) |seed| {
        const damaged = try damage(arena, &vector, &original, &.{}, seed);
        var bits: u32 = 0;
        for (damaged.bytes) |byte| bits += @popCount(byte);
        try testing.expectEqual(@as(u32, 1), bits);
        try testing.expectEqual(original.len, damaged.bytes.len);
    }
}

test "kit: the digest sees one byte, a name and a new file, and not what is built" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();

    var tmp = testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();

    try tmp.dir.makePath("src");
    try tmp.dir.makePath("out/deep");
    try tmp.dir.writeFile(.{ .sub_path = "src/a.txt", .data = "one" });
    try tmp.dir.writeFile(.{ .sub_path = "adapter.json", .data = "{}" });
    const built = &[_][]const u8{"out"};
    const first = try digest(arena, tmp.dir, built);

    // What the digest leaves out.
    try tmp.dir.writeFile(.{ .sub_path = "out/deep/made.o", .data = "made" });
    try testing.expectEqualSlices(u8, &first, &try digest(arena, tmp.dir, built));

    // What it sees: a folder whose name only begins like a built one,
    try tmp.dir.makePath("output");
    try tmp.dir.writeFile(.{ .sub_path = "output/x", .data = "" });
    const with_file = try digest(arena, tmp.dir, built);
    try testing.expect(!std.mem.eql(u8, &first, &with_file));
    try tmp.dir.deleteTree("output");
    try testing.expectEqualSlices(u8, &first, &try digest(arena, tmp.dir, built));

    // one byte,
    try tmp.dir.writeFile(.{ .sub_path = "src/a.txt", .data = "onf" });
    const with_byte = try digest(arena, tmp.dir, built);
    try testing.expect(!std.mem.eql(u8, &first, &with_byte));

    // and the same bytes under another name.
    try tmp.dir.writeFile(.{ .sub_path = "src/a.txt", .data = "one" });
    try tmp.dir.rename("src/a.txt", "src/b.txt");
    const with_name = try digest(arena, tmp.dir, built);
    try testing.expect(!std.mem.eql(u8, &first, &with_name));

    // A link is refused, not followed.
    try tmp.dir.symLink("b.txt", "src/link", .{});
    try testing.expectError(error.NotAPlainFile, digest(arena, tmp.dir, built));
}

const rules_for_tests =
    \\{ "kit": 1,
    \\  "vectors": [ { "file": "a.json", "cases": ["cases/[]/hex"] },
    \\               { "file": "b.bin", "cases": [] } ],
    \\  "faults": [{ "name": "f", "what": "w", "rule": "later" }],
    \\  "rules": [
    \\    { "id": "bytes", "kind": "checked", "class": "correctness", "rule": "r",
    \\      "planted": "p", "tested": true },
    \\    { "id": "later", "kind": "checked", "class": "correctness", "rule": "r",
    \\      "planted": "p", "tested": false, "owed": "not built" },
    \\    { "id": "skipped", "kind": "checked", "class": "correctness", "rule": "r",
    \\      "planted": "p", "tested": true },
    \\    { "id": "benchmark", "kind": "checked", "class": "quality", "rule": "r",
    \\      "planted": "p", "tested": true },
    \\    { "id": "clock", "kind": "declared", "rule": "no clock" },
    \\    { "id": "one-core", "kind": "declared", "rule": "one core" } ] }
;

const adapter_for_tests =
    \\{ "kit": 1, "name": "sample", "state": "active", "language": "sh",
    \\  "version_oldest": 5, "version_command": "echo v7", "number_types": 2, "endings": [".sh"],
    \\  "hand_off": "core", "built": [],
    \\  "commands": { "serve": "s", "replay": "r", "worker": "", "benchmark": "b" },
    \\  "app": { "folder": "app", "build": "", "replay": "answer" },
    \\  "absent": { "worker": "it has no workers yet" },
    \\  "vectors": { "a.json": "read a" },
    \\  "declared": { "clock": { "answer": "partly", "not": "timers are not withheld" },
    \\    "one-core": { "answer": "enforced" } } }
;

/// The sample adapter with one text of it replaced, read and checked: the
/// refusal's words, or null when it may be run.
fn refusal_after(
    arena: std.mem.Allocator,
    find: []const u8,
    replace: []const u8,
) !?[]const u8 {
    var refusal: []const u8 = "";
    const rules = json_read(Rules, arena, "rules.json", rules_for_tests, &refusal).?;
    rules_check(&rules);
    try testing.expectEqual(@as(usize, 1), std.mem.count(u8, adapter_for_tests, find));
    const text = try std.mem.replaceOwned(u8, arena, adapter_for_tests, find, replace);
    const adapter = json_read(Adapter, arena, adapter_name, text, &refusal) orelse {
        return refusal;
    };
    return adapter_refusal(arena, &adapter, &rules);
}

test "kit: an adapter.json is refused for what it may not say" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();

    // As it stands it may be run.
    const untouched = try refusal_after(arena, "echo v7", "echo v8");
    try testing.expectEqual(@as(?[]const u8, null), untouched);
    const flagged = try refusal_after(arena, "\"app\": { ", "\"app\": { \"scan\": " ++
        "[\"--actions-sh=$KIT_BUILD/actions.sh\", \"--flat\"], ");
    try testing.expectEqual(@as(?[]const u8, null), flagged);

    const clock = "\"clock\": { \"answer\": \"partly\", \"not\": \"timers are not withheld\" },";
    const line = ", \"not\": \"timers are not withheld\"";
    const reason = "\"worker\": \"it has no workers yet\"";
    const declared = "\"declared\": {";
    const vectors = "\"vectors\":";
    const app = "\"app\": { ";
    const refused_unknown = "\"refused\": { \"bytes\": { \"file\": \"f\", \"find\": \"a\", " ++
        "\"replace\": \"b\", \"message\": \"m\" } }, ";
    const refused_same = "\"refused\": { \"says-handle\": { \"file\": \"f\", \"find\": \"a\", " ++
        "\"replace\": \"a\", \"message\": \"m\" } }, ";
    const refused_no_message = "\"refused\": { \"says-handle\": { \"file\": \"f\", " ++
        "\"find\": \"a\", \"replace\": \"b\", \"message\": \"\" } }, ";
    const cases = [_][3][]const u8{
        .{ "\"kit\": 1", "\"kit\": 2", "written for kit 2" },
        .{ "\"sample\"", "\"Sample\"", "its name" },
        .{ "\"state\": \"active\"", "\"state\": \"asleep\"", "a word the form does not" },
        .{ "\"built\": [],", "", "a field of the form is missing" },
        .{ "\"built\": [],", "\"built\": [], \"extra\": 1,", "a field the form does not have" },
        .{ "\"language\": \"sh\",", "\"language\": \"sh\", \"language\": \"c\",", "twice" },
        .{ reason, "", "`worker` is empty" },
        .{ "\"worker\": \"\"", "\"worker\": \"w\"", "which is given" },
        .{ reason, "\"worker\": \"\"", "is absent is empty" },
        .{ reason, "\"wrker\": \"x\", " ++ reason, "is no command" },
        .{ vectors, refused_unknown ++ vectors, "no rule a build can refuse" },
        .{ vectors, refused_same ++ vectors, "changes nothing" },
        .{ vectors, refused_no_message ++ vectors, "gives no message of the build" },
        .{ "\"a.json\": \"read a\"", "\"c.json\": \"read c\"", "does not require" },
        .{ "\"read a\"", "\"\"", "that reads a.json is empty" },
        .{ clock, "", "`clock` has no answer" },
        .{ line, "", "with no line on what is not" },
        .{ line, ", \"not\": \"\"", "with no line" },
        .{ "\"partly\"", "\"enforced\"", "and has a line on what is not" },
        .{ "\"partly\"", "\"mostly\"", "a word the form does not know" },
        .{ declared, declared ++ " \"speed\": { \"answer\": \"no\" },", "is no declared rule" },
        .{ declared, declared ++ " \"bytes\": { \"answer\": \"no\" },", "is no declared rule" },
        .{ "\"hand_off\": \"core\"", "\"hand_off\": \"own\"", "its hand-off is its own" },
        .{ app, app ++ "\"scan\": [\"zig\"], ", "does not begin with --" },
        .{ app, app ++ "\"scan\": [\"--a=$(b)\"], ", "a character that is no letter" },
        .{ app, app ++ "\"scan\": [\"--schema=x\"], ", "is one the kit gives" },
    };
    for (cases) |case| {
        const refusal = try refusal_after(arena, case[0], case[1]) orelse {
            std.debug.print("not refused: {s} -> {s}\n", .{ case[0], case[1] });
            return error.TestExpectedRefusal;
        };
        if (std.mem.indexOf(u8, refusal, case[2]) == null) {
            std.debug.print("refused in other words: {s}\nwanted: {s}\n", .{ refusal, case[2] });
            return error.TestExpectedRefusal;
        }
    }
}

test "kit: the report counts met, not met, not checked and not run apart, by class" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();

    var refusal: []const u8 = "";
    const rules = json_read(Rules, arena, "rules.json", rules_for_tests, &refusal).?;
    const adapter = json_read(Adapter, arena, adapter_name, adapter_for_tests, &refusal).?;
    const report = report_write(arena, &rules, &adapter, &.{
        .protocol = 31,
        .checked = &.{
            .{ .verdict = .not_met, .words = "no command reads b.bin" },
            .{ .verdict = .not_checked, .words = "not built" },
            .{ .verdict = .not_run, .words = "left out of this run" },
            .{ .verdict = .met, .words = "it ran" },
        },
    });
    try testing.expectEqualStrings(
        \\adapter kit 1, protocol 31
        \\adapter         sample, hand-off: the shared core
        \\oldest version  sh 5, declared by the author; checked only by a run on it
        \\
        \\correctness, checked by the kit
        \\bytes           NOT MET      no command reads b.bin
        \\later           NOT CHECKED  not built
        \\skipped         not run      left out of this run
        \\
        \\quality, checked by the kit
        \\benchmark       met          it ran
        \\
        \\declared by the author, checked by nobody
        \\clock           partly: timers are not withheld
        \\one-core        enforced
        \\
        \\correctness: 0 met, 1 NOT MET, 1 NOT CHECKED (the kit has no test yet), 0 declared, 1 not run
        \\quality: 1 met, 0 NOT MET, 0 NOT CHECKED (the kit has no test yet), 0 declared, 0 not run
        \\the build or the compiler refuses, as the kit saw: 0
        \\declared by the author: 1 enforced, 1 partly, 0 no
        \\
    , report);
}

test "damage: a row the vectors mark is left alone only for a language that may pass it over" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();

    const original =
        \\{"rows": [
        \\  {"name": "a", "hex": "0a0b"},
        \\  {"name": "b", "hex": "0c0d", "skip": "one number type"},
        \\  {"hex": "0e0f", "name": "c", "skip": "not the one writing"},
        \\  {"name": "d", "hex": "1a1b", "skip": "a mark nobody may pass over"}
        \\]}
    ;
    const vector: VectorFile = .{ .file = "x.json", .cases = &.{"rows/[]/hex"} };
    const Shape = struct {
        rows: []const struct { name: []const u8, hex: []const u8, skip: []const u8 = "" },
    };
    const before = try std.json.parseFromSliceLeaky(Shape, arena, original, .{});

    var one: Adapter = undefined;
    one.number_types = 1;
    var two: Adapter = undefined;
    two.number_types = 2;
    try testing.expectEqual(@as(u32, 2), try skips_count(arena, original, skips_of(&one)));
    try testing.expectEqual(@as(u32, 1), try skips_count(arena, original, skips_of(&two)));
    try testing.expectEqual(@as(u32, 0), try skips_count(arena, original, &.{}));

    // Which rows were changed, over many seeds: one bit a row.
    const expected = [_]struct { skips: []const []const u8, rows: u4 }{
        .{ .skips = skips_of(&one), .rows = 0b1001 },
        .{ .skips = skips_of(&two), .rows = 0b1011 },
        .{ .skips = &.{}, .rows = 0b1111 },
    };
    for (expected) |expect| {
        var changed: u4 = 0;
        for (0..200) |seed| {
            const damaged = try damage(arena, &vector, original, expect.skips, seed);
            const after = try std.json.parseFromSliceLeaky(Shape, arena, damaged.bytes, .{});
            for (before.rows, after.rows, 0..) |a, b, row| {
                try testing.expectEqualStrings(a.skip, b.skip);
                if (!std.mem.eql(u8, a.hex, b.hex)) changed |= @as(u4, 1) << @intCast(row);
            }
        }
        try testing.expectEqual(expect.rows, changed);
    }
}

/// The table of the rules as the page for an adapter's author shows it
/// (`packages/kit/ADAPTER.md`): a row for each rule of the list, in its
/// order, with who checks it.
fn rules_table(arena: std.mem.Allocator, rules: *const Rules) ![]const u8 {
    var table = std.ArrayList(u8).init(arena);
    try table.appendSlice("| Rule | What it says | Who checks |\n|---|---|---|\n");
    for (rules.rules) |rule| {
        try table.writer().print("| `{s}` | {s} | ", .{ rule.id, rule.rule });
        switch (rule.kind) {
            .declared => try table.appendSlice("the author declares it; we read the code"),
            .checked => if (rule.tested.?) {
                try table.appendSlice("the kit checks it");
            } else {
                try table.writer().print("the kit will check it; not yet: {s}", .{rule.owed.?});
            },
        }
        try table.appendSlice(" |\n");
    }
    return table.items;
}

test "kit: the page for an adapter's author shows the rules of the list, each of them" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();

    const list_path = "packages/kit/rules.json";
    const list = try std.fs.cwd().readFileAlloc(arena, list_path, file_size_max);
    var refusal: []const u8 = "";
    const rules = json_read(Rules, arena, list_path, list, &refusal) orelse {
        std.debug.print("{s}\n", .{refusal});
        return error.TestUnexpectedResult;
    };
    rules_check(&rules);

    const page = try std.fs.cwd().readFileAlloc(arena, "packages/kit/ADAPTER.md", file_size_max);
    const begin = "<!-- rules: made from packages/kit/rules.json -->\n";
    const end = "<!-- rules: end -->\n";
    const start = (std.mem.indexOf(u8, page, begin) orelse return error.TestUnexpectedResult) +
        begin.len;
    const stop = std.mem.indexOfPos(u8, page, start, end) orelse
        return error.TestUnexpectedResult;
    // On a difference: the table to put in the page is the first of the two.
    try testing.expectEqualStrings(try rules_table(arena, &rules), page[start..stop]);
    // And the page names each of the rules it opens with by the list's id.
    const opened_with = [_][]const u8{
        "says-route",  "says-handle", "says-status",   "says-render", "says-error",
        "after-throw", "everything",  "nothing-added", "one-list",    "idiomatic",
    };
    for (opened_with) |id| {
        try testing.expect(rules.find(id) != null);
        const named = try std.fmt.allocPrint(arena, "(`{s}`", .{id});
        try testing.expect(std.mem.indexOf(u8, page[0..start], named) != null);
    }
}
