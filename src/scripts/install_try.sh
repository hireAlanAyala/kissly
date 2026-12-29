#!/bin/sh
# Installs Kissly from the files of a release, as a person does, and uses it:
# a new project, a page of it, a test, and a build.
#
#     zig build scripts -- release --sha=<sha> --build     (zig-out/release)
#     python3 -m http.server --bind 127.0.0.1 --directory zig-out/release 28125
#     sh src/scripts/install_try.sh http://127.0.0.1:28125 <new folder>
#
# The folder is the HOME of all of it, so nothing of the machine's own is
# used or changed: the compiler is downloaded too. Needs Node.js 22 and a
# network. .github/workflows/release.yml runs it before a release is made
# public. With a third argument, `install`, it only installs.
set -eu

address=$1
mkdir "$2"
HOME=$(cd "$2" && pwd)
export HOME
unset KISSLY_DIR KISSLY_VERSION KISSLY_CACHE KISSLY_ZIG XDG_CACHE_HOME
cd "$HOME"

began=$(date +%s)
step() {
    now=$(date +%s)
    echo "== $((now - began)) s: $1"
}

if command -v curl >/dev/null 2>&1; then
    curl -fsSL "$address/install.sh" -o install.sh
else
    wget -qO install.sh "$address/install.sh"
fi
# The release's own script, but that it asks this address.
sed -e "s|^from=.*|from=$address|" -e "s|--proto '=https'|--proto '=http'|" install.sh | sh
step "installed"
[ "${3:-}" != install ] || exit 0

PATH=$HOME/.local/bin:$PATH
kissly new --ts myapp
cd myapp
kissly dev --port=28126 >dev.log 2>&1 &
dev=$!
trap 'kill "$dev" 2>/dev/null; cat dev.log' EXIT
until grep -q "listening on http://localhost:28126" dev.log; do
    kill -0 "$dev" # It ended: so does this, with what it said.
    [ $(($(date +%s) - began)) -lt 1200 ]
    sleep 1
done
node -e 'fetch("http://localhost:28126/").then(async (page) => {
    if (!(await page.text()).includes("<title>Items</title>")) process.exit(1);
})'
step "a page of the new project"
kill "$dev"
wait "$dev" || true
trap - EXIT
cat dev.log
mkdir -p tests
printf 'test: the first page opens\n\nann GET /\n    -> list_items ok\n' >tests/first.test
kissly check
step "check, the first time"
kissly build
step "build, the first time"
test -x framework/bin/server
