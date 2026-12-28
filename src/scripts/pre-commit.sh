#!/usr/bin/env bash
# Git pre-commit hook: refuse a commit whose files did not pass the
# gates (src/scripts/gates.sh), so that committing after a red gate is
# not a matter of remembering.
#
# The commit is accepted when every file it holds is, byte for byte,
# the file the gates last passed on. Files that differ from what was
# tested and are not in the commit must be listed, one path a line, in
# .git/tiger-gates/exempt: work of someone else's that the gates do not
# build, left out of the commit. Anything else differing means the
# gates tested a tree the commit is not.
#
# A tree that passed only the documentation gate (gates.sh --docs) is
# accepted for a commit that changes only Markdown files.
#
# What cannot be read is a refusal too: a git command that fails says
# nothing, and nothing would read as "nothing differs". So each one's
# output is taken whole, with its exit, before a line of it is used.
set -u -o pipefail

refuse() {
    echo "pre-commit: refused: $1" >&2
    echo "pre-commit: run bash src/scripts/gates.sh, then commit" >&2
    exit 1
}

top=$(git rev-parse --show-toplevel) || refuse "the repository's folder could not be read"
cd "$top" || refuse "the repository's folder could not be read"
# The worktree's own git directory, as gates.sh finds it.
git_dir=$(git rev-parse --git-dir) || refuse "the repository's git directory could not be read"
state=$git_dir/tiger-gates

[ -f "$state/passed" ] || refuse "no gate run has passed on the current files"
read -r mode tested <"$state/passed" || refuse "the gates' record could not be read"
# The index git is committing (a temporary one for `git commit -- paths`).
committed=$(git write-tree) || refuse "the files of the commit could not be read"

exempt=()
[ -f "$state/exempt" ] && mapfile -t exempt <"$state/exempt"
differing=$(git diff --name-only "$committed" "$tested") ||
    refuse "the files the gates passed on (tree $tested) could not be compared with the commit's"
while IFS= read -r path; do
    [ -z "$path" ] && continue
    in_commit=$(git ls-tree "$committed" -- "$path" | awk '{print $3}') ||
        refuse "$path could not be read in the commit"
    in_head=$(git ls-tree HEAD -- "$path" | awk '{print $3}') ||
        refuse "$path could not be read in HEAD"
    if [ "$in_commit" != "$in_head" ]; then
        refuse "$path is committed as it was not tested"
    fi
    listed=0
    for skip in "${exempt[@]}"; do [ "$skip" = "$path" ] && listed=1; done
    [ $listed -eq 1 ] || refuse "$path was tested with changes the commit leaves out"
done <<<"$differing"

if [ "$mode" = docs ]; then
    changed=$(git diff --name-only HEAD "$committed") ||
        refuse "the commit's files could not be compared with HEAD's"
    while IFS= read -r path; do
        [ -z "$path" ] && continue
        case "$path" in
            *.md) ;;
            *) refuse "only the documentation gate passed, and $path is not documentation" ;;
        esac
    done <<<"$changed"
fi
exit 0
