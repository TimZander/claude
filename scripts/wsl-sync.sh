#!/usr/bin/env bash
# Brings a test clone up to a source repository's working copy: the source's HEAD (with full
# history and tags, which some tests read), then a patch holding its uncommitted and untracked
# changes. scripts/Test-InWsl.ps1 runs this inside WSL so the tests run on WSL's own filesystem,
# from LF files, instead of on a Windows checkout through /mnt/c.
#
#   bash scripts/wsl-sync.sh <source-repo> <clone-dir> [<patch-file>]
#
# The clone is created on first use and marked as this script's. An existing directory without
# that mark is refused, so a typo can't reset a repository you care about: the sync discards
# everything in the clone (checkout -f, clean -ffdx) before applying the patch.
# Exit: 0 synced, 1 a step failed, 2 bad usage.

set -u

MARK=run-all-tests-clone

usage() {
    echo "usage: bash scripts/wsl-sync.sh <source-repo> <clone-dir> [<patch-file>]" >&2
    exit 2
}

[ $# -ge 2 ] && [ $# -le 3 ] || usage
src="$1"; dest="$2"; patch="${3:-}"
[ -n "$src" ] && [ -n "$dest" ] || usage

git -C "$src" rev-parse --verify -q HEAD >/dev/null \
    || { echo "wsl-sync.sh: $src is not a git repository with a commit" >&2; exit 1; }
if [ -n "$patch" ] && [ ! -f "$patch" ]; then
    echo "wsl-sync.sh: no patch file at $patch" >&2; exit 1
fi

if [ -e "$dest" ]; then
    if [ ! -f "$dest/.git/$MARK" ]; then
        echo "wsl-sync.sh: $dest exists and is not a clone this script made; refusing to reset it" >&2
        exit 1
    fi
else
    git init -q "$dest" && : > "$dest/.git/$MARK" \
        || { echo "wsl-sync.sh: could not create $dest" >&2; exit 1; }
fi

git -C "$dest" fetch -q -f --tags --no-recurse-submodules "$src" HEAD \
    || { echo "wsl-sync.sh: fetching from $src failed" >&2; exit 1; }
git -C "$dest" checkout -q -f --detach FETCH_HEAD \
    && git -C "$dest" clean -q -ffdx \
    || { echo "wsl-sync.sh: resetting $dest failed" >&2; exit 1; }

if [ -n "$patch" ] && [ -s "$patch" ]; then
    git -C "$dest" apply --whitespace=nowarn "$patch" \
        || { echo "wsl-sync.sh: the working-copy patch did not apply to $(git -C "$dest" rev-parse --short HEAD)" >&2; exit 1; }
fi

changed="$(git -C "$dest" status --porcelain | wc -l | tr -d ' ')"
echo "wsl-sync.sh: $dest is at $(git -C "$dest" rev-parse --short HEAD) with $changed changed file(s) from the working copy"
