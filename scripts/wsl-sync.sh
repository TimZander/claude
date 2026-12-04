#!/usr/bin/env bash
# Brings a test clone up to a commit of a source repository plus a patch of its working copy:
# the commit (with full history and tags, which some tests read), then the patch holding the
# uncommitted and untracked changes. scripts/Invoke-TestsInWsl.ps1 runs this inside WSL so the tests
# run on WSL's own filesystem, from LF files, instead of on a Windows checkout through /mnt/c.
#
#   bash scripts/wsl-sync.sh <source-git-dir> <commit> <clone-dir> [<patch-file>]
#
# <source-git-dir> is a git directory, not a work tree: for a linked worktree, its common
# directory (`git rev-parse --git-common-dir`), because WSL's git cannot follow the Windows path
# in a worktree's .git file. <commit> is a full SHA, so the patch lands on the commit it was made
# against even if the source moves on meanwhile.
#
# The clone is created on first use and marked as this script's. An existing directory without
# that mark is refused (an empty one is taken over), so a typo can't reset a repository you care
# about: the sync discards everything in the clone (checkout -f, clean -ffdx). Every git command on
# the clone names its git directory and work tree, so a damaged clone can't send git looking for
# a parent repository to reset instead.
#
# Git runs with no global or system config of yours (hooks, templates, core.autocrlf), so the
# clone is the same whoever runs this.
# Exit: 0 synced, 1 a step failed, 2 bad usage.

set -u

MARK=run-all-tests-clone

usage() {
    echo "usage: bash scripts/wsl-sync.sh <source-git-dir> <commit> <clone-dir> [<patch-file>]" >&2
    exit 2
}

[ $# -ge 3 ] && [ $# -le 4 ] || usage
src="$1"; commit="$2"; dest="$3"; patch="${4:-}"
[ -n "$src" ] && [ -n "$dest" ] || usage
case "$commit" in
    *[!0-9a-f]*|'') usage ;;
esac
[ ${#commit} -eq 40 ] || [ ${#commit} -eq 64 ] || usage

# Relative paths are taken from where this was started, not from the clone.
absolute() { case "$1" in /*) printf '%s' "$1" ;; *) printf '%s/%s' "$PWD" "$1" ;; esac; }
src="$(absolute "$src")"; dest="$(absolute "$dest")"
[ -z "$patch" ] || patch="$(absolute "$patch")"

unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY \
    GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_CONFIG GIT_CONFIG_PARAMETERS GIT_CONFIG_COUNT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1

# The source belongs to the user running this, but on /mnt/c its owner can look different to
# git; safe.directory is honoured on the command line.
src_git() { git -c safe.directory='*' --git-dir="$src" "$@"; }
clone_git() { git -c core.autocrlf=false --git-dir="$dest/.git" --work-tree="$dest" "$@"; }

src_git cat-file -e "$commit^{commit}" 2>/dev/null \
    || { echo "wsl-sync.sh: $src is not a git directory holding commit $commit" >&2; exit 1; }
if [ -n "$patch" ] && [ ! -f "$patch" ]; then
    echo "wsl-sync.sh: no patch file at $patch" >&2; exit 1
fi

if [ -e "$dest" ] && [ -n "$(ls -A "$dest" 2>/dev/null)" ]; then
    if [ ! -f "$dest/.git/$MARK" ]; then
        echo "wsl-sync.sh: $dest exists and is not a clone this script made; refusing to reset it" >&2
        exit 1
    fi
else
    git init -q --template= "$dest" && : > "$dest/.git/$MARK" \
        || { echo "wsl-sync.sh: could not create $dest" >&2; exit 1; }
fi

clone_git -c safe.directory='*' fetch -q -f --tags --no-recurse-submodules "$src" "$commit" \
    || { echo "wsl-sync.sh: fetching $commit from $src failed" >&2; exit 1; }
clone_git checkout -q -f --detach "$commit" \
    && clone_git clean -q -ffdx \
    || { echo "wsl-sync.sh: resetting $dest failed" >&2; exit 1; }

if [ -n "$patch" ] && [ -s "$patch" ]; then
    # --index, so new files are tracked in the clone as they will be once committed.
    # From inside the clone: git apply takes the patch's paths from the current directory, even
    # with --work-tree, and this is usually started from the Windows checkout.
    (cd "$dest" && clone_git apply --index --whitespace=nowarn "$patch") \
        || { echo "wsl-sync.sh: the working-copy patch did not apply to ${commit%"${commit#???????}"}" >&2; exit 1; }
fi

changed="$(clone_git status --porcelain | wc -l | tr -d ' ')"
echo "wsl-sync.sh: $dest is at ${commit%"${commit#???????}"} with $changed changed file(s) from the working copy"
