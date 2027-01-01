// A fault in an adapter's own loop, for the kit's control `failure-early`:
// it says READY before it can answer.
//
// The process finishes its CALLs through the native addon. This wraps the
// addon's `finish`: for the first moments after the loop's first look, a
// CALL is finished with nothing, whatever its handler answered. It is the
// fault of a process that tells the server it is ready while something it
// needs is still being set up.
import Module from "node:module";

const early_ms = 400;

const load = Module._load;
Module._load = function (request, ...rest) {
  const loaded = load.call(this, request, ...rest);
  if (!String(request).endsWith("shm.node")) return loaded;
  let first = null;
  return new Proxy(loaded, {
    get(target, name) {
      if (name === "take") {
        return (region, call) => {
          first ??= Date.now();
          return target.take(region, call);
        };
      }
      if (name === "finish") {
        return (region, call, answer) =>
          target.finish(region, call, Date.now() - first < early_ms ? null : answer);
      }
      return target[name];
    },
  });
};
