//! Unpacks an `.xz` file as it is read, in memory of a fixed size.
//!
//! From the standard library's `std.compress.xz` and `std.compress.lzma2`
//! (zig 0.14.1), with one thing changed: those keep a whole block until
//! its end, and the compiler's archive is one block of 308 MiB, in a list
//! that doubles. Unpacking it took 750 MB, and a machine with 1 GB of
//! memory killed the first `tiger-web build` there, with not a word
//! (found on a rented one, 2026-12-28). What a block can refer back to is
//! its dictionary, 64 MiB for that archive, so that is all that is kept
//! here: the bytes go on to the reader a chunk at a time, from a window
//! that is written round and round. The decoding itself is the standard
//! library's (`lzma.decode.DecoderState`, which takes any window).
//!
//! Left out of the original:
//! - The index and the footer, read after the last block: they serve
//!   those who read from the middle. The one archive this unpacks has its
//!   whole file's SHA-256 checked before (`toolchain.zig`).
//! - Checks other than CRC-64, which `xz` writes unless told otherwise.

const std = @import("std");
const stdx = @import("stdx");
const assert = std.debug.assert;
const lzma = std.compress.lzma;
const Crc32 = std.hash.Crc32;
const Crc64 = std.hash.crc.Crc64Xz;
const DecoderState = lzma.decode.DecoderState;
const RangeDecoder = lzma.decode.rangecoder.RangeDecoder;

/// The largest dictionary taken, and so the most memory this needs: 64 MiB,
/// what the compiler's archives are packed with (`xz -9`). A larger one is
/// refused: it would need as much here, on the smallest machine.
pub const dictionary_size_max = 64 * 1024 * 1024;

/// The most bytes one chunk of LZMA2 unpacks to, by its format: 21 bits.
const chunk_size_max = 2 * 1024 * 1024;

const Error = error{ CorruptInput, WrongChecksum, Unsupported, EndOfStream, Overflow };

/// The last bytes that came out, which the next ones are copied from.
/// `len` counts all of them since the dictionary was reset.
const Window = struct {
    buffer: []u8,
    dictionary_size: usize,
    /// Where the next byte is written.
    cursor: usize,
    len: usize,

    pub fn lastOr(window: *const Window, default: u8) u8 {
        if (window.len == 0) return default;
        return window.buffer[window.index_back(1)];
    }

    pub fn lastN(window: *const Window, distance: usize) !u8 {
        if (distance > window.dictionary_size or distance > window.len) return error.CorruptInput;
        return window.buffer[window.index_back(distance)];
    }

    /// The allocator and the writer are the interface's (`DecoderState`):
    /// this window grows by nothing and writes to no one.
    pub fn appendLiteral(window: *Window, _: std.mem.Allocator, byte: u8, _: void) !void {
        window.append(byte);
    }

    pub fn appendLz(
        window: *Window,
        _: std.mem.Allocator,
        len: usize,
        distance: usize,
        _: void,
    ) !void {
        if (distance > window.dictionary_size or distance > window.len) return error.CorruptInput;
        var source = window.index_back(distance);
        // One at a time: what is copied may begin in what is written.
        for (0..len) |_| {
            window.append(window.buffer[source]);
            source += 1;
            if (source == window.buffer.len) source = 0;
        }
    }

    fn append(window: *Window, byte: u8) void {
        window.buffer[window.cursor] = byte;
        window.cursor += 1;
        if (window.cursor == window.buffer.len) window.cursor = 0;
        window.len += 1;
    }

    fn index_back(window: *const Window, distance: usize) usize {
        assert(distance > 0);
        assert(distance <= window.buffer.len);
        if (distance <= window.cursor) return window.cursor - distance;
        return window.cursor + window.buffer.len - distance;
    }
};

/// Unpacks what `Source`, a reader, gives. `reader()` gives the bytes.
pub fn XzStreamType(comptime Source: type) type {
    return struct {
        const XzStream = @This();
        const ReadError = Source.Error || Error || std.mem.Allocator.Error;
        pub const Reader = std.io.Reader(*XzStream, ReadError, read);

        const Counting = std.io.CountingReader(Source);

        allocator: std.mem.Allocator,
        /// Counts from the stream's start, whose header is 12 bytes: a
        /// block's parts are padded to a multiple of 4.
        source: Counting,
        state: DecoderState,
        /// Empty until the first block says the size of its dictionary.
        window: Window,
        /// Unpacked and not yet read, the last bytes of the window.
        unread: usize,
        stage: enum { block_header, chunks, end },
        /// Of the block's unpacked bytes, which its end is checked with.
        checksum: Crc64,
        /// The first chunk of a block resets the dictionary, and the first
        /// that is compressed brings its properties.
        dictionary_needed: bool,
        properties_needed: bool,

        pub fn init(allocator: std.mem.Allocator, source: Source) !XzStream {
            var stream = XzStream{
                .allocator = allocator,
                .source = std.io.countingReader(source),
                .state = try DecoderState.init(allocator, .{ .lc = 0, .lp = 0, .pb = 0 }, null),
                .window = .{ .buffer = &.{}, .dictionary_size = 0, .cursor = 0, .len = 0 },
                .unread = 0,
                .stage = .block_header,
                .checksum = Crc64.init(),
                .dictionary_needed = true,
                .properties_needed = true,
            };
            errdefer stream.deinit();

            const header = try stream.source.reader().readBytesNoEof(12);
            if (!std.mem.eql(u8, header[0..6], "\xFD7zXZ\x00")) return error.CorruptInput;
            if (Crc32.hash(header[6..8]) != std.mem.readInt(u32, header[8..12], .little)) {
                return error.WrongChecksum;
            }
            const check_crc64 = 0x04;
            if (header[6] != 0) return error.CorruptInput;
            if (header[7] != check_crc64) return error.Unsupported;
            return stream;
        }

        pub fn deinit(stream: *XzStream) void {
            stream.state.deinit(stream.allocator);
            stream.allocator.free(stream.window.buffer);
            stream.* = undefined;
        }

        pub fn reader(stream: *XzStream) Reader {
            return .{ .context = stream };
        }

        /// 0 at the end of the last block, and only then.
        fn read(stream: *XzStream, output: []u8) ReadError!usize {
            if (output.len == 0) return 0;
            // Each turn takes a chunk or a header from the source, or ends.
            while (stream.unread == 0) {
                switch (stream.stage) {
                    .block_header => try stream.block_header_read(),
                    .chunks => try stream.chunk_read(),
                    .end => return 0,
                }
            }
            const window = &stream.window;
            const start = window.index_back(stream.unread);
            const contiguous = @min(stream.unread, window.buffer.len - start);
            const count = @min(contiguous, output.len);
            assert(count > 0);
            stdx.copy_disjoint(
                .inexact,
                u8,
                output[0..count],
                window.buffer[start..][0..count],
            );
            stream.checksum.update(output[0..count]);
            stream.unread -= count;
            return count;
        }

        fn block_header_read(stream: *XzStream) ReadError!void {
            assert(stream.unread == 0);
            var header: [1024]u8 = undefined;
            const source = stream.source.reader();
            header[0] = try source.readByte();
            // The index begins with 0 where a block has its header's size.
            if (header[0] == 0) {
                // No block at all is no archive of anyone's.
                if (stream.window.buffer.len == 0) return error.CorruptInput;
                stream.stage = .end;
                return;
            }
            const size = @as(usize, header[0]) * 4;
            try source.readNoEof(header[1..size]);
            const checksum = try source.readInt(u32, .little);
            if (Crc32.hash(header[0..size]) != checksum) return error.WrongChecksum;

            var fields = std.io.fixedBufferStream(header[1..size]);
            const flags = try fields.reader().readByte();
            // One filter, LZMA2, and no other: `xz` as it is without options.
            if (flags & 0x3F != 0) return error.Unsupported;
            // The packed size and the unpacked: the block's end is checked
            // by its checksum.
            if (flags & 0x40 != 0) _ = try std.leb.readUleb128(u64, fields.reader());
            if (flags & 0x80 != 0) _ = try std.leb.readUleb128(u64, fields.reader());
            const filter_lzma2 = 0x21;
            if (try std.leb.readUleb128(u64, fields.reader()) != filter_lzma2) {
                return error.Unsupported;
            }
            if (try std.leb.readUleb128(u64, fields.reader()) != 1) return error.CorruptInput;
            const dictionary_size = try dictionary_size_of(try fields.reader().readByte());
            if (dictionary_size > dictionary_size_max) return error.Unsupported;

            // A chunk is unpacked whole before any of it is read.
            const window_size = @max(dictionary_size, chunk_size_max);
            if (stream.window.buffer.len < window_size) {
                stream.allocator.free(stream.window.buffer);
                stream.window.buffer = &.{};
                stream.window.buffer = try stream.allocator.alloc(u8, window_size);
            }
            stream.window.dictionary_size = dictionary_size;
            stream.window.cursor = 0;
            stream.window.len = 0;
            stream.checksum = Crc64.init();
            stream.dictionary_needed = true;
            stream.properties_needed = true;
            stream.stage = .chunks;
        }

        fn block_end_read(stream: *XzStream) ReadError!void {
            assert(stream.unread == 0);
            const source = stream.source.reader();
            // Bounded: the count is a multiple of 4 within three turns.
            while (stream.source.bytes_read % 4 != 0) {
                if (try source.readByte() != 0) return error.CorruptInput;
            }
            const checksum = try source.readInt(u64, .little);
            if (stream.checksum.final() != checksum) return error.WrongChecksum;
            stream.stage = .block_header;
        }

        /// One chunk of LZMA2, or the 0 that ends them.
        fn chunk_read(stream: *XzStream) ReadError!void {
            assert(stream.unread == 0);
            const status = try stream.source.reader().readByte();
            if (status == 0) return stream.block_end_read();
            const copied = status == 1 or status == 2;
            if (!copied and status & 0x80 == 0) return error.CorruptInput;
            if (status == 1 or status >= 0xE0) {
                stream.window.len = 0;
                stream.dictionary_needed = false;
            }
            if (stream.dictionary_needed) return error.CorruptInput;

            const len_before = stream.window.len;
            if (copied) {
                const size = @as(usize, try stream.source.reader().readInt(u16, .big)) + 1;
                for (0..size) |_| stream.window.append(try stream.source.reader().readByte());
            } else {
                try stream.chunk_unpack(status);
            }
            stream.unread = stream.window.len - len_before;
            assert(stream.unread > 0);
            assert(stream.unread <= chunk_size_max);
        }

        fn chunk_unpack(stream: *XzStream, status: u8) ReadError!void {
            const source = stream.source.reader();
            const unpacked_size = (@as(usize, status & 0x1F) << 16) +
                try source.readInt(u16, .big) + 1;
            const packed_size = @as(usize, try source.readInt(u16, .big)) + 1;
            assert(unpacked_size <= chunk_size_max);

            // 0: goes on; 1: the state begins again; 2 and 3: with new
            // properties; 3: and the dictionary too (`chunk_read`).
            const reset = (status >> 5) & 0x3;
            var properties = stream.state.lzma_props;
            if (reset >= 2) {
                const byte = try source.readByte();
                if (byte >= 225) return error.CorruptInput;
                properties = .{
                    .lc = @intCast(byte % 9),
                    .lp = @intCast(byte / 9 % 5),
                    .pb = @intCast(byte / 45),
                };
                if (@as(u8, properties.lc) + properties.lp > 4) return error.CorruptInput;
                stream.properties_needed = false;
            }
            if (stream.properties_needed) return error.CorruptInput;
            if (reset >= 1) try stream.state.resetState(stream.allocator, properties);

            stream.state.unpacked_size = stream.window.len + unpacked_size;
            const packed_start = stream.source.bytes_read;
            var range = try RangeDecoder.init(source);
            // Each turn adds a byte or more, and stops at `unpacked_size`.
            while (try stream.state.process(
                stream.allocator,
                source,
                {},
                &stream.window,
                &range,
            ) == .continue_) {}
            if (stream.source.bytes_read - packed_start != packed_size) return error.CorruptInput;
        }
    };
}

/// The size a block's header gives in one byte: 2 or 3, times a power of
/// two, from 4 KiB. The last value there is means 4 GiB less a byte.
fn dictionary_size_of(byte: u8) error{CorruptInput}!u64 {
    if (byte > 40) return error.CorruptInput;
    if (byte == 40) return std.math.maxInt(u32);
    return @as(u64, 2 | (byte & 1)) << @intCast(byte / 2 + 11);
}

const testing = std.testing;

/// 3,000,000 bytes that no dictionary of 64 KiB holds, packed with one:
/// `test_byte`, by `xz -6 --lzma2=dict=64KiB`.
const test_packed = @embedFile("testdata/xz_stream.bin");

/// Byte `index` of the text packed in `testdata/xz_stream.bin`: lines that
/// repeat at distances up to the dictionary's size, and stretches that do
/// not repeat, which `xz` stores as they are.
fn test_byte(index: usize) u8 {
    const stretch = index / 30_000;
    if (stretch % 20 == 19) {
        // A stretch that cannot be packed.
        var state: u64 = index / 8;
        state = (state ^ (state >> 30)) *% 0xbf58476d1ce4e5b9;
        state = (state ^ (state >> 27)) *% 0x94d049bb133111eb;
        return @truncate((state ^ (state >> 31)) >> @intCast(8 * (index % 8)));
    }
    const line = "a line of the archive, number ########\n";
    const column = index % line.len;
    if (line[column] != '#') return line[column];
    return '0' + @as(u8, @intCast((index / line.len % 1500) >> @intCast(column % 8) & 7));
}

test "xz stream: unpacks more than its window, whatever is read at a time" {
    for ([_]usize{ 1, 4096, 3 * 1024 * 1024 }) |read_size| {
        // One byte at a time is slow: the first of it shows as much.
        const size: usize = if (read_size == 1) 300_000 else 3_000_000;
        var source = std.io.fixedBufferStream(test_packed);
        var stream = try XzStreamType(@TypeOf(source.reader())).init(
            testing.allocator,
            source.reader(),
        );
        defer stream.deinit();

        const buffer = try testing.allocator.alloc(u8, read_size);
        defer testing.allocator.free(buffer);

        var index: usize = 0;
        while (index < size) {
            const count = try stream.reader().read(buffer);
            try testing.expect(count > 0);
            for (buffer[0..count]) |byte| {
                if (byte != test_byte(index)) return error.TestUnexpectedResult;
                index += 1;
            }
            // What this file is for.
            try testing.expect(stream.window.buffer.len == chunk_size_max);
        }
        if (read_size == 1) continue;
        try testing.expectEqual(3_000_000, index);
        try testing.expectEqual(0, try stream.reader().read(buffer));
        try testing.expectEqual(0, try stream.reader().read(buffer));
    }
}

test "xz stream: a file that is damaged or cut is an error, wherever, and never a crash" {
    var prng = stdx.PRNG.from_seed_testing();
    const damaged = try testing.allocator.dupe(u8, test_packed);
    defer testing.allocator.free(damaged);

    // The blocks' bytes: the index after them is not read (its header).
    const index_size_max = 32;
    for (0..40) |_| {
        const place = prng.index(test_packed[0 .. test_packed.len - index_size_max]);
        const bit = @as(u8, 1) << prng.int(u3);
        damaged[place] ^= bit;
        defer damaged[place] ^= bit;

        errdefer std.debug.print("damaged at {d}\n", .{place});
        try testing.expect(std.meta.isError(test_drain(damaged)));
        try testing.expect(std.meta.isError(test_drain(test_packed[0..place])));
    }
    try test_drain(damaged);

    // The text's own checksum, which nothing but its comparison holds: a
    // damaged stream seldom comes to its end. It is before the index, whose
    // size the footer has, less one, in words of 4 bytes.
    const footer = test_packed[test_packed.len - 12 ..];
    const index_size = (std.mem.readInt(u32, footer[4..8], .little) + 1) * 4;
    const checksum = damaged[damaged.len - footer.len - index_size - @sizeOf(u64) ..];
    for (checksum[0..@sizeOf(u64)]) |*byte| {
        byte.* ^= 1;
        defer byte.* ^= 1;

        try testing.expectError(error.WrongChecksum, test_drain(damaged));
    }
}

fn test_drain(archive: []const u8) !void {
    var source = std.io.fixedBufferStream(archive);
    var stream = try XzStreamType(@TypeOf(source.reader())).init(
        testing.allocator,
        source.reader(),
    );
    defer stream.deinit();

    var buffer: [64 * 1024]u8 = undefined;
    while (try stream.reader().read(&buffer) > 0) {}
}

test "xz stream: the size of a dictionary, and one that is over the limit" {
    try testing.expectEqual(4096, try dictionary_size_of(0));
    try testing.expectEqual(6144, try dictionary_size_of(1));
    try testing.expectEqual(dictionary_size_max, try dictionary_size_of(28));
    try testing.expectEqual(std.math.maxInt(u32), try dictionary_size_of(40));
    try testing.expectError(error.CorruptInput, dictionary_size_of(41));

    // The same file, saying 96 MiB, with its header's checksum made right.
    const large = try testing.allocator.dupe(u8, test_packed);
    defer testing.allocator.free(large);

    const header = large[12..][0 .. @as(usize, large[12]) * 4];
    const place = std.mem.indexOf(u8, header, "\x21\x01").? + 2;
    header[place] = 29;
    std.mem.writeInt(u32, large[12 + header.len ..][0..4], Crc32.hash(header), .little);
    try testing.expectError(error.Unsupported, test_drain(large));
}
