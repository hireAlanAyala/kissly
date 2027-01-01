# Plugins: a whole feature, copied in

**Need a function? Use a package. Need a service? Use its API. Want a whole feature
you can change? Copy a plugin.**

A plugin is a folder of actions, tables and tests that you copy into your
project's `plugins/`: sign-in, comments, a blog. You never need one. There is no
package manager and no command: from the copy on, it is your code.

**Today a plugin is written in Zig, for a project in Zig** ([zig.md](zig.md)). There
is no official one yet.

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

`plugins/comments/`:

| File | What it is |
|---|---|
| `PLUGIN.md` | What comes in, what it needs, how to connect it, what it does not do |
| `FAULTS.md` | Its known faults, by version |
| `tables.sql` | Its tables |
| `*.zig` | Its actions, workers and crons |
| `tests/` | Its tests, which `kissly check` runs after yours |
| `yours.zig` | Not there: you write it. Your choices, your keys' names, your words |

## Take one in

1. **Read it first.** It can do whatever your own code can.
2. **Commit your work**, so that you see what came in.
3. **Copy the folder**, under its own name:

   ```
   mkdir -p plugins
   cp -rn ../comments plugins/
   ```

4. **Add its tables** to the end of `schema.sql`, and again as your next
   migration ([why both](changing-a-live-site.md)).
5. **Write `plugins/comments/yours.zig`**, as `PLUGIN.md` says. Until it is there
   the build stops, and names it.
6. **Run `kissly check`.** It plays your tests, and then each plugin's. One of
   them alone: `kissly check plugins/comments/tests/add.test`.

There is nothing to register. The build reads `plugins/` as it reads `src/`, and
`kissly dev` watches both. It refuses a missing table, and an address that you
have already. An action's name cannot be one of yours: in `plugins/comments/`
every action, worker and cron begins with `comments_`.

Then connect it. Your pages meet a plugin through its addresses and its actions,
as they meet your own:

```html
<body onload="action.comments_show(post, {})">
<div id="comments"></div>
```

`post` is a signal that your page's `render` fills in, as in
[update one part](update-one-part.md).

Your own tests can play a plugin's
[list of steps](testing.md#steps-that-many-tests-begin-with): `ann plays login_sign_in {"email": "ann@example.com"}`.

## Take one out

1. **Let its work finish.** First take away what starts it, the links and the
   calls in your pages, and publish that. Then wait as long as its slowest
   worker's `// timeout`.
2. **Delete its folder.** The build names each page that still calls it.
3. **The files it packed** stay in your bucket: nothing deletes them for you.
4. **Its tables** stay until a migration of yours drops them. Take them out of
   `schema.sql` in the same change.

Deleted while a worker still had something to do, that work is lost: the next
start says so in the log, names the worker, and goes on. The worker does not run,
and no action of the plugin is told.

## When a fault is found

Your copy does not change, and nothing tells you. The first line of each file says
where it came from:

```
// from: comments 1, for Kissly 0.1.0, SQLite, 2026-12-29
```

Hold that version against the author's newest `FAULTS.md`, which says what to do in
your copy. Do it for whatever signs people in or takes money, each time you
publish. To an AI: "Read the first lines in `plugins/`, get each plugin's
`FAULTS.md`, and mend what applies to us."

## Take a newer version

You need not. To do it, merge three things: your copy, the version it began as, and
the newer one.

```
git merge-file plugins/comments/add.zig ../comments-1/add.zig ../comments-2/add.zig
```

A changed table needs a migration of your own. Then run `kissly check`.

## Write one

1. **Name the folder in small letters, digits and `_`**, and begin every action,
   worker, cron and table with that name. The build holds you to it for all but
   the tables. Begin a list of steps in `tests/` with it too: two lists of one
   name are refused.
2. **Ask for what is the application's in `yours.zig`, and do not bring it.** Your
   code imports it, so the build stops until it is written:
   `const yours = @import("yours.zig");`.
3. **Give no value to a choice that matters.** Say in `PLUGIN.md` what you
   recommend, and why.
4. **Bring the tests.** They tell whoever changes the copy what still has to be
   true.
5. **Write the first line in every file**, and keep `FAULTS.md`.
6. **Import nothing from outside the folder** but `std` and `kissly`. A plugin that
   imports a file of your application builds for you, and for nobody else.

**Write it for SQLite.** Whoever uses another database changes their own copy.

**Write `PLUGIN.md` in this order:** what it needs; copy it in; make the choices;
connect it to your pages; see it work; what it does not do.

**Meet the application through addresses, actions and tables**, never through a
function that both call. A feature that touches every action, such as an activity
log, brings a test that lists the actions it does not cover yet.
