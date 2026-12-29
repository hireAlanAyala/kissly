//! The packed files of a worker's run (`docs/plans/pack.md`, ruling 4): a
//! worker's `unpack` asks the server for an address the file can be fetched
//! at, its `pack` for one the file can be sent to, over the QUERY of its
//! run's slot (`protocol.WorkerQueryMode`). The process then moves the bytes
//! itself, as a browser does: they pass neither the server nor the region,
//! and no key of the store leaves the server.
//!
//! What a page is asked is not asked here. A worker is the application's
//! own code, which no visitor writes, so its files count toward no
//! visitor's hour (`pack_admission.zig`): what bounds them is its run's
//! `worker_queries_max` and its timeout. And it may read any file whose
//! name it holds: a row or its dispatch gave it the name.
//!
//! **There is no "done".** A page's word is not taken for its upload, so
//! the store is asked; a worker's is. The process has the store's own
//! answer, and gives its worker the name only then. A name given out before
//! that would be claimed by a save all the same, and lead to no file.
//!
//! **A name holds for the hour of any name** (`pack_store.claim_ms`): a
//! run's `action` is taken at its end, and no run lasts an hour
//! (`protocol.worker_timeout_max_ms`). One that no save names is deleted as
//! a page's is.
//!
//! Functions that take the server (`Server.PackWorkers`).

const std = @import("std");
const assert = std.debug.assert;

const pack_name = @import("pack_name.zig");
const pack_pass = @import("pack_pass.zig");
const pack_store = @import("pack_store.zig");
const protocol = @import("protocol.zig");

comptime {
    assert(protocol.worker_timeout_max_ms <= pack_store.claim_ms);
}

/// What a store of the server's own is reached at: a worker's process runs
/// beside its server.
const here = "http://127.0.0.1:";
const address_size_max = here.len + "65535".len + pack_store.link_size_max;

/// The kinds of file taken, for who asked for another: by their endings,
/// which fit in an answer where the content types do not
/// (`protocol.query_failure_text_max`).
const types_taken = types: {
    var text: []const u8 = "";
    for (std.enums.values(pack_name.Extension), 0..) |extension, index| {
        if (index > 0) text = text ++ ", ";
        text = text ++ "." ++ @tagName(extension);
    }
    break :types text;
};

pub fn ServerPacksWorkersType(comptime App: type, comptime Server: type) type {
    return struct {
        const WorkerDispatch = @FieldType(Server, "worker_dispatch");
        const Failure = WorkerDispatch.QueryFailure;

        /// Once the worker region is there. A project that packs no file
        /// has nothing to answer with.
        pub fn wire(server: *Server) void {
            assert(server.worker_dispatch.files == null);
            if (comptime !App.uses_pack) return;
            server.worker_dispatch.files = .{ .context = @ptrCast(server), .answer = answer };
        }

        fn answer(
            context: *anyopaque,
            query: *const protocol.QueryPayload,
            buffer: []u8,
            failure: *Failure,
        ) ?[]const u8 {
            const server: *Server = @ptrCast(@alignCast(context));
            return switch (query.mode) {
                .query, .query_all => unreachable, // The database's.
                .pack => pack(server, query, buffer, failure),
                .unpack => unpack(server, query, buffer, failure),
            };
        }

        fn pack(
            server: *Server,
            query: *const protocol.QueryPayload,
            buffer: []u8,
            failure: *Failure,
        ) ?[]const u8 {
            var values: [3]protocol.Value = undefined;
            if (!parameters_read(query, &values) or
                values[0] != .integer or values[1] != .text or values[2] != .integer)
            {
                failure.set(.sql, "the server was not asked as its SDK asks: a size, a " ++
                    "type, and whether it is public", .{});
                return null;
            }
            const size = values[0].integer;
            if (size < 0 or size > pack_store.size_max) {
                failure.set(.limit, "the file has {d} bytes; the most is {d} (16 MiB)", .{
                    size, pack_store.size_max,
                });
                return null;
            }
            const extension = pack_pass.extension_of(values[1].text) orelse {
                failure.set(.sql, "files of this type are not taken. Taken is the type of {s}", .{
                    types_taken,
                });
                return null;
            };
            const packs = server.packs.?;
            const object = Server.PackExpiry.object_make(
                server,
                if (values[2].integer != 0) .public else .private,
                @intCast(size),
                extension,
            );
            var link_buffer: [pack_store.link_size_max]u8 = undefined;
            var address_buffer: [address_size_max]u8 = undefined;
            var name_buffer: [pack_name.name_size_max]u8 = undefined;
            const link = packs.store.upload_address(&object, &packs.key, &link_buffer);
            return row_write(buffer, &.{ "address", "type", "name" }, &.{
                .{ .text = address_write(&address_buffer, link, packs.port) },
                .{ .text = extension.content_type() },
                .{ .text = pack_name.write(&name_buffer, &object, &packs.key) },
            });
        }

        fn unpack(
            server: *Server,
            query: *const protocol.QueryPayload,
            buffer: []u8,
            failure: *Failure,
        ) ?[]const u8 {
            var values: [1]protocol.Value = undefined;
            if (!parameters_read(query, &values) or values[0] != .text) {
                failure.set(.sql, "the server was not asked as its SDK asks: a name", .{});
                return null;
            }
            const packs = server.packs.?;
            const object = pack_name.read(values[0].text, &packs.key) orelse {
                failure.set(.sql, "the name is no file's of this server. Give unpack the name " ++
                    "as the row holds it. A name from another database is no name here", .{});
                return null;
            };
            var link_buffer: [pack_store.link_size_max]u8 = undefined;
            var address_buffer: [address_size_max]u8 = undefined;
            const link = packs.store.link(&object, "", &link_buffer);
            return row_write(buffer, &.{ "address", "type", "size" }, &.{
                .{ .text = address_write(&address_buffer, link, packs.port) },
                .{ .text = object.extension.content_type() },
                .{ .integer = object.size },
            });
        }

        /// A provider's address is whole; one of the server's own is a path.
        fn address_write(
            buffer: *[address_size_max]u8,
            link: []const u8,
            port: u16,
        ) []const u8 {
            assert(link.len > 0);
            if (link[0] != '/') return link;
            return std.fmt.bufPrint(buffer, here ++ "{d}{s}", .{ port, link }) catch unreachable;
        }
    };
}

/// Whether the parameters are as many as `values`, whole, with nothing
/// after them. They are a process's bytes: anything may be there.
fn parameters_read(query: *const protocol.QueryPayload, values: []protocol.Value) bool {
    if (query.sql.len > 0) return false;
    if (query.param_count != values.len) return false;
    var pos: usize = 0;
    for (values) |*value| {
        const read = protocol.read_value(query.params_buf, pos) orelse return false;
        value.* = read.value;
        pos = read.pos;
    }
    return pos == query.params_buf.len;
}

/// The row set of one row. The buffer is a slot's area, and one row of an
/// address fits it many times.
fn row_write(
    buffer: []u8,
    comptime names: []const []const u8,
    values: *const [names.len]protocol.Value,
) []const u8 {
    comptime var columns: [names.len]protocol.Column = undefined;
    inline for (names, 0..) |name, index| columns[index] = .{ .name = name };
    const columns_final = columns;
    var pos = protocol.write_row_set_header(buffer, &columns_final).?;
    pos = protocol.write_row_count(buffer, pos, 1).?;
    for (values) |value| pos = protocol.write_value(buffer, pos, value).?;
    return buffer[0..pos];
}
