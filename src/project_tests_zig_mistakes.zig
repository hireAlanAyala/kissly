//! Project tests: mistakes made in a project of Zig, each given to the real
//! build, whose error must be the one named, be the only one, and show what
//! to write in Zig. Their words are `build_diagnostic_zig.zig`'s, whose own
//! tests hold every other kind to them.

const std = @import("std");
const builtin = @import("builtin");
const build_said = @import("project_tests_mistakes.zig").build_said;
const diagnostic = @import("build_diagnostic.zig");
const Shell = @import("shell.zig");

const files = "src/files.zig";
const jobs = "src/jobs.zig";
const sweep = "src/sweep.zig";

/// `from` changed to `to`, where it is first, and what the error says.
pub const Mistake = struct {
    kind: diagnostic.Kind,
    path: []const u8 = jobs,
    from: []const u8,
    to: []const u8,
    says: []const u8,
};

/// `compile_compare_samples.zig` builds each two ways.
pub const mistakes = [_]Mistake{
    .{
        .kind = .function_not_exported,
        .from = "pub fn handle(",
        .to = "fn handle(",
        .says = "= help: write `pub fn handle(`\n",
    },
    .{
        .kind = .constant_not_a_function,
        .from = "// [render] .create_job\n",
        .to = "// [render] .create_job\nconst title = \"Jobs\";\n",
        .says = "= help: move `title` above the annotation",
    },
    .{
        .kind = .declaration_not_a_function,
        .from = "// [render] .create_job\n",
        .to = "// [render] .create_job\nvar shown: u32 = 0;\n",
        .says = "`pub fn name(`\n",
    },
    .{
        .kind = .request_phase_missing,
        .from = "// [render] .create_job\n",
        .to = "",
        .says = "= help: write the action's `// [render]` above a `pub fn` that does it\n",
    },
    .{
        .kind = .submitted_phase_missing,
        .from = "// [handle] .job_counted\n",
        .to = "",
        .says = "= help: write the action's `// [handle]` above a `pub fn` that does it\n",
    },
    .{
        .kind = .route_parameter_name_invalid,
        .from = "// match POST /jobs/:id\n",
        .to = "// match POST /jobs/:job-id\n",
        .says = "`params.get(\"order_id\")`",
    },
    .{
        .kind = .render_status_missing,
        .from = "        .text_missing => page.html(" ++
            "\"<p id=\\\"said\\\">A job needs text.</p>\", .{}),\n",
        .to = "",
        .says = "= help: add a branch for it, `.text_missing => ...,` in a `switch (ctx.status)`\n",
    },
    .{
        .kind = .status_not_literal,
        .from = "return .{ .status = .text_missing };",
        .to = "return .{ .status = missing };",
        .says = "`return .{ .status = .sold_out };`",
    },
    // Said at the word misspelt, with the place of the other.
    .{
        .kind = .render_status_missing,
        .from = "return .{ .status = .text_missing };",
        .to = "return .{ .status = .text_mising };",
        .says = "did you mean `text_missing`, as the render writes it at src/jobs.zig:",
    },
    // The person's own call, with what to add.
    .{
        .kind = .write_rows_unstated,
        .from = ".{ .rows = 1 }",
        .to = ".{}",
        .says = "`.{ .rows = .any }`",
    },
    .{
        .kind = .query_all_without_limit,
        .path = sweep,
        .from = " LIMIT 8",
        .to = "",
        .says = "LIMIT",
    },
    .{
        .kind = .write_replace,
        .from = "\"INSERT INTO jobs",
        .to = "\"INSERT OR REPLACE INTO jobs",
        .says = "ON CONFLICT",
    },
    .{
        .kind = .sql_values_count,
        .from = ".{ ctx.id, ctx.data.text },",
        .to = ".{ctx.id},",
        .says = "its SQL has 2 parameters and it gives 1 value",
    },
    .{
        .kind = .sql_clock_read,
        .path = sweep,
        .from = "swept = 0",
        .to = "swept < unixepoch()",
        .says = "`unixepoch` reads the clock",
    },
    .{
        .kind = .clock_read,
        .from = "    // The same request again",
        .to = "    if (std.time.timestamp() == 0) return .{ .status = .ok };\n" ++
            "    // The same request again",
        .says = "`ctx.now`",
    },
    .{
        .kind = .randomness_unseeded,
        .from = "    // The same request again",
        .to = "    if (std.crypto.random.int(u8) == 0) return .{ .status = .ok };\n" ++
            "    // The same request again",
        .says = "`ctx.random",
    },
    .{
        .kind = .worker_failed_missing,
        .from = "// timeout 10s\n// failed .job_failed\n",
        .to = "// timeout 10s\n",
        .says = "= why: a run that returns an error",
    },
    .{
        .kind = .worker_not_called,
        .from = "        t.worker.count_words(ctx.id, .{ .text = ctx.data.text });\n",
        .to = "        const worker = t.worker;\n        worker.count_words(ctx.id, .{});\n",
        .says = "`t.worker.charge_payment(ctx.id, data);`",
    },
    .{
        .kind = .action_not_called,
        .from = "    t.action.job_counted(ctx.id, .{ .words = words });\n",
        .to = "    t.action.job_counted(ctx.id, .{ .words = words });\n    const a = t.action;\n",
        .says = "`t.action.payment_done(ctx.id, data);`",
    },
    .{
        .kind = .sql_clock_read,
        .path = sweep,
        .from = "WHERE state = 'counted'",
        .to = "WHERE state < CURRENT_TIMESTAMP",
        .says = ", .{ctx.now}`",
    },
    .{
        .kind = .sql_randomness_drawn,
        .path = sweep,
        .from = "ORDER BY id",
        .to = "ORDER BY random()",
        .says = ".{ctx.random.int(\"code\", 1000000)}, .{})`",
    },
    // The compiler's words are under the help.
    .{
        .kind = .client_file_not_parsed,
        .path = files,
        .from = "const file = ctx.packs.file orelse return .{ .status = .not_a_pdf };",
        .to = "const file = ctx.packs.file orelse return .{ .status = .not_a_pdf }",
        .says = "Zig's compiler says: expected ';' after statement\n",
    },
};

test "zig project: each mistake is one error, and its help is in Zig" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const arena = shell.arena.allocator();
    const project = try tmp.dir.realpathAlloc(arena, ".");
    try shell.exec("cp -r src/testdata/zig_workers/. {project}", .{ .project = project });
    try tmp.dir.writeFile(.{ .sub_path = ".framework", .data = "version = 0.1.0\n" });

    var failed: u32 = 0;
    for (mistakes) |mistake| {
        const before = try tmp.dir.readFileAlloc(arena, mistake.path, 1 << 20);
        const from = std.mem.indexOf(u8, before, mistake.from) orelse {
            std.debug.print("not in {s}: {s}\n", .{ mistake.path, mistake.from });
            return error.TestUnexpectedResult;
        };
        try tmp.dir.writeFile(.{ .sub_path = mistake.path, .data = try std.mem.concat(
            arena,
            u8,
            &.{ before[0..from], mistake.to, before[from + mistake.from.len ..] },
        ) });
        const said = try build_said(shell, project);
        try tmp.dir.writeFile(.{ .sub_path = mistake.path, .data = before });

        const title = try shell.fmt("error[{s}]: ", .{@tagName(mistake.kind)});
        const one = std.mem.count(u8, said, "error[") == 1;
        if (one and std.mem.startsWith(u8, said, title) and
            std.mem.indexOf(u8, said, mistake.says) != null) continue;
        std.debug.print("{s}: {s}\nnot said by:\n{s}\n", .{ title, mistake.says, said });
        failed += 1;
    }
    try std.testing.expectEqual(0, failed);
}
