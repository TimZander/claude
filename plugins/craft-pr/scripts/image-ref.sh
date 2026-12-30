#!/usr/bin/env bash
set -euo pipefail

# image-ref.sh — How images can appear in a pull request description. Used by
# craft-pr.md, so that the agent never edits a link or looks up an old version
# of an image itself.
#
# Usage:
#   bash image-ref.sh --base <ref> {--before|--after} <path-or-url>...
#
# <ref> is the PR's base as a fetched ref (e.g. refs/remotes/origin/main).
# Repeat --before and --after for each image; use --after for reference images.
# --before gives the file as it was where the branch started, when it existed
# there, so an image edited in place or deleted still shows its old content.
#
# Prints, for each image in the order given, ITEM=<number> and then:
#   IMAGE=file      FILE= is the image to look at and to attach
#   IMAGE=embed     URL= loads as an image on GitHub: write ![alt](URL)
#   IMAGE=link      URL= is any other address: write [name](URL)
#   IMAGE=missing   there is no such file
#   IMAGE=invalid   a URL that is not http(s), or that holds characters a link
#                   cannot
#   STRIPPED=true   with embed or link: the URL had a login, or something after
#                   `?`, `;` or `#`. Those can carry an access token, so they
#                   are always removed; the address may not open without them
#
# Old versions are written to a new temporary folder; nothing deletes it.
#
# Exit: 0 when every image was handled, 1 when git fails, 2 on a usage error.
# Bash 3.2 compatible.

# Git Bash rewrites arguments such as `HEAD:docs/a.png` into Windows paths.
export MSYS_NO_PATHCONV=1 MSYS2_ARG_CONV_EXCL='*'

usage() {
    echo "usage: bash image-ref.sh --base <ref> {--before|--after} <path-or-url>..." >&2
    exit 2
}
die() { echo "image-ref: $*" >&2; exit 1; }

base=""
sides=()
items=()
while [ $# -gt 0 ]; do
    [ $# -ge 2 ] && [ -n "$2" ] || usage
    case "$1" in
        --base) base="$2" ;;
        --before|--after) sides+=("$1"); items+=("$2") ;;
        *) usage ;;
    esac
    shift 2
done
[ -n "$base" ] && [ ${#items[@]} -gt 0 ] || usage

# File systems and host names ignore case, and so does every match below.
shopt -s nocasematch

# --- URLs. ---

classify_url() {
    local url="$1" kept host path
    case "$url" in
        *[[:space:][:cntrl:]\<\>\"\`\\]*) echo "IMAGE=invalid"; return ;;
        http://?*|https://?*) ;;
        *) echo "IMAGE=invalid"; return ;;
    esac
    kept="${url%%[?;#]*}"
    host="${kept#*://}"
    path=""
    case "$host" in */*) path="/${host#*/}"; host="${host%%/*}" ;; esac
    host="${host##*@}"
    [[ "$host" =~ ^([a-z0-9._-]+|\[[0-9a-f:.]+\])(:[0-9]+)?$ ]] || { echo "IMAGE=invalid"; return; }
    kept="${url%%://*}://$host$path"

    # Only GitHub's own image addresses are known to load in a description,
    # and to carry no token in the path.
    local kind=link suffix=""
    case "$host$path" in
        github.com/user-attachments/assets/?*) kind=embed ;;
        github.com/*/*/blob/*.png|github.com/*/*/blob/*.jpg|github.com/*/*/blob/*.jpeg|github.com/*/*/blob/*.gif|github.com/*/*/blob/*.webp|github.com/*/*/blob/*.svg)
            kind=embed; suffix="?raw=true" ;;
    esac
    [ "$url" = "$kept" ] || [ "$url" = "$kept$suffix" ] || echo "STRIPPED=true"
    # These would end the Markdown link or the table cell early.
    kept="${kept//\(/%28}"
    kept="${kept//\)/%29}"
    kept="${kept//|/%7C}"
    echo "IMAGE=$kind"
    echo "URL=$kept$suffix"
}

# --- Files. ---

# One spelling for every path: C:/x on Windows, where Git Bash also has /c/x,
# C:\x and short names.
if command -v cygpath >/dev/null 2>&1; then
    native() { cygpath -m -l "$1"; }
else
    native() { printf '%s\n' "$1"; }
fi

# Resolves `.` and `..` in an absolute path without needing it to exist.
tidy() {
    local part out="" rest="$1/"
    while [ -n "$rest" ]; do
        part="${rest%%/*}"
        rest="${rest#*/}"
        case "$part" in
            ""|.) ;;
            ..) out="${out%/*}" ;;
            *) out="$out/$part" ;;
        esac
    done
    # A drive letter has no slash before it.
    case "$out" in /[a-z]:/*) out="${out#/}" ;; esac
    printf '%s\n' "$out"
}

# The file's absolute path, whether or not it exists. Symlinked folders are
# resolved as far as the path exists, since git reports the repository's folder
# that way.
absolute() {
    local path="$1" dir name
    case "$path" in "~/"*) path="$HOME/${path#??}" ;; esac
    path="$(native "$path")"
    case "$path" in
        /*|[a-z]:/*) ;;
        *) path="$(pwd -P)/$path" ;;
    esac
    dir="${path%/*}"
    name="${path##*/}"
    while [ ! -d "$dir/" ] && [[ "$dir" == */* ]]; do
        name="${dir##*/}/$name"
        dir="${dir%/*}"
    done
    if [ -d "$dir/" ]; then dir="$(native "$(cd "$dir/" && pwd -P)")"; fi
    tidy "$dir/$name"
}

root=""
start=""
tmp=""
# Writes the file as it was at the merge base to a new file and prints that
# file's name, or prints nothing when it did not exist there.
old_version() {
    local path="$1" n="$2" in_repo
    [[ "$path" == "$root"/* ]] || return 0
    in_repo="${path:$((${#root} + 1))}"
    if [ "$(git cat-file -t "$start:$in_repo" 2>/dev/null || true)" != blob ]; then
        # git minds the case of a name even where the file system doesn't.
        in_repo="$(git -c core.quotePath=false ls-tree -r --name-only --full-tree "$start" \
            | grep -ixF -- "$in_repo" | sed -n 1p || true)"
        [ -n "$in_repo" ] || return 0
    fi
    # --filters turns a Git LFS pointer into the image.
    git cat-file --filters "$start:$in_repo" > "$tmp/$n-${in_repo##*/}" || return 1
    printf '%s\n' "$tmp/$n-${in_repo##*/}"
}

for ((i = 0; i < ${#items[@]}; i++)); do
    item="${items[$i]}"
    echo "ITEM=$((i + 1))"
    # Two letters or more, so that C:/ is not a scheme.
    if [[ "$item" =~ ^[a-z][a-z0-9+.-]+:/ ]]; then
        classify_url "$item"
        continue
    fi
    file="$(absolute "$item")"
    if [ "${sides[$i]}" = --before ]; then
        if [ -z "$tmp" ]; then
            root="$(git rev-parse --show-toplevel)" || die "not inside a git repository"
            root="$(native "$root")"
            start="$(git merge-base "$base" HEAD)" || die "no merge base with '$base'"
            tmp="$(mktemp -d)" || die "cannot create a temporary folder"
            tmp="$(native "$tmp")"
        fi
        old="$(old_version "$file" "$((i + 1))")" || die "cannot read the old version of '$item'"
        [ -z "$old" ] || file="$old"
    fi
    if [ -f "$file" ]; then
        echo "IMAGE=file"
        echo "FILE=$file"
    else
        echo "IMAGE=missing"
    fi
done
