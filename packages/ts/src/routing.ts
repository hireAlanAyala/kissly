// Route matching — shared across all sidecar language implementations.
// `matchRoute` is framework/parse.zig's match_route(), held to it by
// route_match_vectors.json; `routeOrder` and `routeFind` are
// framework/route_table.zig's `before` and `find`, held to them by
// route_table_vectors.json. The server decides with those which action
// a request is for, and says so in a one-trip CALL: this must be the
// same action.
//
// The matching algorithm: split pattern and path by /, match literal
// segments exactly, extract :param values. Reject if segment counts
// differ, if a literal doesn't match, or if a param segment is empty.
// Query strings are stripped before matching.

/**
 * Match a request path against a route pattern, extracting :param values.
 * Returns params object or null if no match.
 *
 * Examples:
 *   matchRoute("/products/abc123", "/products/:id")  → { id: "abc123" }
 *   matchRoute("/orders", "/products")               → null
 *   matchRoute("/products?q=foo", "/products")       → {}
 */
export function matchRoute(
  rawPath: string,
  pattern: string,
): Record<string, string> | null {
  if (rawPath.length === 0 || rawPath[0] !== "/") return null;

  // Strip query string before matching — framework concern, not handler concern.
  // Native Zig pipeline strips query string in http.zig before match_route.
  const qmark = rawPath.indexOf("?");
  const path = qmark >= 0 ? rawPath.slice(0, qmark) : rawPath;

  // Root pattern matches root path only.
  if (pattern === "/") {
    return path === "/" ? {} : null;
  }

  const patSegs = pattern.slice(1).split("/");
  const pathSegs = path.slice(1).split("/");

  if (patSegs.length !== pathSegs.length) return null;

  const params: Record<string, string> = {};
  for (let i = 0; i < patSegs.length; i++) {
    const pat = patSegs[i];
    const val = pathSegs[i];
    if (pat.startsWith(":")) {
      if (val.length === 0) return null;
      params[pat.slice(1)] = val;
    } else {
      if (pat !== val) return null;
    }
  }
  return params;
}

/**
 * The order of a project's routes (`before`, src/framework/
 * route_table.zig): of two that match one address, the one with more
 * fixed text comes first, and wins. The build has refused two of which
 * neither wins. Then by the action's name.
 */
export function routeOrder(
  a: { operation: string; pattern: string }, b: { operation: string; pattern: string },
): number {
  const exact = exactness(b.pattern) - exactness(a.pattern);
  if (exact !== 0) return exact;
  return a.operation < b.operation ? -1 : a.operation > b.operation ? 1 : 0;
}

/** The segments of a pattern, those of fixed text counted twice. */
function exactness(pattern: string): number {
  let score = 0;
  for (const segment of pattern.split("/")) {
    if (segment !== "") score += segment.startsWith(":") ? 1 : 2;
  }
  return score;
}

/**
 * The one route of `routes`, in `routeOrder`, that a request is for, or
 * null: the first whose method and pattern match, and whose `:id` is an
 * id. Its `route` may still refuse the request; no other route is then
 * tried.
 */
export function routeFind<Route extends { method: string; pattern: string }>(
  routes: readonly Route[], method: string, path: string,
): Route | null {
  for (const route of routes) {
    if (route.method !== method) continue;
    const params = matchRoute(path, route.pattern);
    if (params === null) continue;
    if (params.id === undefined || idParse(params.id) !== null) return route;
  }
  return null;
}

const idPattern = /^[0-9a-f]{32}$/;
const idZero = "0".repeat(32);

/**
 * An id as `route` returns it, as a handler sees it: 32 lowercase hex
 * digits once its dashes are removed. Lowercase only, as the server
 * reads a path's `:id` (`id_parse`, src/framework/parse.zig). Null for
 * anything else, a value that is not a string included: no padding, no
 * digits dropped. 32 zeros are no id either: no id is written so on the
 * wire, and is null to a handler.
 */
export function idParse(id: unknown): string | null {
  if (typeof id !== "string") return null;
  const digits = id.replace(/-/g, "");
  return idPattern.test(digits) && digits !== idZero ? digits : null;
}
