#!/usr/bin/env bash
# Tests ci_suite.sh, ci_proven.sh, land.sh and retry.sh: which jobs CI
# starts, and what may reach main. Git is real, on repositories made here;
# `gh` is a stand-in that answers from files. No network, some seconds.
# CI's smoke job runs it.
#
# Usage: bash src/scripts/ci_suite_test.sh
set -eu -o pipefail

scripts=$(cd "$(dirname "$0")" && pwd)
mkdir -p "$scripts/../../.zig-cache/tmp"
work=$(mktemp -d "$(cd "$scripts/../../.zig-cache/tmp" && pwd)/ci_suite_test.XXXXXX")
repository=hireAlanAyala/kissly
api=$work/api
mkdir -p "$work/bin" "$api"
checks=0
fail() { echo "ci_suite_test: FAILED: $1 (in $work)" >&2; exit 1; }
equal() {
    [ "$2" = "$3" ] || fail "$1: '$3', not '$2'"
    checks=$((checks + 1))
}
refused() { # name, what it must say, command...
    local name=$1 says=$2
    shift 2
    if "$@" >"$work/out" 2>&1; then fail "$name: accepted"; fi
    grep -qF "$says" "$work/out" || fail "$name: said $(cat "$work/out")"
    checks=$((checks + 1))
}

# The stand-in: `gh api PATH [--jq FILTER]` prints the file named for the
# path, and fails when there is none; `gh pr close` is written down.
cat >"$work/bin/gh" <<'GH'
#!/usr/bin/env bash
set -eu
if [ "$1 $2" = "pr close" ]; then echo "$*" >>"$GH_API/closed"; exit 0; fi
if [ "$1 $2 ${3:-}" = "api --method POST" ]; then echo "$4" >>"$GH_API/posted"; exit 0; fi
[ "$1" = api ] || exit 1
file=$GH_API/$(tr '/?&=' '____' <<<"$2")
[ -f "$file" ] || { echo "gh: no answer for $2" >&2; exit 1; }
if [ "${3:-}" = --jq ]; then jq -r "$4" "$file"; else cat "$file"; fi
GH
chmod +x "$work/bin/gh"
export GH_API=$api PATH=$work/bin:$PATH
export GIT_CONFIG_GLOBAL=$work/gitconfig GIT_CONFIG_NOSYSTEM=1
unset GIT_DIR GIT_INDEX_FILE GIT_WORK_TREE GITHUB_STEP_SUMMARY
git config --global user.name tester
git config --global user.email tester@example.invalid
git config --global init.defaultBranch main
git config --global advice.detachedHead false

answer() { cat >"$api/$(tr '/?&=' '____' <<<"$1")"; }

# What GitHub says of one run of a commit: event, branch, conclusion,
# repository, and the conclusions of core-pipeline and of a heavy job.
run_is() {
    local commit=$1 event=$2 branch=$3 conclusion=$4 from=$5 core=$6 heavy=$7
    jq -n --arg c "$commit" --arg e "$event" --arg b "$branch" --arg o "$conclusion" \
        --arg f "$from" '{workflow_runs: [{id: 7, run_number: 7, head_sha: $c, event: $e,
            head_branch: $b, status: "completed", conclusion: $o,
            path: ".github/workflows/ci.yml", head_repository: {full_name: $f}}]}' |
        answer "repos/$repository/actions/workflows/ci.yml/runs?head_sha=$commit&per_page=100"
    jq -n --arg c "$commit" --arg core "$core" --arg heavy "$heavy" '
        [["changes", "success"], ["smoke", "success"], ["test (test-unit)", $heavy],
         ["devhub", "skipped"], ["coverage", "skipped"], ["pages", "skipped"],
         ["core-pipeline", $core]]
        | map({name: .[0], conclusion: .[1], status: "completed", head_sha: $c})
        | {total_count: length, jobs: .}' |
        answer "repos/$repository/actions/runs/7/jobs?per_page=100"
}

# --- ci_proven.sh ---

commit=$(printf 'a%.0s' {1..40})
proven() { bash "$scripts/ci_proven.sh" "$repository" "$commit"; }
url=https://github.com/$repository/actions/runs/7
queue=gh-readonly-queue/main/pr-1-b

refused "no answer from GitHub" "did not list the runs" proven
echo '{"message": "error"}' |
    answer "repos/$repository/actions/workflows/ci.yml/runs?head_sha=$commit&per_page=100"
refused "an answer that is not one" "not proven" proven
run_is "$commit" push landing success $repository success success
equal "a landing that passed" "full $url" "$(proven)"
run_is "$commit" merge_group $queue success $repository success success
equal "main's merge queue" "full $url" "$(proven)"
run_is "$commit" push landing success $repository success skipped
equal "a landing of words" "words $url" "$(proven)"
while read -r name event branch conclusion from core heavy; do
    run_is "$commit" "$event" "$branch" "$conclusion" "$from" "$core" "$heavy"
    refused "$name" "not proven" proven
done <<EOF
pull-request pull_request landing success $repository success success
fork push landing success someone/kissly success success
another-branch push landing-2 success $repository success success
main-itself push main success $repository success success
another-queue merge_group gh-readonly-queue/other/pr-1-b success $repository success success
failed push landing failure $repository failure failure
cancelled push landing cancelled $repository cancelled success
core-pipeline-skipped push landing success $repository skipped success
core-pipeline-failed push landing success $repository failure success
job-failed push landing success $repository success failure
EOF
run_is "$commit" push landing success $repository success success
runs=$api/$(tr '/?&=' '____' <<<"repos/$repository/actions/workflows/ci.yml/runs?head_sha=$commit&per_page=100")
jobs=$api/$(tr '/?&=' '____' <<<"repos/$repository/actions/runs/7/jobs?per_page=100")
cp "$runs" "$work/runs" && cp "$jobs" "$work/jobs"
while IFS='|' read -r name file edit; do
    jq "$edit" "$work/$file" >"$api/$(basename "${!file}")"
    refused "$name" "not proven" proven
    cp "$work/$file" "${!file}"
done <<'EOF'
a run of another commit|runs|.workflow_runs[0].head_sha = "b"
another workflow|runs|.workflow_runs[0].path = ".github/workflows/x.yml"
a run not finished|runs|.workflow_runs[0].status = "in_progress"
a newer run that failed|runs|.workflow_runs += [.workflow_runs[0] | .run_number = 8 | .conclusion = "failure"]
a list of jobs cut short|jobs|.total_count = 200
a job of another commit|jobs|.jobs[1].head_sha = "b"
EOF
equal "the same again" "full $url" "$(proven)"

# --- ci_suite.sh ---

git init --quiet --bare "$work/github"
git -C "$work/github" config uploadpack.allowAnySHA1InWant true
git init --quiet "$work/clone"
cd "$work/clone"
git remote add origin "$work/github"
git remote add github "$work/github"
mkdir -p src/scripts docs/plans docs/internal
cp "$scripts/ci_proven.sh" src/scripts/
seq 20 >code
echo words >docs/plans/plan.md
git add . && git commit --quiet -m first
git push --quiet github main
first=$(git rev-parse HEAD)

# commit_of NAME PATH: a commit on a branch from `first` that changes PATH.
commit_of() {
    git checkout --quiet -B "$1" "$first"
    mkdir -p "$(dirname "$2")" && echo "$1" >>"$2"
    git add . && git commit --quiet -m "$1"
}
suite() { # EVENT REF BEFORE, of what is checked out
    EVENT=$1 REF=$2 PUSH_BEFORE=$3 QUEUE_BASE=$3 REPOSITORY=$repository \
        SHA=$(git rev-parse HEAD) bash "$scripts/ci_suite.sh" 2>"$work/err"
}
main=refs/heads/main
landing=refs/heads/landing
zero=0000000000000000000000000000000000000000

commit_of words docs/plans/plan.md
equal "words, on main" words "$(suite push $main "$first")"
equal "words, landing" words "$(suite push $landing $zero)"
equal "words, on a pull request" words "$(suite pull_request refs/pull/1/merge "")"
commit_of guarantees docs/internal/database-guarantees.md
equal "a page a test reads" full "$(suite push $main "$first")"
commit_of code code
equal "a pull request" short "$(suite pull_request refs/pull/1/merge "")"
equal "the merge queue" full "$(suite merge_group refs/heads/$queue "$first")"
equal "landing" full "$(suite push $landing "$first")"
equal "an event not known" full "$(suite workflow_dispatch $main "$first")"
equal "main, no landing" full "$(suite push $main "$first")"
run_is "$(git rev-parse HEAD)" pull_request code success $repository success success
equal "main, a pull request's run" full "$(suite push $main "$first")"
run_is "$(git rev-parse HEAD)" push landing success $repository success skipped
equal "main, code landed as words" full "$(suite push $main "$first")"
run_is "$(git rev-parse HEAD)" push landing success $repository success success
equal "main, landed" landed "$(suite push $main "$first")"
grep -qF "$url" "$work/err" || fail "the run that proved it is not named"
equal "landing again, passed before" full "$(suite push $landing "$first")"
# The change that failed on landing, and then words on top of it.
failed=$(git rev-parse HEAD)
git push --quiet github HEAD:refs/heads/failed
echo more >>docs/plans/plan.md && git commit --quiet -am "words on code"
equal "words on a change that failed" full "$(suite push $landing "$failed")"

# --- land.sh ---

echo '{"id": 5, "login": "writer", "name": "A Writer"}' | answer users/writer
pull() { # NUMBER, of what is checked out
    git push --quiet --force github "HEAD:refs/pull/$1/head"
    jq -n --arg n "$1" --arg sha "$(git rev-parse HEAD)" '{number: ($n | tonumber),
        state: "open", draft: false, base: {ref: "main"}, head: {sha: $sha},
        title: "Change \($n)", body: "Why.\r\n\r\n# Kept\r\n", user: {login: "writer"}}' |
        answer "repos/$repository/pulls/$1"
}
pull_edit() {
    local file
    file=$api/$(tr '/?&=' '____' <<<"repos/$repository/pulls/$1")
    jq "$2" "$file" >"$work/edit" && cp "$work/edit" "$file"
}
land() { bash "$scripts/land.sh" "$@"; }
remote_ref() { git ls-remote github "$1" | cut -f 1; }
commit_of one a/one && pull 1
commit_of two code && pull 2
commit_of three code && pull 3
commit_of four b/four && pull 4
git checkout --quiet --detach "$first"

# Main's own last run: the newest that was not cancelled.
main_runs() { # its conclusion
    jq -n --arg o "$1" '{workflow_runs: [["cancelled", 9], [$o, 8], ["success", 6]]
        | map({conclusion: .[0], run_number: .[1], id: .[1], html_url: "main/\(.[1])"})}' |
        answer "repos/$repository/actions/workflows/ci.yml/runs?branch=main&event=push&status=completed&per_page=20"
}
echo '{"jobs": [{"name": "smoke", "conclusion": "success"}, {"name": "coverage",
    "conclusion": "failure"}, {"name": "pages", "conclusion": "skipped"}]}' |
    answer "repos/$repository/actions/runs/8/jobs?per_page=100"
refused "main's runs were not listed: said" "last run could not be read" land prepare 9
main_runs failure
refused "main's own job failed: said" "LAST RUN FAILED: coverage: main/8" land prepare 9
main_runs success
equal "main passed: nothing said of it" "land: refused: #9 could not be read" \
    "$(land prepare 9 2>&1 | grep '^land')"

refused "finish before prepare" "nothing was prepared" land finish
refused "five at once" "more than four" land prepare 1 2 3 4 5
refused "one twice" "named twice" land prepare 1 1
refused "a conflict" "#3 conflicts" land prepare 1 2 3
equal "nothing is pushed on a conflict" "" "$(remote_ref $landing)"
pull_edit 4 '.draft = true'
refused "a draft" "#4 is not open" land prepare 1 4
pull_edit 4 '.draft = false | .base.ref = "other"'
refused "for another branch" "#4 is not open" land prepare 1 4
pull_edit 4 '.base.ref = "main" | .head.sha = "b"'
refused "a head just pushed" "#4 was just pushed to" land prepare 1 4

# Five is built on two, and changes the line two wrote.
git checkout --quiet two && sed -i 's/^two$/two, then five/' code
git commit --quiet -am five && pull 5
git checkout --quiet --detach "$first"
land prepare 1 2 5 >/dev/null
git fetch --quiet github landing
equal "built on another: its own part alone" "code" \
    "$(git diff --name-only FETCH_HEAD~ FETCH_HEAD)"
equal "built on another: both parts" "two, then five" "$(git show FETCH_HEAD:code | tail -1)"
equal "built on another: a commit each" "Change 5 (#5) Change 2 (#2) Change 1 (#1) first" \
    "$(git log --format=%s FETCH_HEAD | paste -sd ' ')"
git push --quiet github ":$landing"

land prepare 1 2 >/dev/null
tip=$(remote_ref $landing)
git fetch --quiet github landing
equal "one commit for each, on main" "Change 2 (#2) Change 1 (#1) first" \
    "$(git log --format=%s "$tip" | paste -sd ' ')"
equal "the text" $'Change 1 (#1)\n\nWhy.\n\n# Kept' "$(git log -1 --format=%B "$tip~")"
equal "the author" "A Writer <5+writer@users.noreply.github.com>" \
    "$(git log -1 --format='%an <%ae>' "$tip")"
equal "what is checked out is untouched" "$first" "$(git rev-parse HEAD)"
equal "the first's change" one "$(git show "$tip:a/one")"
equal "the second's change" two "$(git show "$tip:code" | tail -1)"

[ ! -f "$api/posted" ] || fail "a run was cancelled that nobody listed"
# A run of each kind: of #1's head one that runs and one that waits, and of
# them alone. GitHub is asked for one head, and is not taken at its word.
jq -n --arg h "$(git rev-parse one)" '{workflow_runs: [
    {id: 11, event: "pull_request", head_sha: $h, status: "in_progress"},
    {id: 12, event: "pull_request", head_sha: $h, status: "queued"},
    {id: 13, event: "pull_request", head_sha: $h, status: "completed"},
    {id: 14, event: "push", head_sha: $h, status: "in_progress"},
    {id: 15, event: "pull_request", head_sha: "b", status: "in_progress"}]}' |
    answer "repos/$repository/actions/workflows/ci.yml/runs?event=pull_request&head_sha=$(git rev-parse one)&per_page=100"
land prepare 1 2 >/dev/null 2>&1
equal "the pull request's own runs are cancelled, and no other" \
    "repos/$repository/actions/runs/11/cancel repos/$repository/actions/runs/12/cancel" \
    "$(paste -sd ' ' "$api/posted")"
tip=$(remote_ref $landing)

refused "CI has not run" "CI has not passed" land finish
run_is "$tip" push landing failure $repository failure failure
refused "CI failed" "CI has not passed" land finish
run_is "$first" push landing success $repository success success
refused "CI passed on another commit" "CI has not passed" land finish
equal "main is as it was" "$first" "$(remote_ref $main)"
run_is "$tip" push landing success $repository success success
git push --quiet --force github "$first:$landing"
refused "landing was replaced" "no longer holds" land finish
git push --quiet --force github "$tip:$landing"

# Main moved: refused, and prepared again on top of it.
commit_of moved docs/plans/moved.md
git push --quiet github HEAD:main
moved=$(git rev-parse HEAD)
refused "main moved" "prepare again" land finish
equal "main keeps what it had" "$moved" "$(remote_ref $main)"
[ ! -f "$api/closed" ] || fail "a pull request was closed that did not land"

land prepare 1 2 >/dev/null
tip=$(remote_ref $landing)
run_is "$tip" push landing success $repository success success
pull_edit 2 '.head.sha = "newer"'
land finish >/dev/null 2>&1
equal "main has the commit that passed" "$tip" "$(remote_ref $main)"
equal "closed, and one with newer commits left open" \
    "pr close 1 -R $repository --comment Landed on main as $(git rev-parse "$tip~")." \
    "$(cat "$api/closed")"
refused "a change that is there" "#1 changes nothing" land prepare 1

# --- retry.sh ---

export RETRY_WAIT_S=0
counted() { bash "$scripts/retry.sh" bash -c "echo x >>$work/$1; $2"; }
counted passes true
equal "passed at once" 1 "$(wc -l <"$work/passes")"
counted second "[ \$(wc -l <$work/second) = 2 ]" 2>/dev/null
equal "passed the second time" 2 "$(wc -l <"$work/second")"
refused "never passes" "attempt 3 of 3 failed with 9" counted never "exit 9"
equal "three times and no more" 3 "$(wc -l <"$work/never")"

echo "ci_suite_test: $checks checks passed"
