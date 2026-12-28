# Decision: the words we use

The owner, 2026-12-28. One word for each part, the same in the code, the
documents and in talk. Only the engine has a name that needs explaining.

| Word | What it is |
|---|---|
| **Kissly** | The whole product: the engine, its adapters, the client, `check`, the build, the documents |
| **DTE** | The engine, written in Zig: the Deterministic Transaction Engine. It takes a request, reads, asks the application's code for a decision, saves it whole or not at all, and records it. It does not run the application's code |
| **Adapter** | Anything that connects to the engine. Always said with its kind: **language adapter**, **database adapter**, **client adapter**, **file adapter** |
| **Sidecar** | The process in which the application's code runs, beside the engine. A language adapter starts it and speaks for it |
| **The protocol** | The messages between the engine and a sidecar. It has a version |
| **Client** | The part that runs in the browser |
| **`check`** | What tests an application: its written tests, and the requests it invents |
| **Pack** | A file an application keeps: `pack`, `unpack` |
| **Plugin** | Actions put together so that several projects can use them. Not built, not designed |

What follows from it:

- An adapter connects the engine to something; a plugin adds something to
  an application. A plugin is written with the same actions an application is
  made of, and needs no word of the engine's.
- "Pack" is taken: a plugin is never called a pack or a package in our words.
- The word DTE stays out of commands, imports and error messages: nobody
  needs it to build an application.
- No other part gets an acronym.

In the code the engine is still `src/framework`; the rename to Kissly
(`../plans/mvp-map.md`) brings it to these words.
