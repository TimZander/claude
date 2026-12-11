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
# in a worktree's .git file. <commit> is a full SHA-1, so the patch lands on the commit it was made
# against even if the source moves on meanwhile.
#
# The clone is created on first use and marked as this script's. An existing directory without
# that mark is refused (an empty one is taken over), so a typo can't reset a repository you care
# about: the sync discards everything in the clone (checkout -f, clean -ffdx). Every git command on
# the clone names its git directory and work tree, so a damaged clone can't send git looking for
# a parent repository to reset instead.
#
# Git runs with no global or system config or attributes of yours (hooks, templates,
# core.autocrlf, eol), so the clone is the same whoever runs this. That needs git 2.32 or later,
# which is checked.
# Exit: 0 synced, 1 a step failed, 2 bad usage or old git.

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
# SHA-1 only: the clone is made by a plain `git init`.
[ ${#commit} -eq 40 ] || usage

# Relative paths are taken from where this was started, not from the clone.
absolute() { case "$1" in /*) printf '%s' "$1" ;; *) printf '%s/%s' "$PWD" "$1" ;; esac; }
src="$(absolute "$src")"; dest="$(absolute "$dest")"
[ -z "$patch" ] || patch="$(absolute "$patch")"
# Out of the starting directory before running any git: even `git config --file` and
# `git --version` look for a repository around them, and in a linked Windows worktree (the .git
# file holds a Windows path, which WSL's git takes as relative) that search dies. Every path is
# absolute by now.
cd / || { echo "wsl-sync.sh: could not leave $PWD" >&2; exit 1; }

# None of the caller's git variables (GIT_DIR, GIT_CONFIG_*, GIT_DEFAULT_HASH, ...) apply.
for v in $(compgen -e); do case "$v" in GIT_*) unset "$v" ;; esac; done
command -v git >/dev/null 2>&1 || { echo "wsl-sync.sh: git not found" >&2; exit 1; }

# A global config of this script's own in place of yours. It trusts every directory: the source
# belongs to the user running this, but on /mnt/c its owner can look different to git, and git
# before 2.38 reads safe.directory only from global or system config.
GIT_CONFIG_GLOBAL="$(mktemp)" || { echo "wsl-sync.sh: could not make a temporary file" >&2; exit 1; }
trap 'rm -f "$GIT_CONFIG_GLOBAL"' EXIT
export GIT_CONFIG_GLOBAL GIT_CONFIG_NOSYSTEM=1 GIT_ATTR_NOSYSTEM=1
git config --file "$GIT_CONFIG_GLOBAL" safe.directory '*' \
    && git config --file "$GIT_CONFIG_GLOBAL" core.attributesFile /dev/null \
    && git config --file "$GIT_CONFIG_GLOBAL" core.hooksPath /dev/null \
    || { echo "wsl-sync.sh: could not write $GIT_CONFIG_GLOBAL" >&2; exit 1; }
# Git before 2.32 ignores GIT_CONFIG_GLOBAL and would use your own config.
if [ "$(git config --global --get core.attributesFile 2>/dev/null)" != /dev/null ]; then
    echo "wsl-sync.sh: this git ($(git --version)) ignores GIT_CONFIG_GLOBAL; git 2.32 or later is needed" >&2
    exit 2
fi

src_git() { git --git-dir="$src" "$@"; }
# core.hooksPath again here: a clone's own .git/config (a test may write one) outranks global.
clone_git() { git -c core.autocrlf=false -c core.hooksPath=/dev/null --git-dir="$dest/.git" --work-tree="$dest" "$@"; }

src_git cat-file -e "$commit^{commit}" \
    || { echo "wsl-sync.sh: $src is not a git directory holding commit $commit (git's reason, if any, above)" >&2; exit 1; }
if [ -n "$patch" ] && [ ! -f "$patch" ]; then
    echo "wsl-sync.sh: no patch file at $patch" >&2; exit 1
fi

# A directory ls cannot read counts as not empty.
if [ -e "$dest" ] && { ! entries="$(ls -A "$dest" 2>/dev/null)" || [ -n "$entries" ]; }; then
    # .git must be a real directory, not a link to another clone's.
    if [ ! -d "$dest/.git" ] || [ -L "$dest/.git" ] || [ ! -f "$dest/.git/$MARK" ]; then
        echo "wsl-sync.sh: $dest exists and is not a clone this script made; refusing to reset it" >&2
        exit 1
    fi
else
    git init -q --template= "$dest" && : > "$dest/.git/$MARK" \
        || { echo "wsl-sync.sh: could not create $dest" >&2; exit 1; }
fi
# Every step runs from inside the clone: git apply takes the patch's paths from the current
# directory, even with --work-tree.
cd "$dest" || { echo "wsl-sync.sh: could not enter $dest" >&2; exit 1; }

clone_git -c safe.directory='*' fetch -q -f --tags --no-recurse-submodules "$src" "$commit" \
    || { echo "wsl-sync.sh: fetching $commit from $src failed" >&2; exit 1; }
clone_git checkout -q -f --detach "$commit" \
    && clone_git clean -q -ffdx \
    || { echo "wsl-sync.sh: resetting $dest failed" >&2; exit 1; }

if [ -n "$patch" ] && [ -s "$patch" ]; then
    # --index, so new files are tracked in the clone as they will be once committed.
    clone_git apply --index --whitespace=nowarn "$patch" \
        || { echo "wsl-sync.sh: the working-copy patch did not apply to ${commit:0:7}" >&2; exit 1; }
fi

changed="$(clone_git status --porcelain | wc -l | tr -d ' ')"
echo "wsl-sync.sh: $dest is at ${commit:0:7} with $changed changed file(s) from the working copy"
