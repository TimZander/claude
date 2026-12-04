#!/usr/bin/env bash
set -euo pipefail

# sdd-mode.sh — Decide which review mode /deep-review runs on the checked-out
# branch: the general review, the SDD-aware review, or the archive check.
# Called by the deep-review command after the review target is checked out and
# the base branch fetched, before the story is fetched.
#
# The script REPORTS facts git can establish; every judgment about the code
# (high risk, contradictions, ADRs, whether main-spec edits match the archived
# deltas) stays with the reviewer. Its archive checks are a SHAPE check only,
# modelled on the sdd plugin's `scripts/sdd/sdd-archive.sh verify`, which also
# re-runs OpenSpec and is the authority; this script cannot run OpenSpec, so
# the deep-review prompt never approves an archive on this script's word alone.
#
# Usage:
#   bash sdd-mode.sh --base <ref> [--mode auto|sdd|general]
#
# Run it from inside the repository, on the branch under review. <ref> is the
# base the review diffs against (e.g. refs/remotes/origin/main). --mode comes
# from a `mode:` token in the /deep-review arguments, normalized by the caller;
# it defaults to auto.
#
# TRUST: whether the repository uses SDD is read from the base tip, never from
# the branch under review, so a PR cannot add `.claude/sdd-workflow.md` or
# remove the opt-out line to pick its own review. Archive checks compare with
# the MERGE BASE (what the branch started from), and flag a change that moved
# on the base since.
#
# Output (KEY=value lines on stdout; errors on stderr; nothing on stdout when
# it fails):
#   SDD_MODE=general|sdd|archive  The mode to run. Always present.
#   SDD_MODE_SOURCE=auto|argument Whether --mode decided it. Always present.
#   SDD_REPO=true|false           On the base: openspec/ and
#                                 .claude/sdd-workflow.md both exist and
#                                 CLAUDE.md (or the file it links to) has no
#                                 opt-out line outside code fences. Always.
#   SDD_REPO_REASON=<word>        Why SDD_REPO is false: no-openspec,
#                                 no-workflow or opted-out. Only when false.
#   SDD_CHANGES=<name>[,<name>]   Active changes (folders under
#                                 openspec/changes/ other than archive/ that
#                                 still hold a file in the index) the diff
#                                 touches. Omitted when none.
#   SDD_INCOMPLETE=<name>[,...]   Of SDD_CHANGES, those with no proposal.md or
#                                 no spec delta (specs/**/spec.md). A change
#                                 folder alone does not earn the SDD review.
#   SDD_CHANGES_DELETED=<name>[,] Changes active at the merge base that the
#                                 branch removes without archiving them.
#   SDD_ARCHIVED=<dir>[,<dir>]    Folders the branch adds under
#                                 openspec/changes/archive/. Omitted when none.
#   SDD_SPECS_EDITED=true|false   The diff edits openspec/specs/ and no archive
#                                 in it passed every check. Always present.
#   SDD_ARCHIVE_ONLY=true|false   Every archive check passed and the diff holds
#                                 nothing else (see ARCHIVE CHECKS). Always.
#   SDD_ARCHIVE_NOTE=<p>[,<p>]    Failed archive checks, whenever the branch
#                                 archives something: <kind>:<name>, kinds
#                                 not-active, archived-twice, not-moved,
#                                 changed, changed-on-base, archive-edited,
#                                 loose-file, deleted, uncommitted.
#   SDD_MODE_NOTE=<word>          Why the mode is not what the inputs suggest:
#                                 sdd-forced-without-openspec, unsafe-name
#                                 (a change or path name with a space, quote,
#                                 comma, backslash, glob or control character:
#                                 the general review runs instead) or
#                                 incomplete-change. Only then.
#
# ARCHIVE CHECKS (all must hold for an archive to pass):
#   - each added archive folder is <change> or <YYYY-MM-DD>-<change> for a
#     change active at the merge base (the whole name is tried first, as
#     OpenSpec keeps a change name that already starts with a date);
#   - no change is archived twice;
#   - the change is gone from openspec/changes/;
#   - the archived folder's tree is identical to the change's tree at the merge
#     base (so no task was ticked and nothing was edited on the way), and the
#     change is unchanged on the base tip since;
#   - no folder archived before, and no file directly in archive/ or directly
#     in openspec/changes/, is touched;
#   - no other active change is deleted;
#   - nothing is uncommitted.
#   It does NOT check that the main-spec edits are exactly what the archived
#   deltas produce (that needs OpenSpec), so SDD_ARCHIVE_ONLY=true is not a
#   verdict.
#
# Decision (first match wins):
#   --mode general                              -> general
#   --mode sdd, no openspec/ at HEAD            -> general + sdd-forced-without-openspec
#   unsafe name in the openspec/ part of the diff -> general + unsafe-name
#   --mode sdd                                  -> archive if archive-only, else sdd
#   auto, SDD_REPO=false                        -> general
#   auto, SDD_ARCHIVE_ONLY=true                 -> archive
#   auto, SDD_INCOMPLETE present                -> general + incomplete-change
#   auto, SDD_CHANGES present, or every changed
#     path is under openspec/specs|changes/     -> sdd
#   auto, otherwise                             -> general
#
# The diff is the committed merge-base..HEAD diff plus tracked uncommitted
# changes (the same inputs the review reads; untracked files are ignored),
# read NUL-separated with renames off, so an archive move shows as a delete
# and an add.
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
# into a Windows path list before git sees it. Turn that off, and use commit ids
# from here on, which have no slash to rewrite.
export MSYS_NO_PATHCONV=1 MSYS2_ARG_CONV_EXCL='*'

root="$(git rev-parse --show-toplevel 2>/dev/null)" || die "not inside a git repository"
cd "$root"
base_name="$base"
base="$(git rev-parse --verify --quiet "$base^{commit}")" || die "base '$base_name' is not a commit"
mb="$(git merge-base "$base" HEAD 2>/dev/null)" || die "no merge base between '$base_name' and HEAD (shallow or unrelated history)"

tmp="$(mktemp -d)" || die "cannot make a temporary directory"
trap 'rm -rf "$tmp"' EXIT

nl='
'
g() { git -c core.quotePath=false "$@"; }
# in_list <item> <newline-terminated list>
in_list() { case "$nl$2" in *"$nl$1$nl"*) return 0 ;; esac; return 1; }
join_list() { printf '%s' "$1" | sed '/^$/d' | paste -sd, -; }
# A change or folder name the reviewer can quote and git can match literally:
# no whitespace, control character, quote, comma, backslash or glob character,
# and not empty or starting with `-`. Non-ASCII letters are fine.
safe_name() {
    case "$1" in ''|-*) return 1 ;; esac
    ! printf '%s' "$1" | LC_ALL=C grep -q "[][[:space:][:cntrl:],'\"\\\\*?]"
}
# Sub-folders of <rev>:<dir>, one per line, newline-terminated; empty when <dir>
# is absent there.
folders_at() {
    local out
    if git cat-file -e "$1:$2" 2>/dev/null; then
        out="$(g ls-tree -d --name-only "$1:$2")" || die "cannot list $2 at $1"
        [ -z "$out" ] || printf '%s\n' "$out"
    fi
}
# The object id of <rev>:<dir> when it is a tree, else empty. `<rev>:<path>^{tree}`
# cannot be used: everything after the colon is read as the path.
tree_of() {
    if [ "$(git cat-file -t "$1:$2" 2>/dev/null || true)" = tree ]; then
        git rev-parse "$1:$2"
    fi
}
# Whether change <c> still holds a file in the index (staged work counts).
in_index() { [ -n "$(g ls-files -- ":(literal)openspec/changes/$1/" | head -n 1)" ]; }

# Whether stdin has the opt-out line outside fenced code blocks, ignoring a
# trailing CR and trailing whitespace. A copy of has_plain in the sdd plugin's
# sdd-optout.sh (test_sdd-mode.sh checks they agree): indented at most 3
# spaces, a backtick fence's info string holds no backtick, and a fence closes
# only on the same character, at least as long, with nothing after it.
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
# CLAUDE.md on the base, following a symlink to a file inside the repository,
# as sdd-optout.sh does. Fails when there is none.
claude_at_base() {
    local path=CLAUDE.md target
    if [ "$(g ls-tree "$base" -- CLAUDE.md | cut -d' ' -f1)" = 120000 ]; then
        target="$(git cat-file -p "$base:CLAUDE.md")"
        case "$target" in ''|/*|*..*|*/) return 1 ;; esac
        path="$target"
    fi
    [ "$(git cat-file -t "$base:$path" 2>/dev/null || true)" = blob ] || return 1
    git cat-file -p "$base:$path"
}

# --- Is the repository SDD? Read from the base tip. ---
sdd_repo=false
repo_reason=""
if ! git cat-file -e "$base:openspec" 2>/dev/null; then
    repo_reason="no-openspec"
elif ! git cat-file -e "$base:.claude/sdd-workflow.md" 2>/dev/null; then
    repo_reason="no-workflow"
elif claude_text="$(claude_at_base)" && printf '%s\n' "$claude_text" | has_optout; then
    repo_reason="opted-out"
else
    sdd_repo=true
fi

# --- What changed (NUL-separated, so no path is quoted or split). ---
g diff -z --no-renames --name-only "$mb" HEAD > "$tmp/committed" || die "git diff $base_name...HEAD failed"
g diff -z --no-renames --name-only HEAD > "$tmp/uncommitted" || die "git diff HEAD failed"
cat "$tmp/committed" "$tmp/uncommitted" > "$tmp/all"

changes=""
specs_touched=false
all_openspec=false
archive_touched=""
loose=""
unsafe=false
seen=""
[ ! -s "$tmp/all" ] || all_openspec=true
while IFS= read -r -d '' p; do
    case "$p" in *"$nl"*) unsafe=true; continue ;; esac
    in_list "$p" "$seen" && continue
    seen="$seen$p$nl"
    case "$p" in
        openspec/specs/*) specs_touched=true ;;
        openspec/changes/archive/*)
            rest="${p#openspec/changes/archive/}"
            d="${rest%%/*}"   # a file directly in archive/ is its own entry
            safe_name "$d" || { unsafe=true; continue; }
            in_list "$d" "$archive_touched" || archive_touched="$archive_touched$d$nl"
            ;;
        openspec/changes/*/*)
            c="${p#openspec/changes/}"; c="${c%%/*}"
            safe_name "$c" || { unsafe=true; continue; }
            if ! in_list "$c" "$changes" && in_index "$c"; then
                changes="$changes$c$nl"
            fi
            ;;
        openspec/changes/*)
            f="${p#openspec/changes/}"
            safe_name "$f" && loose="$loose$f$nl" || unsafe=true
            ;;
        *) all_openspec=false ;;
    esac
done < "$tmp/all"

# Changes that look active but are not a change yet.
incomplete=""
while IFS= read -r c; do
    [ -n "$c" ] || continue
    if [ -z "$(g ls-files -- ":(literal)openspec/changes/$c/proposal.md")" ] \
        || [ -z "$(g ls-files -- ":(glob)openspec/changes/$c/specs/**/spec.md" | head -n 1)" ]; then
        incomplete="$incomplete$c$nl"
    fi
done <<EOF
$changes
EOF

# --- Archive checks, against the merge base. ---
# $(...) strips the trailing newline in_list needs, so put it back.
mb_archive="$(folders_at "$mb" openspec/changes/archive)$nl"
head_archive="$(folders_at HEAD openspec/changes/archive)"
mb_active=""
while IFS= read -r c; do
    [ -n "$c" ] && [ "$c" != archive ] && mb_active="$mb_active$c$nl"
done <<EOF
$(folders_at "$mb" openspec/changes)
EOF

archived=""
while IFS= read -r d; do
    [ -n "$d" ] || continue
    in_list "$d" "$mb_archive" && continue
    safe_name "$d" || { unsafe=true; continue; }
    archived="$archived$d$nl"
done <<EOF
$head_archive
EOF

problems=""
archived_changes=""
if [ -n "$archived" ]; then
    while IFS= read -r d; do
        [ -n "$d" ] || continue
        c=""
        if in_list "$d" "$mb_active"; then
            c="$d"
        else
            case "$d" in
                [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]-?*)
                    in_list "${d:11}" "$mb_active" && c="${d:11}" ;;
            esac
        fi
        if [ -z "$c" ]; then
            problems="${problems}not-active:$d$nl"; continue
        fi
        if in_list "$c" "$archived_changes"; then
            problems="${problems}archived-twice:$c$nl"; continue
        fi
        archived_changes="$archived_changes$c$nl"
        if in_index "$c"; then
            problems="${problems}not-moved:$c$nl"
        fi
        if [ "$(tree_of "$mb" "openspec/changes/$c")" != "$(tree_of HEAD "openspec/changes/archive/$d")" ]; then
            problems="${problems}changed:$c$nl"
        elif [ "$(tree_of "$base" "openspec/changes/$c")" != "$(tree_of "$mb" "openspec/changes/$c")" ]; then
            problems="${problems}changed-on-base:$c$nl"
        fi
    done <<EOF
$archived
EOF
    while IFS= read -r d; do
        [ -n "$d" ] || continue
        in_list "$d" "$archived" || problems="${problems}archive-edited:$d$nl"
    done <<EOF
$archive_touched
EOF
    while IFS= read -r f; do
        [ -n "$f" ] && problems="${problems}loose-file:$f$nl"
    done <<EOF
$loose
EOF
    [ ! -s "$tmp/uncommitted" ] || problems="${problems}uncommitted:working-tree$nl"
fi

# Active changes removed without being archived.
deleted=""
while IFS= read -r c; do
    [ -n "$c" ] || continue
    in_list "$c" "$archived_changes" && continue
    safe_name "$c" || continue
    in_index "$c" || deleted="$deleted$c$nl"
done <<EOF
$mb_active
EOF
if [ -n "$archived" ]; then
    while IFS= read -r c; do
        [ -n "$c" ] && problems="${problems}deleted:$c$nl"
    done <<EOF
$deleted
EOF
fi

archive_valid=false
[ -n "$archived" ] && [ -z "$problems" ] && archive_valid=true
archive_only=false
[ "$archive_valid" = true ] && [ "$all_openspec" = true ] && [ -z "$changes" ] && archive_only=true
specs_edited=false
[ "$specs_touched" = true ] && [ "$archive_valid" != true ] && specs_edited=true

# --- Decide. ---
note=""
source="auto"
[ "$mode" = auto ] || source="argument"
if [ "$mode" = general ]; then
    final=general
elif [ "$mode" = sdd ] && ! git cat-file -e HEAD:openspec 2>/dev/null; then
    final=general; note="sdd-forced-without-openspec"
elif [ "$unsafe" = true ] && { [ "$mode" = sdd ] || [ "$sdd_repo" = true ]; }; then
    final=general; note="unsafe-name"
elif [ "$mode" = sdd ]; then
    if [ "$archive_only" = true ]; then final=archive; else final=sdd; fi
elif [ "$sdd_repo" != true ]; then
    final=general
elif [ "$archive_only" = true ]; then
    final=archive
elif [ -n "$incomplete" ]; then
    final=general; note="incomplete-change"
elif [ -n "$changes" ] || [ "$all_openspec" = true ]; then
    final=sdd
else
    final=general
fi

echo "SDD_MODE=$final"
echo "SDD_MODE_SOURCE=$source"
echo "SDD_REPO=$sdd_repo"
[ -z "$repo_reason" ] || echo "SDD_REPO_REASON=$repo_reason"
[ -z "$changes" ] || echo "SDD_CHANGES=$(join_list "$changes")"
[ -z "$incomplete" ] || echo "SDD_INCOMPLETE=$(join_list "$incomplete")"
[ -z "$deleted" ] || echo "SDD_CHANGES_DELETED=$(join_list "$deleted")"
[ -z "$archived" ] || echo "SDD_ARCHIVED=$(join_list "$archived")"
echo "SDD_SPECS_EDITED=$specs_edited"
echo "SDD_ARCHIVE_ONLY=$archive_only"
[ -z "$problems" ] || echo "SDD_ARCHIVE_NOTE=$(join_list "$problems")"
[ -z "$note" ] || echo "SDD_MODE_NOTE=$note"
