// Cross-language route matching test — verifies TypeScript matchRoute()
// against shared test vectors from dte/parse.zig.
//
// Usage: npx tsx packages/ts/test/routing_test.ts
//
// If this fails, the TypeScript matchRoute() diverges from Zig's match_route().

import { idParse, matchRoute, routeFind, routeIndex, routeOrder } from "../src/routing.ts";
import { readFileSync } from "fs";
import { vectorPath } from "./vectors_folder.ts";

const vectors = JSON.parse(
  readFileSync(vectorPath("route_match_vectors.json"), "utf-8"),
);

let passed = 0;
let failed = 0;

function assert(ok: boolean, msg: string): void {
  if (ok) {
    passed++;
  } else {
    failed++;
    console.error("FAIL:", msg);
  }
}

// Positive cases: path + pattern should match with expected params.
for (const v of vectors.match) {
  const result = matchRoute(v.path, v.pattern);
  if (result === null) {
    assert(false, `expected match: path=${v.path} pattern=${v.pattern}`);
    continue;
  }

  // Check all expected params are present and correct.
  const expectedKeys = Object.keys(v.params);
  const gotKeys = Object.keys(result);

  assert(
    expectedKeys.length === gotKeys.length,
    `param count: path=${v.path} pattern=${v.pattern} expected=${expectedKeys.length} got=${gotKeys.length}`,
  );

  for (const key of expectedKeys) {
    assert(
      result[key] === v.params[key],
      `param ${key}: path=${v.path} pattern=${v.pattern} expected=${v.params[key]} got=${result[key]}`,
    );
  }
}

// Negative cases: path + pattern should NOT match.
for (const v of vectors.no_match) {
  const result = matchRoute(v.path, v.pattern);
  assert(
    result === null,
    `expected no match: path=${v.path} pattern=${v.pattern} reason=${v._reason}`,
  );
}

// A table of routes and the one each request is for, as the server
// answers (src/dte/route_table.zig), and the build's order of the
// table, whatever order the routes come in.
{
  const table = JSON.parse(
    readFileSync(vectorPath("route_table_vectors.json"), "utf-8"),
  );
  const routes: { operation: string; method: string; pattern: string }[] = table.routes.map(
    (route: any) => ({ operation: route.action, method: route.method, pattern: route.pattern }));
  const names = (list: { operation: string }[]) => list.map((route) => route.operation).join(" ");
  for (let turn = 0; turn < routes.length; turn++) {
    const turned = [...routes.slice(turn), ...routes.slice(0, turn)].reverse().sort(routeOrder);
    assert(names(turned) === names(routes), `order: ${names(turned)}`);
  }
  assert(table.requests.length > 0, "requests");
  for (const request of table.requests) {
    const found = routeFind(routeIndex(routes), request.method, request.target)?.operation ?? null;
    assert(found === request.action,
      `${request.method} ${request.target}: ${found}, not ${request.action}`);
  }
}

// The index (`routeIndex`) against what it stands for: each route tried in
// turn, the first that matches being the one, over tables and addresses
// made from a seed. That was the SDK's way until 2027-01-01.
{
  type Route = { operation: string; method: string; pattern: string };
  const inTurn = (routes: Route[], method: string, path: string): Route | null => {
    for (const route of routes) {
      if (route.method !== method) continue;
      const params = matchRoute(path, route.pattern);
      if (params === null) continue;
      if (params.id === undefined || idParse(params.id) !== null) return route;
    }
    return null;
  };
  let state = 20270101;
  // Park and Miller's: enough to pick with, and the same everywhere.
  const pick = (below: number): number => {
    state = (state * 48271) % 2147483647;
    return state % below;
  };
  const id = "0123456789abcdef0123456789abcdef";
  const words = ["a", "b", "a", "b", "ab", "new", "constructor", "__proto__", id];
  const names = [":id", ":ref", ":name"];
  const others = [...words, "", "12", "A", ":id", id.toUpperCase(), "0".repeat(32)];
  let found = 0;
  let several = 0;
  for (let table = 0; table < 400; table++) {
    const routes: Route[] = [];
    const taken = new Set<string>();
    for (let count = pick(40); count > 0; count--) {
      let pattern = "";
      for (let segments = pick(5); segments > 0; segments--) {
        pattern += "/" + (pick(3) === 0 ? names[pick(names.length)] : words[pick(words.length)]);
      }
      if (pattern === "") pattern = "/";
      const method = pick(2) === 0 ? "get" : "post";
      // The build refuses two that take the same addresses.
      const addresses = method + pattern.replace(/:[a-z]+/g, ":");
      if (taken.has(addresses)) continue;
      taken.add(addresses);
      routes.push({ operation: `action_${routes.length}`, method, pattern });
    }
    if (table % 2 === 0) routes.sort(routeOrder);
    const index = routeIndex(routes);
    for (let count = 0; count < 200; count++) {
      let path = "";
      if (routes.length > 0 && pick(8) > 0) {
        path = routes[pick(routes.length)].pattern.replace(/:[a-z]+/g, () =>
          pick(2) === 0 ? id : others[pick(others.length)]);
      } else {
        for (let segments = pick(6); segments > 0; segments--) {
          path += "/" + others[pick(others.length)];
        }
      }
      path += ["", "", "", "", "/", "//", "/a", "?a=/b", "?"][pick(9)];
      if (pick(20) === 0) path = path.slice(1);
      for (const method of ["get", "post", "put"]) {
        const expected = inTurn(routes, method, path);
        const actual = routeFind(index, method, path);
        if (expected !== null) found++;
        const matching = routes.filter((route) =>
          route.method === method && matchRoute(path, route.pattern) !== null);
        if (matching.length > 1) several++;
        if (actual === expected) continue;
        assert(false, `index: ${method} ${JSON.stringify(path)}: ` +
          `${actual?.pattern}, not ${expected?.pattern} of ` +
          routes.map((route) => `${route.method} ${route.pattern}`).join(", "));
      }
    }
  }
  assert(found > 10_000, `index: ${found} addresses were a route's`);
  assert(several > 1_000, `index: ${several} addresses had several routes`);

  let refused = false;
  try {
    routeIndex([
      { method: "get", pattern: "/orders/:id" }, { method: "get", pattern: "/orders/:ref" },
    ]);
  } catch { refused = true; }
  assert(refused, "index: two routes that take the same addresses");
}

// A late route of a large table costs what an early one does: counted, in
// the steps the lookup takes, not timed.
{
  const routes = Array.from({ length: 1000 }, (_, at) => (
    { method: "get", pattern: `/page_${at}/:id` }));
  const index = routeIndex(routes);
  const get = Map.prototype.get;
  const steps = (path: string): number => {
    let count = 0;
    Map.prototype.get = function (key) { count++; return get.call(this, key); };
    try { routeFind(index, "get", path); } finally { Map.prototype.get = get; }
    return count;
  };
  const id = "0123456789abcdef0123456789abcdef";
  for (const route of [routes[0], routes[500], routes[999], { pattern: "/page_1000/:id" }]) {
    const count = steps(route.pattern.replace(":id", id));
    // The method's, and one for each segment.
    assert(count <= 3, `index: ${route.pattern} took ${count} steps`);
  }
}

// Query string stripping: path with ?key=value should match pattern without it.
{
  const result = matchRoute("/products?q=widget", "/products");
  assert(result !== null, "query string: /products?q=widget should match /products");
}
{
  const result = matchRoute("/products/abc123?format=json", "/products/:id");
  assert(result !== null, "query string with param: should match");
  if (result) {
    assert(result.id === "abc123", "query string param extraction: id should be abc123, got " + result.id);
  }
}
{
  const result = matchRoute("/?", "/");
  assert(result !== null, "root with empty query string should match /");
}

// --- Method enum mapping (cross-language contract) ---
// Verify the method_vectors.json matches what the dispatch uses.
{
  const methodVectors = JSON.parse(
    readFileSync(vectorPath("method_vectors.json"), "utf-8"),
  );
  const expectedMethods = ["get", "put", "post", "delete"];
  assert(
    JSON.stringify(methodVectors.methods) === JSON.stringify(expectedMethods),
    `method vectors mismatch: got ${JSON.stringify(methodVectors.methods)}, expected ${JSON.stringify(expectedMethods)}`,
  );
}

console.log(`${passed} passed, ${failed} failed`);
if (failed > 0) process.exit(1);
