# Decision: Annotation-driven routing — one syntax for all languages

## Status: Adopted (2026-03-26)

## Context

Route metadata must be declared per handler. With multiple sidecar
languages (TypeScript, future Python/Go), the declaration mechanism
must be language-agnostic.

## Decision

Every handler — Zig, TypeScript, Python — declares its route with
comment annotations:

```
// [route] .get_product
// match GET /products/:id
// query q                    (optional — extracts query params)
```

The annotation scanner parses these from any language (`//`, `#`, `--`
comment prefixes). Two outputs:
- `generated/manifest.json` → TypeScript adapter → `dispatch.generated.ts`
- `generated/routes.generated.zig` → Zig pipeline reads at comptime

Handlers receive pre-extracted params: `route(params, body)`. The
framework handles all URL parsing — path segments, query strings.
Handlers don't import match_route or parse query strings manually.

## `// query` annotations

Query params are extracted into `RouteParams` alongside path params.
The handler doesn't know whether a param came from the path or the
query string:

```zig
// match GET /products
// query q
// query cursor
pub fn route(params: t.RouteParams, body: []const u8) ?t.Message {
    if (params.get("q")) |q| {
```

One operation reads its optional parameters (GET /products: a listing,
or with `?q=` a search) without URL hacks (/products/search) or path
param shims.

## Generated routes table

`routes.generated.zig` includes `@import` for handler modules:
```zig
.{ .operation = .get_product, .method = .get, .pattern = "/products/:id",
   .query_params = &.{}, .handler = @import("../handlers/get_product.zig") },
```

Comptime assertions verify:
- Every Operation has a route entry (missing annotation = compile error)
- Path params + query params fit RouteParams (overflow = compile error)

## One address, one action

Owner, 2026-12-26 (`docs/plans/syntax-audit.md`, "2. Route"). The
address decides which action a request is for, from the annotations
alone. A `route` that returns null has refused the request; it is not
offered to another action.

- **Fixed text wins over a parameter.** `/products/new` over
  `/products/:name`. One route wins over another when it has fixed text
  wherever the two differ.
- **An `:id` matches an id only**, 32 hex digits, dashes or not. So
  `/products/new` and `/products/:id` never match one address.
- **Two that neither wins are refused by the build.** `/a/:x/c` and
  `/a/b/:y` both match `/a/b/c` (`route_ambiguous`), and two patterns
  that match all of the same addresses are one (`route_shared`).

The rule is `src/framework/route_table.zig`. The build writes the table
with the winner first, on every machine in one order; the server and
`tiger-web check` take the first route that matches, and so does each
SDK, which is held to `packages/vectors/route_table_vectors.json`. An
SDK given a one-trip CALL for an action its own table does not find by
the address fails the CALL: the two do not agree, and no handler runs.

Before, a `route` could decline with null and the next route that
matched was tried (`rerouted`). The flag stays in the protocol for its
other use: the same action, whose prefetch asks for other rows than the
server read.

## Why not comptime constants on handlers

Previously Zig handlers had `pub const route_method`/`route_pattern`.
These were redundant with annotations, required cross-validation, and
weren't available for non-Zig languages. One source of truth (annotations)
eliminates the mismatch class of bugs.

The performance difference is unmeasurable — pattern matching is not
the bottleneck in any HTTP server. One code path for all languages,
one place to test, is worth more than theoretical zero-overhead routing.

## Consequences

- Scanner must run before compilation (generated files committed, CI
  freshness check: `zig build scan` + `git diff --exit-code generated/`)
- New handler: create file with annotations, run scanner, handler appears
- New language adapter: read manifest.json, implement matchRoute, verify
  against route_match_vectors.json (cross-language test vectors)
- Handlers tuple in app.zig stays for PrefetchCache type construction
  (separate concern from routing, Zig deduplicates @import)
