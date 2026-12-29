//! Project tests: a CALL as text, end to end (`call_text.zig`).
//!
//! A recorded CALL is written as text (`failures --export-text=<file>`),
//! read and edited as a developer would, and run (`replay <file>`): the
//! server binary encodes it with the builders it sends CALLs with, and
//! the SDK's replay process answers it through the dispatch the live
//! sidecar uses. Run unchanged, the answer is the one recorded, which the
//! text holds; with its body edited, it differs. The answer taken out,
//! it is run and shown: with its body edited, its status changes; with a
//! row edited, its page; told to throw, the error and its stack are
//! shown. A folder of them is run whole. Every CALL a session
//! recorded is written as text, which `export_text` checks encodes back
//! to its bytes. What is not a CALL is refused, naming the field.
//!
//! In a file of its own (`project_tests.zig` is near the size past which
//! a file is split), imported by that file: it uses its helpers, and so
//! is in its binary.

const std = @import("std");
const builtin = @import("builtin");
const assert = std.debug.assert;
const project_tests = @import("project_tests.zig");
const failure_record = @import("framework/failure_record.zig");
const http = @import("framework/http.zig");
const Shell = @import("shell.zig");

const ProjectServer = project_tests.ProjectServer;
const cli_exe = project_tests.cli_exe;
const zig_exe = project_tests.zig_exe;
const replay_expect = project_tests.replay_expect;

/// A handler whose status is decided by its body: `passed` for a score
/// of 50 or more, `low` under it; told `throw`, its handle throws. It
/// writes a row, so that a decoded answer shows a write, and keeps it
/// (`keep: true`): either status is a refusal.
const grade_item_source =
    \\import type {
    \\  RouteRequest, RouteResult, HandleContext, WriteDb, RenderContext, Page,
    \\} from "tigerweb-node";
    \\
    \\// [route] .grade_item
    \\// match POST /grade
    \\export function route(req: RouteRequest): RouteResult | null {
    \\  const parsed = JSON.parse(req.body || "{}");
    \\  const score = Number(parsed.score || 0);
    \\  return { data: { score, mode: String(parsed.mode || "") } };
    \\}
    \\
    \\// [prefetch] .grade_item
    \\export function prefetch() { return {}; }
    \\
    \\// [handle] .grade_item
    \\export function handle(ctx: HandleContext, db: WriteDb): string {
    \\  if (ctx.data.mode === "throw") throw new Error("grade_item: told to throw");
    \\  const id = "f".repeat(32);
    \\  db.execute("INSERT OR IGNORE INTO items (id, name) VALUES (?1, ?2)", [id, "graded"])
    \\    .expectRows("any");
    \\  if (ctx.data.score >= 50) return { status: "passed", keep: true };
    \\  return { status: "low", keep: true };
    \\}
    \\
    \\// [render] .grade_item
    \\export function render(ctx: RenderContext, page: Page): void {
    \\  switch (ctx.status) {
    \\    case "passed":
    \\    case "low":
    \\      page.html(`<p>grade=${ctx.status}</p>`, {}); return;
    \\  }
    \\  page.html("", {});
    \\}
    \\
;

const item_id = "0123456789abcdef0123456789abcdef";

test "scaffolded project: a recorded CALL is written as text, edited and run" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    const project = try project_tests.project_scaffold(shell);
    defer std.fs.cwd().deleteTree(project) catch {};

    var dir = try std.fs.openDirAbsolute(project, .{});
    defer dir.close();

    try dir.writeFile(.{ .sub_path = "src/grade_item.ts", .data = grade_item_source });

    var dev = try ProjectServer.start(shell, project);
    defer dev.stop();

    try dev.wait_until_serving();

    // A CALL of each kind: one trip with a write, one trip with rows,
    // two trips (a route_prefetch, then a handle_render), a dispatch and
    // the operation its worker named, submitted (a submitted_prefetch,
    // then a handle_render with no request and no visitor).
    const graded = try dev.request(.POST, "/grade", "{\"score\":80}");
    try graded.expect_ok();
    try std.testing.expect(std.mem.indexOf(u8, graded.body, "<p>grade=passed</p>") != null);
    const created = try dev.request(.POST, "/", "{\"id\":\"" ++ item_id ++ "\",\"name\":\"kept\"}");
    try created.expect_ok();
    const listed = try dev.request(.GET, "/", null);
    try std.testing.expect(std.mem.indexOf(u8, listed.body, "<li>kept</li>") != null);
    const found = try dev.request(.GET, "/find?q=kep", null);
    try found.expect_ok();
    const stamped = try dev.request(.POST, "/stamp", "{\"id\":\"" ++ item_id ++ "\"}");
    try stamped.expect_ok();
    const item_stamped = try project_tests.registry_value(shell, project, "item_stamped");
    try submitted_wait(shell, project, item_stamped);
    dev.stop();
    const stamped_record = try project_tests.record_newest(
        shell,
        project,
        item_stamped,
        .submitted,
        true,
    );

    const grade_item = try project_tests.registry_value(shell, project, "grade_item");
    const list_items = try project_tests.registry_value(shell, project, "list_items");
    const grade = try project_tests.record_newest(shell, project, grade_item, .request, true);
    const list = try project_tests.record_newest(shell, project, list_items, .request, true);

    try shell.env.put("TIGERWEB_ZIG", zig_exe);
    try shell.env.put("TIGERWEB_CACHE", try project_tests.toolchain_cache(shell));
    try shell.pushd(project);
    defer shell.popd();

    const arena = shell.arena.allocator();
    const grade_hex = try shell.fmt("{x:0>32}", .{grade.reference});
    try shell.exec("{cli} failures --export-text=grade.json {reference}", .{
        .cli = cli_exe,
        .reference = grade_hex,
    });
    const grade_text = try dir.readFileAlloc(arena, "grade.json", 1 << 20);
    for ([_][]const u8{
        "\"kind\": \"handle_render\"",
        "\"operation\": \"grade_item\"",
        "\"method\": \"POST\"",
        "\"path\": \"/grade\"",
        "\"body\": {\"score\":80}",
        "\"rows\": []",
    }) |expected| try text_expect(grade_text, expected);

    const grade_shown = try answer_out(arena, grade_text);
    try dir.writeFile(.{ .sub_path = "grade_shown.json", .data = grade_shown });

    // Unchanged, it is compared, and the same.
    {
        const replay = try shell.exec_raw("{cli} replay grade.json", .{ .cli = cli_exe });
        try replay_expect(replay, 0, &.{
            "replay grade.json\n",
            " now (the same)\n",
            "same: the answer is the recorded one, byte for byte",
        }, &.{"answer status"});
    }
    // Its answer taken out, it is run and shown: each part of the
    // recorded answer, decoded, is the answer now.
    {
        const shown = try shell.exec_stdout("{cli} failures {reference}", .{
            .cli = cli_exe,
            .reference = grade_hex,
        });
        const replay = try shell.exec_raw("{cli} replay grade_shown.json", .{ .cli = cli_exe });
        var answer_lines: u32 = 0;
        var lines = std.mem.splitScalar(u8, shown, '\n');
        while (lines.next()) |line| {
            if (!std.mem.startsWith(u8, line, "answer ")) continue;
            // The record's own lines about the answer: its size.
            if (std.mem.startsWith(u8, line, "answer frame")) continue;
            if (std.mem.startsWith(u8, line, "answer  ")) continue;
            if (std.mem.indexOf(u8, replay.stdout, line) == null) {
                std.debug.print("recorded \"{s}\" not in the replay of the text:\n{s}\n", .{
                    line,
                    replay.stdout,
                });
                return error.TestUnexpectedResult;
            }
            answer_lines += 1;
        }
        try std.testing.expect(answer_lines >= 4);
        try replay_expect(replay, 0, &.{
            "replay grade_shown.json\n",
            "call function     handle_render",
            "answer status     \"passed\"",
            "answer write 1    \"INSERT OR IGNORE INTO items",
            "<p>grade=passed</p>",
        }, &.{});
    }
    // The body edited: another answer than the recorded one, by the same
    // handlers.
    {
        const edited = try replace_one(arena, grade_text, "{\"score\":80}", "{\"score\":10}");
        try dir.writeFile(.{ .sub_path = "grade_edited.json", .data = edited });
        const replay = try shell.exec_raw("{cli} replay grade_edited.json", .{ .cli = cli_exe });
        try replay_expect(replay, 1, &.{
            "different: the answer is not the recorded one.",
            "\"passed\"",
            "\"low\"",
            "The handlers are the ones recorded: the text was edited since",
        }, &.{"same:"});
    }
    // The body edited, and no answer to compare: another status.
    {
        const edited = try replace_one(arena, grade_shown, "{\"score\":80}", "{\"score\":10}");
        try dir.writeFile(.{ .sub_path = "grade_low.json", .data = edited });
        const replay = try shell.exec_raw("{cli} replay grade_low.json", .{ .cli = cli_exe });
        try replay_expect(replay, 0, &.{ "answer status     \"low\"", "<p>grade=low</p>" }, &.{});
    }
    // Told to throw: exit 1, the error and its stack in the handler's
    // source.
    {
        const edited = try replace_one(
            arena,
            grade_shown,
            "{\"score\":80}",
            "{\"score\":80,\"mode\":\"throw\"}",
        );
        try dir.writeFile(.{ .sub_path = "grade_throw.json", .data = edited });
        const replay = try shell.exec_raw("{cli} replay grade_throw.json", .{ .cli = cli_exe });
        try replay_expect(replay, 1, &.{
            "answer flag       failure",
            "grade_item: told to throw (at src/grade_item.ts:",
        }, &.{});
    }
    // A row edited: another page.
    {
        try shell.exec("{cli} failures --export-text=list.json {reference}", .{
            .cli = cli_exe,
            .reference = try shell.fmt("{x:0>32}", .{list.reference}),
        });
        const list_text = try dir.readFileAlloc(arena, "list.json", 1 << 20);
        try text_expect(list_text, "\"key\": \"items\"");
        try text_expect(list_text, "\"columns\": [\"id\", \"name\"]");
        const replay_same = try shell.exec_raw("{cli} replay list.json", .{ .cli = cli_exe });
        try replay_expect(replay_same, 0, &.{"same: the answer is the recorded one"}, &.{});
        const list_shown = try answer_out(arena, list_text);
        const edited = try replace_one(arena, list_shown, "\"kept\"]", "\"edited by hand\"]");
        try dir.writeFile(.{ .sub_path = "list_edited.json", .data = edited });
        const replay = try shell.exec_raw("{cli} replay list_edited.json", .{ .cli = cli_exe });
        try replay_expect(replay, 0, &.{"<li>edited by hand</li>"}, &.{"<li>kept</li>"});
    }

    try submitted_expect(shell, dir, stamped_record.reference);
    try refusals_expect(shell, dir, grade_text, grade_hex);
    try contents_expect(shell, dir, grade_text, grade_hex);
    try folder_expect(shell, dir, grade_text, grade_shown);
    try session_export_all(shell, project);

    try edited_expect(shell, dir, grade_hex);
}

/// A handler edited and nothing built: `replay` runs it as it is now, of
/// a text, a folder of them, a record and every record; and what the
/// build refuses is replayed by nobody.
fn edited_expect(shell: *Shell, dir: std.fs.Dir, grade_hex: []const u8) !void {
    const arena = shell.arena.allocator();
    const source_new = try replace_one(arena, grade_item_source, "<p>grade=", "<p>mark=");
    try dir.writeFile(.{ .sub_path = "src/grade_item.ts", .data = source_new });
    for ([_][]const u8{ "grade.json", grade_hex }) |played| {
        const replay = try shell.exec_raw("{cli} replay {played}", .{
            .cli = cli_exe,
            .played = played,
        });
        try replay_expect(replay, 1, &.{
            " now (changed)\n",
            "different: the answer is not the recorded one.",
            "<p>mark=passed</p>",
            "The handlers have changed since this was recorded",
        }, &.{});
    }
    const folder = try shell.exec_raw("{cli} replay kept", .{ .cli = cli_exe });
    try replay_expect(folder, 1, &.{
        "different: a.json\n  the handlers have changed since",
        "<p>mark=passed</p>",
    }, &.{"same: a.json"});
    const every = try shell.exec_raw("{cli} replay --all", .{ .cli = cli_exe });
    try replay_expect(every, 1, &.{
        "<p>mark=passed</p>",
        " different (0 with the handlers recorded, ",
    }, &.{"(0 with the handlers recorded, 0 with"});

    // What the build refuses is not replayed as it was before.
    const refused_source = try replace_one(arena, source_new, "// match POST /grade", "// match");
    try dir.writeFile(.{ .sub_path = "src/grade_item.ts", .data = refused_source });
    for ([_][]const u8{ "grade.json", "kept", "--all" }) |played| {
        const refused = try shell.exec_raw("{cli} replay {played}", .{
            .cli = cli_exe,
            .played = played,
        });
        try replay_expect(refused, 2, &.{"src/grade_item.ts"}, &.{
            "<p>mark=passed</p>",
            "same: ",
        });
    }

    // Put back, it answers as it did. A build that takes long is said:
    // here npm runs a script of the project's.
    try dir.writeFile(.{ .sub_path = "src/grade_item.ts", .data = grade_item_source });
    const quick = try dir.readFileAlloc(arena, "package.json", 1 << 20);
    const slow = try replace_one(arena, quick, "\"private\": true,", "\"private\": true,\n" ++
        "  \"scripts\": { \"postinstall\": \"sleep 2\" },");
    try dir.writeFile(.{ .sub_path = "package.json", .data = slow });
    const replay = try shell.exec_raw("{cli} replay grade.json", .{ .cli = cli_exe });
    try replay_expect(replay, 0, &.{
        "note: building the project first, to replay your source as it is now\n",
        "same: the answer is the recorded one",
    }, &.{});

    // What NODE_OPTIONS holds, a debugger's flag most often, reaches the
    // process that runs the handlers, and none of the build's.
    try dir.writeFile(.{ .sub_path = "said.cjs", .data = "if (require(" ++
        "'node:worker_threads').isMainThread) require('node:fs')" ++
        ".appendFileSync('said.txt', process.argv[1] + '\\n');\n" });
    try shell.env.put("NODE_OPTIONS", "--require ./said.cjs");
    defer _ = shell.env.remove("NODE_OPTIONS");

    const debugged = try shell.exec_raw("{cli} replay grade.json", .{ .cli = cli_exe });
    try replay_expect(debugged, 0, &.{"same: the answer is the recorded one"}, &.{});
    const said = try dir.readFileAlloc(arena, "said.txt", 1 << 20);
    try std.testing.expect(std.mem.count(u8, said, "\n") > 0);
    try std.testing.expectEqual(
        std.mem.count(u8, said, "\n"),
        std.mem.count(u8, said, "tigerweb-replay"),
    );
}

/// What a file is, by what is in it and not by its name; what is neither
/// a record nor a text, or is another version's, is refused.
fn contents_expect(
    shell: *Shell,
    dir: std.fs.Dir,
    grade_text: []const u8,
    grade_hex: []const u8,
) !void {
    const arena = shell.arena.allocator();
    try dir.writeFile(.{ .sub_path = "grade.failures", .data = grade_text });
    const text = try shell.exec_raw("{cli} replay grade.failures", .{ .cli = cli_exe });
    try replay_expect(text, 0, &.{"same: the answer is the recorded one"}, &.{});

    const exported = try shell.exec_raw("{cli} failures --export=record.json {reference}", .{
        .cli = cli_exe,
        .reference = grade_hex,
    });
    try std.testing.expectEqual(@as(u8, 0), exported.term.Exited);
    const record = try shell.exec_raw("{cli} replay record.json", .{ .cli = cli_exe });
    try replay_expect(record, 0, &.{"same: the answer is the recorded one"}, &.{});

    // The record's format, a version on.
    const bytes = try dir.readFileAlloc(arena, "record.json", 1 << 22);
    const version_at = @offsetOf(failure_record.FileHeader, "format_version");
    std.mem.writeInt(u32, bytes[version_at..][0..4], failure_record.format_version + 1, .little);
    try dir.writeFile(.{ .sub_path = "newer.record", .data = bytes });
    const newer = try shell.exec_raw("{cli} replay newer.record", .{ .cli = cli_exe });
    try replay_expect(newer, 2, &.{"newer.record: a failure record of format 5, and this build " ++
        "reads 4\n"}, &.{});

    for ([_][]const u8{ "", "grade: 80\n" }) |data| {
        try dir.writeFile(.{ .sub_path = "neither.json", .data = data });
        const neither = try shell.exec_raw("{cli} replay neither.json", .{ .cli = cli_exe });
        try replay_expect(neither, 2, &.{"neither.json: neither a failure record nor a CALL " ++
            "as text\n"}, &.{});
    }
}

/// `replay <folder>`: every text in it, in the order of their names, and
/// what each comes to; the exit says whether any differs.
fn folder_expect(
    shell: *Shell,
    dir: std.fs.Dir,
    grade_text: []const u8,
    grade_shown: []const u8,
) !void {
    const arena = shell.arena.allocator();
    try dir.makeDir("kept");
    const none = try shell.exec_raw("{cli} replay kept", .{ .cli = cli_exe });
    try replay_expect(none, 2, &.{"error[texts_missing]: kept holds no CALL as text\n"}, &.{});

    try dir.writeFile(.{ .sub_path = "kept/b.json", .data = grade_text });
    try dir.writeFile(.{ .sub_path = "kept/a.json", .data = grade_text });
    try dir.writeFile(.{ .sub_path = "kept/c.json", .data = grade_shown });
    try dir.writeFile(.{ .sub_path = "kept/README.md", .data = "What each one is.\n" });
    const same = try shell.exec_raw("{cli} replay kept", .{ .cli = cli_exe });
    try replay_expect(same, 0, &.{"left out: README.md: not a CALL as text\n" ++
        "same: a.json\n" ++
        "same: b.json\n" ++
        "answered: c.json: it holds no answer to compare with\n" ++
        "ran 3: 2 same, 0 different, 1 with no answer to compare; refused 0; left out 1\n"}, &.{});

    // One that cannot be read is no test that passed.
    try dir.writeFile(.{ .sub_path = "kept/d.json", .data = "" });
    const refused = try shell.exec_raw("{cli} replay kept", .{ .cli = cli_exe });
    try replay_expect(refused, 2, &.{
        "refused: d.json: not JSON",
        "refused 1; left out 1\n",
    }, &.{});

    const edited = try replace_one(arena, grade_text, "{\"score\":80}", "{\"score\":10}");
    try dir.writeFile(.{ .sub_path = "kept/b.json", .data = edited });
    const throws = try replace_one(
        arena,
        grade_shown,
        "{\"score\":80}",
        "{\"score\":80,\"mode\":\"throw\"}",
    );
    try dir.writeFile(.{ .sub_path = "kept/c.json", .data = throws });
    const different = try shell.exec_raw("{cli} replay kept", .{ .cli = cli_exe });
    try replay_expect(different, 1, &.{
        "same: a.json\ndifferent: b.json\n  the handlers are the ones recorded",
        "\"low\"",
        "different: c.json\n  it holds no answer, and the handlers refused it:\n",
        "grade_item: told to throw",
        "ran 3: 1 same, 2 different, 0 with no answer to compare; refused 1; left out 1\n",
        "tiger-web replay kept/<name>\n",
    }, &.{});

    const called = try shell.exec_raw("{cli} replay --all kept", .{ .cli = cli_exe });
    try replay_expect(called, 2, &.{
        "error[text_alone]: kept is a folder: every text in it is run\n",
    }, &.{});
    // A folder that is a server's data holds a record, and no texts.
    const data = try shell.exec_raw("{cli} replay ./", .{ .cli = cli_exe });
    try replay_expect(data, 2, &.{"a server's data is named with --data=./"}, &.{});
}

/// A text with its recorded answer taken out, as a developer deletes it.
fn answer_out(arena: std.mem.Allocator, text: []const u8) ![]const u8 {
    const start = std.mem.indexOf(u8, text, ",\n  \"answer\": {").?;
    const end = std.mem.indexOfPos(u8, text, start, "\n  }").? + "\n  }".len;
    return std.mem.concat(arena, u8, &.{ text[0..start], text[end..] });
}

/// The first trip of the operation the worker named, as text: no
/// request, no visitor; run again, its recorded answer. With a visitor
/// it is refused: one operation has two roles, told apart by the
/// visitor, and a submitted_prefetch is the one with none.
fn submitted_expect(shell: *Shell, dir: std.fs.Dir, reference: u128) !void {
    const arena = shell.arena.allocator();
    try shell.exec("{cli} failures --export-text=stamped.json --call=1 {reference}", .{
        .cli = cli_exe,
        .reference = try shell.fmt("{x:0>32}", .{reference}),
    });
    const text = try dir.readFileAlloc(arena, "stamped.json", 1 << 20);
    for ([_][]const u8{
        "\"kind\": \"submitted_prefetch\"",
        "\"operation\": \"item_stamped\"",
        "\"id\": \"" ++ item_id ++ "\"",
        "\"visitor\": null",
        "\"user\": null",
    }) |expected| try text_expect(text, expected);
    try std.testing.expect(std.mem.indexOf(u8, text, "\"route\"") == null);

    const replay = try shell.exec_raw("{cli} replay stamped.json", .{ .cli = cli_exe });
    try replay_expect(replay, 0, &.{ "call function     submitted_prefetch", "same: " }, &.{});

    const visitor = "\"visitor\": \"" ++ item_id ++ "\"";
    const edited = try replace_one(arena, text, "\"visitor\": null", visitor);
    try dir.writeFile(.{ .sub_path = "stamped_visitor.json", .data = edited });
    const refused = try shell.exec_raw("{cli} replay stamped_visitor.json", .{ .cli = cli_exe });
    try replay_expect(refused, 2, &.{
        "context.visitor: a submitted_prefetch is of an action the server submits",
    }, &.{"--- the handlers' output ---"});
}

/// Each refusal: exit 2, the field and the reason said, nothing run.
fn refusals_expect(
    shell: *Shell,
    dir: std.fs.Dir,
    grade_text: []const u8,
    grade_hex: []const u8,
) !void {
    const arena = shell.arena.allocator();
    // Past the highest limit a project can set (`http.body_max_ceiling`),
    // so past this one's, whatever its `.tigerweb` says (a project with a
    // worker is sized for `protocol.worker_failure_body_max`).
    const body_long = try std.mem.concat(arena, u8, &.{
        "\"body_text\": \"",
        "x" ** (http.body_max_ceiling + 1),
        "\"",
    });
    comptime assert(http.body_max_ceiling + 1 == 65_536); // The 65536 the case expects.
    // The request's visitor, 32 hex digits: written null, the operation
    // would be a submitted one's, and no worker names it.
    const visitor_start = std.mem.indexOf(u8, grade_text, "\"visitor\": \"").?;
    const visitor_field = grade_text[visitor_start..][0 .. "\"visitor\": \"".len + 32 + 1];
    assert(visitor_field[visitor_field.len - 1] == '"');
    const cases = [_]struct { []const u8, []const u8, []const u8 }{
        .{
            "\"operation\": \"grade_item\"",
            "\"operation\": \"grade_items\"",
            "operation: \"grade_items\": no action of this build has that name",
        },
        .{
            "\"operation\": \"grade_item\"",
            "\"operation\": \"stamp_item\"",
            "operation: .stamp_item is a worker: its function runs in a worker process",
        },
        .{
            visitor_field,
            "\"visitor\": null",
            "context.visitor: .grade_item is a request's action, and a request has a visitor",
        },
        .{ "\"kind\": \"handle_render\"", "\"kind\": \"handle\"", "kind: \"handle\": one of" },
        .{ "\"request_id\"", "\"extra\": 1, \"request_id\"", "extra: not a field of this CALL" },
        .{ "\"body\": {\"score\":80}", body_long, "body: 65536 bytes; the most is" },
        .{ "\"seed\": \"", "\"seed\": \"0", "context.seed: 64 hex digits" },
        .{ "\"method\": \"POST\"", "\"method\": \"post\"", "route.method: \"post\"" },
        .{ "\"tiger_web_call\": 5,", "\"tiger_web_call\": 5", "not JSON, at line 3" },
        .{ "\"tiger_web_call\": 5,", "\"tiger_web_call\": 6,", "tiger_web_call: this build reads" },
        .{
            "\"call\": null",
            "\"call\": {\"page\": \"" ++ "0" ** 32 ++ "\", \"order\": 1}",
            "context.call.page: zeros",
        },
    };
    for (cases, 0..) |case, index| {
        const edited = try replace_one(arena, grade_text, case[0], case[1]);
        const name = try shell.fmt("refused_{d}.json", .{index});
        try dir.writeFile(.{ .sub_path = name, .data = edited });
        const replay = try shell.exec_raw("{cli} replay {name}", .{ .cli = cli_exe, .name = name });
        try replay_expect(replay, 2, &.{case[2]}, &.{"--- the handlers' output ---"});
    }
    // A text is one CALL: no reference, no --call.
    const called = try shell.exec_raw("{cli} replay --call=1 grade.json", .{ .cli = cli_exe });
    try replay_expect(called, 2, &.{"error[text_alone]: grade.json is one CALL, as text\n"}, &.{});
    // An export does not write over a file.
    const again = try shell.exec_raw("{cli} failures --export-text=grade.json {ref}", .{
        .cli = cli_exe,
        .ref = grade_hex,
    });
    try std.testing.expectEqual(@as(u8, 1), again.term.Exited);
    try std.testing.expect(std.mem.startsWith(
        u8,
        again.stderr,
        "error[export_exists]: grade.json is there already\n  = saved: nothing was written\n",
    ));
    // Nor does it make a folder.
    const none = try shell.exec_raw("{cli} failures --export-text=none/grade.json {ref}", .{
        .cli = cli_exe,
        .ref = grade_hex,
    });
    try std.testing.expectEqual(@as(u8, 1), none.term.Exited);
    try std.testing.expectEqualStrings("error[export_folder]: the folder none is not there\n" ++
        "  = saved: nothing was written\n" ++
        "  = why: grade.json would be in it, and an export makes no folder\n" ++
        "  = help: make it first: `mkdir -p none`\n", none.stderr);
}

/// Every CALL the session recorded, written as text: each export checks
/// that its text encodes back to the CALL's bytes, and would stop there.
/// At least one of each kind of CALL.
fn session_export_all(shell: *Shell, project: []const u8) !void {
    const path = try shell.fmt("{s}/tiger_web.db.failures", .{project});
    const file = try std.fs.cwd().openFile(path, .{});
    defer file.close();

    const source: failure_record.Target = .{ .file = file.handle };
    const slot_count = failure_record.file_header_read(source).?.slot_count;
    var kinds = std.StringHashMap(u32).init(shell.arena.allocator());
    var exported: u32 = 0;
    var header: failure_record.SlotHeader = undefined;
    for (0..slot_count) |index| {
        const read = failure_record.slot_header_read(source, slot_count, @intCast(index), &header);
        if (read != .valid) continue;
        if (header.slot_kind == @intFromEnum(failure_record.SlotKind.worker_run)) continue;
        if (header.call_len == 0) continue;
        const name = try shell.fmt("session_{d}.json", .{index});
        const result = try shell.exec_raw("{cli} failures --export-text={name} --call={call} " ++
            "{reference}", .{
            .cli = cli_exe,
            .name = name,
            .call = try shell.fmt("{d}", .{header.call_number}),
            .reference = try shell.fmt("{x:0>32}", .{header.reference}),
        });
        if (result.term != .Exited or result.term.Exited != 0) {
            std.debug.print("export of {x:0>32} CALL {d}: {}\n{s}\n", .{
                header.reference,
                header.call_number,
                result.term,
                result.stderr,
            });
            return error.TestUnexpectedResult;
        }
        const text_path = try shell.fmt("{s}/{s}", .{ project, name });
        const text = try std.fs.cwd().readFileAlloc(shell.arena.allocator(), text_path, 1 << 22);
        const kind_start = std.mem.indexOf(u8, text, "\"kind\": \"").? + "\"kind\": \"".len;
        const kind_end = std.mem.indexOfScalarPos(u8, text, kind_start, '"').?;
        const entry = try kinds.getOrPutValue(text[kind_start..kind_end], 0);
        entry.value_ptr.* += 1;
        exported += 1;
    }
    try std.testing.expect(exported >= 6);
    for ([_][]const u8{ "route_prefetch", "handle_render", "submitted_prefetch" }) |kind| {
        try std.testing.expect((kinds.get(kind) orelse 0) > 0);
    }
}

/// Until `operation`, submitted for a worker's run, is recorded answered.
fn submitted_wait(shell: *Shell, project: []const u8, operation: u16) !void {
    for (0..1200) |_| {
        if (project_tests.record_newest(shell, project, operation, .submitted, true)) |_| {
            return;
        } else |_| {}
        std.time.sleep(100 * std.time.ns_per_ms);
    }
    return error.SubmittedNeverRecorded;
}

fn replace_one(
    arena: std.mem.Allocator,
    text: []const u8,
    before: []const u8,
    after: []const u8,
) ![]const u8 {
    assert(std.mem.count(u8, text, before) == 1);
    return std.mem.replaceOwned(u8, arena, text, before, after);
}

fn text_expect(text: []const u8, expected: []const u8) !void {
    if (std.mem.indexOf(u8, text, expected) != null) return;
    std.debug.print("missing {s} in\n{s}\n", .{ expected, text });
    return error.TestUnexpectedResult;
}
