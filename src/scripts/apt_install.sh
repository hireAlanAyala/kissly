#!/usr/bin/env bash
# Install Ubuntu packages on one of CI's machines from the files in FOLDER;
# when there are none, or they do not install, from the mirror, and leave
# the files in FOLDER for the next run (.github/actions/apt).
#
# With files nothing is asked of the mirror, its lists neither: they are
# 32 MB, and took 4 of the 10 minutes of 2026-12-31.
#
# Usage: bash src/scripts/apt_install.sh FOLDER PACKAGE...
set -eu

[ $# -ge 2 ] || { echo "apt_install: usage: FOLDER PACKAGE..." >&2; exit 2; }
folder=$(realpath -m "$1")
shift
if compgen -G "$folder/*.deb" >/dev/null; then
    # Without the image's lists: with them apt fetches the same version, and
    # with none there is nothing it could fetch.
    sudo apt-get install -y -o Dir::State::lists="$(mktemp -d)" \
        "$folder"/*.deb && exit 0
    echo "apt_install: the files kept did not install: from the mirror" >&2
fi
mkdir -p "$folder"
# shellcheck disable=SC2016 # expanded by the sh that is root's
bash "$(dirname "$0")/retry.sh" sudo sh -c 'apt-get update && apt-get install -y \
    -o Dir::Cache::archives="$0" -o APT::Keep-Downloaded-Packages=true "$@"' "$folder" "$@"
# apt's own, which only root reads: GitHub's cache could not keep the folder.
sudo rm -rf "$folder/partial" "$folder/lock"
