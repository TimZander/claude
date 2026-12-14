#!/usr/bin/env bash
#
# Installed by the sdd plugin (sdd-init). Re-running sdd-init overwrites this file.
#
# Archive helpers for the OpenSpec change lifecycle: an archive PR holds only
# the output of `openspec archive`. It needs no code review once it is verified
# mechanical; the repository's own branch protection and policies still apply,
# required approvals included, unless `archiveBypassReviewers` lets an Azure
# DevOps archive PR complete past a minimum-reviewer count.
#
#   bash sdd-archive.sh active  [-C <dir>]
#       Active change names (folders in openspec/changes/ other than archive/),
#       one per line, in ascending byte order: the order they are archived in.
#       Fails when a name isn't [A-Za-z0-9][A-Za-z0-9._-]*, so no folder name
#       can reach the CLI as an option, or breaks the repository's stricter
#       rule ("sdd": { "changeNames": "lowercase" } in package.json).
#
#   bash sdd-archive.sh run     [-C <dir>]
#       Archives every active change in that order. Stops at the first failure.
#
#   bash sdd-archive.sh verify  [-C <dir>] --base <rev> --result <rev>
#       Is <result> a mechanical archive of <base>? True when every folder it
#       adds under openspec/changes/archive/ archives a change active on <base>,
#       re-running `openspec archive` for those changes on <base> reproduces
#       <result>'s openspec/ tree exactly (every file counts: ignore rules don't
#       apply), and nothing outside openspec/ changed. A reproduction that fails is
#       a failure, never a match.
#       Right before each archive, in that order, the change's base pins must
#       match the main specs as they are at that moment (unless pins are off in
#       package.json). Unfinished tasks don't fail it: the change is archived as
#       it merged, and each change with any gets a `- note: ` line, printed
#       before the problems (copy them into the archive PR's body).
#       Last line, on every exit path: `archive-mechanical: success|failure|
#       not-an-archive-pr`, preceded by `- compared base <sha> with result <sha>`
#       when a comparison ran. Every other line starts with `- ` or `  | `, so
#       text from the PR (paths, folder names, CLI output) never starts a line.
#       The OpenSpec CLI always comes from this checkout's node_modules.
#
#   bash sdd-archive.sh verdict [--line <name>] <log-file>
#       Reads a CI log and prints `verdict=<state>` and `base=<sha>`. Counts only
#       whole lines (after GitHub's timestamp prefix, or `gh run view --log`'s
#       job, step and timestamp), takes the last, and accepts `success` only
#       when the line right before it is the `- compared base` line. Accepts
#       the `openspec/archive-mechanical:` spelling too.
#       With --line, reads another check's verdict instead: the last whole line
#       `<name>: success|failure|error`, with `base=unknown`. For the extra
#       verdicts a repository names in package.json ("archiveVerdicts").
#
# Exit status: 0 success (or not-an-archive-pr, or no active change), 1 failure,
# 2 usage error, 3 internal error.

set -euo pipefail
# A git hook (pre-commit, say) runs this with GIT_INDEX_FILE set to the user's index. The
# checkouts below have indexes of their own, so git must never be pointed at that one.
unset GIT_INDEX_FILE

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
OPENSPEC="$SCRIPT_DIR/openspec.sh"
ARCHIVE="openspec/changes/archive"

usage() {
    sed -n '2,/^$/p' "$0" | sed 's/^# \{0,1\}//' >&2
    exit 2
}

VERIFYING=0
VERDICT_PRINTED=0
NOTES=
NAME_RE='^[A-Za-z0-9][A-Za-z0-9._-]*$'
LOWER_RE='^[a-z0-9][a-z0-9-]*$'
DATE_RE='^[0-9]{4}-[0-9]{2}-[0-9]{2}-'
NAME_RULE=""

# The repository's change-name rule, from this checkout's package.json (never the PR's).
load_name_rule() {
    [ -n "$NAME_RULE" ] && return 0
    NAME_RULE="$(node "$SCRIPT_DIR/sdd-config.mjs" changeNames)" || internal "invalid sdd settings in package.json"
}

# Is $1 a valid change name? [[ =~ ]] matches the whole string, so a name with a line
# break in it never passes. Call load_name_rule first.
name_ok() {
    [[ "$1" =~ $NAME_RE ]] || return 1
    if [ "$NAME_RULE" = lowercase ]; then
        [[ "$1" =~ $LOWER_RE ]] || return 1
        if [[ "$1" =~ $DATE_RE ]]; then return 1; fi
    fi
    return 0
}

# Does $1 start with a real calendar date, YYYY-MM-DD-, as OpenSpec names an archive folder?
# DATE_RE alone would take 9999-99-99-.
dated() {
    [[ "$1" =~ ^([0-9]{4})-([0-9]{2})-([0-9]{2})- ]] || return 1
    local y=$((10#${BASH_REMATCH[1]})) m=$((10#${BASH_REMATCH[2]})) d=$((10#${BASH_REMATCH[3]})) days
    case $m in
        1|3|5|7|8|10|12) days=31 ;;
        4|6|9|11) days=30 ;;
        2) days=28; if (( (y % 4 == 0 && y % 100 != 0) || y % 400 == 0 )); then days=29; fi ;;
        *) return 1 ;;
    esac
    [ "$d" -ge 1 ] && [ "$d" -le "$days" ]
}

internal() {
    echo "sdd-archive: $*" >&2
    [ $VERIFYING -eq 0 ] || echo "- reason: $*" | neutralise
    exit 3
}

verdict_line() {
    VERDICT_PRINTED=1
    echo "archive-mechanical: $1"
}

# verify always ends with a verdict line, whatever stops it.
on_exit() {
    local code=$?
    [ -z "$NOTES" ] || rm -f "$NOTES"
    if [ $VERIFYING -eq 1 ] && [ $VERDICT_PRINTED -eq 0 ]; then
        echo "archive-mechanical: failure"
        [ $code -ne 0 ] || code=3
    fi
    exit $code
}
trap on_exit EXIT

# Breaks workflow-command syntax in text from the repo: GitHub's `##[` and `::`, and Azure
# Pipelines' `##vso[` (in any case).
neutralise() {
    sed -e 's/##\[/#\\u0023[/g' -e 's/##\([vV][sS][oO]\)\[/#\\u0023\1[/g' -e 's/::/:\\u003a/g'
}

# Does $1 hold a `- ` line? grep reads all of it (no -q), so with pipefail an early
# exit can't SIGPIPE printf into a false "no".
has_problem_line() {
    printf '%s\n' "$1" | grep '^- ' >/dev/null
}

# Folders directly under $2 at revision $1, one per line.
folders_at() {
    git ls-tree -d --name-only --end-of-options "$1" "$2/" 2>/dev/null | sed "s#^$2/##" | LC_ALL=C sort
}

active_in() {
    local root="$1" d names="" bad=0
    [ -d "$root/openspec/changes" ] || return 0
    for d in "$root"/openspec/changes/*/; do
        [ -d "$d" ] || continue
        d="${d%/}"
        d="${d##*/}"
        [ "$d" = "archive" ] && continue
        if name_ok "$d"; then
            names="$names$d"$'\n'
        else
            echo "sdd-archive: not a valid change name: $(printf '%q' "$d")" >&2
            bad=1
        fi
    done
    printf '%s' "$names" | LC_ALL=C sort
    return $bad
}

cmd_active() {
    local root
    root="$(git -C "$DIR" rev-parse --show-toplevel)" || internal "$DIR is not a git repository"
    load_name_rule
    active_in "$root" || exit 1
}

cmd_run() {
    local root names name
    root="$(git -C "$DIR" rev-parse --show-toplevel)" || internal "$DIR is not a git repository"
    load_name_rule
    names="$(active_in "$root")" || exit 1
    if [ -z "$names" ]; then
        echo "no active change"
        return 0
    fi
    while IFS= read -r name; do
        echo "archiving $name"
        if ! bash "$OPENSPEC" -C "$root" --cli-root "$root" archive "$name" --yes; then
            echo "sdd-archive: \`openspec archive $name\` failed; later changes were not archived" >&2
            exit 1
        fi
    done <<EOF
$names
EOF
}

cmd_verify() {
    local base="" result=""
    while [ $# -gt 0 ]; do
        case "$1" in
            --base) [ $# -ge 2 ] || usage; base="$2"; shift 2 ;;
            --result) [ $# -ge 2 ] || usage; result="$2"; shift 2 ;;
            *) usage ;;
        esac
    done
    [ -n "$base" ] && [ -n "$result" ] || usage
    VERIFYING=1

    local root
    root="$(git -C "$DIR" rev-parse --show-toplevel)" || internal "$DIR is not a git repository"
    cd "$root"
    base="$(git rev-parse --verify --quiet --end-of-options "$base^{commit}")" || internal "base is not a commit"
    result="$(git rev-parse --verify --quiet --end-of-options "$result^{commit}")" || internal "result is not a commit"

    local added
    added="$(LC_ALL=C comm -13 <(folders_at "$base" "$ARCHIVE") <(folders_at "$result" "$ARCHIVE"))"
    if [ -z "$added" ]; then
        echo "- compared base $base with result $result"
        verdict_line not-an-archive-pr
        return 0
    fi

    local problems="" active="" folder change names="" seen=""
    load_name_rule
    while IFS= read -r folder; do
        if [ -n "$folder" ] && [ "$folder" != archive ] && name_ok "$folder"; then
            active="$active$folder"$'\n'
        fi
    done <<EOF
$(folders_at "$base" openspec/changes)
EOF
    while IFS= read -r folder; do
        # A dated folder, YYYY-MM-DD-<change>. OpenSpec keeps a change name that
        # already starts with a date as the whole folder name, so try that first.
        if printf '%s' "$active" | grep -qxF -- "$folder"; then
            change="$folder"
        elif dated "$folder" && name_ok "${folder:11}"; then
            change="${folder:11}"
        else
            problems="$problems- $folder is not a dated archive folder of a valid change name"$'\n'
            continue
        fi
        if ! printf '%s' "$active" | grep -qxF -- "$change"; then
            problems="$problems- $folder archives $change, which is not an active change on the base"$'\n'
        elif printf '%s' "$seen" | grep -qxF -- "$change"; then
            problems="$problems- $change is archived more than once"$'\n'
        else
            seen="$seen$change"$'\n'
            names="$names$change $folder"$'\n'
        fi
    done <<EOF
$added
EOF

    # git's status apart from grep's: a failed diff must never read as "nothing outside".
    local changed outside
    changed="$(git diff --no-renames --name-only --end-of-options "$base" "$result")" \
        || internal "git diff $base $result failed, so what the PR changes outside openspec/ is unknown"
    outside="$(printf '%s\n' "$changed" | grep -v '^openspec/' || true)"
    if [ -n "$outside" ]; then
        problems="$problems$(printf '%s\n' "$outside" | sed 's/^/- changed outside openspec\/: /')"$'\n'
    fi

    if [ -z "$problems" ]; then
        if [ ! -f "$root/node_modules/@fission-ai/openspec/bin/openspec.js" ]; then
            internal "OpenSpec is not installed. Installing is a person's decision (.claude/sdd-workflow.md), once they have read the branch's package.json, package-lock.json, scripts/sdd/ and any .npmrc: \`npm ci --ignore-scripts --include=dev\`"
        fi
        # The gate's notes (unfinished tasks) come back through their own file, never
        # through the problems, so no line in them can hide or stand in for a problem.
        NOTES="$(mktemp)"
        # Its exit status counts as much as its output: a reproduction that failed part way
        # must never leave a partial tree to pass for a match. 3 is this checkout failing
        # (git, the file system), not a verdict on the PR.
        local rstatus=0
        problems="$(reproduce "$root" "$base" "$result" "$names" "$NOTES")" || rstatus=$?
        sed -n 's/^- note: /- note: /p' "$NOTES" | neutralise
        if [ $rstatus -eq 3 ]; then
            printf '%s\n' "$problems" | sed '/^$/d' | neutralise
            internal "cannot re-run the archives in this checkout"
        fi
        if [ $rstatus -ne 0 ] && ! has_problem_line "$problems"; then
            problems="$problems"$'\n'"- re-running the archives on the base failed"
        fi
    fi

    printf '%s\n' "${problems%$'\n'}" | sed '/^$/d' | neutralise
    echo "- compared base $base with result $result"
    if [ -n "$problems" ]; then
        verdict_line failure
        exit 1
    fi
    verdict_line success
}

# Re-runs the archives on a checkout of $2 and compares its openspec/ tree with
# $3's. Prints a problem line for each difference; prints nothing on a match.
# Returns 0 on a match, 1 when the result isn't a faithful archive, 3 when this
# checkout can't do the reproduction (each failure prints its reason first). A
# problem with the PR found before this checkout failed keeps the 1, so it is never
# mistaken for a local failure to retry.
# reproduce's cleanup, as a function: paths are never spliced into a trap string, where a
# quote in one would break the cleanup or run as code. It clears the RETURN trap, which would
# otherwise stay set and fire on every later function return.
REPRO_ROOT= REPRO_CHECKOUT= REPRO_SCRATCH=
reproduce_cleanup() {
    trap - RETURN
    git -C "$REPRO_ROOT" worktree remove --force "$REPRO_CHECKOUT" >/dev/null 2>&1 || true
    rm -rf "$REPRO_SCRATCH"
}

reproduce() {
    local root="$1" base="$2" result="$3" names="$4" notes="$5"
    local scratch checkout status=0 err
    scratch="$(mktemp -d)" || { echo "- cannot make a scratch directory"; return 3; }
    checkout="$scratch/base"
    REPRO_ROOT="$root" REPRO_CHECKOUT="$checkout" REPRO_SCRATCH="$scratch"
    trap reproduce_cleanup RETURN
    # No hooks: a post-checkout hook could write files (ignored ones too) into the reproduction.
    if ! err="$(git -C "$root" -c core.hooksPath=/dev/null worktree add -q --detach --end-of-options "$checkout" "$base" 2>&1)"; then
        echo "- cannot check out the base:"
        printf '%s\n' "$err" | sed '/^$/d' | head -n 3 | sed 's/^/  | /'
        return $((status ? 1 : 3))
    fi

    local change folder made before out gstatus
    while IFS=' ' read -r change folder; do
        [ -n "$change" ] || continue
        # Pins, against the main specs as the archives before it left them. A passing
        # gate prints only notes (unfinished tasks): those go to the notes file.
        gstatus=0
        out="$(node "$SCRIPT_DIR/sdd-specs.mjs" gate --cli-root "$root" --dir "$checkout" --change "$change" 2>&1)" || gstatus=$?
        if [ $gstatus -eq 0 ]; then
            printf '%s\n' "$out" | sed '/^$/d' >> "$notes"
        elif [ $gstatus -ge 2 ]; then
            # 2 (usage) or 3 (internal, node missing...): the gate couldn't run here.
            echo "- the base-pin gate could not run for $change:"
            printf '%s\n' "$out" | sed '/^[[:space:]]*$/d' | head -n 3 | sed 's/^/  | /'
            return $((status ? 1 : 3))
        else
            # Its problems become `- ` lines; anything else it printed (a stack trace, say) is
            # quoted. A gate that fails without a problem line still gets a reason.
            out="$(printf '%s\n' "$out" | sed -e '/^[[:space:]]*$/d' -e 's/^sdd-specs: /- /' -e '/^- /!s/^/  | /')"
            has_problem_line "$out" || echo "- the base-pin gate failed for $change"
            [ -z "$out" ] || printf '%s\n' "$out"
            status=1
        fi
        before="$(ls -1 "$checkout/$ARCHIVE" 2>/dev/null | LC_ALL=C sort)"
        if ! out="$(bash "$OPENSPEC" -C "$checkout" --cli-root "$root" archive "$change" --yes 2>&1)"; then
            echo "- \`openspec archive $change\` fails on the base:"
            printf '%s\n' "$out" | sed '/^$/d' | tail -n 5 | sed 's/^/  | /'
            return 1
        fi
        # The archive folder carries today's date; give it the result's name.
        # The new folder is the one that wasn't there before this archive.
        made="$(LC_ALL=C comm -13 <(printf '%s\n' "$before" | sed '/^$/d') \
            <(ls -1 "$checkout/$ARCHIVE" 2>/dev/null | LC_ALL=C sort))"
        if [ "$(printf '%s\n' "$made" | sed '/^$/d' | wc -l | tr -d ' ')" != 1 ]; then
            echo "- \`openspec archive $change\` did not add exactly one archive folder"
            return 1
        fi
        if [ "$made" != "$folder" ]; then
            if ! err="$(mv "$checkout/$ARCHIVE/$made" "$checkout/$ARCHIVE/$folder" 2>&1)"; then
                echo "- cannot rename the archive folder of $change to $folder:"
                printf '%s\n' "$err" | sed '/^$/d' | head -n 3 | sed 's/^/  | /'
                return $((status ? 1 : 3))
            fi
        fi
    done <<EOF
$(printf '%s' "$names" | LC_ALL=C sort)
EOF

    # -f: no ignore rule (.gitignore, info/exclude, core.excludesFile; bin/, packages/...)
    # may drop a file the archives wrote: the comparison is with all a faithful archive holds.
    local want got
    if ! err="$(git -C "$checkout" add -A -f -- openspec 2>&1)"; then
        echo "- cannot stage the reproduced openspec/:"
        printf '%s\n' "$err" | sed '/^$/d' | head -n 3 | sed 's/^/  | /'
        return $((status ? 1 : 3))
    fi
    if ! got="$(git -C "$checkout" write-tree --prefix=openspec/ 2>&1)"; then
        echo "- cannot read the reproduced openspec/:"
        printf '%s\n' "$got" | sed '/^$/d' | head -n 3 | sed 's/^/  | /'
        return $((status ? 1 : 3))
    fi
    want="$(git -C "$root" rev-parse --verify --end-of-options "$result:openspec")"
    if [ "$got" != "$want" ]; then
        echo "- re-running the archives on the base does not reproduce the result's openspec/:"
        git -C "$root" diff --stat --end-of-options "$got" "$want" 2>/dev/null | sed 's/^/  | /'
        status=1
    fi
    return $status
}

cmd_verdict() {
    local line=""
    if [ "${1:-}" = "--line" ]; then
        [ $# -ge 2 ] || usage
        line="$2"
        shift 2
        [[ "$line" =~ ^[A-Za-z0-9][A-Za-z0-9._/-]*$ ]] || usage
    fi
    [ $# -eq 1 ] || usage
    [ -f "$1" ] || internal "no such log file: $1"
    if [ -n "$line" ]; then
        # Another check's verdict: the last whole line `<name>: <state>`, nothing more.
        awk -v name="$line" '
            BEGIN {
                ts = "^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T[0-9:.]+Z "
                ghts = "^[^\t]+\t[^\t]*\t[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T[0-9:.]+Z "
            }
            {
                sub(/\r$/, "")
                # A raw log line is `<timestamp> <text>`; a `gh run view --log` line is
                # `<job>\t<step>\t<timestamp> <text>`. Strip only those, so a tab in the
                # text never makes what follows it count.
                if ($0 ~ ts) { sub(ts, "") }
                else if ($0 ~ ghts) { sub(/^[^\t]+\t[^\t]*\t/, ""); sub(ts, "") }
                n = length(name) + 2
                if (substr($0, 1, n) == name ": ") {
                    v = substr($0, n + 1)
                    if (v == "success" || v == "failure" || v == "error") { verdict = v }
                }
            }
            END {
                if (verdict == "") { print "verdict=none"; exit 1 }
                print "verdict=" verdict
                print "base=unknown"
            }
        ' "$1"
        return
    fi
    # Strip a log line to the text the step printed: drop `gh run view --log`'s
    # `<job>\t<step>\t` and GitHub's `<timestamp> ` prefix, nothing else. A line
    # with any other prefix (such as the `  | ` on quoted output) never matches.
    awk '
        BEGIN { ts = "^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T[0-9:.]+Z " }
        {
            sub(/\r$/, "")
            if ($0 ~ /^checks\t[^\t]*\t/) { sub(/^checks\t[^\t]*\t/, "") }
            if ($0 ~ ts) { sub(ts, "") }
            if ($0 ~ /^(openspec\/)?archive-mechanical: (success|failure|not-an-archive-pr)$/) {
                v = $0; sub(/^.*: /, "", v)
                b = ""
                if (prev ~ /^- compared base [0-9a-f]+ with result [0-9a-f]+$/) {
                    b = prev; sub(/^- compared base /, "", b); sub(/ .*$/, "", b)
                }
                verdict = v; base = b
            }
            prev = $0
        }
        END {
            if (verdict == "") { print "verdict=none"; exit 1 }
            if (verdict == "success" && base == "") { print "verdict=none"; exit 1 }
            print "verdict=" verdict
            print "base=" (base == "" ? "unknown" : base)
        }
    ' "$1"
}

[ $# -ge 1 ] || usage
sub="$1"
shift
DIR="."
if [ "${1:-}" = "-C" ]; then
    [ $# -ge 2 ] || usage
    DIR="$2"
    shift 2
fi

case "$sub" in
    active) [ $# -eq 0 ] || usage; cmd_active ;;
    run) [ $# -eq 0 ] || usage; cmd_run ;;
    verify) cmd_verify "$@" ;;
    verdict) cmd_verdict "$@" ;;
    -h|--help|help) usage ;;
    *) usage ;;
esac
