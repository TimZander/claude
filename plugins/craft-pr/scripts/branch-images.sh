#!/usr/bin/env bash
set -euo pipefail

# branch-images.sh — Every image that pushing HEAD would publish and the base
# does not already have. Used by create-pr.sh, so that nobody pushes a
# screenshot with a secret in it unseen.
#
# Usage:
#   bash branch-images.sh --base <ref>
#
# It lists what the branch's commits contain, not what the files look like
# now: each version of an image is there, also one that a later commit
# replaced, renamed or deleted, or that came in with a merge.
#
# Prints one line per image, and nothing when there are none:
#   BRANCH_IMAGE=<path in the repository>|<copy to look at>
# The copy is empty when the image could not be written out. The copies stay
# in a new temporary folder; nothing deletes them.
#
# Exit: 0 on success, 1 when git fails, 2 on a usage error. Bash 3.2 compatible.

# Git Bash rewrites arguments that look like paths before git sees them.
export MSYS_NO_PATHCONV=1 MSYS2_ARG_CONV_EXCL='*'

if [ $# -ne 2 ] || [ "$1" != --base ] || [ -z "$2" ]; then
    echo "usage: bash branch-images.sh --base <ref>" >&2
    exit 2
fi

# "<id> <path>" for every file and folder the base does not have.
objects="$(git rev-list --objects HEAD --not "$2" --)" || exit 1

dir=""
n=0
shopt -s nocasematch
while IFS= read -r line; do
    path="${line#* }"
    case "$path" in
        *.png|*.jpg|*.jpeg|*.gif|*.webp|*.svg|*.bmp|*.tif|*.tiff|*.heic|*.avif|*.pdf) ;;
        *) continue ;;
    esac
    id="${line%% *}"
    [ "$(git cat-file -t "$id")" = blob ] || continue
    if [ -z "$dir" ]; then
        dir="$(mktemp -d)"
        # Git Bash's /tmp means nothing to other programs.
        if command -v cygpath >/dev/null 2>&1; then dir="$(cygpath -m "$dir")"; fi
    fi
    n=$((n + 1))
    copy="$dir/$n.${path##*.}"
    # --filters turns a Git LFS pointer into the image.
    git cat-file --filters --path="$path" "$id" > "$copy" || copy=""
    echo "BRANCH_IMAGE=$path|$copy"
done <<LINES
$objects
LINES
