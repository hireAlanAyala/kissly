# Plugins: whole features, copied in

An idea of the owner's, 2026-12-29: people share whole features as open source,
actions and settings and all, and somebody else takes one in: sign-in with
Google, a health page. Some are official, some are the community's. They are what
people want to have and what we do not promise to keep stable. Being
explored since 2026-12-29 (owner: now, not after the first outside person).

## Ruled by the owner, 2026-12-29

- **The code is copied into the project, as C libraries are.** No package
  manager and no dependency that changes by itself. From then on it is the
  project's own code.
- **So we are not in charge of updates.** Whoever took a plugin in brings it
  forward: they take what they want of a newer one, and write their own
  migration for the tables.
- **A plugin may leave the work to the service it speaks to**, where that service
  does it well, in place of holding it in the application.

## What follows

- **The core stays small and stable, and plugins may churn**: a changed plugin
  breaks nobody, as nobody is changed by it.
- **It is made of what exists**: actions, workers, crons, tables, settings,
  tests. A plugin needs no new thing to learn.
- **Its tests come with it** and run in the project's own `check`, beside the
  project's. When the copy is changed later, they say what broke. This is what
  copying has lacked elsewhere.
- **Its first line says where it came from and which version**, so that a person,
  or an agent, can see what has changed there since.

## Open

1. **Is a command needed at all?** Copying a folder is `cp`. What `cp` does not
   do: give the plugin's migration the project's next number, add its tables to
   `schema.sql`, say that a name is taken, and list what comes in (addresses,
   tables, workers, keys, outside services) before anything is written.
2. **Where it touches the application.** After a sign-in the application makes its
   own user. As the code is the project's, the simplest answer is that the
   person edits that place, and the plugin marks it.
3. **Mistakes in security.** With copies nobody is told that the sign-in they took
   last year has a hole. The least: a public list of the official plugins'
   faults, by version, which a person can hold their first lines against. We
   promise to say it, not to mend their copy.
4. **Trust.** Copied code can do all that the application can. The build lists
   what it finds; it cannot stop code that hides. Read it, as any code of
   yours. Official ones are reviewed and attacked by us.
5. **What an official one promises**: that it was right with the Kissly it names,
   on the day it names, with its tests.
6. **A health page** asks the server about itself, which no action can today
   (`repl-and-status.md`): not everything wanted is a plugin.

## How to begin

One by hand before anything is designed: sign-in with a mailed code, which the
example shop has, copied into two other applications. What hurts says what a
command has to do.
