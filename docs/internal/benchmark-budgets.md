# Benchmark budgets — calibration reference

Source of truth for the `assert_budget` thresholds in every
`*_benchmark.zig` file at repo root. Each file header points here;
this doc holds the actual observations.

Every figure `zig build bench` prints follows a `build:` line naming
the build it came from. `zig build bench` alone is Debug; add
`--release=safe` for the build a user's server is. devhub publishes the
release figures; the budgets below, which `unit-test` checks, are
Debug's.

## Environment (current — dev-machine Debug)

| Property | Value |
|---|---|
| OS | Linux 6.18.13-arch1-1 |
| Mode | `zig build bench` (Debug) |
| Runner class | dev machine (pre-CI) |

Budgets are **placeholders pending Phase F**, which re-runs the same
calibration on `ubuntu-22.04` under `ReleaseSafe` and regenerates this
table. Until then:

- Every budget here is `10× max(3 runs)` rounded up to a readable
  figure, per plan engineering-value-7.
- Debug-mode numbers on a quiescent dev machine are typically 2–5×
  faster than GitHub Actions `ubuntu-22.04` Debug, and 5–10× faster
  than `ReleaseSafe` where AES-NI / SIMD paths engage.
- Budgets are **generous by design** to avoid false positives on slow
  CI runners; they catch only order-of-magnitude regressions.

## Per-bench calibration

### aegis_checksum_benchmark.zig

Kernel: `dte/checksum.zig:checksum` — Aegis-128L MAC.

Smoke mode is 1 KiB; benchmark mode is 1 MiB. `assert_budget` fires
in smoke only, so calibration uses 1 KiB input (forced in benchmark
mode via `blob_size=1024 ./zig/zig build bench` to observe).

| Run | Duration |
|---|---|
| 1 | 4942 ns |
| 2 | 2976 ns |
| 3 | 4841 ns |
| max | 4942 ns |
| 10× | 49420 ns |
| **budget** | **50 000 ns** |

### crc_frame_benchmark.zig

Kernel: `dte/shm_layout.zig:crc_frame` — CRC32 of
`len (u32 LE) ++ payload`. Smoke and benchmark modes see the same
fixed size array, so observed numbers apply to both.

| Size    | Run 1    | Run 2    | Run 3    | max      | 10×       | budget       |
|---------|----------|----------|----------|----------|-----------|--------------|
| 64 B    |   1366   |    615   |    316   |   1366   |   13 660  |     15 000   |
| 256 B   |   4735   |   2103   |   1086   |   4735   |   47 350  |     50 000   |
| 1024 B  |  14722   |   8060   |   4194   |  14722   |  147 220  |    150 000   |
| 4096 B  |  54241   |  32239   |  16417   |  54241   |  542 410  |    600 000   |
| 65536 B | 260480   | 264483   | 119601   | 264483   |2 644 830  |  3 000 000   |

Note: run 1 numbers are consistently highest — cold cache on first
`zig build bench` invocation after a rebuild. Runs 2 and 3 were
warmer. The `max` row uses the actual max across the three.

Since 2026-12-26 the kernel reads eight bytes a step. Debug, one run: 196,
593, 2 179, 8 525 and 133 557 ns; ReleaseSafe: 42, 116, 413, 1 599 and
25 378 ns. The budgets stand: they are for the slowest machine that runs
the smoke mode.

### hmac_session_benchmark.zig

Kernel: `dte/auth.zig:verify_cookie` — 147-byte cookie (visitor,
user, issue time, MAC): length check, separator decode, hex decode of
the ids, the stamp and the HMAC, HMAC-SHA256 recompute over 40 bytes,
`timingSafeEql`. Fixed input (no parameter).

| Run | Duration |
|---|---|
| 1 | 2109 ns |
| 2 | 2072 ns |
| 3 | 2691 ns |
| max | 2691 ns |
| 10× | 26 910 ns |
| **budget** | **30 000 ns** |

The 130-byte cookie measured 9 516, 9 636, 9 527 and 10 796 ns on
2026-12-11 (this table's machine has since changed); the 147-byte one
8 857, 9 228 and 7 046 ns in the same session: no change past the
noise. The budget stands.

Second kernel, `revocations_check`: `dte/revocations.zig`
`check` against a full cache (256 cutoffs) for a user with no entry,
the longest scan a signed-in request makes. Calibrated 2026-12-11:

| Run | Duration |
|---|---|
| 1 | 580 ns |
| 2 | 309 ns |
| 3 | 243 ns |
| max | 580 ns |
| 10× | 5 800 ns |
| **budget** | **6 000 ns** |

### wal_parse_benchmark.zig

Kernel: `dte/wal.zig:skip_writes_section` +
`dte/pending_dispatch.zig:parse_one_dispatch` over a hand-built
in-memory body (3 writes + 2 dispatches, ~300 bytes). Fixed input.

| Run | Duration |
|---|---|
| 1 | 139 ns |
| 2 | 136 ns |
| 3 | 112 ns |
| max | 139 ns |
| 10× | 1390 ns |
| **budget** | **2000 ns** |

### route_match_benchmark.zig

Kernel: `dte/route_table.zig:find` over the routes of
`generated/project.generated.zig`, as a request's route is found. One
sample is 1,000 passes over the 5 probes, and the figure is one pass.
Smoke and benchmark modes see the same.

| Run | Duration |
|---|---|
| 1 | 1971 ns |
| 2 | 1979 ns |
| 3 | 1963 ns |
| max | 1979 ns |
| 10× | 19 790 ns |
| **budget** | **25 000 ns** |

ReleaseSafe, what a server is, 225 to 231 ns in ten runs on one
core, and 563 to 567 on one of the machine's slow cores. Until
2026-12-28 a sample was one pass over a loop of the benchmark's own,
which went on past the first match: the same machine code gave 210 to
942 ns on the tracker, and its figures from before are not to be
compared with those since.

### pack_name_benchmark.zig

Kernel: `dte/pack_name.zig:Finder` over a whole text, as every
answer of a project that uses `pack` is searched. Smoke and benchmark
modes see the same texts.

| Text | Run 1 | Run 2 | Run 3 | max | 10× | budget |
|---|---|---|---|---|---|---|
| small, 256 bytes, 1,000 times | 876 310 | 903 501 | 475 489 | 903 501 | 9 035 010 | 10 000 000 |
| ordinary, 60 KiB, 15 names | 59 205 | 59 253 | 59 309 | 59 309 | 593 090 | 600 000 |
| lookalikes, 256 KiB, 2 497 forged names | 9 072 918 | 8 887 503 | 8 906 214 | 9 072 918 | 90 729 180 | 100 000 000 |
| near, 256 KiB of the word alone | 687 401 | 741 527 | 705 589 | 741 527 | 7 415 270 | 8 000 000 |

All in ns, 2026-12-27, on a machine that others were using. ReleaseSafe,
what a server is, two runs: ordinary 10 618 and 10 982; lookalikes
867 643 and 862 962; near 104 822 and 101 053. So the dearest answer a
visitor can have searched holds the server for 0.9 ms. Small, on the same
day: 31 254 and 31 998, so a save of a form with no name in it pays 31 ns.
An application that packs nothing does not have the search compiled in.

A name that is found costs its claim too, an insert in the save's own
transaction (`Storage.pack_claim`; measured once in ReleaseSafe, SQLite in
memory, not a budget): 1.1 to 1.9 us each, 2.7 to 4.7 ms for the 2,500
that fit in one answer. Since 2026-12-28 each name is also looked up, and
found a second time to be claimed (`server_packs.zig`, `claim`): not
measured again. No visitor can cause that without a handler that writes as
many real names.

### state_machine_benchmark.zig (pipeline-tier)

Pipeline-tier. Exercises the state machine's prefetch + commit path
against in-memory SQLite. Smoke mode uses `entity_count=10, ops=50`;
benchmark mode uses `1000` / `5000`. Budgets fire on smoke mode only.

Smoke-equivalent inputs forced in benchmark mode via
`entity_count=10 ops=50 ./zig/zig build bench` for observation.

| Op              | Run 1 | Run 2 | Run 3 |  max  |   10×    | budget    |
|-----------------|-------|-------|-------|-------|----------|-----------|
| get_product     |  8871 |  8920 |  8877 |  8920 |   89 200 |  100 000  |
| list_products   | 44423 | 44567 | 44546 | 44567 |  445 670 |  500 000  |
| update_product  | 14763 | 14803 | 14804 | 14804 |  148 040 |  200 000  |

Prior budgets (500 / 2000 / 1000 µs, pre-phase-C) were 5-6× looser
than `10 × max(3 runs)` under the current discipline. Tightened as
part of the same pass that brought the file under `bench-check`.

### bridge_benchmark.zig

The sidecar bridge's parts, with the functions the server and a process
call (`shm_bus.zig`, `shm_process.zig`): publish, take, answer, collect.
The budget is on the four together for one call, per size. Calibrated
2026-12-30 in Debug at the smoke mode's inputs
(`samples=8 cycles=1 round_trip_ms=5 ./zig/zig build bench-bridge`), ns
a call:

| Size (CALL / answer) | Run 1   | Run 2   | Run 3   | max     | 10×       | budget    |
|----------------------|---------|---------|---------|---------|-----------|-----------|
| small, 200 / 300 B   |    2061 |    2085 |    2537 |    2537 |    25 370 |    30 000 |
| medium, 2 / 4 KiB    |   19885 |   20765 |   20077 |   20765 |   207 650 |   250 000 |
| large, 16 / 32 KiB   |  165181 |  163762 |  159323 |  165181 | 1 651 810 | 2 000 000 |

ReleaseSafe, the same machine, the middle of thirty runs, ns a call.
The checksum is a CALL's twice and its answer's twice, by itself; so are
the copies. With next to no bytes the four parts take 75 ns together
(`bridge_handoff_empty`).

| Size   | publish | take (Zig) | answer (Zig) | collect | checksum | copies | take (Node) | answer (Node) |
|--------|---------|------------|--------------|---------|----------|--------|-------------|---------------|
| small  |      96 |         80 |          127 |     128 |      335 |     12 |         457 |           134 |
| medium |     774 |        766 |         1586 |    1607 |     4457 |     87 |        1404 |          1453 |
| large  |    6331 |       6221 |        12687 |   12883 |    35835 |   1428 |        7904 |         12372 |

Between two processes, calls a second, one at a time and eight in flight:
1,419,000 and 3,762,000 (small), 177,000 and 375,000 (medium), 23,600 and
51,000 (large). The machine was at work for others, and the two processes
were given no processors of their own: rough figures.

Node's half is `packages/ts/test/bridge_benchmark.ts`, through the real
addon with a fixed page and no handler; its smoke run is one of
`test-adapter`'s and has no budget (it checks that every answer is
whole). These figures are compared in CI, base against head, and
reported (`decision-benchmark-tracking.md`, "The bridge's parts").

Instructions a call, the four parts together (`bridge-count` under
cachegrind): 5,376 (small), 52,839 (medium), 414,375 (large); the same
to the instruction on every run.

## Regenerating

Single command, automated across all three configurations (default,
aegis at 1 KiB smoke, state_machine at smoke-equivalent inputs):

```sh
./zig/zig build scripts -- bench-calibrate
```

This runs every bench 3 times per configuration (9 builds total,
~60–90 s in Debug) and prints per-run measurements in
markdown-spliceable form. Copy into the tables above; update the
`budget_ns_smoke_max` constant in each `*_benchmark.zig` to
`10 × max(runs)` rounded up.

The script does **not** mutate this doc or the bench constants —
the mutation step stays a deliberate human act so regenerations
are visible in git diffs and reviewable.

## Invariants worth preserving when regenerating

- **3 runs minimum.** Single-run numbers hide cold-cache variance;
  we've seen 4× spread between run 1 and run 3.
- **max, not median.** Budget guards the worst observed case so a
  cold CI run doesn't false-positive.
- **Round up.** `max × 10` is a sketch; round to a readable figure
  (15_000, 50_000, 3_000_000) so the constant is legible at the
  call site.
- **Rerun after any change to the kernel.** A budget is a property
  of the kernel, not the bench file. If `crc_frame` gains a branch,
  recalibrate.
