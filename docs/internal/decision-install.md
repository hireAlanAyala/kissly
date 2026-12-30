# Decision: how a person gets `kissly`

2026-12-29. Built and tried from files on our own machine; nothing is public
until the first release. The code: `src/scripts/install.sh`, `release.zig`,
`install_test.ts`, `install_try.sh`; `site/build.py`; `release.yml`.

## What was decided

- **One line, a script of ours**: `curl -fsSL https://kissly.dev/install | sh`.
  `kissly` is one file that carries everything, so there is nothing for a
  package manager to resolve. The script is short enough to be read first.
- **It refuses before it downloads**: another system, a processor without the
  instructions we compile for (AVX2; AES on ARM, which a Raspberry Pi 4
  lacks), musl, a glibc before 2.28. Each would otherwise be "illegal
  instruction" or "not found" at the first command.
- **The hashes are in the script**, which comes from another place
  (kissly.dev) than the program (GitHub): who changes a release's file alone
  installs nothing. Another version asked for by `KISSLY_VERSION` is held to
  the `SHA256SUMS` of its own release, which is weaker.
- **It runs the program before it puts it in place**, by one rename in the
  same folder. An older one stays until then.
- **It changes no file of the person's.** The line for the PATH is said, for
  their shell, and they type it.
- **The whole script is in one pair of braces**, so a shell runs none of a
  download that was cut. A `main` called in the last line would leave one
  place where a cut is silent: before that line.
- **The site has the script as the release has it** (`site/install.sh`), not
  the one the next release is made from. Without that file there is no
  address: the page appears with the first release and changes with each.
- **The program is not stripped.** 12.6 MB packed, 7.4 without debugging data;
  but a crash is then said without file and line
  (`decision-panic-stops.md`), and the first build downloads 49 MB more.
  `xz` would give 10.6 and is not on every machine.
- **Only a program built for release is packed.** The script builds with
  `--release=safe`, then asks the program (`kissly --version --verbose`) and
  refuses any other: one built for debugging works too, only larger and
  slower, so nobody would see it.
- **Every error has the shape of our others** (`decision-error-messages.md`).

## What was not

- **npm (`npx kissly new`)**, natural to people who write TypeScript. It needs
  Node first, whose lack our script can say; a package for each processor; an
  account whose loss is a way into everybody's machine; and it leaves two ways
  to have a version, npm's and `.framework`'s. Worth adding second, as a
  package that holds the same two files.
- **Packages of the distributions.** Each has its own form, its reviewers and
  its pace: a Debian user would have a version that is years old, and each
  project names its exact one. For others to make, once there is something
  stable to pack.

## Making a release

The changelog and the branch are by hand, as TigerBeetle's are.

1. In a pull request: in `CHANGELOG.md`, `## Kissly (unreleased)` becomes
   `## Kissly 0.1.0`, an empty line, and `Released: <date>`. `version` in `cli.zig` says the
   same number, and the compiler names the other places. The guide's "from
   version 0.1.0 on" goes out.
2. `git push origin main:release` says which commit it is.
3. `gh workflow run release.yml`. It builds both programs, installs each on a
   machine of its kind and makes a project with it. Then it waits: nothing is
   public until the environment `release` is approved.
4. Approved, the release is there. Then the site:
   `gh release download v0.1.0 -p install.sh -O site/install.sh`, in a pull
   request. Merged, the address works.
5. `gh workflow run release_validate.yml` types what a person types. It runs
   each day after that.

## Reproducible

The same commit built in the same folder gives the same bytes, also with an
empty cache (tried). In another folder the program should differ only where
the folder was taken out of it (`src/neutral_paths.zig` fills its place with
slashes); that was not tried. GitHub's machines all have one folder, so a
release can be built again there and compared.
