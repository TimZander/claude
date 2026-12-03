#!/usr/bin/env bash
set -euo pipefail

# sdd-pr.sh — What /craft-pr needs to know about a spec-driven (SDD) branch:
# whether it is one, what its OpenSpec change says, and whether the workflow's
# rules allow opening a PR for it. Used by craft-pr.md (to write the
# description) and by create-pr.sh (to block or warn before creating the PR).
#
# Usage:
#   bash sdd-pr.sh --base <ref>
#
# Run from inside the repository on the branch to be proposed; <ref> is the
# PR's base as a fetched ref (e.g. origin/main).
#
# Detection is sdd-mode.sh, next to this file: a byte-for-byte copy of
# deep-review's, so both plugins agree on what an SDD branch is (the plugins
# install separately, so neither may read the other's copy; test_sdd-pr.sh
# fails when the copies drift). Its KEY=value lines are passed through first:
# SDD_MODE, SDD_MODE_SOURCE, SDD_REPO, SDD_REPO_REASON, SDD_CHANGES,
# SDD_SPECS_EDITED, SDD_ARCHIVE_ONLY, SDD_ARCHIVE_NOTE. Then, only when
# SDD_REPO=true:
#
#   SDD_BLOCK=<reason>[,<reason>]  Rules that forbid opening this PR; omitted
#                                  when none. Reasons:
#       archive-only               the branch only archives changes; use
#                                  /sdd:archive-pr instead
#       archive-not-mechanical     an archive-shaped branch failed a check
#                                  (see SDD_ARCHIVE_NOTE)
#       archive-in-change          a change PR also archives (never archive
#                                  inside a change's own PR)
#       specs-edited               openspec/specs/ edited outside an archive
#                                  (requirements change only through a change)
#
# And, only when SDD_MODE=sdd, one line per item (values may contain spaces):
#   SDD_REQ=<change>|<ADDED|MODIFIED|REMOVED|RENAMED>|<capability>|<requirement>
#   SDD_SCENARIO=<change>|<requirement>|<scenario>   (ADDED/MODIFIED only)
#   SDD_OPEN_TASK=<change>|<task line>  an unticked task with no
#                                       "not done: <reason>" on its line
#   SDD_ADR=<path>                      an ADR the branch adds under
#                                       docs/decisions/ (NNNN-*.md)
#
# Exit: 0 on success; 1 when detection fails (its stderr is passed on);
# 2 on a usage error. Bash 3.2 compatible.

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

usage() {
    echo "usage: bash sdd-pr.sh --base <ref>" >&2
    exit 2
}

base=""
while [ $# -gt 0 ]; do
    case "$1" in
        --base) [ $# -ge 2 ] || usage; base="$2"; shift 2 ;;
        -h|--help) usage ;;
        *) usage ;;
    esac
done
[ -n "$base" ] || usage

detected="$(bash "$SCRIPT_DIR/sdd-mode.sh" --base "$base" --mode auto)" || exit 1
printf '%s\n' "$detected"

get() { printf '%s\n' "$detected" | sed -n "s/^$1=//p" | head -n 1; }
mode="$(get SDD_MODE)"
repo="$(get SDD_REPO)"
changes="$(get SDD_CHANGES)"

[ "$repo" = true ] || exit 0

root="$(git rev-parse --show-toplevel)"
cd "$root"

# Same path set as sdd-mode.sh: committed + uncommitted + untracked.
touches_archive=false
if {
    git diff --no-renames --name-only "$base...HEAD" -- openspec/changes/archive/
    git diff --no-renames --name-only HEAD -- openspec/changes/archive/
    git ls-files --others --exclude-standard -- openspec/changes/archive/
} | grep -q .; then
    touches_archive=true
fi

block=""
add_block() { block="${block:+$block,}$1"; }
[ "$mode" != archive ] || add_block archive-only
[ -z "$(get SDD_ARCHIVE_NOTE)" ] || add_block archive-not-mechanical
if [ -n "$changes" ] && [ "$touches_archive" = true ]; then add_block archive-in-change; fi
[ "$(get SDD_SPECS_EDITED)" != true ] || add_block specs-edited
[ -z "$block" ] || echo "SDD_BLOCK=$block"

[ "$mode" = sdd ] || exit 0

old_ifs="$IFS"; IFS=','
for c in $changes; do
    IFS="$old_ifs"
    dir="openspec/changes/$c"

    # Requirements and scenarios from each delta spec.
    for f in "$dir"/specs/*/spec.md; do
        [ -f "$f" ] || continue
        cap="${f#"$dir/specs/"}"; cap="${cap%/spec.md}"
        tr -d '\r' < "$f" | awk -v c="$c" -v cap="$cap" '
            /^## [A-Z]+ Requirements/ { op = $2; req = ""; next }
            /^## / { op = ""; next }
            op == "" { next }
            op == "RENAMED" && /TO:/ {
                n = $0; sub(/.*Requirement:[ \t]*/, "", n); sub(/[ \t`]+$/, "", n)
                print "SDD_REQ=" c "|RENAMED|" cap "|" n; next
            }
            /^### Requirement:/ {
                req = $0; sub(/^### Requirement:[ \t]*/, "", req); sub(/[ \t]+$/, "", req)
                print "SDD_REQ=" c "|" op "|" cap "|" req; next
            }
            /^#### Scenario:/ && (op == "ADDED" || op == "MODIFIED") && req != "" {
                s = $0; sub(/^#### Scenario:[ \t]*/, "", s); sub(/[ \t]+$/, "", s)
                print "SDD_SCENARIO=" c "|" req "|" s
            }
        '
    done

    # Unticked tasks that give no reason.
    if [ -f "$dir/tasks.md" ]; then
        tr -d '\r' < "$dir/tasks.md" \
            | grep -E '^[[:space:]]*[-*][[:space:]]+\[ \]' \
            | grep -viE 'not done:' \
            | sed -E "s/^[[:space:]]*[-*][[:space:]]+\[ \][[:space:]]*/SDD_OPEN_TASK=$c|/" || true
    fi
    IFS=','
done
IFS="$old_ifs"

# ADRs the branch adds.
{
    git diff --no-renames --diff-filter=A --name-only "$base...HEAD" -- docs/decisions/
    git ls-files --others --exclude-standard -- docs/decisions/
} | tr -d '\r' | sort -u | grep -E '^docs/decisions/[0-9]{4}-[^/]*\.md$' | sed 's/^/SDD_ADR=/' || true
