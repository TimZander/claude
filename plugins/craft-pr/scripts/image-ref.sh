#!/usr/bin/env bash
set -euo pipefail

# image-ref.sh — How one image can appear in a pull request description.
# Used by craft-pr.md for every screenshot and reference image, so that the
# agent never builds an image URL or judges a link itself.
#
# Usage:
#   bash image-ref.sh --base <ref> [--before] <path-or-url>
#
# <ref> is the PR's base as a fetched ref (e.g. refs/remotes/origin/main).
# --before asks for the image as it was before the branch: when the merge base
# has the path, that version is used, so an image edited in place or deleted
# still shows its old content. Otherwise HEAD's version is used.
#
# Prints KEY=value lines:
#   IMAGE=embed      URL= loads as an image: write ![alt](URL)
#   IMAGE=link       URL= is a page, or needs its own sign-in: write [name](URL)
#   IMAGE=attach     FILE= is a local file with the right content; it has to be
#                    uploaded or attached
#   IMAGE=missing    no such file here, in HEAD, or (--before) in the merge base
#   IMAGE=refused    a URL that must not be published; REASON= says why:
#       credential   it holds a user name, or a query parameter that is not
#                    known to be harmless (signed URLs, share tokens)
#       invalid      not http(s), or holds characters a link cannot
#   COMMITTED=true   a commit on the branch added or changed this file, so
#                    pushing publishes it whatever the description says, even
#                    when a later commit deleted it
#   PUSHED=false     with IMAGE=embed for a committed file: the commit is not
#                    on origin yet, so the URL works only after a push
#
# A refused URL is never printed. Only a github.com origin gives embeddable
# URLs for committed files; anywhere else they come back as IMAGE=attach.
#
# Exit: 0 when it printed IMAGE=, 1 when git fails, 2 on a usage error.
# Bash 3.2 compatible.

# Bytes, not characters, so percent-encoding works on any file name.
export LC_ALL=C
# Git Bash rewrites arguments such as `HEAD:docs/a.png` into Windows paths.
export MSYS_NO_PATHCONV=1 MSYS2_ARG_CONV_EXCL='*'

usage() {
    echo "usage: bash image-ref.sh --base <ref> [--before] <path-or-url>" >&2
    exit 2
}
die() { echo "image-ref: $*" >&2; exit 1; }

base=""
before=false
target=""
while [ $# -gt 0 ]; do
    case "$1" in
        --base) [ $# -ge 2 ] || usage; base="$2"; shift 2 ;;
        --before) before=true; shift ;;
        -*) usage ;;
        *) [ -z "$target" ] || usage; target="$1"; shift ;;
    esac
done
[ -n "$base" ] && [ -n "$target" ] || usage

lower() { printf '%s' "$1" | tr 'A-Z' 'a-z'; }

is_image_name() {
    case "$(lower "$1")" in
        *.png|*.jpg|*.jpeg|*.gif|*.webp|*.svg) return 0 ;;
        *) return 1 ;;
    esac
}

# Percent-encodes everything but unreserved characters and `/`.
encode_path() {
    local s="$1" out="" c i
    for ((i = 0; i < ${#s}; i++)); do
        c="${s:i:1}"
        case "$c" in
            [A-Za-z0-9._~/-]) out="$out$c" ;;
            # The mask is for bash 3.2, which reads bytes over 127 as negative.
            *) out="$out$(printf '%%%02X' "$(( $(printf '%d' "'$c") & 255 ))")" ;;
        esac
    done
    printf '%s' "$out"
}

# --- A URL. ---

refuse() { echo "IMAGE=refused"; echo "REASON=$1"; exit 0; }

classify_url() {
    local url="$1" rest authority host path query="" pair name
    case "$url" in
        *[[:space:][:cntrl:]\<\>\"\`\\]*) refuse invalid ;;
    esac
    case "$(lower "${url%%://*}")" in
        http|https) ;;
        *) refuse invalid ;;
    esac
    # A fragment is never needed to load an image, and can hold a token.
    url="${url%%#*}"
    rest="${url#*://}"
    authority="${rest%%[/?]*}"
    case "$authority" in
        "") refuse invalid ;;
        *@*) refuse credential ;;
    esac
    host="$(lower "${authority%%:*}")"
    path="${rest%%\?*}"
    path="${path#"$authority"}"
    case "$rest" in *\?*) query="${rest#*\?}" ;; esac

    # Only parameters known to be harmless. A list of dangerous ones would
    # always miss some service's signature.
    pair="$query&"
    while [ -n "$pair" ]; do
        name="$(lower "${pair%%&*}")"
        name="${name%%=*}"
        pair="${pair#*&}"
        case "$name" in
            ""|raw|path|version|api-version|filename|node-id|page-id|web|width|height|w|h|v) ;;
            *) refuse credential ;;
        esac
    done

    # These would end the Markdown link or the table cell early.
    url="${url//\(/%28}"
    url="${url//\)/%29}"
    url="${url//|/%7C}"

    case "$host" in
        github.com)
            case "$path" in
                /user-attachments/assets/?*) echo "IMAGE=embed"; echo "URL=$url"; return ;;
                /*/*/blob/*)
                    if is_image_name "$path"; then
                        echo "IMAGE=embed"; echo "URL=${url%%\?*}?raw=true"; return
                    fi ;;
            esac ;;
        # Services that ask for their own sign-in, or that only this machine
        # can reach: a reviewer can follow a link, but the image won't load.
        *.sharepoint.com|figma.com|*.figma.com|dev.azure.com|*.visualstudio.com|*.atlassian.net|drive.google.com|docs.google.com|onedrive.live.com|1drv.ms|localhost|127.*|\[*) ;;
        *)
            if is_image_name "$path"; then
                echo "IMAGE=embed"; echo "URL=$url"; return
            fi ;;
    esac
    echo "IMAGE=link"
    echo "URL=$url"
}

if [[ "$target" =~ ^[A-Za-z][A-Za-z0-9+.-]+:// ]]; then
    classify_url "$target"
    exit 0
fi

# --- A file. ---

case "$target" in
    [A-Za-z]:\\*) target="${target//\\//}" ;;
esac
case "$target" in
    *$'\n'*|*$'\r'*) die "the file name holds a line break" ;;
esac

root="$(git rev-parse --show-toplevel)" || die "not inside a git repository"
merge_base="$(git merge-base "$base" HEAD)" || die "no merge base with '$base'"
head_id="$(git rev-parse HEAD)" || die "cannot read HEAD"

# The path inside this repository, or empty when it is outside. git works it
# out from the file's own folder, so no path styles need comparing. A folder
# that is gone (the branch deleted it) leaves the path as given, from the
# current folder.
repo_path=""
dir="$(dirname "$target")"
if [ -d "$dir" ]; then
    if [ "$(git -C "$dir" rev-parse --show-toplevel 2>/dev/null || true)" = "$root" ]; then
        repo_path="$(git -C "$dir" rev-parse --show-prefix)$(basename "$target")"
    fi
else
    case "$target" in
        /*|[A-Za-z]:/*) ;;
        *) repo_path="$(git rev-parse --show-prefix)${target#./}" ;;
    esac
fi

# blob <commit>: the image's object id in that commit, or nothing.
blob() {
    [ -n "$repo_path" ] || return 0
    [ "$(git cat-file -t "$1:$repo_path" 2>/dev/null || true)" = blob ] || return 0
    git rev-parse "$1:$repo_path"
}
base_blob="$(blob "$merge_base")"
head_blob="$(blob "$head_id")"

commit=""
if [ "$before" = true ] && [ -n "$base_blob" ]; then
    commit="$merge_base"
elif [ -n "$head_blob" ] && { [ ! -f "$target" ] || git -C "$root" diff --quiet HEAD -- ":(top,literal)$repo_path"; }; then
    # An uncommitted edit makes the file on disk the one the user means.
    commit="$head_id"
fi

if [ -n "$repo_path" ] && [ ! -d "$target" ]; then
    added="$(git -C "$root" log --format=%H --full-history --diff-filter=AM "$merge_base..HEAD" -- ":(top,literal)$repo_path")" || die "cannot list the branch's commits"
    [ -z "$added" ] || echo "COMMITTED=true"
fi

# owner/repo for a github.com origin, else nothing. The remote URL itself is
# never printed: it can hold a credential.
github_slug() {
    local url
    url="$(git remote get-url origin 2>/dev/null)" || return 0
    if [[ "$url" =~ ^(https://([^/@]*@)?github\.com/|git@github\.com:|ssh://git@github\.com(:22)?/)([A-Za-z0-9-]+)/([A-Za-z0-9._-]+)/?$ ]]; then
        printf '%s/%s' "${BASH_REMATCH[4]}" "${BASH_REMATCH[5]%.git}"
    fi
}

# A path the user can open: Git Bash's /tmp means nothing to other programs.
native() {
    if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf '%s\n' "$1"; fi
}

if [ -n "$commit" ]; then
    slug="$(github_slug)"
    if [ -n "$slug" ] && is_image_name "$repo_path"; then
        echo "IMAGE=embed"
        echo "URL=https://github.com/$slug/blob/$commit/$(encode_path "$repo_path")?raw=true"
        if [ -z "$(git for-each-ref --count=1 --contains "$commit" refs/remotes/origin)" ]; then
            echo "PUSHED=false"
        fi
        exit 0
    fi
    if [ "$commit" = "$merge_base" ] || [ ! -f "$target" ]; then
        # What is on disk is another version, so write this one out.
        # --filters turns a Git LFS pointer into the image.
        out="$(mktemp -d)/$(basename "$repo_path")"
        git cat-file --filters "$commit:$repo_path" > "$out" || die "cannot read '$repo_path' from git"
        echo "IMAGE=attach"
        echo "FILE=$(native "$out")"
        exit 0
    fi
fi

if [ -f "$target" ]; then
    echo "IMAGE=attach"
    echo "FILE=$(native "$(cd "$dir" && pwd)/$(basename "$target")")"
else
    echo "IMAGE=missing"
fi
