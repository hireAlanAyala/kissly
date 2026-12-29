//! The signature of a cloud store: AWS's "Signature Version 4", which
//! every provider with S3's interface takes. Arithmetic only: nothing
//! here calls anybody.
//!
//! Two forms of the one signature:
//!
//! - **An address** (`address_put`, `address_get`) that whoever holds it
//!   can use until it ends, for one file and one thing to do with it. A
//!   browser is given these. They show the bucket's address and the key's
//!   id, which are no secrets; that is how signed addresses work.
//! - **Headers** (`Headers`), for the server's own calls.
//!
//! An address to upload to signs what the sender must send with it
//! (`put_headers`), each to its exact value, as tried on a real provider
//! (`docs/plans/pack-r2.md`, sections 1 and 2):
//!
//! - `content-length`: not signed, any length was taken.
//! - `content-type`: what the name's extension says.
//! - `if-none-match: *`: only if nothing has the name, so an upload never
//!   replaces a file, also one that is sent twice.
//! - `content-encoding: identity`: without it a sender may store "this is
//!   gzip", and a file of 16 KiB becomes 16 MiB in whoever reads it.
//!
//! The tests hold it to the examples that AWS publishes, not to itself.

const std = @import("std");
const assert = std.debug.assert;
const stdx = @import("stdx");
const HmacSha256 = std.crypto.auth.hmac.sha2.HmacSha256;
const Sha256 = std.crypto.hash.sha2.Sha256;

const constants = @import("constants.zig");
const pack_name = @import("pack_name.zig");
const pack_store = @import("pack_store.zig");
const Object = pack_name.Object;

/// The longest parts of an account that are taken. What they bound: the
/// buffers here, `pack_store.link_size_max` among them. Why these: a
/// bucket's name is at most 63 characters by S3's rule; a provider's host
/// is about 60, its key ids 20 to 32, its secrets 40 to 64. An excess:
/// the start is refused, which names the part (`Account.parse`).
pub const host_size_max = 128;
pub const bucket_size_max = 63;
pub const key_id_size_max = 128;
pub const secret_size_max = 128;

const algorithm = "AWS4-HMAC-SHA256";
const service_end = "/s3/aws4_request";
/// Said in the place of the body's checksum: over TLS the provider is
/// believed to have what was sent, and its length is held to.
pub const payload_unsigned = "UNSIGNED-PAYLOAD";

/// Where the files are and who may use them. Its text is the caller's and
/// stays where it is.
pub const Account = struct {
    /// With the port, when it is given: that is what `host:` says.
    host: []const u8,
    bucket: []const u8,
    region: []const u8,
    key_id: []const u8,
    secret: []const u8,

    pub const Error = error{
        /// Not `https://<host>/<bucket>`.
        AddressInvalid,
        BucketInvalid,
        KeyIdInvalid,
        SecretInvalid,
    };

    pub fn parse(address: []const u8, key_id: []const u8, secret: []const u8) Error!Account {
        const place = stdx.cut_prefix(address, "https://") orelse return error.AddressInvalid;
        const host, const path = stdx.cut(place, "/") orelse return error.AddressInvalid;
        if (host.len == 0 or host.len > host_size_max) return error.AddressInvalid;
        // Lower case: the client may lower the host it sends, and what is
        // signed is what is sent.
        for (host) |c| switch (c) {
            'a'...'z', '0'...'9', '.', '-', ':' => {},
            else => return error.AddressInvalid,
        };
        const bucket = std.mem.trimRight(u8, path, "/");
        if (bucket.len < 3 or bucket.len > bucket_size_max) return error.BucketInvalid;
        for (bucket) |c| switch (c) {
            'a'...'z', '0'...'9', '.', '-' => {},
            else => return error.BucketInvalid,
        };
        // Neither is ever printed: they may have been given the wrong way
        // round.
        if (key_id.len == 0 or key_id.len > key_id_size_max) return error.KeyIdInvalid;
        for (key_id) |c| if (!std.ascii.isAlphanumeric(c)) return error.KeyIdInvalid;
        if (secret.len == 0 or secret.len > secret_size_max) return error.SecretInvalid;
        for (secret) |c| if (!std.ascii.isPrint(c) or c == ' ') return error.SecretInvalid;
        return .{
            .host = host,
            .bucket = bucket,
            .region = region_of(host),
            .key_id = key_id,
            .secret = secret,
        };
    }

    /// AWS says the region in its host (`s3.eu-west-1.amazonaws.com`).
    /// Others have none, and take the word `auto`.
    fn region_of(host: []const u8) []const u8 {
        const after = stdx.cut_prefix(host, "s3.") orelse return "auto";
        const region, const rest = stdx.cut(after, ".amazonaws.com") orelse return "auto";
        return if (rest.len == 0 and region.len > 0) region else "auto";
    }
};

/// A header or a part of a query, by name and value.
pub const Pair = struct { name: []const u8, value: []const u8 };

/// `20130524T000000Z`.
pub const Date = [16]u8;

fn date_write(seconds: i64) Date {
    assert(seconds > 0);
    const epoch: std.time.epoch.EpochSeconds = .{ .secs = @intCast(seconds) };
    const year_day = epoch.getEpochDay().calculateYearDay();
    const month_day = year_day.calculateMonthDay();
    const time = epoch.getDaySeconds();
    var date: Date = undefined;
    const written = std.fmt.bufPrint(&date, "{d:0>4}{d:0>2}{d:0>2}T{d:0>2}{d:0>2}{d:0>2}Z", .{
        year_day.year,
        month_day.month.numeric(),
        month_day.day_index + 1,
        time.getHoursIntoDay(),
        time.getMinutesIntoHour(),
        time.getSecondsIntoMinute(),
    }) catch unreachable;
    assert(written.len == date.len);
    return date;
}

/// One request, as the signature sees it.
pub const Canonical = struct {
    method: []const u8,
    path: []const u8,
    /// Sorted by name, each part encoded as it is sent.
    query: []const u8,
    /// Names in lower case, sorted, `host` among them.
    headers: []const Pair,
    payload: []const u8,

    /// The checksum of the "canonical request".
    fn hash(canonical: *const Canonical) [Sha256.digest_length]u8 {
        assert(canonical.path[0] == '/');
        assert(canonical.headers.len > 0);
        var sha: Sha256 = .init(.{});
        const writer = sha.writer();
        writer.print("{s}\n{s}\n{s}\n", .{
            canonical.method, canonical.path, canonical.query,
        }) catch unreachable;
        var previous: []const u8 = "";
        for (canonical.headers) |header| {
            if (constants.verify) assert(std.mem.lessThan(u8, previous, header.name));
            previous = header.name;
            writer.print("{s}:{s}\n", .{ header.name, header.value }) catch unreachable;
        }
        writer.writeByte('\n') catch unreachable;
        names_write(writer, canonical.headers, ";") catch unreachable;
        writer.print("\n{s}", .{canonical.payload}) catch unreachable;
        return sha.finalResult();
    }
};

fn names_write(writer: anytype, headers: []const Pair, separator: []const u8) !void {
    for (headers, 0..) |header, index| {
        if (index > 0) try writer.writeAll(separator);
        try writer.writeAll(header.name);
    }
}

/// Public for the test's provider, which checks what it is sent.
pub fn signature(account: *const Account, date: *const Date, canonical: *const Canonical) [64]u8 {
    var secret_buffer: [4 + secret_size_max]u8 = undefined;
    const secret = std.fmt.bufPrint(&secret_buffer, "AWS4{s}", .{account.secret}) catch
        unreachable;
    defer std.crypto.secureZero(u8, &secret_buffer);

    var key: [HmacSha256.mac_length]u8 = undefined;
    HmacSha256.create(&key, date[0..8], secret);
    HmacSha256.create(&key, account.region, &key);
    HmacSha256.create(&key, "s3", &key);
    HmacSha256.create(&key, "aws4_request", &key);

    var hmac = HmacSha256.init(&key);
    for ([_][]const u8{
        algorithm,                                     "\n",
        date,                                          "\n",
        date[0..8],                                    "/",
        account.region,                                service_end ++ "\n",
        &std.fmt.bytesToHex(canonical.hash(), .lower),
    }) |part| hmac.update(part);
    var mac: [HmacSha256.mac_length]u8 = undefined;
    hmac.final(&mac);
    return std.fmt.bytesToHex(mac, .lower);
}

// Addresses.

/// What an upload must send, and is refused without. The engine sends
/// them, all but the length, which the browser says itself.
pub const PutHeaders = struct {
    size_buffer: [10]u8 = undefined,

    pub fn pairs(headers: *PutHeaders, object: *const Object) [4]Pair {
        const size = std.fmt.bufPrint(&headers.size_buffer, "{d}", .{object.size}) catch
            unreachable;
        return .{
            .{ .name = "content-encoding", .value = "identity" },
            .{ .name = "content-length", .value = size },
            .{ .name = "content-type", .value = object.extension.content_type() },
            .{ .name = "if-none-match", .value = "*" },
        };
    }
};

/// The address the file can be sent to, once, from its name's time until
/// its pass ends.
pub fn address_put(
    account: *const Account,
    object: *const Object,
    buffer: *[pack_store.link_size_max]u8,
) []const u8 {
    var put_headers: PutHeaders = .{};
    const signed = put_headers.pairs(object);
    return address_write(account, buffer, .{
        .method = "PUT",
        .object = object,
        .from_s = @divFloor(object.time_ms, std.time.ms_per_s),
        .for_s = @divExact(pack_store.pass_ms, std.time.ms_per_s),
        .headers = &.{ signed[0], signed[1], signed[2], .{
            .name = "host",
            .value = account.host,
        }, signed[3] },
    });
}

/// The address the file can be read at (`pack_store.link_window`), and
/// the name it is saved under, or empty.
pub fn address_get(
    account: *const Account,
    object: *const Object,
    download: []const u8,
    now_ms: i64,
    buffer: *[pack_store.link_size_max]u8,
) []const u8 {
    const window = pack_store.link_window(object.kind, now_ms);
    return address_write(account, buffer, .{
        .method = "GET",
        .object = object,
        .from_s = window.from_s,
        .for_s = window.for_s,
        .headers = &.{.{ .name = "host", .value = account.host }},
        .download = download,
    });
}

fn address_write(account: *const Account, buffer: *[pack_store.link_size_max]u8, what: struct {
    method: []const u8,
    object: *const Object,
    from_s: i64,
    for_s: u32,
    headers: []const Pair,
    download: []const u8 = "",
}) []const u8 {
    var key_buffer: [pack_name.key_size_max]u8 = undefined;
    var stream = std.io.fixedBufferStream(buffer);
    const writer = stream.writer();
    writer.print("https://{s}", .{account.host}) catch unreachable;
    const path_start = stream.pos;
    writer.print("/{s}/{s}", .{
        account.bucket, what.object.key_write(&key_buffer),
    }) catch unreachable;
    const path = buffer[path_start..stream.pos];
    writer.writeByte('?') catch unreachable;
    const query_start = stream.pos;
    const date = date_write(what.from_s);
    query_write(writer, account, &date, what.for_s, what.headers) catch unreachable;
    if (what.download.len > 0) {
        // Last: the parts are sorted by name, and `X` is before `r`.
        writer.writeAll("&response-content-disposition=") catch unreachable;
        pack_store.disposition_write(writer, what.download, .query) catch unreachable;
    }
    const signed = signature(account, &date, &.{
        .method = what.method,
        .path = path,
        .query = buffer[query_start..stream.pos],
        .headers = what.headers,
        .payload = payload_unsigned,
    });
    writer.print("&X-Amz-Signature={s}", .{signed}) catch unreachable;
    return stream.getWritten();
}

fn query_write(
    writer: anytype,
    account: *const Account,
    date: *const Date,
    for_s: u32,
    headers: []const Pair,
) !void {
    // By S3's rule a week is the longest an address can be good for.
    assert(for_s > 0);
    assert(for_s <= std.time.s_per_week);
    try writer.print("X-Amz-Algorithm=" ++ algorithm ++
        "&X-Amz-Credential={s}%2F{s}%2F{s}%2Fs3%2Faws4_request" ++
        "&X-Amz-Date={s}&X-Amz-Expires={d}&X-Amz-SignedHeaders=", .{
        account.key_id, date[0..8], account.region, date, for_s,
    });
    try names_write(writer, headers, "%3B");
}

// Headers.

const authorization_size_max = 512;

/// The headers that sign one call of the server's own. A provider takes
/// them for a quarter of an hour around their time.
pub const Headers = struct {
    date: Date = undefined,
    authorization_buffer: [authorization_size_max]u8 = undefined,

    /// `path` and `query` are as they are sent, the query's parts sorted
    /// by name. To send: `content_sha256`, `date` as `x-amz-date`, and the
    /// value this returns as `authorization`.
    pub fn sign(
        headers: *Headers,
        account: *const Account,
        method: []const u8,
        path: []const u8,
        query: []const u8,
        now_ms: i64,
    ) []const u8 {
        headers.date = date_write(@divFloor(now_ms, std.time.ms_per_s));
        return headers.write(account, &.{
            .method = method,
            .path = path,
            .query = query,
            .headers = &.{
                .{ .name = "host", .value = account.host },
                .{ .name = "x-amz-content-sha256", .value = payload_unsigned },
                .{ .name = "x-amz-date", .value = &headers.date },
            },
            .payload = payload_unsigned,
        });
    }

    pub const content_sha256 = payload_unsigned;

    fn write(headers: *Headers, account: *const Account, canonical: *const Canonical) []const u8 {
        var stream = std.io.fixedBufferStream(&headers.authorization_buffer);
        const writer = stream.writer();
        writer.print(algorithm ++ " Credential={s}/{s}/{s}" ++ service_end ++ ",SignedHeaders=", .{
            account.key_id, headers.date[0..8], account.region,
        }) catch unreachable;
        names_write(writer, canonical.headers, ";") catch unreachable;
        writer.print(",Signature={s}", .{
            signature(account, &headers.date, canonical),
        }) catch unreachable;
        return stream.getWritten();
    }
};

// =====================================================================
// Tests
// =====================================================================

const testing = std.testing;

// AWS's published examples: "Authenticating Requests: Using Query
// Parameters" and "... Using the Authorization Header" of the S3 API
// reference. The keys are the ones printed there.
const example: Account = .{
    .host = "examplebucket.s3.amazonaws.com",
    .bucket = "examplebucket",
    .region = "us-east-1",
    .key_id = "AKIAIOSFODNN7EXAMPLE",
    .secret = "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY",
};
const example_date: Date = "20130524T000000Z".*;
const example_s = 1_369_353_600;
const example_empty = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855";

test "pack sign: AWS's example of a signed address" {
    try testing.expectEqualStrings(&example_date, &date_write(example_s));

    var query_buffer: [512]u8 = undefined;
    var stream = std.io.fixedBufferStream(&query_buffer);
    const headers = [_]Pair{.{ .name = "host", .value = example.host }};
    try query_write(stream.writer(), &example, &example_date, 86400, &headers);
    try testing.expectEqualStrings("X-Amz-Algorithm=AWS4-HMAC-SHA256" ++
        "&X-Amz-Credential=AKIAIOSFODNN7EXAMPLE%2F20130524%2Fus-east-1%2Fs3%2Faws4_request" ++
        "&X-Amz-Date=20130524T000000Z&X-Amz-Expires=86400" ++
        "&X-Amz-SignedHeaders=host", stream.getWritten());
    try testing.expectEqualStrings(
        "aeeed9bbccd4d02ee5c0109b86d86835f995330da4c265957d157751f604d404",
        &signature(&example, &example_date, &.{
            .method = "GET",
            .path = "/test.txt",
            .query = stream.getWritten(),
            .headers = &headers,
            .payload = payload_unsigned,
        }),
    );
}

test "pack sign: AWS's four examples of signed headers" {
    const put_hash = "44ce7dd67c959e0d3524ffac1771dfbba87d2b6b4b4e99e42034a8b803f8b072";
    const Example = struct { canonical: Canonical, signature: []const u8 };
    const date: Pair = .{ .name = "x-amz-date", .value = &example_date };
    const host: Pair = .{ .name = "host", .value = example.host };
    const empty: Pair = .{ .name = "x-amz-content-sha256", .value = example_empty };
    for ([_]Example{
        .{
            .canonical = .{
                .method = "GET",
                .path = "/test.txt",
                .query = "",
                .headers = &.{ host, .{ .name = "range", .value = "bytes=0-9" }, empty, date },
                .payload = example_empty,
            },
            .signature = "f0e8bdb87c964420e857bd35b5d6ed310bd44f0170aba48dd91039c6036bdb41",
        },
        .{
            .canonical = .{
                .method = "PUT",
                .path = "/test%24file.text",
                .query = "",
                .headers = &.{
                    .{ .name = "date", .value = "Fri, 24 May 2013 00:00:00 GMT" },
                    host,
                    .{ .name = "x-amz-content-sha256", .value = put_hash },
                    date,
                    .{ .name = "x-amz-storage-class", .value = "REDUCED_REDUNDANCY" },
                },
                .payload = put_hash,
            },
            .signature = "98ad721746da40c64f1a55b78f14c238d841ea1380cd77a1b5971af0ece108bd",
        },
        .{
            .canonical = .{
                .method = "GET",
                .path = "/",
                .query = "lifecycle=",
                .headers = &.{ host, empty, date },
                .payload = example_empty,
            },
            .signature = "fea454ca298b7da1c68078a5d1bdbfbbe0d65c699e0f91ac7a200a0136783543",
        },
        .{
            .canonical = .{
                .method = "GET",
                .path = "/",
                .query = "max-keys=2&prefix=J",
                .headers = &.{ host, empty, date },
                .payload = example_empty,
            },
            .signature = "34b48302e7b5fa45bde8084f4b7868a86f0a534bc59db6670ed5711ef69dc6f7",
        },
    }) |case| {
        var headers: Headers = .{ .date = example_date };
        const authorization = headers.write(&example, &case.canonical);
        try testing.expect(std.mem.startsWith(u8, authorization, "AWS4-HMAC-SHA256 " ++
            "Credential=AKIAIOSFODNN7EXAMPLE/20130524/us-east-1/s3/aws4_request," ++
            "SignedHeaders="));
        try testing.expect(std.mem.endsWith(u8, authorization, case.signature));
    }
}

const test_object: Object = .{
    .kind = .private,
    .time_ms = example_s * 1000 + 999,
    .random = 0xabc,
    .size = 16 * 1024 * 1024,
    .extension = .docx,
};

test "pack sign: an upload's address signs every header it must have" {
    const account = try Account.parse("https://s3.eu-west-1.amazonaws.com/shop", "ID", "secret");
    try testing.expectEqualStrings("eu-west-1", account.region);
    var buffer: [pack_store.link_size_max]u8 = undefined;
    const address = address_put(&account, &test_object, &buffer);
    var key_buffer: [pack_name.key_size_max]u8 = undefined;
    try testing.expect(std.mem.startsWith(u8, address, "https://s3.eu-west-1.amazonaws.com/shop/"));
    try testing.expect(std.mem.indexOf(u8, address, test_object.key_write(&key_buffer)) != null);
    try testing.expect(std.mem.indexOf(
        u8,
        address,
        "&X-Amz-Date=20130524T000000Z&X-Amz-Expires=600&X-Amz-SignedHeaders=" ++
            "content-encoding%3Bcontent-length%3Bcontent-type%3Bhost%3Bif-none-match" ++
            "&X-Amz-Signature=",
    ) != null);

    // Another size, and so another signature.
    var other = test_object;
    other.size -= 1;
    var other_buffer: [pack_store.link_size_max]u8 = undefined;
    const other_address = address_put(&account, &other, &other_buffer);
    try testing.expect(!std.mem.eql(u8, address[address.len - 64 ..], other_address[address.len -
        64 ..]));
}

test "pack sign: the longest account has room" {
    const account = try Account.parse(
        "https://" ++ "s3." ++ "r" ** (host_size_max - 17) ++ ".amazonaws.com/" ++
            "b" ** bucket_size_max,
        "I" ** key_id_size_max,
        "S" ** secret_size_max,
    );
    try testing.expectEqual(host_size_max, account.host.len);
    var buffer: [pack_store.link_size_max]u8 = undefined;
    const now_ms = example_s * 1000;
    try testing.expect(address_put(&account, &test_object, &buffer).len > 700);
    const download = "é" ** @divExact(pack_store.download_size_max, 2);
    const address = address_get(&account, &test_object, download, now_ms, &buffer);
    try testing.expect(address.len > 1200);
    var headers: Headers = .{};
    try testing.expect(headers.sign(&account, "GET", "/", "", now_ms).len > 300);
}

test "pack sign: a public address is one all day" {
    const account = try Account.parse("https://localhost:9000/shop/", "ID", "secret");
    try testing.expectEqualStrings("auto", account.region);
    try testing.expectEqualStrings("localhost:9000", account.host);
    try testing.expectEqualStrings("shop", account.bucket);
    var object = test_object;
    var buffers: [2][pack_store.link_size_max]u8 = undefined;
    for ([_]pack_name.Kind{ .public, .private }) |kind| {
        object.kind = kind;
        const early = address_get(&account, &object, "", example_s * 1000, &buffers[0]);
        const late = address_get(&account, &object, "", (example_s + 80_000) * 1000, &buffers[1]);
        try testing.expectEqual(kind == .public, std.mem.eql(u8, early, late));
    }
}

test "pack sign: accounts that are none" {
    const parse = Account.parse;
    for ([_][]const u8{
        "",                                                  "http://host/shop", "https://host", "https:///shop",
        "https://Host/shop",                                 "https://a@b/shop", "host/shop",    "https://ho st/shop",
        "https://" ++ "h" ** (host_size_max + 1) ++ "/shop",
    }) |address| try testing.expectError(error.AddressInvalid, parse(address, "ID", "secret"));
    for ([_][]const u8{
        "https://host/",     "https://host/ab",     "https://host/shop/files",
        "https://host/Shop", "https://host/shop?a", "https://host/" ++ "b" ** 64,
    }) |address| try testing.expectError(error.BucketInvalid, parse(address, "ID", "secret"));
    const address = "https://host/shop";
    try testing.expectError(error.KeyIdInvalid, parse(address, "", "secret"));
    try testing.expectError(error.KeyIdInvalid, parse(address, "a/b", "secret"));
    try testing.expectError(error.SecretInvalid, parse(address, "ID", ""));
    try testing.expectError(error.SecretInvalid, parse(address, "ID", "one\n"));
    try testing.expectError(error.SecretInvalid, parse(address, "ID", "S" ** 129));
}
