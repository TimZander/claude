#!/usr/bin/env bash
# Every merge a release would ship: the first-parent commits between the last release and the
# commit about to be released, oldest first, with each one's pull request and whether its files
# can start a pipeline run. Read-only: it runs git log, git show and git diff-tree, nothing else.
#
#   bash merges.sh <repo-dir> <from-ref> [<to-ref>] [--pipeline-file <path>]
#
#   <from-ref>  the last release tag (e.g. stc-release-2026.12.08)
#   <to-ref>    the commit to be released; default origin/main
#   --pipeline-file  the pipeline YAML, relative to the repo root; default azure-pipelines.yml
#
# Output, tab-separated, one line per merge, oldest first:
#
#   <full sha> <TAB> <pr> <TAB> <runs> <TAB> <subject>
#
#   pr    the pull request number from an Azure DevOps "Merged PR <n>:" subject or a GitHub
#         "(#<n>)" subject, or "-" for a commit with neither (a direct push)
#   runs  "yes" when at least one file it touches is outside the pipeline's trigger.paths.exclude
#         (a main build should exist for it, or for a later commit that includes it), "no" when
#         every file is excluded (no run starts, by design), "unknown" when the pipeline file or
#         its excludes could not be read at <to-ref>
#
# The excludes are read from <to-ref>'s pipeline file: top-level `trigger:` → `paths:` →
# `exclude:` list items. A pattern matches a file that equals it or sits under it; `*` in a
# pattern is a glob. Exit 0 when it ran, 2 on a usage error, 3 when a ref or the repo is missing.

set -euo pipefail
export LC_ALL=C

usage() {
    echo "usage: bash merges.sh <repo-dir> <from-ref> [<to-ref>] [--pipeline-file <path>]" >&2
    exit 2
}

pipeline_file="azure-pipelines.yml"
positional=()
while [ $# -gt 0 ]; do
    case "$1" in
        --pipeline-file)
            [ $# -ge 2 ] || usage
            pipeline_file="$2"; shift 2 ;;
        -h|--help) usage ;;
        --*) echo "unknown option: $1" >&2; usage ;;
        *) positional+=("$1"); shift ;;
    esac
done
[ "${#positional[@]}" -ge 2 ] && [ "${#positional[@]}" -le 3 ] || usage

repo="${positional[0]}"
from="${positional[1]}"
to="${positional[2]:-origin/main}"

git -C "$repo" rev-parse --git-dir >/dev/null 2>&1 || { echo "not a git repository: $repo" >&2; exit 3; }
for ref in "$from" "$to"; do
    git -C "$repo" rev-parse --verify --quiet "$ref^{commit}" >/dev/null \
        || { echo "ref not found in $repo: $ref (fetch it first: git fetch origin --tags)" >&2; exit 3; }
done

# The trigger's path excludes, one per line. Empty output with exit 0 means "no excludes";
# exit 1 means the pipeline file is not there.
excludes() {
    git -C "$repo" cat-file -e "$to:$pipeline_file" 2>/dev/null || return 1
    git -C "$repo" show "$to:$pipeline_file" | tr -d '\r' | awk '
        function indent(s) { match(s, /^ */); return RLENGTH }
        /^[ \t]*(#.*)?$/ { next }
        { ind = indent($0) }
        intrig && ind == 0 { intrig = 0; inpaths = 0; inex = 0 }
        inpaths && ind <= pathsind { inpaths = 0; inex = 0 }
        inex && (ind < exind || (ind == exind && $0 !~ /^ *- /)) { inex = 0 }
        /^trigger:[ \t]*(#.*)?$/ { intrig = 1; next }
        intrig && /^ *paths:[ \t]*(#.*)?$/ { inpaths = 1; pathsind = ind; next }
        inpaths && /^ *exclude:[ \t]*(#.*)?$/ { inex = 1; exind = ind; next }
        inex && /^ *- / {
            p = $0; sub(/^ *- */, "", p); sub(/[ \t]+#.*$/, "", p); sub(/[ \t]+$/, "", p)
            gsub(/^["\x27]|["\x27]$/, "", p); sub(/^\//, "", p); sub(/\/$/, "", p)
            if (p != "") { print p }
        }
    '
}

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

have_excludes=1
excludes > "$tmp/excludes" || have_excludes=0

# 0 when every file in $tmp/files matches an exclude pattern.
all_excluded() {
    local f p matched
    [ -s "$tmp/files" ] || return 1
    while IFS= read -r f; do
        matched=0
        while IFS= read -r p; do
            # shellcheck disable=SC2053  # $p is a glob on purpose
            if [ "$f" = "$p" ] || [[ "$f" == "$p"/* ]] || [[ "$f" == $p ]] || [[ "$f" == $p/* ]]; then
                matched=1; break
            fi
        done < "$tmp/excludes"
        [ "$matched" = 1 ] || return 1
    done < "$tmp/files"
    return 0
}

git -C "$repo" log --first-parent --reverse --format='%H%x09%s' "$from..$to" > "$tmp/merges"

while IFS=$'\t' read -r sha subject; do
    pr="$(printf '%s' "$subject" | sed -nE 's/^Merged PR ([0-9]+):.*/\1/p; s/.*\(#([0-9]+)\)$/\1/p' | head -n 1)"
    [ -n "$pr" ] || pr="-"
    if [ "$have_excludes" = 0 ]; then
        runs="unknown"
    else
        # -m --first-parent: a merge's files against its first parent, i.e. what it brought to main.
        git -C "$repo" -c core.quotePath=false diff-tree -r -m --first-parent --no-commit-id --name-only "$sha" > "$tmp/files"
        if all_excluded; then runs="no"; else runs="yes"; fi
    fi
    printf '%s\t%s\t%s\t%s\n' "$sha" "$pr" "$runs" "$subject"
done < "$tmp/merges"
