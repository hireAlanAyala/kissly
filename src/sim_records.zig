//! What a server left of the operations it ran, read back from its
//! files: the CALLs and their answers from its failure record, which
//! keeps every one (`--failures-calls`), and the entries of its log.
//!
//! Two read it: the comparison with production (`sim_production.zig`),
//! which holds the files of both servers to each other, and `tiger-web
//! check` (`check_run.zig`), which tells a developer what answered a
//! step and what the step wrote. So what a test is told is read from
//! what the server wrote, not from what the simulation did.

const std = @import("std");
const assert = std.debug.assert;
const failure_record = @import("framework/failure_record.zig");
const protocol = @import("framework/protocol.zig");
const revocations = @import("framework/revocations.zig");
const shm_process = @import("framework/shm_process.zig");
const wal_format = @import("framework/wal.zig");

const SlotHeader = failure_record.SlotHeader;

pub const Record = struct {
    header: *SlotHeader,
    call: []u8,
    answer: []u8,

    pub fn kind(record: *const Record) failure_record.SlotKind {
        return @enumFromInt(record.header.slot_kind);
    }

    /// What the answer's flag says; null when it has none: no answer
    /// came, or the CALL was a worker's.
    pub fn flag(record: *const Record) ?protocol.ResultFlag {
        if (record.answer.len < protocol.result_prefix_size) return null;
        return std.meta.intToEnum(
            protocol.ResultFlag,
            record.answer[protocol.result_prefix_size - 1],
        ) catch null;
    }

    /// The status of a handle's answer, and whether it is a refusal
    /// that keeps its writes (`keep: true`): the beginning of the layout
    /// beside `protocol.handle_result_status_offset`. Null for an answer
    /// that is not a handle's: a failure, or the first of two trips.
    pub fn handle_answer(record: *const Record) ?struct { status: []const u8, kept: bool } {
        if (record.flag() != .success) return null;
        const call = shm_process.call_parse(record.call).?;
        if (!std.mem.eql(u8, call.name, "handle_render")) return null;
        const payload = record.answer[protocol.result_prefix_size..];
        const status_len = std.mem.readInt(u16, payload[0..2], .big);
        const session: protocol.SessionByte = @enumFromInt(payload[2 + status_len]);
        const user_size: usize = if (session.names_user()) 16 else 0;
        return .{
            .status = payload[2..][0..status_len],
            .kept = payload[2 + status_len + 1 + user_size] == 1,
        };
    }
};

/// Reads the records of a server that runs, in the order they were
/// written, each once.
pub const Reader = struct {
    path: []const u8,
    slot_count: u32,
    /// The number of the next record.
    next: u64 = 0,
    /// Where a record's frames are read: 500 KiB, so one for the reader.
    frames: *[failure_record.frames_size]u8,

    /// Those written since the last read, of `arena`'s memory. The ring
    /// holds more than are written between two reads: one written over
    /// before it was read is an error, not a gap.
    pub fn read(reader: *Reader, arena: std.mem.Allocator) ![]const Record {
        const file = try std.fs.cwd().openFile(reader.path, .{});
        defer file.close();

        const source: failure_record.Target = .{ .file = file.handle };
        var records: std.ArrayListUnmanaged(Record) = .empty;
        for (0..reader.slot_count) |_| {
            const index: u32 = @intCast(reader.next % reader.slot_count);
            const header = try arena.create(SlotHeader);
            const count = reader.slot_count;
            const found = failure_record.slot_header_read(source, count, index, header);
            // The slot's record of a turn of the ring ago, or none yet.
            if (found != .valid or header.sequence < reader.next) return records.items;
            if (header.sequence != reader.next) return error.RecordsPastTheRing;
            const frames = reader.frames;
            const whole = failure_record.slot_frames_read(source, count, index, header, frames);
            if (!whole) return error.RecordTorn;
            const bytes = try arena.dupe(u8, frames[0 .. header.call_len + header.answer_len]);
            try records.append(arena, .{
                .header = header,
                .call = bytes[0..header.call_len],
                .answer = bytes[header.call_len..],
            });
            reader.next += 1;
        }
        return error.RecordsPastTheRing;
    }
};

/// The entries of a piece of a log, the root entry too.
pub const Entries = struct {
    bytes: []const u8,
    at: usize = 0,

    pub const Entry = struct {
        header: wal_format.EntryHeader,
        body: []const u8,
        /// The whole entry, header and body.
        bytes: []const u8,

        pub fn revocation(entry: *const Entry) ?revocations.Cutoff {
            return entry.header.revocation(entry.bytes);
        }
    };

    pub fn next(entries: *Entries) ?Entry {
        if (entries.at == entries.bytes.len) return null;
        const header_size = @sizeOf(wal_format.EntryHeader);
        const bytes = entries.bytes[entries.at..];
        const header = std.mem.bytesToValue(wal_format.EntryHeader, bytes[0..header_size]);
        assert(header.entry_len >= header_size);
        entries.at += header.entry_len;
        return .{
            .header = header,
            .body = bytes[header_size..header.entry_len],
            .bytes = bytes[0..header.entry_len],
        };
    }
};

/// The writes of an entry's body (`[sql_len: u16 BE][sql][param_count: u8]
/// [params]` each), one after the other.
pub const Writes = struct {
    body: []const u8,
    left: u8,
    pos: usize = 0,

    pub const Write = struct { sql: []const u8, params: []const u8, params_count: u8 };

    pub fn of(entry: *const Entries.Entry) Writes {
        return .{ .body = entry.body, .left = entry.header.write_count };
    }

    pub fn next(writes: *Writes) ?Write {
        if (writes.left == 0) return null;
        writes.left -= 1;
        const body = writes.body;
        const sql_len = std.mem.readInt(u16, body[writes.pos..][0..2], .big);
        const sql = body[writes.pos + 2 ..][0..sql_len];
        const params_at = writes.pos + 2 + sql_len + 1;
        const params_count = body[params_at - 1];
        // Pair: the server wrote the entry whole, and this reads it so.
        writes.pos = protocol.skip_params(body, params_at, params_count).?;
        return .{
            .sql = sql,
            .params = body[params_at..writes.pos],
            .params_count = params_count,
        };
    }
};
