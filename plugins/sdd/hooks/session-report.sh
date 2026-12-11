#!/usr/bin/env bash
#
# The sdd plugin's SessionStart hook (hooks/hooks.json). Runs from the installed plugin, never
# from the checkout, and only reports: it prints the repository's sdd state, one `sdd:` line
# each, into the session's context.
#
#   bash session-report.sh [<repo-dir>]     (default: $CLAUDE_PROJECT_DIR, else git's top level)
#
# It installs nothing and runs nothing from the checkout: no npm, nothing in node_modules, no
# script in scripts/sdd/, no OpenSpec. A session can start in a checkout of a branch nobody has
# reviewed yet (a PR worktree, say), so everything in it is data:
#   - it works from the plugin's own folder, so a relative PATH entry never finds a checkout file;
#   - it reads only regular files, never through a symlink, and at most a fixed number of bytes,
#     so a branch can't stall or exhaust memory at session start with /dev/zero or a huge file
#     (install-state.mjs applies the same rule to the files it parses);
#   - hooks.json starts it with an empty environment plus PATH, HOME, SYSTEMROOT and
#     CLAUDE_PROJECT_DIR, so BASH_ENV, NODE_OPTIONS and exported functions don't reach it.
# The only code that runs is this plugin's own (this script and install-state.mjs) and
# `git rev-parse` when no directory is given. Installing is a person's decision (README,
# "Installing the pinned OpenSpec CLI"); the lines below say how, as facts.
#
# What it reports, for a spec-driven repository (.claude/sdd-workflow.md at its top level; for
# anything else it prints nothing):
#   - that it is spec-driven, and its sdd files' version when it isn't the plugin's;
#   - OpenSpec not installed, or node_modules not installed from this lock file;
#   - the active changes in openspec/changes/, read from the folder; learning mode.
#
# Its output goes into the session's context, so it stays short. It never fails the session:
# it always exits 0.

here="$(cd "$(dirname "$0")" && pwd)"
plugin="$(dirname "$here")"

root="${1:-${CLAUDE_PROJECT_DIR:-}}"
[ -n "$root" ] || root="$(git rev-parse --show-toplevel 2>/dev/null)" || true
[ -n "$root" ] || exit 0
# Absolute, before leaving the caller's directory: a relative <repo-dir> means the caller's.
root="$(CDPATH='' cd -- "$root" 2>/dev/null && pwd)" || exit 0
cd "$here" || exit 0

# A session opened in a subfolder: the repository is the nearest folder up with .git.
while [ ! -e "$root/.git" ]; do
    up="${root%/*}"
    [ -n "$up" ] && [ "$up" != "$root" ] || exit 0
    root="$up"
done
[ -f "$root/.claude/sdd-workflow.md" ] || exit 0

# The first <max> bytes of a regular file that isn't a symlink; nothing (status 1) otherwise.
read_small() {
    [ -f "$1" ] && [ ! -L "$1" ] || return 1
    head -c "$2" -- "$1" 2>/dev/null
}

# Change names as sdd-archive.sh accepts them, at most 64 characters; others aren't echoed.
NAME_RE='^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$'
VERSION_RE='^[0-9]+\.[0-9]+\.[0-9]+$'

# Compares two x.y.z versions: prints -1, 0 or 1.
version_cmp() {
    local IFS=.
    # shellcheck disable=SC2206
    local a=($1) b=($2) i
    for i in 0 1 2; do
        if [ "${a[$i]}" -lt "${b[$i]}" ]; then echo -1; return; fi
        if [ "${a[$i]}" -gt "${b[$i]}" ]; then echo 1; return; fi
    done
    echo 0
}

echo "sdd: this repository uses spec-driven development (.claude/sdd-workflow.md)."

# The version of sdd's files here, when it isn't the plugin's.
have="$(read_small "$root/.claude/sdd-version" 64 | tr -d '\r\n')"
want="$(sed -n 's/^ *"version": *"\([^"]*\)".*/\1/p' "$plugin/.claude-plugin/plugin.json" 2>/dev/null | head -n 1)"
if [[ "$want" =~ $VERSION_RE ]]; then
    if ! [[ "$have" =~ $VERSION_RE ]]; then
        echo "sdd: this repository's .claude/sdd-version is missing or unreadable; the plugin is $want. The owner re-runs /sdd:init on a branch to record it."
    else
        case "$(version_cmp "$have" "$want")" in
            -1) echo "sdd: this repository's sdd files are version $have and the plugin is $want; the owner updates them by re-running /sdd:init on a branch." ;;
            1)  echo "sdd: this repository's sdd files are version $have, newer than the plugin's $want; the plugin needs updating (/plugin update sdd). Re-running /sdd:init with this plugin would install older files." ;;
        esac
    fi
fi

# The pinned OpenSpec CLI: is it installed here, from this lock file?
how="Installing is a person's decision: once someone has read this branch's package.json, package-lock.json and scripts/sdd/, they run \`npm ci --ignore-scripts --include=dev\` and then \`node scripts/sdd/setup-agent-skills.mjs\` in the checkout, or ask a session to."
if command -v node >/dev/null 2>&1; then
    state="$(node "$here/install-state.mjs" "$root" 2>/dev/null)" || state="error"
    [ -n "$state" ] || state="error"
else
    state=nonode
fi
lock="${state#* }"
case "$lock" in
    package-lock.json|npm-shrinkwrap.json|node_modules/.package-lock.json|node_modules/@fission-ai/openspec/package.json) ;;
    *) lock="package-lock.json" ;;
esac
case "$state" in
    ok|ok\ *) ;;
    nolock)
        echo "sdd: no package-lock.json, so nothing pins the OpenSpec CLI; the owner creates one with \`npm install --package-lock-only --ignore-scripts\` (it installs nothing and runs no scripts) on a branch and commits it." ;;
    missing*)
        echo "sdd: the pinned OpenSpec CLI isn't installed here (no node_modules/.package-lock.json), so the /opsx:* commands and the sdd scripts that need OpenSpec won't work yet. $how" ;;
    mismatch*)
        echo "sdd: node_modules wasn't installed from this $lock, so the OpenSpec CLI here may not be the pinned one. $how" ;;
    unreadable*)
        echo "sdd: $lock or npm's install record (node_modules/.package-lock.json) isn't a lock npm 7 or later wrote, so it isn't known whether the pinned OpenSpec CLI is installed. $how" ;;
    unsafe*)
        echo "sdd: $lock isn't a regular file of at most 64 MiB (a symlink, a device, or too large), so it wasn't read, and it isn't known whether the pinned OpenSpec CLI is installed." ;;
    nonode)
        echo "sdd: node isn't on the PATH, so OpenSpec can't run here; it needs Node.js 20.19 or later." ;;
    *)
        echo "sdd: the plugin's install check (hooks/install-state.mjs) failed, so it isn't known whether the pinned OpenSpec CLI is installed; that is a problem with the sdd plugin, not this repository." ;;
esac

# Active changes: the folders under openspec/changes/ other than archive/.
names=() hidden=0
for d in "$root"/openspec/changes/*/; do
    [ -d "$d" ] || continue
    d="${d%/}"; d="${d##*/}"
    [ "$d" = archive ] && continue
    if [[ "$d" =~ $NAME_RE ]]; then
        names+=("$d")
    else
        hidden=$((hidden + 1))
    fi
done
if [ ${#names[@]} -gt 0 ]; then
    list=""
    shown=0
    for n in "${names[@]}"; do
        [ $shown -lt 10 ] || break
        list="$list${list:+, }$n"
        shown=$((shown + 1))
    done
    more=$(( ${#names[@]} - shown + hidden ))
    [ $more -eq 0 ] || list="$list, and $more more"
    echo "sdd: active change(s) in openspec/changes/: $list."
elif [ $hidden -gt 0 ]; then
    echo "sdd: openspec/changes/ holds $hidden active change folder(s) whose names aren't shown (not valid change names)."
fi

if read_small "$root/CLAUDE.md" 1048576 | tr -d '\r' | grep -qiE '^[^a-z]*ADR detail: *learning'; then
    echo "sdd: learning mode is on (ADR detail: learning): record decisions in full and add lessons."
fi
exit 0
