# An adapter and the versions of its language

**An adapter works with its language's oldest supported version and every newer
one. Upgrading the language never means changing the adapter** (owner,
2026-12-29). A developer upgrades when they like, and Kissly is not in the way.

## The rules, for every adapter

1. **"This version or newer", never one exact version.** The adapter names the
   oldest version it works with, in one place. A start on an older one is
   refused in words, before anything is changed.
2. **The oldest and the newest are tested**, on every change: the whole test
   project, not a part. When the language brings out a long-term version, it
   joins the tests before we say it works.
3. **Only what the language promises to keep.** Compiled code uses the
   interface that stays the same between versions (Node-API for Node, the stable
   ABI for Python), and never the runtime's inside. Where there is none, the
   adapter does without compiled code, or compiles it on the person's
   machine.
4. **The build reads the language's new syntax, or says that it cannot.** Our
   build reads the developer's code itself, so this is where a new version of
   the language breaks us first. New syntax is tried when the version comes
   out. What the build cannot read it refuses by name; it is never misread.
5. **Few packages, each with its reason.** What an adapter asks a new project
   to install is our choice and not the language's cost. A package goes when the
   language can do its work itself.
6. **The oldest version rises when its makers stop mending it**, said in the
   changelog one release ahead, and never in a small release.
7. **The first install is measured in three parts**: Kissly's core, what the
   adapter chose to install, and what the language itself needs. The first
   two are ours to shorten. Only the third is what a developer accepts by
   choosing the language, and it is the figure shown beside the others when
   they choose.

What makes it possible: the server speaks to an adapter in bytes that know no
language and no version (`decision-multi-language-sidecar.md`), and one core
does the work under every adapter (`decision-adapter-core.md`).

## TypeScript today

| Rule | State |
|---|---|
| 1 | Holds: Node 22 or later (`node_major_min` in `src/project_tools.zig`), checked at the start |
| 2 | Holds from the first run of the workflow that has it: Node 22 and Node 26, the newest (long-term since 2026-10-28), run the adapter's tests, the example's build and all of `test-project` (`.github/workflows/ci.yml`; tidy fails a workflow that drops one). When 27 is out (2027-04-22), the 26 there becomes 27 |
| 3 | Holds: the one compiled piece, `packages/ts/native/shm.c`, uses Node-API |
| 4 | Partly: a misreading was mended in #180 (regular expressions). Nothing tries new syntax when a version comes out |
| 5 | Three packages: `typescript` (23 MB), `tsx` with `esbuild` (12 MB), `@types/node` (3 MB). Newer versions of Node run much TypeScript without `tsx`: to be tried |
| 7 | Being measured |

- [x] Node's newest beside 22 in the tests (`test-project`, the adapter's own):
  26, not 24, which is no longer the newest.
- [ ] Try whether `tsx` can go. Since 2027-01-01 no process that runs handlers loads it: what
  is left is the project's own unit tests, and the esbuild it brings, which the build uses.
