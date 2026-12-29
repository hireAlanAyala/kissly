//! The command that runs a site, as it is said to the person at the
//! terminal: by `create` and by `restore`. One that is pasted has to
//! work, so it is whole: the program by the name it was run by (on a
//! server there is no `kissly` in the PATH, only the project's own),
//! and the address we recommend, as a start has none of its own.

const std = @import("std");
const assert = std.debug.assert;

pub const StartCommand = struct {
    program: []const u8,
    data: []const u8,
    /// The project keeps files that people add, and starts with a bucket.
    packs: bool,
    /// And deletes some (`pack.delete`): its start says how long their
    /// bytes are kept.
    deletes: bool,
    /// Beside the site it is a copy of: another port, and never its bucket.
    trial: bool = false,

    pub fn init(data: []const u8, packs: bool, deletes: bool) StartCommand {
        assert(data.len > 0);
        if (deletes) assert(packs);
        return .{
            .program = if (std.os.argv.len == 0) "server" else std.mem.span(std.os.argv[0]),
            .data = data,
            .packs = packs,
            .deletes = deletes,
        };
    }

    pub fn format(
        command: StartCommand,
        comptime fmt: []const u8,
        options: std.fmt.FormatOptions,
        writer: anytype,
    ) !void {
        _ = fmt;
        _ = options;
        try word_write(writer, command.program);
        try writer.writeAll(if (command.trial)
            " start --address=127.0.0.1 --port=3001 --data="
        else
            " start --address=127.0.0.1 --port=3000 --data=");
        try word_write(writer, command.data);
        // Which bucket is not known here: pasted as it is, the start says
        // what the address has to be.
        if (command.packs) try writer.writeAll(if (command.trial)
            " '--pack=https://<endpoint>/<a bucket of the trial's own>'"
        else
            " '--pack=https://<endpoint>/<bucket>'");
        // How much may be added in an hour: the recommended numbers, there
        // to be read and changed (`pack_start.hour_limits_read`).
        if (command.packs) try writer.writeAll(" --pack-hour-site=1GiB " ++
            "--pack-hour-person=256MiB --pack-hour-strangers=512MiB");
        // Nor how old a backup the owner would put back: there is no
        // number that is right for everybody (`pack_start.delete_days_read`).
        if (command.deletes) try writer.writeAll(" '--pack-delete-days=<days>'");
    }
};

/// The last words of `create` and of `restore`: how the site is run. The
/// command is a line of its own, the last.
pub fn after_write(
    writer: anytype,
    folder: []const u8,
    key: enum { new, kept, trial },
    packs: bool,
    deletes: bool,
) !void {
    if (packs) try writer.writeAll("The files that people add are kept in a bucket, whose key " ++
        "is PACK_KEY_ID and PACK_SECRET in the environment.\n" ++
        "How much may be added in an hour is yours to say, for it is your bill: by everyone " ++
        "together (--pack-hour-site), by one person (--pack-hour-person), and by everyone " ++
        "who is not signed in together (--pack-hour-strangers; where nobody signs in, the " ++
        "same as the site's). The command has the recommended ones.\n");
    if (deletes) try writer.writeAll("The bytes of a file that an action deleted stay in the " ++
        "bucket for the days you say, so that a backup put back still finds its files: give " ++
        "at least the age of the oldest backup you would put back, as 30.\n");
    try writer.writeAll(switch (key) {
        .new => "To run the site on it, in the project's folder, with a key of 32 bytes in " ++
            "SECRET_KEY (once: `openssl rand -hex 16` makes one, to keep):\n",
        .kept => "To run the site on it, in the project's folder, with the site's key in " ++
            "SECRET_KEY (with another, everyone is signed out):\n",
        .trial => "To look at the trial, in the project's folder, with the site's key in " ++
            "SECRET_KEY (with another, nobody is signed in on it), on a port and with " ++
            "everything else of its own:\n",
    });
    var command = StartCommand.init(folder, packs, deletes);
    command.trial = key == .trial;
    try writer.print("  {}\n", .{command});
}

/// `text` as one word of a shell's.
fn word_write(writer: anytype, text: []const u8) !void {
    const plain = for (text) |byte| switch (byte) {
        'a'...'z', 'A'...'Z', '0'...'9', '/', '.', '-', '_', '+', ',', ':', '@', '%' => {},
        else => break false,
    } else text.len > 0;
    if (plain) return writer.writeAll(text);
    try writer.writeByte('\'');
    for (text) |byte| {
        if (byte == '\'') try writer.writeAll("'\\''") else try writer.writeByte(byte);
    }
    try writer.writeByte('\'');
}

test "start command: it is whole, and a folder with a space in its name is one word" {
    const words = "./framework/bin/server start --address=127.0.0.1 --port=3000 --data=/srv/shop";
    var command: StartCommand = .{
        .program = "./framework/bin/server",
        .data = "/srv/shop",
        .packs = false,
        .deletes = false,
    };
    try std.testing.expectFmt(words, "{}", .{command});
    command = .{
        .program = "kissly",
        .data = "/srv/my shop's",
        .packs = false,
        .deletes = false,
    };
    try std.testing.expectFmt(
        "kissly start --address=127.0.0.1 --port=3000 --data='/srv/my shop'\\''s'",
        "{}",
        .{command},
    );
    command = .{ .program = "kissly", .data = "/srv/shop", .packs = true, .deletes = false };
    try std.testing.expectFmt(
        "kissly start --address=127.0.0.1 --port=3000 --data=/srv/shop " ++
            "'--pack=https://<endpoint>/<bucket>' --pack-hour-site=1GiB " ++
            "--pack-hour-person=256MiB --pack-hour-strangers=512MiB",
        "{}",
        .{command},
    );
    command.deletes = true;
    try std.testing.expectFmt(
        "kissly start --address=127.0.0.1 --port=3000 --data=/srv/shop " ++
            "'--pack=https://<endpoint>/<bucket>' --pack-hour-site=1GiB " ++
            "--pack-hour-person=256MiB --pack-hour-strangers=512MiB " ++
            "'--pack-delete-days=<days>'",
        "{}",
        .{command},
    );
}
