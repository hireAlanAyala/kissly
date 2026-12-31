#!/usr/bin/env bash
# Has the whole suite passed on exactly this commit? Read by CI on a push
# to main (ci_suite.sh) and before one (land.sh).
#
# Usage: bash src/scripts/ci_proven.sh OWNER/REPOSITORY COMMIT
#
# Yes: prints `full URL` or `words URL`, the run that proves it, and exits
# 0. `words`: a change of words only, whose heavy jobs were not started.
# Anything else, a question GitHub did not answer too: says why and exits 1.
#
# What is believed is what GitHub itself says of a run: the commit, the
# event, the branch, and how each job ended. Nothing a run wrote is read (a
# log, an artifact, a cache). Only who may push to this repository can start
# a run that counts: a push to `landing`, or main's merge queue. A pull
# request's run never does, whatever its branch is called. The workflow that
# ran is the commit's own file, so it is the one that main has with it.
set -u -o pipefail

no() { echo "ci_proven: not proven: $1" >&2; exit 1; }

[ $# -eq 2 ] || no "usage: ci_proven.sh OWNER/REPOSITORY COMMIT"
repository=$1
commit=$2
[[ $commit =~ ^[0-9a-f]{40}$ ]] || no "not a whole commit: $commit"

runs=$(gh api "repos/$repository/actions/workflows/ci.yml/runs?head_sha=$commit&per_page=100") ||
    no "GitHub did not list the runs of $commit"
# The newest that counts, passed or not: one that failed is not passed over
# for an older one.
run=$(jq -er --arg repository "$repository" --arg commit "$commit" '
    [.workflow_runs[]
     | select(.head_sha == $commit and .path == ".github/workflows/ci.yml")
     | select(.head_repository.full_name == $repository)
     | select((.event == "push" and .head_branch == "landing") or
              (.event == "merge_group" and
               (.head_branch | startswith("gh-readonly-queue/main/"))))]
    | max_by(.run_number)
    | select(.status == "completed" and .conclusion == "success")
    | .id' <<<"$runs") || no "no landing run of $commit has passed"
[[ $run =~ ^[0-9]+$ ]] || no "the run's number could not be read"

jobs=$(gh api "repos/$repository/actions/runs/$run/jobs?per_page=100") ||
    no "GitHub did not list the jobs of run $run"
# The jobs that main alone has (`main_only`) are skipped there. Another that
# was skipped means a change of words only.
answer=$(jq -er --arg commit "$commit" '
    ["devhub", "coverage", "pages"] as $main_only
    | select((.jobs | length) == .total_count)
    | select(all(.jobs[]; .head_sha == $commit and .status == "completed"))
    | [.jobs[] | select(.name | IN($main_only[]) | not)]
    | select(any(.[]; .name == "core-pipeline" and .conclusion == "success"))
    | select(all(.[]; .conclusion == "success" or .conclusion == "skipped"))
    | if all(.[]; .conclusion == "success") then "full" else "words" end
    ' <<<"$jobs") || no "core-pipeline, or a job it waits for, did not pass in run $run"

echo "$answer https://github.com/$repository/actions/runs/$run"
