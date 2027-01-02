// Route matching — shared across all sidecar language implementations.
// `matchRoute` is dte/parse.zig's match_route(), held to it by
// route_match_vectors.json; `routeOrder` and `routeFind` are
// dte/route_table.zig's `before` and `find`, held to them by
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
 * The order of a project's routes (`before`, src/dte/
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

/** A route's place in a `RouteIndex`, and where its path has its `:id`:
 *  which segment, or -1. */
interface RoutePlace<Route> { route: Route; order: number; idSegment: number }

/** One place in the tree of the patterns' segments: what follows it, by
 *  fixed text and by a parameter of any name, and the route whose pattern
 *  ends there. */
interface RouteNode<Route> {
  fixed: Map<string, RouteNode<Route>>;
  parameter: RouteNode<Route> | null;
  ends: RoutePlace<Route> | null;
}

/** A project's routes, made once (`routeIndex`): by method, a tree. */
export type RouteIndex<Route> = ReadonlyMap<string, RouteNode<Route>>;

/**
 * The index of `routes`, which are in `routeOrder`. A process answers
 * every request by it: with each route tried in turn, a project of 900
 * actions spent most of this process's time here.
 */
export function routeIndex<Route extends { method: string; pattern: string }>(
  routes: readonly Route[],
): RouteIndex<Route> {
  const empty = (): RouteNode<Route> => ({ fixed: new Map(), parameter: null, ends: null });
  const index = new Map<string, RouteNode<Route>>();
  routes.forEach((route, order) => {
    let node = index.get(route.method);
    if (node === undefined) index.set(route.method, node = empty());
    const segments = pathSegments(route.pattern);
    for (const segment of segments) {
      if (segment.startsWith(":")) {
        node = node.parameter ??= empty();
      } else {
        let next = node.fixed.get(segment);
        if (next === undefined) node.fixed.set(segment, next = empty());
        node = next;
      }
    }
    // The build refuses two that take the same addresses.
    if (node.ends !== null) {
      throw new Error("error[handlers_stale]: what was built here cannot be used\n" +
        `  = cause: two routes take the same addresses: ${route.method} ${route.pattern}\n` +
        "  = help: `kissly build` writes it again");
    }
    node.ends = { route, order, idSegment: segments.lastIndexOf(":id") };
  });
  return index;
}

/** The segments of a path that begins with a slash: none for "/". */
function pathSegments(path: string): string[] {
  return path === "/" ? [] : path.slice(1).split("/");
}

/**
 * The one route a request is for, or null: the first, in `routeOrder`,
 * whose method and pattern match, and whose `:id` is an id. Its `route`
 * may still refuse the request; no other route is then tried.
 */
export function routeFind<Route>(
  index: RouteIndex<Route>, method: string, rawPath: string,
): Route | null {
  const root = index.get(method);
  if (root === undefined || rawPath[0] !== "/") return null;
  const query = rawPath.indexOf("?");
  const segments = pathSegments(query >= 0 ? rawPath.slice(0, query) : rawPath);
  return placeFind(root, segments, 0)?.route ?? null;
}

/** The first of the routes under `node` that the segments from `depth`
 *  on match. As deep as the patterns are, which the build bounds. */
function placeFind<Route>(
  node: RouteNode<Route>, segments: string[], depth: number,
): RoutePlace<Route> | null {
  if (depth === segments.length) {
    const ends = node.ends;
    if (ends === null || ends.idSegment < 0) return ends;
    return idParse(segments[ends.idSegment]) === null ? null : ends;
  }
  const segment = segments[depth];
  // "//", or a slash at the end: no pattern has an empty segment.
  if (segment === "") return null;
  const next = node.fixed.get(segment);
  const fixed = next === undefined ? null : placeFind(next, segments, depth + 1);
  const parameter = node.parameter === null
    ? null : placeFind(node.parameter, segments, depth + 1);
  if (fixed === null) return parameter;
  return parameter === null || fixed.order < parameter.order ? fixed : parameter;
}

const idPattern = /^[0-9a-f]{32}$/;
const idZero = "0".repeat(32);

/**
 * An id as `route` returns it, as a handler sees it: 32 lowercase hex
 * digits once its dashes are removed. Lowercase only, as the server
 * reads a path's `:id` (`id_parse`, src/dte/parse.zig). Null for
 * anything else, a value that is not a string included: no padding, no
 * digits dropped. 32 zeros are no id either: no id is written so on the
 * wire, and is null to a handler.
 */
export function idParse(id: unknown): string | null {
  if (typeof id !== "string") return null;
  const digits = id.replace(/-/g, "");
  return idPattern.test(digits) && digits !== idZero ? digits : null;
}
