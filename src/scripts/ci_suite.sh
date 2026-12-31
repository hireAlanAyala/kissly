#!/usr/bin/env bash
# Which jobs a run of CI starts: the `changes` job of
# .github/workflows/ci.yml. Prints one word; why goes to stderr.
#
#   words   a change to files no test reads: smoke alone (tidy checks them)
#   short   a pull request: smoke, and the unit and simulation tests on
#           x86-64. The rest runs once, when the change lands
#   full    everything: a push to `landing`, or the merge queue (land.sh)
#   landed  a push to main of the very commit that passed `full`: what main
#           alone does, coverage, the devhub's figures and the pages
#
# Whatever cannot be told is `full`, on a pull request too.
#
# From the environment: EVENT, REF, SHA, REPOSITORY, PUSH_BEFORE, QUEUE_BASE.
set -u -o pipefail

say() { echo "ci_suite: $1" >&2; }

# Two trees are compared, so no history is needed.
case "$EVENT $REF" in
    "pull_request "*) base=$(git rev-parse HEAD^1) ;;
    # Not what `landing` held before: that may be a change that failed, and
    # one that differs from it by words would then pass untested.
    "push refs/heads/landing")
        base=$(git fetch --quiet --depth=1 origin main && git rev-parse FETCH_HEAD) ;;
    "push refs/heads/main") base=$PUSH_BEFORE ;;
    "merge_group "*) base=$QUEUE_BASE ;;
    *) base="" ;;
esac || base=""

# The files no job but smoke reads: site/ (the home page and docs, served by
# site.yml) and the Markdown of docs/plans/ and docs/internal/, but for
# database-guarantees.md, which a unit test compares with the code.
# (docs/guide/ is read: the CLI carries it.)
words='^(site/.*|docs/(plans|internal)/.*\.md)$'
read_by_tests='^docs/internal/database-guarantees\.md$'
# --no-renames: a file moved here from elsewhere is a change there.
if [[ $base =~ ^[0-9a-f]{40}$ && ! $base =~ ^0+$ ]] &&
    git fetch --quiet --depth=1 origin "$base" &&
    files=$(git diff --name-only --no-renames "$base" HEAD) && [ -n "$files" ]; then
    say "changed since $base:"
    echo "$files" >&2
    if ! grep -qvE "$words" <<<"$files" && ! grep -qE "$read_by_tests" <<<"$files"; then
        say "words only"
        echo words
        exit 0
    fi
    if [ "$EVENT" = pull_request ]; then
        say "a pull request: the short set; the whole suite runs when it lands"
        echo short
        exit 0
    fi
fi

if [ "$EVENT $REF" = "push refs/heads/main" ] &&
    proof=$(bash src/scripts/ci_proven.sh "$REPOSITORY" "$SHA") && [[ $proof == "full "* ]]; then
    say "the whole suite passed on this very commit: ${proof#full }"
    say "only what main alone does is run"
    echo "Not run again: the whole suite passed on $SHA in ${proof#full }" \
        >>"${GITHUB_STEP_SUMMARY:-/dev/null}"
    echo landed
    exit 0
fi

say "everything"
echo full
