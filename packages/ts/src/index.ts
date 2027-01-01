// kissly — public API for TypeScript handlers.
//
// Handlers import types and utilities from "kissly":
//   import type { RouteRequest, HandleContext, WriteDb } from "kissly";
//   import { assert, value } from "kissly";
//   import { action, worker } from "kissly";

export type {
  Now,
  NowMicros,
  Random,
  CallOrder,
  RouteRequest,
  RouteResult,
  PrefetchContext,
  PrefetchQuery,
  PrefetchDb,
  HandleContext,
  WriteDb,
  WriteOptions,
  Workers,
  Actions,
  WorkerContext,
  WorkerEnded,
  WorkerFailure,
  ReadDb,
  RenderContext,
} from "./types.js";

export { assert } from "./assert.js";

export { matchRoute } from "./routing.js";

// What a render writes its answer on (its second parameter), and the
// encoder of a signal's first value for a script.
export { value, type Page, type Shown } from "./items.js";

// One specifier for each of these modules everywhere in the package: the
// sidecar, the worker host and the handlers must load the same one.
export { worker } from "./worker.js";
export { action } from "./action.js";
export { pack, unpack, type Packed } from "./pack.js";
