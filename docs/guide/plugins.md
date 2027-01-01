# Plugins: a whole feature, copied in

**Need a function? Use a package. Need a service? Use its API. Want a whole feature
you can change? Copy a plugin.**

A plugin is a folder of actions, tables and tests that you copy into your
project: sign-in, comments, a blog. You never need one. There is no package manager and no
command: from the copy on, it is your code.

There is no official plugin yet. One written in TypeScript works today, in a
TypeScript project. Plugins written in Zig, for a project in any language, are
being built.

## Why a copy and not a package

- **You keep control.** Nothing changes until you change it. No update arrives
  by itself, and nobody can break your site by taking a package down.
- **An AI can edit it easily.** All of it is in your project, written like the
  rest: it can read the feature whole, change what you ask for, and run its
  tests. Code inside a package can only be worked around.
- **You can make it yours.** Another word on the page, another column, a step
  taken out: edit the file.

**The price: nobody updates it for you**, not even for a fault in security. See
[When a fault is found](#when-a-fault-is-found).

## What is in the folder

| File | What it is |
|---|---|
| `PLUGIN.md` | What comes in, what it needs, how to connect it, what it does not do |
| `FAULTS.md` | Its known faults, by version |
| `tables.sql` | Its tables |
| `src/` | Its actions |
| `tests/` | Its tests, which `kissly check` runs with yours |
| `yours/` | The file you fill in: your choices, your keys' names, your addresses |

## Take one in

1. **Read it first.** It can do whatever your own code can.
2. **Commit your work**, so that you see what came in.
3. **Copy it.** `-n` writes over nothing:

   ```
   cp -rn ../comments/src/. src/
   cp -rn ../comments/tests/. tests/
   git status
   ```

4. **Add its tables** to the end of `schema.sql`, and again as your next
   migration ([why both](changing-a-live-site.md)).
5. **Copy the file in `yours/` to `src/`**, and fill it in.
6. **Run `kissly check`.** The build finds the new actions as it finds yours:
   there is nothing to register. It refuses a missing table, and an action or an
   address that you have already.

Then connect it. Your pages meet a plugin through its addresses and its actions,
as they meet your own:

```html
<body onload="action.comments_show(post, {})">
<div id="comments"></div>
```

`post` is a signal that your page's `render` fills in, as in
[update one part](update-one-part.md).

## When a fault is found

Your copy does not change, and nothing tells you. The first line of each file says
where it came from:

```
// from: comments 1, for Kissly 0.1.0, SQLite, 2026-12-29
```

Hold that version against the author's newest `FAULTS.md`, which says what to do in
your copy. Do it for whatever signs people in or takes money, each time you
publish. To an AI: "Read the first lines in `src/`, get each plugin's `FAULTS.md`,
and mend what applies to us."

## Take a newer version

You need not. To do it, merge three things: your copy, the version it began as, and
the newer one.

```
git merge-file src/comments_add.ts ../comments-1/src/comments_add.ts ../comments-2/src/comments_add.ts
```

A changed table needs a migration of your own. Then run `kissly check`.

## Write one

1. **Begin every file, action and table with the plugin's name**: `comments_add.ts`.
   Then a copy writes over nothing.
2. **Put what is the application's in one file, in `yours/`.** Do not put it in
   `src/`. Your code imports it, so the build refuses until it is written.
3. **Give no value to a choice that matters.** Write your recommendation in the
   lines above it.
4. **Bring the tests.** They tell whoever changes the copy what still has to be
   true.
5. **Write the first line in every file**, and keep `FAULTS.md`.

**Write it for SQLite.** Whoever uses another database changes their own copy.

**Write `PLUGIN.md` in this order:** what it needs; copy it in; make the choices;
connect it to your pages; see it work; what it does not do.

**Meet the application through addresses, actions and tables**, never through a
function that both call. A feature that touches every action, such as an activity
log, brings a test that lists the actions it does not cover yet.
