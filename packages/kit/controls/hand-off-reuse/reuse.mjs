// A fault in an adapter's own loop, for the kit's control `hand-off-reuse`.
//
// The process takes its CALLs from the shared memory through the native
// addon. This wraps the addon's `take`: when a CALL is taken right after
// another, with no look in between that found none waiting, the handler is
// given the bytes of the one before. It is the fault of a loop that keeps
// one buffer for what it takes. With one CALL out at a time it never shows:
// after each answer the loop looks again and finds nothing.
import Module from "node:module";

const load = Module._load;
Module._load = function (request, ...rest) {
  const loaded = load.call(this, request, ...rest);
  if (!String(request).endsWith("shm.node")) return loaded;
  let before = null;
  return new Proxy(loaded, {
    get(target, name) {
      if (name !== "take") return target[name];
      return (region, call) => {
        const args = target.take(region, call);
        const given = args !== null && before !== null ? before : args;
        before = args;
        return given;
      };
    },
  });
};
