#!/usr/bin/env bash
set -euo pipefail

# sdd-mode.sh — Decide which review mode /deep-review runs on the checked-out
# branch: the general review, the SDD-aware review, or the archive-only short
# circuit. Called by the deep-review command after the review target is checked
# out and the base branch fetched.
#
# The script REPORTS facts git can establish; every judgment about the code
# (high risk, contradictions, ADRs) stays with the reviewer.
#
# Usage:
#   bash sdd-mode.sh --base <ref> [--mode auto|sdd|general]
#
# Run it from inside the repository, on the branch under review. <ref> is the
# base the review diffs against (e.g. refs/remotes/origin/main). --mode comes
# from a `mode:` token in the /deep-review arguments; it defaults to auto.
#
# Output (KEY=value lines on stdout; errors on stderr):
#   SDD_MODE=general|sdd|archive  The mode to run. Always present.
#   SDD_MODE_SOURCE=auto|argument Whether --mode decided it. Always present.
#   SDD_REPO=true|false           The repository is set up for spec-driven
#                                 development: openspec/ and
#                                 .claude/sdd-workflow.md both exist and
#                                 CLAUDE.md has no opt-out line. Always present.
#   SDD_REPO_REASON=<word>        Why SDD_REPO is false: no-openspec,
#                                 no-workflow or opted-out. Only when false.
#   SDD_CHANGES=<name>[,<name>]   Active OpenSpec changes (folders under
#                                 openspec/changes/ other than archive/, still
#                                 present at HEAD) that the diff touches.
#                                 Omitted when there are none.
#   SDD_SPECS_EDITED=true|false   The diff edits openspec/specs/ directly. Only
#                                 an archive may do that; on any other PR it is
#                                 a hand edit. Always present.
#   SDD_ARCHIVE_ONLY=true|false   The diff only archives changes: every path is
#                                 under openspec/specs/ or openspec/changes/,
#                                 at least one is under openspec/changes/archive/,
#                                 and no archived tasks.md ticks a task that was
#                                 open on the base. Always present.
#   SDD_ARCHIVE_NOTE=<word>       Why an archive-shaped diff is NOT archive-only:
#                                 task-ticked:<change> or
#                                 tasks-unverifiable:<change>. Only then.
#   SDD_MODE_NOTE=<word>          A forced mode that could not be honored:
#                                 sdd-forced-without-openspec. Only then.
#
# Decision (first match wins):
#   --mode general                              -> general
#   --mode sdd, openspec/ exists                -> sdd (archive when archive-only)
#   --mode sdd, no openspec/                    -> general + SDD_MODE_NOTE
#   auto, SDD_REPO=false                        -> general
#   auto, SDD_ARCHIVE_ONLY=true                 -> archive
#   auto, SDD_CHANGES present, or the diff is
#     all under openspec/ (a failed archive)    -> sdd
#   auto, otherwise                             -> general
#
# The diff is the committed BASE...HEAD diff plus uncommitted changes, with
# renames off, so an archive move shows as a delete under changes/<x>/ and an
# add under changes/archive/.
#
# Exit: 0 on success, 1 on a git failure (not a repository, unknown base),
# 2 on a usage error. Bash 3.2 compatible.

# Must match plugins/sdd/scripts/optout-line.txt. Copied rather than read,
# because an installed deep-review plugin cannot rely on the sdd plugin being
# installed next to it; test_sdd-mode.sh fails when the two drift.
OPTOUT_LINE="This repository doesn't use spec-driven development (sdd)."

usage() {
    echo "usage: bash sdd-mode.sh --base <ref> [--mode auto|sdd|general]" >&2
    exit 2
}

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

root="$(git rev-parse --show-toplevel 2>/dev/null)" || { echo "sdd-mode: not inside a git repository" >&2; exit 1; }
cd "$root"
git rev-parse --verify --quiet "$base^{commit}" >/dev/null || { echo "sdd-mode: base '$base' is not a commit" >&2; exit 1; }

# Whether CLAUDE.md carries the opt-out line outside fenced code blocks,
# ignoring a trailing CR and trailing whitespace.
opted_out() {
    [ -f CLAUDE.md ] || return 1
    awk -v want="$OPTOUT_LINE" '
        { t = $0; sub(/\r$/, "", t); sub(/[ \t]+$/, "", t) }
        t ~ /^ ? ? ?(```|~~~)/ { fence = !fence; next }
        !fence && t == want { found = 1 }
        END { exit found ? 0 : 1 }
    ' CLAUDE.md
}

sdd_repo=false
repo_reason=""
if [ ! -d openspec ]; then
    repo_reason="no-openspec"
elif [ ! -f .claude/sdd-workflow.md ]; then
    repo_reason="no-workflow"
elif opted_out; then
    repo_reason="opted-out"
else
    sdd_repo=true
fi

# Changed paths: committed + uncommitted (staged, unstaged, untracked), renames off.
paths="$(
    {
        git diff --no-renames --name-only "$base...HEAD"
        git diff --no-renames --name-only HEAD
        git ls-files --others --exclude-standard
    } | tr -d '\r' | sort -u
)"

changes=""
specs_edited=false
all_openspec=true
touches_archive=false
archived_dirs=""
if [ -n "$paths" ]; then
    while IFS= read -r p; do
        [ -n "$p" ] || continue
        case "$p" in
            openspec/specs/*) specs_edited=true ;;
            openspec/changes/archive/*)
                touches_archive=true
                d="${p#openspec/changes/archive/}"; d="${d%%/*}"
                case ",$archived_dirs," in *",$d,"*) ;; *) archived_dirs="${archived_dirs:+$archived_dirs,}$d" ;; esac
                ;;
            openspec/changes/*/*)
                c="${p#openspec/changes/}"; c="${c%%/*}"
                # Active only while the folder still holds a file: an archive
                # move can leave an empty directory behind (git mv on Windows).
                if [ -n "$(git ls-files --cached --others --exclude-standard -- "openspec/changes/$c/" | head -n 1)" ]; then
                    case ",$changes," in *",$c,"*) ;; *) changes="${changes:+$changes,}$c" ;; esac
                fi
                ;;
            openspec/changes/*) ;;
            *) all_openspec=false ;;
        esac
    done <<EOF
$paths
EOF
else
    all_openspec=false
fi

count_ticked() { grep -ciE '^[[:space:]]*[-*][[:space:]]+\[x\]' || true; }

archive_only=false
archive_note=""
if [ "$all_openspec" = true ] && [ "$touches_archive" = true ] && [ -z "$changes" ]; then
    archive_only=true
    old_ifs="$IFS"; IFS=','
    for d in $archived_dirs; do
        IFS="$old_ifs"
        # Archive folders are named <YYYY-MM-DD>-<change>.
        name="$(printf '%s' "$d" | sed -E 's/^[0-9]{4}-[0-9]{2}-[0-9]{2}-//')"
        new_file="openspec/changes/archive/$d/tasks.md"
        [ -f "$new_file" ] || continue
        if ! old_text="$(git show "$base:openspec/changes/$name/tasks.md" 2>/dev/null)"; then
            # Archived earlier and only touched now, or never on the base: nothing to compare.
            if git cat-file -e "$base:$new_file" 2>/dev/null; then
                old_text="$(git show "$base:$new_file")"
            else
                archive_only=false; archive_note="tasks-unverifiable:$name"; break
            fi
        fi
        old_n="$(printf '%s\n' "$old_text" | count_ticked)"
        new_n="$(tr -d '\r' < "$new_file" | count_ticked)"
        if [ "$new_n" -gt "$old_n" ]; then
            archive_only=false; archive_note="task-ticked:$name"; break
        fi
        IFS=','
    done
    IFS="$old_ifs"
fi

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
[ -z "$changes" ] || echo "SDD_CHANGES=$changes"
echo "SDD_SPECS_EDITED=$([ "$specs_edited" = true ] && [ "$archive_only" != true ] && echo true || echo false)"
echo "SDD_ARCHIVE_ONLY=$archive_only"
[ -z "$archive_note" ] || echo "SDD_ARCHIVE_NOTE=$archive_note"
[ -z "$note" ] || echo "SDD_MODE_NOTE=$note"
