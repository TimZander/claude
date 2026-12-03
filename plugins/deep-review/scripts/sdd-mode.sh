#!/usr/bin/env bash
set -euo pipefail

# sdd-mode.sh — Decide which review mode /deep-review runs on the checked-out
# branch: the general review, the SDD-aware review, or the archive-only short
# circuit. Called by the deep-review command after the review target is checked
# out and the base branch fetched, before the story is fetched.
#
# The script REPORTS facts git can establish; every judgment about the code
# (high risk, contradictions, ADRs, whether main-spec edits match the archived
# deltas) stays with the reviewer.
#
# Usage:
#   bash sdd-mode.sh --base <ref> [--mode auto|sdd|general]
#
# Run it from inside the repository, on the branch under review. <ref> is the
# base the review diffs against (e.g. refs/remotes/origin/main). --mode comes
# from a `mode:` token in the /deep-review arguments, normalized by the caller;
# it defaults to auto.
#
# TRUST: whether the repository uses SDD is read from the BASE, never from the
# branch under review, so a PR cannot add `.claude/sdd-workflow.md` or remove
# the opt-out line to pick its own, narrower review.
#
# Output (KEY=value lines on stdout; errors on stderr):
#   SDD_MODE=general|sdd|archive  The mode to run. Always present.
#   SDD_MODE_SOURCE=auto|argument Whether --mode decided it. Always present.
#   SDD_REPO=true|false           On the base: openspec/ and
#                                 .claude/sdd-workflow.md both exist and
#                                 CLAUDE.md has no opt-out line (outside code
#                                 fences). Always present.
#   SDD_REPO_REASON=<word>        Why SDD_REPO is false: no-openspec,
#                                 no-workflow or opted-out. Only when false.
#   SDD_CHANGES=<name>[,<name>]   Active OpenSpec changes (folders under
#                                 openspec/changes/ other than archive/ that
#                                 still hold a tracked file at HEAD) that the
#                                 diff touches. Omitted when there are none.
#   SDD_ARCHIVED=<dir>[,<dir>]    Folders this branch adds under
#                                 openspec/changes/archive/. Omitted when none.
#   SDD_SPECS_EDITED=true|false   The diff edits openspec/specs/ and archives
#                                 nothing. Only an archive may touch main specs,
#                                 so this is a hand edit. Always present.
#   SDD_ARCHIVE_ONLY=true|false   The branch is a mechanical-looking archive: see
#                                 ARCHIVE CHECKS. Always present.
#   SDD_ARCHIVE_NOTE=<p>[,<p>]    Why an archive that touches nothing outside
#                                 openspec/ is NOT archive-only. Each problem is
#                                 <kind>:<name>; kinds: not-active, not-moved,
#                                 changed, archive-edited, uncommitted. Only then.
#   SDD_MODE_NOTE=<word>          A forced mode that could not be honored:
#                                 sdd-forced-without-openspec. Only then.
#
# ARCHIVE CHECKS (all must hold for SDD_ARCHIVE_ONLY=true):
#   - the branch adds at least one folder under openspec/changes/archive/;
#   - every committed path is under openspec/specs/ or openspec/changes/, and
#     there are no uncommitted changes;
#   - each added folder is <change> or <YYYY-MM-DD>-<change> for a change that
#     was active on the base (the whole name is tried first, as OpenSpec keeps a
#     change name that already starts with a date), that change is gone at HEAD,
#     and the archived folder's tree is identical to the change's tree on the
#     base — so no task was ticked and nothing else was edited on the way;
#   - no folder that was already archived on the base is touched, and no file
#     sits directly in archive/;
#   - no change is still active in the diff.
#   It does NOT check that the main-spec edits are exactly what the archived
#   deltas produce; that needs OpenSpec itself, and the reviewer checks it.
#
# Decision (first match wins):
#   --mode general                              -> general
#   --mode sdd, openspec/ exists at HEAD        -> archive if archive-only, else sdd
#   --mode sdd, no openspec/                    -> general + SDD_MODE_NOTE
#   auto, SDD_REPO=false                        -> general
#   auto, SDD_ARCHIVE_ONLY=true                 -> archive
#   auto, SDD_CHANGES present, or every changed
#     path is under openspec/specs|changes/     -> sdd
#   auto, otherwise                             -> general
#
# The diff is the committed BASE...HEAD diff plus tracked uncommitted changes
# (the same inputs the review reads; untracked files are ignored), with renames
# off, so an archive move shows as a delete and an add.
#
# Exit: 0 on success, 1 on a git failure (not a repository, unknown base, no
# merge base, a failed git call), 2 on a usage error. Bash 3.2 compatible.

# Must match plugins/sdd/scripts/optout-line.txt. Copied rather than read,
# because an installed deep-review plugin cannot rely on the sdd plugin being
# installed next to it; test_sdd-mode.sh fails when the two drift.
OPTOUT_LINE="This repository doesn't use spec-driven development (sdd)."

usage() {
    echo "usage: bash sdd-mode.sh --base <ref> [--mode auto|sdd|general]" >&2
    exit 2
}
die() { echo "sdd-mode: $*" >&2; exit 1; }

base=""
mode="auto"
while [ $# -gt 0 ]; do
    case "$1" in
        --base) [ $# -ge 2 ] || usage; base="$2"; shift 2 ;;
        --mode) [ $# -ge 2 ] || usage; mode="$2"; shift 2 ;;
        -h|--help) usage ;;
        *) usage ;;
    esac
done
[ -n "$base" ] || usage
case "$mode" in auto|sdd|general) ;; *) echo "sdd-mode: unknown mode '$mode'" >&2; usage ;; esac

# Git Bash (MSYS) rewrites an argument such as `refs/remotes/origin/main:openspec`
# into a Windows path list before git sees it. Turn that off, and use the base's
# commit id from here on, which has no slash to rewrite.
export MSYS_NO_PATHCONV=1 MSYS2_ARG_CONV_EXCL='*'

root="$(git rev-parse --show-toplevel 2>/dev/null)" || die "not inside a git repository"
cd "$root"
base_name="$base"
base="$(git rev-parse --verify --quiet "$base^{commit}")" || die "base '$base_name' is not a commit"
git merge-base "$base" HEAD >/dev/null 2>&1 || die "no merge base between '$base_name' and HEAD (shallow or unrelated history)"

g() { git -c core.quotePath=false "$@"; }
in_list() { printf '%s\n' "$2" | grep -qxF -- "$1"; }
join() { printf '%s\n' "$1" | sed '/^$/d' | paste -sd, -; }
# Sub-folders of <rev>:<dir>, one per line; empty when <dir> is absent there.
folders_at() {
    if git cat-file -e "$1:$2" 2>/dev/null; then
        g ls-tree -d --name-only "$1:$2" || die "cannot list $2 at $1"
    fi
}
# The object id of <rev>:<dir>, or empty when it is missing. `<rev>:<path>^{tree}`
# cannot be used: everything after the colon is read as the path.
tree_of() {
    if [ "$(git cat-file -t "$1:$2" 2>/dev/null || true)" = tree ]; then
        git rev-parse "$1:$2"
    fi
}

# Whether stdin has the opt-out line outside fenced code blocks, ignoring a
# trailing CR and trailing whitespace. Fences follow the same rules as the sdd
# plugin's sdd-optout.sh: indented at most 3 spaces, a backtick fence's info
# string holds no backtick, and a fence closes only on the same character, at
# least as long, with nothing after it.
has_optout() {
    awk -v want="$OPTOUT_LINE" '
        { t = $0; sub(/\r$/, "", t); sub(/[ \t]+$/, "", t) }
        t ~ /^(   |  | )?(```|~~~)/ {
            s = t; sub(/^ */, "", s); c = substr(s, 1, 1); n = 0
            while (substr(s, n + 1, 1) == c) n++
            rest = substr(s, n + 1)
            if (!fence && !(c == "`" && index(rest, "`"))) { fence = 1; fc = c; fl = n; next }
            if (fence && c == fc && n >= fl && rest ~ /^[ \t]*$/) { fence = 0; next }
        }
        !fence && t == want { found = 1 }
        END { exit found ? 0 : 1 }'
}

# --- Is the repository SDD? Read from the base. ---
sdd_repo=false
repo_reason=""
if ! git cat-file -e "$base:openspec" 2>/dev/null; then
    repo_reason="no-openspec"
elif ! git cat-file -e "$base:.claude/sdd-workflow.md" 2>/dev/null; then
    repo_reason="no-workflow"
elif git cat-file -e "$base:CLAUDE.md" 2>/dev/null && git show "$base:CLAUDE.md" | has_optout; then
    repo_reason="opted-out"
else
    sdd_repo=true
fi

# --- What changed. ---
committed="$(g diff --no-renames --name-only "$base...HEAD")" || die "git diff $base...HEAD failed"
uncommitted="$(g diff --no-renames --name-only HEAD)" || die "git diff HEAD failed"
paths="$(printf '%s\n%s\n' "$committed" "$uncommitted" | tr -d '\r' | sed '/^$/d' | sort -u)"

changes=""
checked=""
specs_touched=false
all_openspec=false
archive_touched=""
if [ -n "$paths" ]; then
    all_openspec=true
    while IFS= read -r p; do
        case "$p" in
            openspec/specs/*) specs_touched=true ;;
            openspec/changes/archive/*)
                rest="${p#openspec/changes/archive/}"
                case "$rest" in
                    */*) d="${rest%%/*}" ;;
                    *) d="$rest" ;;   # a file directly in archive/
                esac
                in_list "$d" "$archive_touched" || archive_touched="$archive_touched$d"$'\n'
                ;;
            openspec/changes/*/*)
                c="${p#openspec/changes/}"; c="${c%%/*}"
                if ! in_list "$c" "$checked"; then
                    checked="$checked$c"$'\n'
                    # Active only while the folder still holds a tracked file: an
                    # archive move can leave an empty directory (git mv on Windows).
                    if [ -n "$(g ls-files -- "openspec/changes/$c/" | head -n 1)" ]; then
                        changes="$changes$c"$'\n'
                    fi
                fi
                ;;
            openspec/changes/*) ;;
            *) all_openspec=false ;;
        esac
    done <<EOF
$paths
EOF
fi

# --- Archive checks. ---
base_archive="$(folders_at "$base" openspec/changes/archive)"
head_archive="$(folders_at HEAD openspec/changes/archive)"
archived=""
while IFS= read -r d; do
    [ -n "$d" ] || continue
    in_list "$d" "$base_archive" || archived="$archived$d"$'\n'
done <<EOF
$head_archive
EOF

problems=""
if [ -n "$archived" ]; then
    base_active="$(folders_at "$base" openspec/changes | grep -vxF archive || true)"
    head_active="$(folders_at HEAD openspec/changes | grep -vxF archive || true)"
    while IFS= read -r d; do
        [ -n "$d" ] || continue
        if in_list "$d" "$base_active"; then
            c="$d"
        else
            case "$d" in
                [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]-?*) c="${d#???????????}" ;;
                *) c="" ;;
            esac
        fi
        if [ -z "$c" ] || ! in_list "$c" "$base_active"; then
            problems="${problems}not-active:$d"$'\n'; continue
        fi
        if in_list "$c" "$head_active" && [ -n "$(g ls-files -- "openspec/changes/$c/" | head -n 1)" ]; then
            problems="${problems}not-moved:$c"$'\n'
        fi
        if [ "$(tree_of "$base" "openspec/changes/$c")" != "$(tree_of HEAD "openspec/changes/archive/$d")" ]; then
            problems="${problems}changed:$c"$'\n'
        fi
    done <<EOF
$archived
EOF
    while IFS= read -r d; do
        [ -n "$d" ] || continue
        in_list "$d" "$archived" || problems="${problems}archive-edited:$d"$'\n'
    done <<EOF
$archive_touched
EOF
    [ -z "$uncommitted" ] || problems="${problems}uncommitted:working-tree"$'\n'
fi

archive_only=false
archive_note=""
if [ -n "$archived" ] && [ "$all_openspec" = true ] && [ -z "$changes" ]; then
    if [ -z "$problems" ]; then
        archive_only=true
    else
        archive_note="$(join "$problems")"
    fi
fi

specs_edited=false
if [ "$specs_touched" = true ] && [ -z "$archived" ]; then
    specs_edited=true
fi

# --- Decide. ---
note=""
source="auto"
[ "$mode" = auto ] || source="argument"
case "$mode" in
    general) final=general ;;
    sdd)
        if [ -d openspec ]; then
            if [ "$archive_only" = true ]; then final=archive; else final=sdd; fi
        else
            final=general; note="sdd-forced-without-openspec"
        fi
        ;;
    auto)
        if [ "$sdd_repo" != true ]; then final=general
        elif [ "$archive_only" = true ]; then final=archive
        elif [ -n "$changes" ] || [ "$all_openspec" = true ]; then final=sdd
        else final=general
        fi
        ;;
esac

echo "SDD_MODE=$final"
echo "SDD_MODE_SOURCE=$source"
echo "SDD_REPO=$sdd_repo"
[ -z "$repo_reason" ] || echo "SDD_REPO_REASON=$repo_reason"
[ -z "$changes" ] || echo "SDD_CHANGES=$(join "$changes")"
[ -z "$archived" ] || echo "SDD_ARCHIVED=$(join "$archived")"
echo "SDD_SPECS_EDITED=$specs_edited"
echo "SDD_ARCHIVE_ONLY=$archive_only"
[ -z "$archive_note" ] || echo "SDD_ARCHIVE_NOTE=$archive_note"
[ -z "$note" ] || echo "SDD_MODE_NOTE=$note"
