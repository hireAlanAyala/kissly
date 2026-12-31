# Decision: names, the product's and ours

Decided 2026-12-28 (owner). It replaces the convention of 2026-05-06 (`tiger-web` for the
command, `tigerweb-node` for the package, `TigerWeb` in prose), from when the framework was called
Tiger Web. It is called **Kissly**.

TigerBeetle's core is `vsr`, not `tigerbeetle`: the product's name is for its users. A name that is
also inside the code, in a user's database and in their browser is one that can only be changed with
a migration.

## Three kinds of name

| Kind | What | Its name |
|---|---|---|
| A. Read by a user as the product | the command, the package or crate a handler imports, the object a page's code calls (`kissly.action`) and `<script type="kissly">`, the documents, the site, messages, the two variables of the command, its cache folder, release files | `kissly`, literally |
| B. Inside the code | modules, identifiers, files, log scopes, test programs, build steps | what the thing is: `framework`, `server`, `fuzz`, `unit-test`, `wal-replay`, `gates`. The core, which knows no application, (`decision-vocabulary.md`) is `dte` as TigerBeetle's is `vsr`: Deterministic Transaction Engine. An engine: it does not run a user's code (node does), it asks it for decisions. `dte` is only in the source |
| C. Left on a disk or in a browser | tables, the cookie, files, shared memory, public paths, headers, the project's folder | neutral: `framework_...`, `engine-...`, or what it is |

A is changed by `src/scripts/rename_product.py "<old>" "<new>"`. It moves no data. Where code uses
the name as a value it takes it from `src/product.zig`; a message holds the word as it is, so that
what a user was told can be searched for in the source.

Tidy holds B and C to it (`tidy_product_name`): the product's name joined to another word, in an
identifier, or in a file's name is refused, and so is every name the product had.

## Kind C, one by one

| | Name | Why |
|---|---|---|
| Tables, the reserved prefix | `framework_` | One database has one framework. The prefix says "not yours" as `sqlite_` does; a bare `log` would not, and would take the name from the application |
| The cookie | `__Host-visit_id` | A browser does not keep ports apart: on one localhost a plain `session` or `id` is another program's too |
| The database and what is beside it | `site.db`, `site.db.wal`, `site.db.failures`, `site.db.sock` (the socket of the handlers' processes, since 2026-12-30: it was `/tmp/framework_sidecar_<port>.sock`, a name another user could take first) | In a folder that is the site's alone |
| Shared memory, sockets | `/dev/shm/framework-<port>`, `/tmp/framework_admin_<port>.sock` | Folders of the whole machine: the word says whose, the port which |
| What the engine serves, and what it and the client say to each other | `/engine-<build>.js`, `/engine-pack/`, `Engine-Request`, `#engine-failure` | The addresses of packed files are in databases and in mails: dear to change. Not `client-`, the word for the sender: `data-client-id` and `/client-list` are an application's own. No route of an application may begin `/engine-`, and the build says so |
| The project's folder and settings | `framework/`, `.framework`, `framework/bin/server` | They are in a service's file, a Dockerfile, a `.gitignore`. A folder of the command's name would collide with the command put into the project |
| What the server gives its processes | `FRAMEWORK_ROLE` and others | Both ends are ours |
| `KISSLY_ZIG`, `KISSLY_CACHE`, the cache folder | the product's | Among those of every program of the machine; a name lost costs one download |
| Labels of keys, the failure file's magic | `framework.random.v1`, `failures` | Changing one changes every value made with it |

`framework` has as many letters as `tiger_web` had, `engine` as `kissly`, `visit_id` as `tiger_id`. So
no size moved, and no limit that is counted from one: the longest page is a sum that has the names of
headers in it.

## Packages

- npm: `kissly` (`packages/ts`). It is not published: the command carries it into a project.
- crates.io: `kissly` (`packages/rust/sdk`), the same.
- Another language: `kissly` where its registry has names of one word.
- All have the version of the release.

The build-options module stays `build_options`, Zig's own convention.
