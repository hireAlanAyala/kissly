//! Sidecar sim tests: a request's reference and new visitor given from
//! outside (`dte/reference_given.zig`), the door `kissly benchmark`
//! opens on its own servers. A server that is not a development server
//! with the published key cannot be told to take them, and reads the
//! header as any it does not know; one that is and was told draws what
//! each request states.

const std = @import("std");
const sidecar_harness = @import("sim_sidecar_harness.zig");
const auth = @import("dte/auth.zig");
const handler_random = @import("dte/handler_random.zig");
const reference_given = @import("dte/reference_given.zig");
const TestHarness = sidecar_harness.TestHarness;
const Failures = sidecar_harness.Server.Failures;

const key_published: *const auth.Key = &auth.Key.init(auth.key_development);

const given: reference_given.Given = .{
    .reference = 0x1111_2222_3333_4444_5555_6666_7777_8888,
    .visitor = 0x9999_aaaa_bbbb_cccc_dddd_eeee_ffff_0001,
};

/// A POST that states `given`, answered: the CALL it made.
fn post_given(h: *TestHarness) !sidecar_harness.SimSidecar.CallTime {
    var line_buffer: [reference_given.line_size]u8 = undefined;
    var body_buffer: [128]u8 = undefined;
    const before = h.sidecar.call_times_count;
    h.io.inject_post_with_headers(
        TestHarness.http_slot,
        "/products",
        h.post_body(&body_buffer),
        reference_given.line_write(&line_buffer, given),
    );
    const response = h.wait_response() orelse return error.TestUnexpectedResult;
    try response.expect_ok();
    try std.testing.expectEqual(before + 1, h.sidecar.call_times_count);
    h.prepare_next_request();
    return h.sidecar.call_times[before];
}

fn seed_given(key: *const auth.Key) handler_random.Seed {
    return handler_random.seed_derive(key, given.reference);
}

test "references given: a server that is not a benchmark's cannot be told, and takes none" {
    var h: TestHarness = undefined;
    try h.init();
    defer h.deinit();

    h.connect_sidecar();
    h.connect_http();

    // A site's: no development data.
    try std.testing.expect(!Failures.references_give(&h.server));
    try std.testing.expect(!h.server.references_given);
    const first = try post_given(&h);
    const second = try post_given(&h);
    // The same reference sent twice draws two seeds, neither the one
    // that follows from it, and a visitor that is not the one stated
    // (the second request names the first's, by its cookie).
    try std.testing.expect(!std.mem.eql(u8, &first.seed, &second.seed));
    try std.testing.expect(!std.mem.eql(u8, &first.seed, &seed_given(sidecar_harness.test_key)));
    try std.testing.expect(first.visitor != given.visitor);
    try std.testing.expectEqual(first.visitor, second.visitor);

    // A site's with the published key (which no start allows): still none.
    h.sm.secret_key = key_published;
    try std.testing.expect(!Failures.references_give(&h.server));

    // Development data with a key of its own: a trial run with the
    // site's key.
    h.sm.secret_key = sidecar_harness.test_key;
    h.failures_on_page("site.db");
    try std.testing.expect(!Failures.references_give(&h.server));
    try std.testing.expect(!h.server.references_given);
    const third = try post_given(&h);
    try std.testing.expect(!std.mem.eql(u8, &third.seed, &seed_given(sidecar_harness.test_key)));
    try std.testing.expect(third.visitor != given.visitor);
}

test "references given: a development server with the published key draws what it is given" {
    var h: TestHarness = undefined;
    try h.init();
    defer h.deinit();

    h.sm.secret_key = key_published;
    h.failures_on_page("site.db");
    h.connect_sidecar();
    h.connect_http();

    // Not before it is told.
    const before = try post_given(&h);
    try std.testing.expect(!std.mem.eql(u8, &before.seed, &seed_given(key_published)));
    try std.testing.expect(before.visitor != given.visitor);

    try std.testing.expect(Failures.references_give(&h.server));
    const first = try post_given(&h);
    const second = try post_given(&h);
    // The same reference sent twice draws one seed, the one that follows
    // from it under the key, and the visitor stated.
    try std.testing.expectEqualSlices(u8, &seed_given(key_published), &first.seed);
    try std.testing.expectEqualSlices(u8, &first.seed, &second.seed);
    try std.testing.expectEqual(given.visitor, first.visitor);
    try std.testing.expectEqual(given.visitor, second.visitor);

    // A request that states none draws its own, as on any server.
    h.inject_post();
    const own = h.wait_response() orelse return error.TestUnexpectedResult;
    try own.expect_ok();
    const own_call = h.sidecar.call_times[h.sidecar.call_times_count - 1];
    try std.testing.expect(!std.mem.eql(u8, &own_call.seed, &first.seed));
    try std.testing.expect(own_call.visitor != given.visitor);
    h.prepare_next_request();

    // The reference a failure's page shows is the one given.
    h.sidecar.handle_fails = true;
    var line_buffer: [reference_given.line_size]u8 = undefined;
    var body_buffer: [128]u8 = undefined;
    h.io.inject_post_with_headers(
        TestHarness.http_slot,
        "/products",
        h.post_body(&body_buffer),
        reference_given.line_write(&line_buffer, given),
    );
    const failed = h.wait_response() orelse return error.TestUnexpectedResult;
    try failed.expect_failure(.failed);
    try std.testing.expectEqual(given.reference, failed.reference().?);
}
