# What we hand out: our comments and tests come out

Planned 2027-01-01, not begun. The owner: "Yes make a plan for that", after choosing that
the adapters are private and that the server, the scanner and `kissly check` stay public.
It waits behind Kissly compiling itself and the batch of SDK mends.

**Why.** An installed Kissly puts 10.3 MB of our source on a developer's disk. AI reads code
well, compiled or not. What it cannot work out is why we did it so, what we measured and what
we dropped: that is in our comments and tests, half of those bytes.

**What an honest developer keeps.** They read all the code that runs on their computer.
Errors lead to the same lines, and the programs made are the same, byte for byte.

## Steps, each landing alone

- [ ] **1. The list, and the test that holds it.** The test unpacks all that the CLI carries
  and writes, and every file must be of one kind: source without comments, the names a
  developer uses with their comments, a page to read, or a compiled file. It refuses a file
  that is on no list, a comment outside the second kind, a test of ours, and any mention of
  a private page, a plan or the owner. It begins by writing down what is there today, and
  each step below makes that shorter.
- [ ] **2. Comments out of the Zig files**, as `src/source_archive.zig` packs them: an empty
  line for each, so that no line moves. Tried: all 316 files still compile, and the shared
  core is the same, byte for byte. Test: the server and the core built from what is handed
  out equal those built from the repository.
- [ ] **3. Comments out of Rust and TypeScript.** A reader for each, of their strings and
  block comments too: the trial's simple one had to skip 21 of 39 Rust files. Kept: what an
  editor shows beside a name the developer uses.
- [ ] **4. Our tests out**, and the helpers that only tests import.
- [ ] **5. The shared core carried compiled.** First `kissly check` stops reading its source.
  Tried, and works for Rust and Zig; TypeScript has it already. Least gain, so last.

About a working day for the list, three for 2 and 3, two for 4 and one for 5: guesses, from
trials that did a part of each.

## Rules

- The notices of TigerBeetle and SQLite stay, whatever else goes.
- One tool makes this and the public repository's copy, with a list for each. It is made
  once, with the marks on comments that the owner asked for (`todo.md`, "Kissly open source
  ready").
- Our own repository keeps every comment. Nothing is taken out by hand.
- Not done: a compiled server, TypeScript made short, and names taken out of the programs.
  Each makes a developer's errors or trust worse, and hides little.
