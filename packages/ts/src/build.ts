// kissly/build — what the build's own code imports, and no action.
//
// The build rewrites a project's files into the copies that run
// (`src/client_build.zig`). Where a copy needs a function of the SDK that
// no developer calls, the build writes the call and imports the function
// from here, under a name of its own, on the copy's first line. It is
// apart from the index so that it is no part of what a developer is
// given (`packages/vectors/surface.json` lists the index).

// The encoder of a signal's first value: `sig name = ${x};` runs as
// `${__k_signal_value((x), "name")}`.
export { signalValue } from "./items.js";
