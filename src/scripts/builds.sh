#!/usr/bin/env bash
# Ask the record of a project's builds (src/compile_record.zig), which is kept
# where `zig build compiler-app -- --record` was run. Only reads, and may be
# run beside a build. For this repository's own work, and no command of
# `kissly`.
#
#   bash src/scripts/builds.sh <project folder> list           the newest builds
#   bash src/scripts/builds.sh <project folder> changed <a> <b>
#                                             files added, gone and changed
#                                             from build a to build b, and
#                                             which generated file differs
#
# A build that was refused is not in it yet, nor which action writes a table
# (docs/plans/todo.md, "The record of builds").
set -euo pipefail

usage() {
    sed -n '2,/^set /p' "$0" | sed '/^set /d; s/^# \{0,1\}//' >&2
    exit 2
}

[ $# -ge 2 ] || usage
project=$1
question=$2
shift 2

databases=("$project"/framework/compiler/*/data/site.db)
if [ ${#databases[@]} -ne 1 ] || [ ! -f "${databases[0]}" ]; then
    echo "builds.sh: $project has no record of its builds" >&2
    exit 1
fi
ask() { sqlite3 -readonly -column -header "${databases[0]}" "$1"; }

number() {
    [[ $1 =~ ^[0-9]{1,18}$ ]] || usage
    # A build that is not sealed says nothing (packages/compiler/RULES.md, 1).
    if [ "$(sqlite3 -readonly "${databases[0]}" \
        "SELECT count(*) FROM builds WHERE build = $1 AND sealed = 1")" != 1 ]; then
        echo "builds.sh: there is no build $1" >&2
        exit 1
    fi
}

case $question in
list)
    [ $# -eq 0 ] || usage
    ask "SELECT build, datetime(started / 1000, 'unixepoch', 'localtime') AS kept, files
         FROM builds WHERE sealed = 1 ORDER BY build DESC LIMIT 50"
    ;;
changed)
    [ $# -eq 2 ] || usage
    number "$1"
    number "$2"
    # Each generated file is its parts in order. `:` begins what is no file:
    # the numbers, the options and the plans.
    ask "WITH a AS (SELECT path, text_hash FROM named WHERE build = $1),
              b AS (SELECT path, text_hash FROM named WHERE build = $2)
         SELECT CASE WHEN a.path IS NULL THEN 'added' WHEN b.path IS NULL THEN 'gone'
                ELSE 'changed' END AS what, coalesce(a.path, b.path) AS path
         FROM a FULL JOIN b ON a.path = b.path WHERE a.text_hash IS NOT b.text_hash
         UNION ALL
         SELECT 'made anew', path FROM (
           SELECT DISTINCT coalesce(a.path, b.path) AS path
           FROM (SELECT * FROM outputs WHERE build = $1) AS a
           FULL JOIN (SELECT * FROM outputs WHERE build = $2) AS b
             ON a.path = b.path AND a.part = b.part WHERE a.text IS NOT b.text)
         ORDER BY what, path"
    ;;
*) usage ;;
esac
