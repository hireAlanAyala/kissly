//! A worker's own code as `kissly check` runs it (`src/worker_run.zig`):
//! the stand-in's lines in, the run's lines out, over two pipes and the
//! test app's workers.

const std = @import("std");
const testing = std.testing;
const adapter = @import("adapter");

const bytes = @import("bytes.zig");
const Bytes = bytes.Bytes;

const Runner = adapter.worker.RunnerType(@import("actions").actions);

/// Give `commands` to the runner, and return every line it said.
fn said(commands: []const u8, out: []u8) ![]const u8 {
    const input = try std.posix.pipe();
    const output = try std.posix.pipe();
    const lines: std.fs.File = .{ .handle = output[0] };
    defer lines.close();

    {
        const writer: std.fs.File = .{ .handle = input[1] };
        defer writer.close();

        try writer.writeAll(commands);
    }
    {
        const reader: std.fs.File = .{ .handle = input[0] };
        defer reader.close();

        const answers: std.fs.File = .{ .handle = output[1] };
        defer answers.close();

        try adapter.worker_run.serve(Runner, reader, answers);
    }
    try testing.expect(adapter.memory.untouched());
    return out[0..try lines.readAll(out)];
}

fn answer_rows(buffer: []u8, rows: []const u8) ![]const u8 {
    return std.fmt.bufPrint(buffer, "{{\"answer\":{{\"ok\":true,\"rows\":\"{}\"}}}}\n", .{
        std.fmt.fmtSliceHexLower(rows),
    });
}

const run_count = "{\"run\":{\"worker\":\"count_words\",\"id\":\"" ++ bytes.id_text ++
    "\",\"data\":\"{\\\"text\\\":\\\"a b  c\\\"}\",\"now\":5,\"timeout\":30000}}\n";

test "worker-run: a run's queries are lines, and its end names its action" {
    var job: Bytes = .{};
    job.rows(&.{ "text", "tries" }, 1);
    job.cell(.{ .text = "kept" });
    job.cell(.{ .integer = 1 });
    var others: Bytes = .{};
    others.rows(&.{"id"}, 0);

    var commands: [4096]u8 = undefined;
    var stream = std.io.fixedBufferStream(&commands);
    var line: [1024]u8 = undefined;
    try stream.writer().writeAll(run_count);
    // A line that is for no query is passed over.
    try stream.writer().writeAll("{\"quiet\":{\"question\":1,\"activity\":0}}\n");
    try stream.writer().writeAll(try answer_rows(&line, job.slice()));
    try stream.writer().writeAll(try answer_rows(&line, others.slice()));

    var out: [4096]u8 = undefined;
    const lines = try said(stream.getWritten(), &out);
    var each = std.mem.splitScalar(u8, lines, '\n');
    try testing.expectEqualStrings("{\"ready\":true}", each.next().?);
    // The id is bound as text, as the server is sent it.
    try testing.expectEqualStrings("{\"query\":{\"mode\":\"query\",\"sql\":" ++
        "\"SELECT text, tries FROM jobs WHERE id = ?1\",\"count\":1,\"params\":\"" ++
        id_bound ++ "\"}}", each.next().?);
    const second = each.next().?;
    try testing.expect(std.mem.startsWith(u8, second, "{\"query\":{\"mode\":\"queryAll\"," ++
        "\"sql\":\"SELECT id FROM jobs WHERE state = 'counting' AND id <> ?1 LIMIT 3\"," ++
        "\"count\":1,\"params\":\"" ++ id_bound ++ "\"}}"));
    try testing.expectEqualStrings("{\"end\":{\"kind\":\"named\",\"action\":\"job_counted\"," ++
        "\"data\":\"{\\\"words\\\":3,\\\"beside\\\":0}\"}}", each.next().?);
    try testing.expectEqualStrings("{\"settled\":true}", each.next().?);
    try testing.expectEqualStrings("", each.next().?);
    try testing.expectEqual(null, each.next());
}

/// `bytes.id_text` as a parameter: its type, its length, its bytes.
const id_bound = "030020" ++ std.fmt.bytesToHex(bytes.id_text.*, .lower);

test "worker-run: a query refused fails the run in the database's words, and the next runs" {
    var commands: [4096]u8 = undefined;
    var stream = std.io.fixedBufferStream(&commands);
    try stream.writer().writeAll(run_count);
    try stream.writer().writeAll("{\"answer\":{\"ok\":false,\"text\":\"no such table: jobs\"}}\n");
    try stream.writer().writeAll(run_count);
    try stream.writer().writeAll("{\"abort\":true}\n");

    var out: [4096]u8 = undefined;
    const lines = try said(stream.getWritten(), &out);
    try testing.expect(std.mem.indexOf(u8, lines, "{\"end\":{\"kind\":\"threw\",\"text\":" ++
        "\"db.query: no such table: jobs: SELECT text, tries FROM jobs WHERE id = ?1\"}}\n" ++
        "{\"settled\":true}\n{\"query\":") != null);
    // Stopped while its query waited.
    try testing.expect(std.mem.endsWith(u8, lines, "{\"end\":{\"kind\":\"threw\",\"text\":" ++
        "\"the run has ended: `kissly check` stopped it\"}}\n{\"settled\":true}\n"));
}

test "worker-run: a file is not given, and the run is told so" {
    const run_shrink = "{\"run\":{\"worker\":\"shrink_file\",\"id\":\"" ++ bytes.id_text ++
        "\",\"data\":\"{\\\"file\\\":\\\"/engine-pack/p0123456789ab-" ++ "0" ** 32 ++
        "-00000010-" ++ "1" ** 32 ++ ".txt\\\"}\",\"now\":5,\"timeout\":30000}}\n";
    var out: [4096]u8 = undefined;
    const lines = try said(run_shrink, &out);
    try testing.expect(std.mem.startsWith(u8, lines, "{\"ready\":true}\n{\"file\":\"unpack\"}\n" ++
        "{\"end\":{\"kind\":\"threw\",\"text\":\"t.unpack: `kissly check` gives a worker's own " ++
        "code no file: this run is not one of a server's\"}}\n"));
}
