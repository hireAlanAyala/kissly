//! Why a start is refused, and why a running server ends: the errors of
//! `start`, and of what a command finds wrong with a site's data as a
//! start would. One list of names, and the one function that prints them.
//! The words are where each is raised: `migrations.zig`,
//! `database_lock.zig`, `data_folder.zig`, `start_refusal.zig`, `main.zig`
//! and others. The shape: `stdx/error_shape.zig`.

const std = @import("std");
const stdx = @import("stdx");

/// What can be searched for, and never changes its meaning. A name that is
/// a command's too (`command_error.zig`) says the same there.
pub const Name = enum {
    // What a start is given.
    address_missing,
    address_invalid,
    address_not_here,
    address_ipv6_off,
    port_in_use,
    port_denied,
    secret_key_missing,
    secret_key_known,
    secret_key_size,
    data_missing,
    data_name_long,
    argument_value,
    /// `--failures` keeps more of each, and .framework keeps none.
    failures_none,
    /// `--trace` and `--trace-max` go together.
    trace_unbounded,

    // The project it is started in, and .framework.
    project_missing,
    package_missing,
    packages_missing,
    node_missing,
    node_old,
    build_differs,
    /// The tables the program is linked with (`tables_refusal.zig`).
    tables_other,
    tables_refused,
    handlers_other,
    setting_form,
    setting_unknown,
    setting_gone,
    setting_twice,
    setting_empty,
    setting_invalid,
    settings_unread,

    // The folder of the data, and the files in it.
    folder_missing,
    folder_closed,
    folder_other_user,
    file_other_user,
    data_is_file,
    data_in_project,
    data_in_memory,
    data_in_container,
    data_on_network,
    disk_full,
    database_missing,
    database_exists,
    database_gone,
    database_empty,
    database_link,
    database_linked,
    database_not_file,
    database_not_writable,
    database_not_created,
    database_unopened,
    database_in_use,
    database_locked,
    database_moved,
    database_damaged,
    not_a_database,
    /// The disk could not read or write it.
    database_fault,
    database_setting,

    // What an earlier start or command left unfinished.
    reset_stopped,
    restore_running,
    restore_stopped,
    rescue_running,
    rescue_stopped,
    saves_elsewhere,
    database_overwritten,

    // Its migrations.
    database_newer,
    database_unrecorded,
    migration_changed,
    migration_replaced,
    migration_failed,
    tables_changed,
    foreign_keys_broken,
    foreign_keys_unread,

    // Its log.
    log_not_ours,
    log_version,
    log_entry_unknown,
    log_other_database,
    log_other_moment,
    log_unexpected,
    log_unnamed,
    log_unsettled,

    // Packed files.
    pack_unused,
    pack_missing,
    /// No --pack-delete-days, and no --pack-hour-...
    pack_delete_days_missing,
    pack_hour_missing,
    pack_key_missing,
    pack_key_lost,
    pack_folder,
    bucket_address,
    bucket_name,
    bucket_key_id,
    bucket_secret,
    bucket_calls,
    bucket_refused,
    clock_wrong,

    // A trial, and what its start runs (`--run`).
    run_unknown,
    run_twice,
    run_empty,
    run_on_site,
    trial_unread,

    // Why a server that had started ends.
    /// Said by a server that goes on too, which kills the one process and
    /// starts another (`supervisor.zig`).
    handlers_late,
    /// A process that answers the handlers ends again and again, soon after
    /// it is ready. The server goes on.
    handlers_ending,
    /// A handler file does not load. These are said by the process that
    /// loads it (`packages/ts/src/load_failure.ts`, `dispatch.ts`).
    handlers_unbuilt,
    handlers_stale,
    handlers_syntax,
    handlers_import,
    handlers_threw,
    /// Its database's file was taken from under it.
    database_lost,
    rescue_failed,
    server_failed,
};

/// One error, whole. `format` is everything after `error[name]: `.
pub fn write(
    writer: anytype,
    comptime name: Name,
    comptime format: []const u8,
    args: anytype,
) !void {
    comptime stdx.error_shape.check(format);
    try writer.print("error[" ++ @tagName(name) ++ "]: " ++ format, args);
}

test "start error: a name, then the words as they are given" {
    var text = std.ArrayList(u8).init(std.testing.allocator);
    defer text.deinit();

    try write(text.writer(), .port_in_use, "port {d} is taken\n  = help: another\n", .{3000});
    try std.testing.expectEqualStrings(
        "error[port_in_use]: port 3000 is taken\n  = help: another\n",
        text.items,
    );
}
