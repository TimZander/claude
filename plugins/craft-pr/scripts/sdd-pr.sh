#!/usr/bin/env bash
set -euo pipefail

# sdd-pr.sh — What /craft-pr needs to know about a spec-driven (SDD) branch:
# whether it is one, what its OpenSpec change says, and whether the workflow's
# rules allow opening a PR for it. Used by craft-pr.md (to write the
# description) and by create-pr.mjs (to block or warn before creating the PR).
#
# Usage:
#   bash sdd-pr.sh --base <ref>
#
# Run from anywhere inside the repository, on the branch to be proposed;
# <ref> is the PR's base as a fetched ref (e.g. refs/remotes/origin/main).
#
# COMMITTED CONTENT ONLY. A PR carries HEAD's commits, not the working tree,
# so everything is judged on HEAD and nothing is checked out:
#   - files are read with `git show HEAD:<path>` and `git ls-tree HEAD`;
#   - when tracked files differ from HEAD, sdd-mode.sh runs against a
#     throwaway index built from HEAD (every entry skip-worktree) and an empty
#     work tree, both inside the git directory, so it sees no uncommitted
#     change. Untracked files are never read.
#
# Detection is sdd-mode.sh, next to this file: a copy of deep-review's (CR
# stripped, otherwise identical), so both plugins agree on what an SDD branch
# is. The plugins install separately, so neither may read the other's copy;
# test_sdd-pr.sh fails when the copies drift. Its KEY=value lines are passed
# through first (see its header): SDD_MODE, SDD_MODE_SOURCE, SDD_REPO,
# SDD_REPO_REASON, SDD_CHANGES, SDD_INCOMPLETE, SDD_CHANGES_DELETED,
# SDD_ARCHIVED, SDD_SPECS_EDITED, SDD_ARCHIVE_ONLY, SDD_ARCHIVE_NOTE and
# SDD_MODE_NOTE (here only unsafe-name or incomplete-change, both with
# SDD_MODE=general: --mode is always auto). Then, only when SDD_REPO=true:
#
#   SDD_BLOCK=<reason>[,<reason>]  Rules that forbid opening this PR; omitted
#                                  when none. Reasons, in this order:
#       archive-only               the branch only archives changes; use
#                                  /sdd:archive-pr instead
#       archive-not-mechanical     an archive failed one of sdd-mode.sh's
#                                  checks (SDD_ARCHIVE_NOTE says which)
#       archive-in-change          a change PR also archives a change
#       archive-with-code          a branch archives a change alongside work
#                                  outside openspec/ (code, docs, ...): an
#                                  archive is its own PR
#       archive-edited             a branch that archives nothing edits or
#                                  deletes a folder already in
#                                  openspec/changes/archive/
#       specs-edited               openspec/specs/ edited with nothing archived
#                                  (requirements change only through a change;
#                                  with an archive, the archive reasons cover
#                                  it)
#   SDD_BLOCK_MSG=<text>           One per reason, in the same order: what is
#                                  wrong and how to fix it, for the user.
#                                  Folder names in it are in backticks.
#
# And, only when SDD_MODE=sdd, one line per item. Fields are separated by `|`;
# a `|` or control character inside any field is written as `/`:
#   SDD_REQ=<change>|<ADDED|MODIFIED|REMOVED|RENAMED>|<capability>|<requirement>
#   SDD_SCENARIO=<change>|<requirement>|<scenario>   (ADDED/MODIFIED only)
#   SDD_OPEN_TASK=<change>|<task text>  an open task (`[ ]`, `[]` or `[~]`, the
#                                       forms OpenSpec counts as open) that
#                                       gives no reason: a reason is
#                                       ` - not done: <text>` after the task
#                                       text (any dash, with a space before it)
#   SDD_ADR=<path>                      an ADR the branch adds under
#                                       docs/decisions/ (NNNN-*.md)
# Lines inside fenced code blocks are ignored (a fence closes only on the
# same character, at least as long, with nothing after it). SDD_MODE=sdd with
# no SDD_CHANGES is possible (e.g. only files directly in openspec/changes/
# changed); then only SDD_ADR lines can follow.
#
# Change names come from sdd-mode.sh's comma list, so a change folder whose
# name holds a comma cannot be read; OpenSpec change names are kebab-case.
#
# Exit: 0 on success, blocked or not; 1 when detection or a git call fails
# (git's stderr is passed on); 2 on a usage error. SDD_BLOCK, when present, is
# printed before anything that could still fail, so a caller can honour it
# even on exit 1. Bash 3.2 compatible.

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

usage() {
    echo "usage: bash sdd-pr.sh --base <ref>" >&2
    exit 2
}
die() { echo "sdd-pr: $*" >&2; exit 1; }

# Git Bash (MSYS) rewrites arguments such as `HEAD:openspec/...` or
# `:(exclude)openspec/` into Windows paths before git sees them.
export MSYS_NO_PATHCONV=1 MSYS2_ARG_CONV_EXCL='*'

base=""
while [ $# -gt 0 ]; do
    case "$1" in
        --base) [ $# -ge 2 ] || usage; base="$2"; shift 2 ;;
        -h|--help) usage ;;
        *) usage ;;
    esac
done
[ -n "$base" ] || usage

root="$(git rev-parse --show-toplevel)" || die "not inside a git repository"
# ls-tree and diff paths are relative to the current directory; work from the top.
cd "$root"
base_id="$(git rev-parse --verify --quiet "$base^{commit}")" || die "base '$base' is not a commit"

# Most repositories are not spec-driven, and sdd-mode.sh takes many seconds in
# Git Bash to say so. Its first two reasons need only this one look.
sdd_files="$(git ls-tree --name-only "$base_id" -- openspec .claude/sdd-workflow.md)" || die "cannot read '$base'"
case "
$sdd_files
" in
    *"
openspec
"*) reason=no-workflow ;;
    *) reason=no-openspec ;;
esac
case "$sdd_files" in
    *openspec*.claude/sdd-workflow.md*|*.claude/sdd-workflow.md*openspec*) ;;
    *) printf 'SDD_MODE=general\nSDD_MODE_SOURCE=auto\nSDD_REPO=false\nSDD_REPO_REASON=%s\n' "$reason"; exit 0 ;;
esac

gitdir="$(git rev-parse --absolute-git-dir)" || die "cannot find the git directory"

g() { git -c core.quotePath=false "$@"; }
# A name made safe for one `|`-separated output line: `|` and control
# characters (newline included) become `/`.
safe() { printf '%s' "$1" | tr '|\001-\037\177' '/'; }

# --- Detection, on HEAD's committed content only. ---
tmp_index=""
tmp_tree=""
cleanup() {
    [ -z "$tmp_index" ] || rm -f "$tmp_index"
    [ -z "$tmp_tree" ] || rm -rf "$tmp_tree"
}
trap cleanup EXIT
trap 'cleanup; exit 130' INT
trap 'cleanup; exit 143' TERM

dirty=0
git diff --quiet HEAD -- || dirty=$?
case "$dirty" in
    0) detected="$(bash "$SCRIPT_DIR/sdd-mode.sh" --base "$base_id" --mode auto)" || exit 1 ;;
    1)
        tmp_index="$gitdir/sdd-pr-index.$$"
        tmp_tree="$gitdir/sdd-pr-tree.$$"
        mkdir "$tmp_tree" || die "cannot create $tmp_tree"
        GIT_INDEX_FILE="$tmp_index" git read-tree HEAD || die "git read-tree HEAD failed"
        GIT_INDEX_FILE="$tmp_index" git ls-files -z \
            | GIT_INDEX_FILE="$tmp_index" git update-index -z --skip-worktree --stdin \
            || die "git update-index failed"
        detected="$(GIT_INDEX_FILE="$tmp_index" GIT_WORK_TREE="$tmp_tree" \
            bash "$SCRIPT_DIR/sdd-mode.sh" --base "$base_id" --mode auto)" || exit 1
        ;;
    *) die "git diff HEAD failed" ;;
esac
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
note="$(get SDD_ARCHIVE_NOTE)"

[ "$repo" = true ] || exit 0

# Committed paths outside openspec/ (for archive-with-code).
outside="$(g diff --no-renames --name-only "$base_id...HEAD" -- . ':(exclude)openspec/')" \
    || die "git diff outside openspec/ failed"

# Earlier archive folders the branch edits or deletes. sdd-mode.sh checks this
# only on a branch that archives something (SDD_ARCHIVE_NOTE).
committed="$(g diff --no-renames --name-only "$base_id...HEAD" -- openspec/changes/archive/)" \
    || die "git diff for openspec/changes/archive/ failed"
old_archive=""
while IFS= read -r p; do
    case "$p" in openspec/changes/archive/*/*) ;; *) continue ;; esac
    d="${p#openspec/changes/archive/}"; d="${d%%/*}"
    case ",$archived," in *",$d,"*) continue ;; esac
    case ",$old_archive," in *",$d,"*) ;; *) old_archive="${old_archive:+$old_archive,}$d" ;; esac
done <<EOF
$committed
EOF

reasons=""
msgs=""
add_block() { reasons="${reasons:+$reasons,}$1"; msgs="$msgs$2"$'\n'; }
q() { printf '`%s`' "$(safe "$1")"; }
[ "$mode" != archive ] || add_block archive-only \
    "This branch only archives OpenSpec changes. Run /sdd:archive-pr instead: it checks the archive is mechanical and merges it."
[ -z "$note" ] || add_block archive-not-mechanical \
    "This archive failed a check ($(q "$note")): an archive moves each change, unedited, into openspec/changes/archive/ and touches no other change. Redo it with /sdd:archive-pr."
if [ -n "$archived" ] && [ -n "$changes" ]; then
    add_block archive-in-change \
        "This branch carries an OpenSpec change ($(q "$changes")) and also archives $(q "$archived"). Never archive inside a change's own PR: remove the archive move here, and archive after merge with /sdd:archive-pr."
elif [ -n "$archived" ] && [ -n "$outside" ]; then
    add_block archive-with-code \
        "This branch archives $(q "$archived") alongside other work. An archive is its own PR: move the other work to its own branch, and archive with /sdd:archive-pr."
fi
if [ -z "$archived" ] && [ -n "$old_archive" ]; then
    add_block archive-edited \
        "This branch edits or deletes $(q "$old_archive") under openspec/changes/archive/. An archived change is history: revert those edits, and change behaviour through a new change."
fi
[ "$(get SDD_SPECS_EDITED)" != true ] || [ -n "$archived" ] || add_block specs-edited \
    "This branch edits openspec/specs/ directly. Requirements change only through a change: revert those edits and put them in the change's delta."
if [ -n "$reasons" ]; then
    echo "SDD_BLOCK=$reasons"
    printf '%s' "$msgs" | sed '/^$/d; s/^/SDD_BLOCK_MSG=/'
fi

[ "$mode" = sdd ] || exit 0

# Shared awk: fenced code blocks (CommonMark: up to 3 spaces, 3+ backticks or
# tildes; closed by the same character, at least as long, nothing after).
FENCE_AWK='
function fence_skip(line,   m, c) {
    if (fence == "") {
        if (match(line, /^ ? ? ?(```+|~~~+)/)) {
            m = substr(line, RSTART, RLENGTH); sub(/^ */, "", m); fence = m
            return 1
        }
        return 0
    }
    if (match(line, /^ ? ? ?(`+|~+)[ \t]*$/)) {
        m = substr(line, RSTART, RLENGTH); sub(/^ */, "", m); sub(/[ \t]*$/, "", m)
        c = substr(fence, 1, 1)
        if (substr(m, 1, 1) == c && length(m) >= length(fence) && index(m, c == "`" ? "~" : "`") == 0) { fence = "" }
    }
    return 1
}
{ sub(/\r$/, "") }
fence_skip($0) { next }
'

# Requirements and scenarios from each delta spec, and open tasks, per change.
while IFS= read -r c; do
    [ -n "$c" ] || continue
    dir="openspec/changes/$c"
    C="$(safe "$c")"
    caps="$(g ls-tree --name-only "HEAD:$dir/specs" 2>/dev/null || true)"
    while IFS= read -r cap; do
        [ -n "$cap" ] || continue
        f="$dir/specs/$cap/spec.md"
        [ "$(git cat-file -t "HEAD:$f" 2>/dev/null || true)" = blob ] || continue
        git show "HEAD:$f" | C="$C" CAP="$(safe "$cap")" awk "$FENCE_AWK"'
            function clean(s) { gsub(/\|/, "/", s); sub(/[ \t`]+$/, "", s); return s }
            /^##[ \t]+(ADDED|MODIFIED|REMOVED|RENAMED)[ \t]+Requirements[ \t]*$/ { op = $2; req = ""; next }
            /^##[ \t]/ { op = ""; next }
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
        '
    done <<EOF
$caps
EOF

    if [ "$(git cat-file -t "HEAD:$dir/tasks.md" 2>/dev/null || true)" = blob ]; then
        git show "HEAD:$dir/tasks.md" | C="$C" awk "$FENCE_AWK"'
            /^[ \t]*[-*][ \t]+\[( |~)?\]/ {
                t = $0; sub(/^[ \t]*[-*][ \t]+\[( |~)?\][ \t]*/, "", t)
                if (tolower(t) ~ /[ \t](-|–|—)[ \t]*not done:[ \t]*[^ \t]/) { next }
                gsub(/\|/, "/", t)
                print "SDD_OPEN_TASK=" ENVIRON["C"] "|" t
            }
        '
    fi
done <<EOF
$(printf '%s\n' "$changes" | tr ',' '\n')
EOF

# ADRs the branch adds (committed only).
adrs="$(g diff --no-renames --diff-filter=A --name-only "$base_id...HEAD" -- docs/decisions/)" \
    || die "git diff for docs/decisions/ failed"
printf '%s\n' "$adrs" | grep -E '^docs/decisions/[0-9]{4}-[^/]*\.md$' | sed 's/^/SDD_ADR=/' || true
