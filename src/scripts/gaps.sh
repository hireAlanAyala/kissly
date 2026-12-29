#!/usr/bin/env bash
# Try Kissly's own gaps again: every case in gaps/, a right application
# and a wrong one, each given to `tiger-web check` as a developer would
# run it, and the case's own verdict.sh asked whether our tools found the
# wrong one. For us, not for users. How a case is made and when one is
# closed: docs/internal/gap-loop.md. The list: docs/plans/our-gaps.md.
#
# Usage: bash src/scripts/gaps.sh                  every case in gaps/
#        bash src/scripts/gaps.sh gaps/page-script  the cases named
#        bash src/scripts/gaps.sh gaps <folder>     also the cases of a
#                                    folder kept outside the repository
#                                    (the cases a mender has not seen)
#        GAPS_JOBS=<n>               checks side by side (default 4)
#
# It prints one line a case: the gap, its state as the case says it (open
# or closed), what our tools did today (found or missed) and the seconds
# its two checks took. Then it exits:
#   0  every closed gap was found and every open one was missed
#   1  a closed gap was not found: something of ours broke, mend it;
#      or an open gap was found: close its line, in gap.txt and in
#      our-gaps.md, in the commit that made the tool find it;
#      or a case said neither (its right application no longer passes,
#      or the tool tells the two apart in words the case does not
#      expect): read its folder of results, which is kept;
#      or a case in gaps/ and its line in our-gaps.md do not agree
#   2  it could not run (no compiler, no CLI, no case)
#
# When it runs: by hand before a release, after any change to `check` or
# to what a test may say, and at the start and the end of a round of the
# loop. Not in the gates: it takes minutes of every core, compiles a
# server for every case, and a commit that touches no tool for developers
# cannot change its answer. What it costs is said in gap-loop.md.
#
# A case is a folder:
#   gap.txt     its first line is `open` or `closed`; the rest says what
#               the gap is, where it was seen, the right and the wrong
#   app/        the application: schema.sql, src/, tests/ (the one
#               migration is made here from schema.sql, unless the case
#               has a migrations/ of its own)
#   right/      files laid over app/ for the right one (may be absent)
#   wrong/      files laid over app/ for the wrong one
#   verdict.sh  prints `found` or `missed`, given right_exit, wrong_exit
#               and, in its folder, right.out, wrong.out (what check
#               printed), right.audit, wrong.audit (audit.txt, or empty).
#               Anything else it prints, or nothing, is "neither"
#
# Nothing is shared between cases but this file: a case that needs
# another's table or action has its own copy.
set -u
cd "$(git rev-parse --show-toplevel)"
root=$PWD
cli=$root/zig-out/dist/tiger-web
list=docs/plans/our-gaps.md
jobs=${GAPS_JOBS:-4}
# A check of a small application takes seconds, and its first one on a
# machine a minute (it compiles SQLite). Ten minutes is a check that hangs.
check_seconds_max=600

cases=()
for argument in "${@:-gaps}"; do
    if [ -f "$argument/gap.txt" ]; then
        cases+=("${argument%/}")
    elif [ -d "$argument" ]; then
        for folder in "$argument"/*/; do
            [ -f "${folder}gap.txt" ] && cases+=("${folder%/}")
        done
    else
        echo "gaps.sh: $argument is not a case, nor a folder of cases"
        exit 2
    fi
done
if [ ${#cases[@]} -eq 0 ]; then
    echo "gaps.sh: no case found"
    exit 2
fi

./zig/zig build cli || {
    echo "gaps.sh: the CLI did not build"
    exit 2
}

# Where the projects are made and the results kept until the next run.
# Under the build cache, as the project tests' are; the compiler's own
# cache is theirs too (src/project_tests.zig), held shared so that a
# test run beside this one does not empty it.
mkdir -p .zig-cache/tmp/tigerweb-cache
work=$(cd .zig-cache/tmp && pwd)/gaps
exec 9>>.zig-cache/tmp/tigerweb-cache.lock
flock -s 9
if [ -d "$work" ]; then find "$work" -depth -delete; fi
mkdir -p "$work"
# A temporary folder of this run's own, new and empty: every start of
# node lists the whole of the one it is given, and a shared one that
# has grown costs each of the many starts here seconds.
mkdir -p "$work/tmp"
export TMPDIR=$work/tmp
export TIGERWEB_ZIG=$root/zig/zig
export TIGERWEB_CACHE=$root/.zig-cache/tmp/tigerweb-cache

# One new project, as `tiger-web new` and `npm ci` make it; each
# application is put into a copy of it.
"$cli" new --ts "$work/base" >/dev/null || exit 2
(cd "$work/base" && npm ci --prefer-offline --no-audit --no-fund >/dev/null 2>&1) || {
    echo "gaps.sh: npm ci failed in the new project"
    exit 2
}
find "$work/base/src" "$work/base/migrations" -type f -delete
rm -f "$work/base/schema.sql"

# One application of one case: its project made, `check` run in it, and
# what it said kept beside the other's.
check_one() {
    local case_folder=$1 name=$2 version=$3
    local project=$work/$name/$version
    local started=$SECONDS
    cp -a "$work/base" "$project"
    cp -R "$case_folder/app/." "$project"
    if [ -d "$case_folder/$version" ]; then cp -R "$case_folder/$version/." "$project"; fi
    # A case about rows of before has migrations of its own.
    if [ ! -d "$case_folder/app/migrations" ]; then
        cp "$project/schema.sql" "$project/migrations/0001_initial.sql"
    fi
    (cd "$project" && timeout "$check_seconds_max" "$cli" check 9>&-) \
        >"$work/$name/$version.out" 2>&1
    echo $? >"$work/$name/$version.exit"
    if [ -f "$project/audit.txt" ]; then
        cp "$project/audit.txt" "$work/$name/$version.audit"
    else
        : >"$work/$name/$version.audit"
    fi
    echo $((SECONDS - started)) >"$work/$name/$version.seconds"
}

started_all=$SECONDS
for case_folder in "${cases[@]}"; do
    name=$(basename "$case_folder")
    if [ -e "$work/$name" ]; then
        echo "gaps.sh: two cases are named $name"
        exit 2
    fi
    mkdir "$work/$name"
    for version in right wrong; do
        while [ "$(jobs -rp | wc -l)" -ge "$jobs" ]; do wait -n; done
        check_one "$case_folder" "$name" "$version" &
    done
done
wait

failed=0
remarks=()
printf '%-22s %-7s %-8s %s\n' gap state today seconds
for case_folder in "${cases[@]}"; do
    name=$(basename "$case_folder")
    state=$(head -n 1 "$case_folder/gap.txt")
    right_exit=$(cat "$work/$name/right.exit")
    wrong_exit=$(cat "$work/$name/wrong.exit")
    seconds=$(($(cat "$work/$name/right.seconds") + $(cat "$work/$name/wrong.seconds")))
    today=$(cd "$work/$name" && right_exit=$right_exit wrong_exit=$wrong_exit \
        bash "$(cd "$root/$case_folder" 2>/dev/null || cd "$case_folder"; pwd)/verdict.sh" 2>&1)
    case "$state $today" in
        "closed found" | "open missed") ;;
        closed\ *)
            # Whatever else its verdict says: a closed gap is found, or
            # it is open again.
            failed=1
            today=missed
            remarks+=("$name: CLOSED AND MISSED AGAIN. Our tools no longer find it: mend them. What they said: $work/$name")
            ;;
        "open found")
            failed=1
            remarks+=("$name: OPEN AND FOUND. Close it: \`closed\` in $case_folder/gap.txt and in $list.")
            ;;
        open\ *)
            failed=1
            today=neither
            remarks+=("$name: NEITHER found nor missed as its verdict.sh says them: read $work/$name")
            ;;
        *)
            failed=1
            remarks+=("$name: the first line of gap.txt is neither \`open\` nor \`closed\`")
            ;;
    esac
    printf '%-22s %-7s %-8s %s\n' "$name" "$state" "$today" "$seconds"

    # The list and the case say the same state. Only for the
    # repository's own cases: one kept outside has no line to point at it.
    case "$case_folder" in
        gaps/*)
            line=$(grep -F "\`$case_folder\`" "$list")
            if [ "$(printf '%s\n' "$line" | grep -c .)" -ne 1 ]; then
                failed=1
                remarks+=("$name: $list must name \`$case_folder\` on one line, and names it on another number")
            elif ! printf '%s\n' "$line" | grep -Eq "\| $state[^|]*\|[^|]*\|\$"; then
                failed=1
                remarks+=("$name: the case says $state, and its line in $list does not")
            fi
            ;;
    esac
done
echo "${#cases[@]} cases, $((SECONDS - started_all)) seconds, results in $work"
for remark in "${remarks[@]:+${remarks[@]}}"; do echo "$remark"; done
exit $failed
