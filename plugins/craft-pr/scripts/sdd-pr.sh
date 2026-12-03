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
# PR's base as a fetched ref (e.g. refs/remotes/origin/main).
#
# COMMITTED CONTENT ONLY. A PR carries HEAD's commits, not the working tree, so
# everything here is judged on HEAD: when the working tree has any change or
# untracked file, the checks run in a throwaway worktree of HEAD instead.
#
# Detection is sdd-mode.sh, next to this file: a copy of deep-review's (CR
# stripped, otherwise identical), so both plugins agree on what an SDD branch
# is. The plugins install separately, so neither may read the other's copy;
# test_sdd-pr.sh fails when the copies drift. Its KEY=value lines are passed
# through first (see its header): SDD_MODE, SDD_MODE_SOURCE, SDD_REPO,
# SDD_REPO_REASON, SDD_CHANGES, SDD_ARCHIVED, SDD_SPECS_EDITED,
# SDD_ARCHIVE_ONLY, SDD_ARCHIVE_NOTE (SDD_MODE_NOTE never appears: --mode is
# always auto here). Then, only when SDD_REPO=true:
#
#   SDD_BLOCK=<reason>[,<reason>]  Rules that forbid opening this PR; omitted
#                                  when none. Reasons:
#       archive-only               the branch only archives changes; use
#                                  /sdd:archive-pr instead
#       archive-not-mechanical     an archive-only branch failed a check
#                                  (SDD_ARCHIVE_NOTE says which)
#       archive-in-change          a change PR also archives a change
#       archive-with-code          a branch archives a change alongside other
#                                  work (code, docs, ...): an archive is its
#                                  own PR
#       specs-edited               openspec/specs/ edited with nothing archived
#                                  (requirements change only through a change)
#   SDD_BLOCK_MSG=<text>           One per reason, in the same order: what is
#                                  wrong and how to fix it, for the user.
#
# And, only when SDD_MODE=sdd, one line per item. Fields are separated by `|`;
# a `|` inside a name is written as `/`:
#   SDD_REQ=<change>|<ADDED|MODIFIED|REMOVED|RENAMED>|<capability>|<requirement>
#   SDD_SCENARIO=<change>|<requirement>|<scenario>   (ADDED/MODIFIED only)
#   SDD_OPEN_TASK=<change>|<task text>  an open task (`[ ]`, `[]` or `[~]`, the
#                                       forms OpenSpec counts as open) whose line
#                                       does not end its text with a reason,
#                                       `- not done: <reason>` (any dash)
#   SDD_ADR=<path>                      an ADR the branch adds under
#                                       docs/decisions/ (NNNN-*.md)
# Headings and task lines inside fenced code blocks are ignored.
#
# Change names come from sdd-mode.sh's comma list, so a change folder whose
# name holds a comma cannot be read; OpenSpec change names are kebab-case.
#
# Exit: 0 on success; 1 when detection or a git call fails (its stderr is
# passed on); 2 on a usage error. SDD_BLOCK, when present, is printed before
# anything that could still fail, so a caller can honour it even on exit 1.
# Bash 3.2 compatible.

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

usage() {
    echo "usage: bash sdd-pr.sh --base <ref>" >&2
    exit 2
}
die() { echo "sdd-pr: $*" >&2; exit 1; }

base=""
while [ $# -gt 0 ]; do
    case "$1" in
        --base) [ $# -ge 2 ] || usage; base="$2"; shift 2 ;;
        -h|--help) usage ;;
        *) usage ;;
    esac
done
[ -n "$base" ] || usage

root="$(git rev-parse --show-toplevel 2>/dev/null)" || die "not inside a git repository"
cd "$root"
git rev-parse --verify --quiet "$base^{commit}" >/dev/null || die "base '$base' is not a commit"

# Judge HEAD, not the working tree.
tmp=""
cleanup() {
    if [ -n "$tmp" ]; then
        git -C "$root" worktree remove --force "$tmp/head" >/dev/null 2>&1 || true
        rm -rf "$tmp"
    fi
}
trap cleanup EXIT
if [ -n "$(git status --porcelain --untracked-files=normal)" ]; then
    tmp="$(mktemp -d)"
    git -c core.hooksPath=/dev/null worktree add --quiet --detach "$tmp/head" HEAD >/dev/null 2>&1 \
        || die "could not check out HEAD in a temporary worktree to judge committed content"
    cd "$tmp/head"
fi

detected="$(bash "$SCRIPT_DIR/sdd-mode.sh" --base "$base" --mode auto)" || exit 1
printf '%s\n' "$detected"

get() {
    sed -n "/^$1=/{s/^$1=//p;q;}" <<EOF
$detected
EOF
}
mode="$(get SDD_MODE)"
repo="$(get SDD_REPO)"
changes="$(get SDD_CHANGES)"
archived="$(get SDD_ARCHIVED)"

[ "$repo" = true ] || exit 0

# Every changed path is under openspec/specs/ or openspec/changes/?
only_openspec=true
committed="$(git -c core.quotePath=false diff --no-renames --name-only "$base...HEAD")" || die "git diff $base...HEAD failed"
while IFS= read -r p; do
    case "$p" in
        ''|openspec/specs/*|openspec/changes/*) ;;
        *) only_openspec=false ;;
    esac
done <<EOF
$committed
EOF

reasons=""
msgs=""
add_block() { reasons="${reasons:+$reasons,}$1"; msgs="$msgs$2"$'\n'; }
[ "$mode" != archive ] || add_block archive-only \
    "This branch only archives OpenSpec changes. Run /sdd:archive-pr instead: it checks the archive is mechanical and merges it."
[ -z "$(get SDD_ARCHIVE_NOTE)" ] || add_block archive-not-mechanical \
    "This archive is not mechanical ($(get SDD_ARCHIVE_NOTE)): an archive moves each change into openspec/changes/archive/ unedited and touches nothing else. Redo it with /sdd:archive-pr."
if [ -n "$archived" ] && [ -n "$changes" ]; then
    add_block archive-in-change \
        "This branch carries an OpenSpec change ($changes) and also archives $archived. Never archive inside a change's own PR: remove the archive move here, and archive after merge with /sdd:archive-pr."
elif [ -n "$archived" ] && [ "$only_openspec" = false ]; then
    add_block archive-with-code \
        "This branch archives $archived alongside other work. An archive is its own PR: move the other work to its own branch, and archive with /sdd:archive-pr."
fi
[ "$(get SDD_SPECS_EDITED)" != true ] || add_block specs-edited \
    "This branch edits openspec/specs/ directly. Requirements change only through a change: revert those edits and put them in the change's delta."
if [ -n "$reasons" ]; then
    echo "SDD_BLOCK=$reasons"
    printf '%s' "$msgs" | sed '/^$/d; s/^/SDD_BLOCK_MSG=/'
fi

[ "$mode" = sdd ] || exit 0

# Requirements and scenarios from each delta spec; open tasks; per change.
set -f
old_ifs="$IFS"; IFS=','
set -- $changes
IFS="$old_ifs"
set +f
for c in "$@"; do
    dir="openspec/changes/$c"
    for f in "$dir"/specs/*/spec.md; do
        [ -f "$f" ] || continue
        cap="${f#"$dir/specs/"}"; cap="${cap%/spec.md}"
        C="$c" CAP="$cap" awk '
            function clean(s) { gsub(/\|/, "/", s); sub(/[ \t`]+$/, "", s); return s }
            { sub(/\r$/, "") }
            /^ ? ? ?(```|~~~)/ { fence = !fence; next }
            fence { next }
            /^##[ \t]+(ADDED|MODIFIED|REMOVED|RENAMED)[ \t]+Requirements[ \t]*$/ { op = $2; req = ""; next }
            /^##[ \t]/ && !/^###/ { op = ""; next }
            op == "" { next }
            op == "RENAMED" {
                if ($0 ~ /^[ \t]*[-*][ \t]*TO:/ && $0 ~ /Requirement:/) {
                    n = $0; sub(/.*Requirement:[ \t]*/, "", n)
                    print "SDD_REQ=" ENVIRON["C"] "|RENAMED|" ENVIRON["CAP"] "|" clean(n)
                }
                next
            }
            /^###[ \t]+Requirement:/ {
                req = $0; sub(/^###[ \t]+Requirement:[ \t]*/, "", req); req = clean(req)
                print "SDD_REQ=" ENVIRON["C"] "|" op "|" ENVIRON["CAP"] "|" req; next
            }
            /^####[ \t]+Scenario:/ && (op == "ADDED" || op == "MODIFIED") && req != "" {
                s = $0; sub(/^####[ \t]+Scenario:[ \t]*/, "", s)
                print "SDD_SCENARIO=" ENVIRON["C"] "|" req "|" clean(s)
            }
        ' "$f"
    done

    if [ -f "$dir/tasks.md" ]; then
        C="$c" awk '
            { sub(/\r$/, "") }
            /^ ? ? ?(```|~~~)/ { fence = !fence; next }
            fence { next }
            /^[ \t]*[-*][ \t]+\[( |~)?\]/ {
                t = $0; sub(/^[ \t]*[-*][ \t]+\[( |~)?\][ \t]*/, "", t)
                low = tolower(t)
                if (low ~ /(-|\342\200\223|\342\200\224)[ \t]*not done:[ \t]*[^ \t]/) { next }
                gsub(/\|/, "/", t)
                print "SDD_OPEN_TASK=" ENVIRON["C"] "|" t
            }
        ' "$dir/tasks.md"
    fi
done

# ADRs the branch adds (committed only).
adrs="$(git -c core.quotePath=false diff --no-renames --diff-filter=A --name-only "$base...HEAD" -- docs/decisions/)" \
    || die "git diff for docs/decisions/ failed"
printf '%s\n' "$adrs" | grep -E '^docs/decisions/[0-9]{4}-[^/]*\.md$' | sed 's/^/SDD_ADR=/' || true
