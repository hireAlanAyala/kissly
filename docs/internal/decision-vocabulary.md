# Decision: the words we use

The owner, 2026-12-28. One word for each part, the same in the code, the
documents and in talk. Only the server has a name that needs explaining.

**2026-12-30, the owner: DTE is now DOTS**, and "the server" where we said "the
engine". A server is what it is, and "engine" was also our word for the
browser's part.

| Word | What it is |
|---|---|
| **Kissly** | The whole product: the server, its adapters, the client, `check`, the build, the documents |
| **DOTS** | The server, written in Zig: Deterministic, Ordered, Transactional Server. It takes a request, reads, asks the application's code for a decision, saves it whole or not at all, and records it. It does not run the application's code. How it works: `dots.md` |
| **Adapter** | Anything that connects to the server. Always said with its kind: **language adapter**, **database adapter**, **client adapter**, **file adapter** |
| **Sidecar** | The process in which the application's code runs, beside the server. A language adapter starts it and speaks for it |
| **The protocol** | The messages between the server and a sidecar. It has a version |
| **Client** | The part that runs in the browser |
| **`check`** | What tests an application: its written tests, and the requests it invents |
| **Pack** | A file an application keeps: `pack`, `unpack` |
| **Plugin** | Actions put together so that several projects can use them. Not built, not designed |

What follows from it:

- An adapter connects the server to something; a plugin adds something to
  an application. A plugin is written with the same actions an application is
  made of, and needs no word of the server's.
- "Pack" is taken: a plugin is never called a pack or a package in our words.
- The word DOTS stays out of commands, imports and error messages: nobody
  needs it to build an application.
- No other part gets an acronym.

In the code the server is still `src/dte`. It becomes `src/dots` in one change of its
own, when no branch is open (`../plans/roadmap.md`).
