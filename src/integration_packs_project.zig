//! The shop, as an application that packs files: the project of the server
//! that `integration_packs_tests.zig` starts. No example packs any yet:
//! the page's side of it is not built (`docs/plans/pack.md`).
//!
//! The shop's `create_product` saves whatever text it is given, which is
//! all that a file's name is to a handler.

const shop = @import("shop");

pub const uses_pack = true;
/// As a project whose handle deletes one: its start is asked the days
/// (`--pack-delete-days`), and `create` says so.
pub const uses_pack_delete = true;

pub const Operation = shop.Operation;
pub const Status = shop.Status;
pub const registry_checksum = shop.registry_checksum;
pub const build_digest = shop.build_digest;
pub const routes = shop.routes;
pub const prefetch_specs = shop.prefetch_specs;
pub const worker_timeouts_ms = shop.worker_timeouts_ms;
pub const worker_failures = shop.worker_failures;
pub const worker_operations = shop.worker_operations;
pub const live_operations = shop.live_operations;
pub const prefetch_keys = shop.prefetch_keys;
pub const operation_statuses = shop.operation_statuses;
pub const cron_intervals_ms = shop.cron_intervals_ms;
pub const handlers = shop.handlers;
pub const body_max = shop.body_max;
pub const schema = shop.schema;
pub const benchmark_load = shop.benchmark_load;
