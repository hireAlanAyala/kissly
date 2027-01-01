#!/usr/bin/env bash
# Land finished pull requests: the commit that is tested is the commit that
# main gets. For the one session that lands (CLAUDE.md, "Working Habits").
#
#   bash src/scripts/land.sh prepare PR...   at most four, landed in this order
#   bash src/scripts/land.sh finish          when CI passed on `landing`
#
# prepare: one commit for each pull request on top of main, with its author,
# title and text, as GitHub's squash makes it. It refuses on a conflict. One
# built on another of them is named after it, and adds only its own part. Then
# it pushes the branch `landing`, where CI runs the whole suite once, for all.
# finish: pushes that commit to main, if the suite passed on exactly it, and
# closes the pull requests. Never forced: git refuses when main has moved,
# and then they are prepared again.
#
# prepare says first when main's own last run failed, and in which jobs: some
# run on main alone, after the landing, and nobody waits for them there. It
# goes on: what mends main is landed too.
#
# The commits are made without a working tree, so what is checked out is not
# touched, and the pre-commit hook, which asks for gates run here, has no
# part: the suite on `landing` is the gate. What was prepared is kept in
# refs/land/ of this clone, so `finish` is run where `prepare` was.
#
# LAND_REMOTE: the remote's name in this clone (`github`).
set -eu -o pipefail

repository=hireAlanAyala/kissly
remote=${LAND_REMOTE:-github}

refuse() { echo "land: refused: $1" >&2; exit 1; }

# What GitHub's `landing` holds: nothing, when it has no such branch.
landing_read() { git ls-remote "$remote" refs/heads/landing | cut -f 1; }

main_run_say() {
    local run jobs
    # The newest that ended by itself: a later push cancels one that waits.
    run=$(gh api "repos/$repository/actions/workflows/ci.yml/runs?branch=main&event=push&status=completed&per_page=20" |
        jq -c '[.workflow_runs[] | select(.conclusion != "cancelled")] | max_by(.run_number)') &&
        [ "$run" != null ] || { echo "land: main's own last run could not be read" >&2; return; }
    [ "$(jq -r .conclusion <<<"$run")" != success ] || return 0
    jobs=$(gh api "repos/$repository/actions/runs/$(jq -r .id <<<"$run")/jobs?per_page=100" --jq \
        '[.jobs[] | select(.conclusion | IN("success", "skipped") | not) | .name] | join(", ")') ||
        jobs="its jobs could not be read"
    echo "land: MAIN'S OWN LAST RUN FAILED: $jobs: $(jq -r .html_url <<<"$run")" >&2
}

prepare() {
    [ $# -ge 1 ] || refuse "no pull request is named"
    [ $# -le 4 ] || refuse "more than four at once: a failure would not say whose it is"
    [ "$(printf '%s\n' "$@" | sort -u | wc -l)" = $# ] || refuse "one is named twice"
    local landing base tip tree head pull user login number earlier from heads=()
    main_run_say
    landing=$(landing_read) || refuse "$remote could not be read"
    git fetch --quiet "$remote" refs/heads/main
    base=$(git rev-parse FETCH_HEAD)
    tip=$base
    for number in "$@"; do
        [[ $number =~ ^[1-9][0-9]*$ ]] || refuse "not a pull request's number: $number"
        pull=$(gh api "repos/$repository/pulls/$number") || refuse "#$number could not be read"
        jq -e '.state == "open" and (.draft | not) and .base.ref == "main"' <<<"$pull" \
            >/dev/null || refuse "#$number is not open, is a draft, or is not for main"
        git fetch --quiet "$remote" "refs/pull/$number/head"
        head=$(git rev-parse FETCH_HEAD)
        [ "$head" = "$(jq -r .head.sha <<<"$pull")" ] || refuse "#$number was just pushed to"
        # Built on an earlier one here: that one is in `tip` as one commit,
        # which git does not know for it, so git is told where it began.
        from=()
        for earlier in "${heads[@]}"; do
            if git merge-base --is-ancestor "$earlier" "$head"; then
                from=("--merge-base=$earlier")
            fi
        done
        heads+=("$head")
        tree=$(git merge-tree --write-tree --name-only "${from[@]}" "$tip" "$head") ||
            refuse "#$number conflicts with main or with one before it:"$'\n'"$tree"
        [ "$tree" != "$(git rev-parse "$tip^{tree}")" ] || refuse "#$number changes nothing"
        # The author as GitHub writes one: the account's own address there.
        login=$(jq -r .user.login <<<"$pull")
        user=$(gh api "users/$login") || refuse "$login could not be read"
        tip=$(jq -r '"\(.title) (#\(.number))\n\n\(.body // "")"' <<<"$pull" | tr -d '\r' |
            git stripspace |
            GIT_AUTHOR_NAME=$(jq -r '.name // .login' <<<"$user") \
            GIT_AUTHOR_EMAIL=$(jq -r '"\(.id)+\(.login)@users.noreply.github.com"' <<<"$user") \
                git commit-tree "$tree" -p "$tip" -F -)
        git update-ref "refs/land/pull/$number" "$head"
        echo "land: #$number is $tip"
    done
    # Only over what was there at the start: another session's is not lost.
    git push --quiet --force-with-lease="refs/heads/landing:$landing" \
        "$remote" "$tip:refs/heads/landing" || refuse "landing was not pushed"
    git update-ref refs/land/base "$base"
    git update-ref refs/land/tip "$tip"
    echo "land: pushed $tip to landing; when CI passed: bash src/scripts/land.sh finish"
}

finish() {
    local tip base commit number head
    tip=$(git rev-parse --verify --quiet refs/land/tip) || refuse "nothing was prepared here"
    base=$(git rev-parse --verify --quiet refs/land/base) || refuse "nothing was prepared here"
    [ "$(landing_read)" = "$tip" ] || refuse "landing no longer holds what was prepared here"
    bash "$(dirname "$0")/ci_proven.sh" "$repository" "$tip" ||
        refuse "CI has not passed on $tip"
    git push "$remote" "$tip:refs/heads/main" ||
        refuse "main was not pushed; if it has moved, prepare again"
    # Run again after a failure here, it goes on: main has the commit.
    for commit in $(git rev-list --reverse "$base..$tip"); do
        number=$(git log -1 --format=%s "$commit" | sed -nE 's/.* \(#([0-9]+)\)$/\1/p')
        head=$(gh api "repos/$repository/pulls/$number" --jq .head.sha)
        if [ "$head" != "$(git rev-parse "refs/land/pull/$number")" ]; then
            echo "land: #$number has newer commits, which did not land: left open" >&2
            continue
        fi
        gh pr close "$number" -R "$repository" --comment "Landed on main as $commit."
    done
}

case "${1:-}" in
    prepare) shift; prepare "$@" ;;
    finish) finish ;;
    *) refuse "usage: land.sh prepare PR... | land.sh finish" ;;
esac
