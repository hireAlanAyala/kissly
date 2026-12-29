//! The other end of a TLS connection, for tests of a client: enough of
//! TLS 1.3 to be talked to by Zig's client, with a certificate made on
//! the spot. A test of `pack_cloud.zig` needs a provider that behaves
//! badly at every step, the handshake among them, and none can be asked
//! to; a server from outside the repository would be one more thing to
//! install.
//!
//! **For tests only.** It takes one key exchange (x25519), one cipher
//! (AES-128-GCM with SHA-256) and one kind of key (P-256), checks little
//! that the client says, and offers nothing else.

const std = @import("std");
const assert = std.debug.assert;
const stdx = @import("stdx");
const tls = std.crypto.tls;
const Ecdsa = std.crypto.sign.ecdsa.EcdsaP256Sha256;
const X25519 = std.crypto.dh.X25519;
const Bundle = std.crypto.Certificate.Bundle;

const Cipher = tls.HandshakeCipherT(
    std.crypto.aead.aes_gcm.Aes128Gcm,
    std.crypto.hash.sha2.Sha256,
    8,
).A;
const Aead = Cipher.AEAD;
const Hash = Cipher.Hash;
const Hmac = Cipher.Hmac;
const Hkdf = Cipher.Hkdf;
const Secret = [Hash.digest_length]u8;

const certificate_size_max = 512;
/// The most bytes of one record, by the protocol: 16 KiB, and what the
/// cipher adds.
const record_size_max = 16 * 1024;
const record_body_max = tls.max_ciphertext_len;

/// Who the server is: a key, and a certificate for `localhost` that it
/// signed itself.
pub const Identity = struct {
    key_pair: Ecdsa.KeyPair,
    certificate_buffer: [certificate_size_max]u8,
    certificate_size: u32,

    pub fn generate() Identity {
        var identity: Identity = .{
            .key_pair = Ecdsa.KeyPair.generate(),
            .certificate_buffer = undefined,
            .certificate_size = undefined,
        };
        const written = certificate_write(&identity.key_pair, &identity.certificate_buffer);
        identity.certificate_size = @intCast(written.len);
        return identity;
    }

    pub fn certificate(identity: *const Identity) []const u8 {
        return identity.certificate_buffer[0..identity.certificate_size];
    }

    /// The certificates of a client that trusts this server and no other.
    pub fn bundle(identity: *const Identity, gpa: std.mem.Allocator) !Bundle {
        var trusted: Bundle = .{};
        errdefer trusted.deinit(gpa);

        try trusted.bytes.appendSlice(gpa, identity.certificate());
        try trusted.parseCert(gpa, 0, std.time.timestamp());
        assert(trusted.map.count() == 1);
        return trusted;
    }
};

/// One element of DER: a tag, a length, and what it holds.
fn der(comptime tag: u8, parts: []const []const u8, buffer: []u8) []const u8 {
    var size: usize = 0;
    for (parts) |part| size += part.len;
    assert(size < 0x10000);
    var stream = std.io.fixedBufferStream(buffer);
    const writer = stream.writer();
    writer.writeByte(tag) catch unreachable;
    if (size < 0x80) {
        writer.writeByte(@intCast(size)) catch unreachable;
    } else {
        writer.writeByte(0x82) catch unreachable;
        writer.writeInt(u16, @intCast(size), .big) catch unreachable;
    }
    for (parts) |part| writer.writeAll(part) catch unreachable;
    return stream.getWritten();
}

fn certificate_write(key_pair: *const Ecdsa.KeyPair, buffer: *[certificate_size_max]u8) []const u8 {
    const sequence = 0x30;
    // ecdsa-with-SHA256.
    const signing = "\x30\x0a\x06\x08\x2a\x86\x48\xce\x3d\x04\x03\x02";
    // id-ecPublicKey, on prime256v1.
    const key_kind = "\x30\x13\x06\x07\x2a\x86\x48\xce\x3d\x02\x01" ++
        "\x06\x08\x2a\x86\x48\xce\x3d\x03\x01\x07";
    // commonName=localhost; and the same as the subject's other name, which
    // is what a client reads.
    const name = "\x30\x14\x31\x12\x30\x10\x06\x03\x55\x04\x03\x0c\x09localhost";
    const names = "\xa3\x18\x30\x16\x30\x14\x06\x03\x55\x1d\x11\x04\x0d\x30\x0b\x82\x09localhost";
    const validity = "\x30\x1e\x17\x0d200101000000Z\x17\x0d490101000000Z";

    var buffers: [4][certificate_size_max]u8 = undefined;
    const point = key_pair.public_key.toUncompressedSec1();
    const to_sign = der(sequence, &.{
        "\xa0\x03\x02\x01\x02", "\x02\x01\x01", signing, name, validity, name,
        der(sequence, &.{
            key_kind, der(0x03, &.{ "\x00", &point }, &buffers[0]),
        }, &buffers[1]),
        names,
    }, &buffers[2]);
    var signature_buffer: [Ecdsa.Signature.der_encoded_length_max]u8 = undefined;
    const signature = (key_pair.sign(to_sign, null) catch unreachable).toDer(&signature_buffer);
    return der(sequence, &.{
        to_sign, signing, der(0x03, &.{ "\x00", signature }, &buffers[3]),
    }, buffer);
}

pub const Session = struct {
    stream: std.net.Stream,
    transcript: Hash = .init(.{}),
    reading: Keys = undefined,
    writing: Keys = undefined,
    /// One record as it came, and what of it was not yet read.
    record: [record_body_max]u8 = undefined,
    unread: []const u8 = &.{},

    pub const Error = error{ Closed, HandshakeFailed, NotTls };

    const Keys = struct {
        key: [Aead.key_length]u8,
        iv: [Aead.nonce_length]u8,
        sequence: u64 = 0,

        fn init(secret: Secret) Keys {
            return .{
                .key = tls.hkdfExpandLabel(Hkdf, secret, "key", "", Aead.key_length),
                .iv = tls.hkdfExpandLabel(Hkdf, secret, "iv", "", Aead.nonce_length),
            };
        }

        fn nonce_next(keys: *Keys) [Aead.nonce_length]u8 {
            var nonce = keys.iv;
            const counter = tls.int(u64, keys.sequence);
            for (nonce[nonce.len - counter.len ..], counter) |*byte, other| byte.* ^= other;
            keys.sequence += 1;
            return nonce;
        }
    };

    /// Once with every client, before `read` and `write`.
    pub fn handshake(session: *Session, identity: *const Identity) !void {
        const hello = try session.record_read();
        if (hello.kind != .handshake) return error.NotTls;
        session.transcript.update(hello.body);
        const client = try hello_parse(hello.body);

        const key_pair = X25519.KeyPair.generate();
        try session.hello_write(&client, &key_pair);
        const shared = X25519.scalarmult(key_pair.secret_key, client.key_share) catch
            return error.HandshakeFailed;

        // The key schedule of RFC 8446, 7.1, with nothing kept from before.
        const zeroes: Secret = @splat(0);
        const empty = tls.emptyHash(Hash);
        const early = Hkdf.extract(&.{0}, &zeroes);
        const handshake_secret = Hkdf.extract(&derive(early, "derived", &empty), &shared);
        const master = Hkdf.extract(&derive(handshake_secret, "derived", &empty), &zeroes);
        const hello_hash = session.transcript.peek();
        const client_secret = derive(handshake_secret, "c hs traffic", &hello_hash);
        const server_secret = derive(handshake_secret, "s hs traffic", &hello_hash);
        session.writing = Keys.init(server_secret);
        session.reading = Keys.init(client_secret);
        try session.identity_write(identity, server_secret);

        const finished_hash = session.transcript.peek();
        const reply = try session.record_read_open();
        const expected = tls.hmac(Hmac, &finished_hash, finished_key(client_secret));
        if (reply.kind != .handshake or reply.body.len != 4 + expected.len or
            !std.mem.eql(u8, reply.body[4..], &expected)) return error.HandshakeFailed;
        session.writing = Keys.init(derive(master, "s ap traffic", &finished_hash));
        session.reading = Keys.init(derive(master, "c ap traffic", &finished_hash));
    }

    fn derive(secret: Secret, label: []const u8, context: []const u8) Secret {
        return tls.hkdfExpandLabel(Hkdf, secret, label, context, Hash.digest_length);
    }

    fn finished_key(secret: Secret) [Hmac.key_length]u8 {
        return tls.hkdfExpandLabel(Hkdf, secret, "finished", "", Hmac.key_length);
    }

    const ClientHello = struct { session_id: []const u8, key_share: [32]u8 };

    fn hello_parse(body: []u8) !ClientHello {
        var decoder = tls.Decoder.fromTheirSlice(body);
        try decoder.ensure(4 + 2 + 32 + 1);
        if (decoder.decode(tls.HandshakeType) != .client_hello) return error.NotTls;
        decoder.skip(3 + 2 + 32);
        const session_id_size = decoder.decode(u8);
        try decoder.ensure(session_id_size + 2);
        const session_id = decoder.slice(session_id_size);
        const suites_size = decoder.decode(u16);
        try decoder.ensure(suites_size + 1);
        decoder.skip(suites_size);
        const compressions_size = decoder.decode(u8);
        try decoder.ensure(compressions_size + 2);
        decoder.skip(compressions_size);
        var extensions = try decoder.sub(decoder.decode(u16));
        while (!extensions.eof()) {
            try extensions.ensure(4);
            const kind = extensions.decode(tls.ExtensionType);
            var extension = try extensions.sub(extensions.decode(u16));
            if (kind != .key_share) continue;
            try extension.ensure(2);
            extension.skip(2);
            while (!extension.eof()) {
                try extension.ensure(4);
                const group = extension.decode(tls.NamedGroup);
                var share = try extension.sub(extension.decode(u16));
                if (group != .x25519) continue;
                try share.ensure(32);
                return .{ .session_id = session_id, .key_share = share.array(32).* };
            }
        }
        return error.HandshakeFailed;
    }

    fn hello_write(
        session: *Session,
        client: *const ClientHello,
        key_pair: *const X25519.KeyPair,
    ) !void {
        var random: [32]u8 = undefined;
        std.crypto.random.bytes(&random);
        const extensions = tls.extension(.supported_versions, tls.int(u16, 0x0304)) ++
            tls.extension(.key_share, tls.int(u16, @intFromEnum(tls.NamedGroup.x25519)) ++
                tls.array(u16, u8, key_pair.public_key));
        try session.message_write(.server_hello, &.{
            &tls.int(u16, 0x0303),
            &random,
            &.{@intCast(client.session_id.len)},
            client.session_id,
            &tls.int(u16, @intFromEnum(tls.CipherSuite.AES_128_GCM_SHA256)),
            &.{0},
            &tls.int(u16, extensions.len),
            &extensions,
        }, .open);
        // Says nothing in TLS 1.3; the client waits for it.
        try session.stream.writeAll(&.{ 20, 3, 3, 0, 1, 1 });
    }

    fn identity_write(session: *Session, identity: *const Identity, server_secret: Secret) !void {
        const certificate = identity.certificate();
        try session.message_write(.encrypted_extensions, &.{&.{ 0, 0 }}, .sealed);
        try session.message_write(.certificate, &.{
            &.{0},
            &tls.int(u24, @intCast(3 + certificate.len + 2)),
            &tls.int(u24, @intCast(certificate.len)),
            certificate,
            &.{ 0, 0 },
        }, .sealed);

        var signer = try identity.key_pair.signer(null);
        signer.update(" " ** 64 ++ "TLS 1.3, server CertificateVerify\x00");
        signer.update(&session.transcript.peek());
        var signature_buffer: [Ecdsa.Signature.der_encoded_length_max]u8 = undefined;
        const signature = (try signer.finalize()).toDer(&signature_buffer);
        try session.message_write(.certificate_verify, &.{
            &tls.int(u16, @intFromEnum(tls.SignatureScheme.ecdsa_secp256r1_sha256)),
            &tls.int(u16, @intCast(signature.len)),
            signature,
        }, .sealed);

        const transcript = session.transcript.peek();
        const mac = tls.hmac(Hmac, &transcript, finished_key(server_secret));
        try session.message_write(.finished, &.{&mac}, .sealed);
    }

    /// One message of the handshake, in a record of its own.
    fn message_write(
        session: *Session,
        kind: tls.HandshakeType,
        parts: []const []const u8,
        how: enum { open, sealed },
    ) !void {
        var buffer: [certificate_size_max + 64]u8 = undefined;
        var stream = std.io.fixedBufferStream(&buffer);
        const writer = stream.writer();
        try writer.writeInt(u32, 0, .big);
        for (parts) |part| try writer.writeAll(part);
        const message = stream.getWritten();
        std.mem.writeInt(u32, message[0..4], @intCast(message.len - 4), .big);
        message[0] = @intFromEnum(kind);
        session.transcript.update(message);
        switch (how) {
            .open => {
                try session.stream.writeAll(&record_header(.handshake, message.len));
                try session.stream.writeAll(message);
            },
            .sealed => try session.record_write(.handshake, message),
        }
    }

    fn record_header(kind: tls.ContentType, size: usize) [tls.record_header_len]u8 {
        return .{ @intFromEnum(kind), 3, 3 } ++ tls.int(u16, @intCast(size));
    }

    fn record_write(session: *Session, kind: tls.ContentType, body: []const u8) !void {
        assert(body.len <= record_size_max);
        var buffer: [tls.record_header_len + record_body_max]u8 = undefined;
        var clear: [record_size_max + 1]u8 = undefined;
        stdx.copy_disjoint(.inexact, u8, &clear, body);
        clear[body.len] = @intFromEnum(kind);
        const size = body.len + 1;
        const header = record_header(.application_data, size + Aead.tag_length);
        stdx.copy_disjoint(.exact, u8, buffer[0..header.len], &header);
        const sealed = buffer[header.len..];
        Aead.encrypt(
            sealed[0..size],
            sealed[size..][0..Aead.tag_length],
            clear[0..size],
            &header,
            session.writing.nonce_next(),
            session.writing.key,
        );
        try session.stream.writeAll(buffer[0 .. header.len + size + Aead.tag_length]);
    }

    const Record = struct { kind: tls.ContentType, body: []u8 };

    fn record_read(session: *Session) !Record {
        // The client's own word that says nothing is passed over.
        for (0..2) |_| {
            var header: [tls.record_header_len]u8 = undefined;
            if (try session.stream.readAll(&header) != header.len) return error.Closed;
            const size = std.mem.readInt(u16, header[3..5], .big);
            if (size > session.record.len) return error.NotTls;
            const body = session.record[0..size];
            if (try session.stream.readAll(body) != size) return error.Closed;
            const kind: tls.ContentType = @enumFromInt(header[0]);
            if (kind != .change_cipher_spec) return .{ .kind = kind, .body = body };
        }
        return error.NotTls;
    }

    /// Opens a sealed record in its place.
    fn record_read_open(session: *Session) !Record {
        const record = try session.record_read();
        if (record.kind != .application_data) return error.NotTls;
        if (record.body.len <= Aead.tag_length) return error.NotTls;
        const size = record.body.len - Aead.tag_length;
        var clear: [record_body_max]u8 = undefined;
        Aead.decrypt(
            clear[0..size],
            record.body[0..size],
            record.body[size..][0..Aead.tag_length].*,
            &record_header(.application_data, record.body.len),
            session.reading.nonce_next(),
            session.reading.key,
        ) catch return error.HandshakeFailed;
        stdx.copy_disjoint(.exact, u8, record.body[0..size], clear[0..size]);
        return .{
            .kind = @enumFromInt(record.body[size - 1]),
            .body = record.body[0 .. size - 1],
        };
    }

    /// Some bytes, at least one. `error.Closed`: there are none any more.
    pub fn read(session: *Session, into: []u8) !usize {
        assert(into.len > 0);
        while (session.unread.len == 0) {
            const record = try session.record_read_open();
            if (record.kind != .application_data) return error.Closed;
            session.unread = record.body;
        }
        const size = @min(into.len, session.unread.len);
        stdx.copy_disjoint(.exact, u8, into[0..size], session.unread[0..size]);
        session.unread = session.unread[size..];
        return size;
    }

    pub fn write(session: *Session, bytes: []const u8) !void {
        var rest = bytes;
        while (rest.len > 0) {
            const size = @min(rest.len, record_size_max);
            try session.record_write(.application_data, rest[0..size]);
            rest = rest[size..];
        }
    }
};

// =====================================================================
// Tests
// =====================================================================

const testing = std.testing;

test "tls server: Zig's client trusts it, and both hear each other" {
    const identity = Identity.generate();
    var bundle = try identity.bundle(testing.allocator);
    defer bundle.deinit(testing.allocator);

    var listener = try std.net.Address.initIp4(.{ 127, 0, 0, 1 }, 0).listen(.{});
    defer listener.deinit();

    const Echo = struct {
        fn run(server: *std.net.Server, who: *const Identity) !void {
            const connection = try server.accept();
            defer connection.stream.close();

            var session: Session = .{ .stream = connection.stream };
            try session.handshake(who);
            var bytes: [1000]u8 = undefined;
            var left: usize = 100_000;
            while (left > 0) {
                const size = try session.read(&bytes);
                try session.write(bytes[0..size]);
                left -= size;
            }
        }
    };
    const thread = try std.Thread.spawn(.{}, Echo.run, .{ &listener, &identity });
    defer thread.join();

    const stream = try std.net.tcpConnectToAddress(listener.listen_address);
    defer stream.close();

    var client = try tls.Client.init(stream, .{
        .host = .{ .explicit = "localhost" },
        .ca = .{ .bundle = bundle },
    });
    var sent: [1000]u8 = undefined;
    var heard: [1000]u8 = undefined;
    for (0..100) |round| {
        @memset(&sent, @intCast(round));
        try client.writeAll(stream, &sent);
        try testing.expectEqual(heard.len, try client.readAll(stream, &heard));
        try testing.expectEqualSlices(u8, &sent, &heard);
    }
}
