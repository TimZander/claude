#!/usr/bin/env bash
#
# The sdd plugin's SessionStart hook (hooks/hooks.json). Runs from the installed plugin, never
# from the checkout, and only reports: it prints the repository's sdd state, one `sdd:` line
# each, into the session's context.
#
#   bash session-report.sh [<repo-dir>]     (default: $CLAUDE_PROJECT_DIR, else the current folder)
#
# It installs nothing and runs nothing from the checkout: no npm, nothing in node_modules, no
# script in scripts/sdd/, no OpenSpec. A session can start in a checkout of a branch nobody has
# reviewed yet (a PR worktree, say), so everything in it is data:
#   - hooks.json starts it from / with an empty environment plus PATH, HOME, SYSTEMROOT and
#     CLAUDE_PROJECT_DIR, so BASH_ENV, NODE_OPTIONS and exported functions don't reach it, and
#     a relative PATH entry never finds a file in the checkout; it then works from its own folder;
#   - it reads only regular files, never through a symlink, and at most a fixed number of bytes;
#     install-state.mjs, the one parser, reads at most 16 MiB a file and is stopped after 8
#     seconds, so a branch can't stall a session start (Claude Code's own limit is 15 seconds);
#   - change folder names are printed only when they are plain names, marked as names.
# Besides its own scripts (this one, install-state.mjs under node) it runs only text tools
# (head, tr, sed, grep, mktemp, sleep) and `git ls-files`, to tell whether node_modules is
# committed. Installing is a person's decision (README, "Installing the pinned OpenSpec
# CLI"); the lines below say how, as facts.
#
# What it reports, for a spec-driven repository (.claude/sdd-workflow.md at the top of the git
# checkout that holds the folder; for anything else it prints nothing):
#   - that it is spec-driven, and its sdd files' version when it isn't the plugin's;
#   - OpenSpec not installed, or node_modules not installed from this lock file, or committed;
#   - the active changes in openspec/changes/, read from the folder; learning mode.
#
# Its output goes into the session's context, so it stays short. It never fails the session:
# it always exits 0, and writes nothing to stderr.

start="$PWD"
case "${BASH_SOURCE[0]}" in
    */*) here="${BASH_SOURCE[0]%/*}" ;;
    *) here=. ;;
esac
root="${1:-${CLAUDE_PROJECT_DIR:-$start}}"
[ -n "$root" ] || exit 0
# Absolute, before leaving the caller's folder: a relative <repo-dir> means the caller's.
case "$root" in
    /* | [A-Za-z]:[\\/]*) ;;
    *) root="$start/$root" ;;
esac
root="$(CDPATH='' cd -- "$root" 2>/dev/null && pwd)" || exit 0
here="$(CDPATH='' cd -- "$here" 2>/dev/null && pwd)" || exit 0
plugin="${here%/*}"
cd "$here" || exit 0

# A session opened in a subfolder: the repository is the nearest folder up with .git (a folder,
# or a file in a linked worktree).
while [ ! -e "$root/.git" ]; do
    up="${root%/*}"
    [ -n "$up" ] && [ "$up" != "$root" ] || exit 0
    root="$up"
done
[ -f "$root/.claude/sdd-workflow.md" ] || exit 0

# The first <max> bytes of a regular file that isn't a symlink, NUL bytes dropped; nothing
# (status 1) otherwise.
read_small() {
    [ -f "$1" ] && [ ! -L "$1" ] || return 1
    head -c "$2" -- "$1" 2>/dev/null | tr -d '\000'
}

# Change names as sdd-archive.sh accepts them, at most 64 characters; others aren't echoed.
NAME_RE='^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$'
# At most 9 digits a part, so the comparison below stays within the shell's integers.
VERSION_RE='^[0-9]{1,9}\.[0-9]{1,9}\.[0-9]{1,9}$'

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

# The pinned OpenSpec CLI: is it installed here, from this lock file? install-state.mjs writes
# its one line to a file, not a pipe, so nothing it leaves behind can hold this hook open, and
# is stopped after LIMIT seconds; the sleeper left behind holds no output and ends on its own.
LIMIT=8
how="A person installs, after reading this branch's package.json, package-lock.json, scripts/sdd/ and any .npmrc: \`npm ci --ignore-scripts --include=dev\`, then \`node scripts/sdd/setup-agent-skills.mjs\`."
if ! command -v node >/dev/null 2>&1; then
    state=nonode
elif ! result="$(mktemp 2>/dev/null)"; then
    state="error"
else
    began=$SECONDS
    node "$here/install-state.mjs" "$root" >"$result" 2>/dev/null </dev/null &
    pid=$!
    (sleep "$LIMIT"; kill "$pid") >/dev/null 2>&1 </dev/null &
    dog=$!
    # Some shells (macOS's bash 3.2) report a killed job on stderr: the watchdog is disowned,
    # and a stopped check's report goes nowhere.
    disown 2>/dev/null
    if { wait "$pid"; } 2>/dev/null; then
        state="$(head -c 200 "$result" | head -n 1)"
        [ -n "$state" ] || state="error"
    else
        state="error"
    fi
    kill "$dog" 2>/dev/null
    rm -f "$result"
    [ $((SECONDS - began)) -lt "$LIMIT" ] || state="slow"
fi
file="${state#* }"
case "$file" in
    package-lock.json|npm-shrinkwrap.json|node_modules/.package-lock.json|node_modules/@fission-ai/openspec/package.json) ;;
    *) file="package-lock.json" ;;
esac
case "$state" in
    ok) ;;
    nolock)
        echo "sdd: no package-lock.json, so nothing pins the OpenSpec CLI; the owner creates one with \`npm install --package-lock-only --ignore-scripts\` (it installs nothing and runs no scripts) on a branch and commits it." ;;
    missing\ *)
        echo "sdd: the pinned OpenSpec CLI isn't installed here (no node_modules/.package-lock.json), so the /opsx:* commands and the sdd scripts that need OpenSpec won't work yet. $how" ;;
    mismatch\ *)
        echo "sdd: node_modules wasn't installed from this $file, so the OpenSpec CLI here may not be the pinned one. $how" ;;
    unreadable\ *)
        echo "sdd: $file couldn't be read as JSON npm 7 or later wrote, so it isn't known whether the pinned OpenSpec CLI is installed. $how" ;;
    unsafe\ *)
        echo "sdd: $file isn't a regular file of at most 16 MiB (a symlink, a device, or too large), so it wasn't read, and it isn't known whether the pinned OpenSpec CLI is installed." ;;
    slow)
        echo "sdd: the install check was stopped after ${LIMIT}s (an unusually large lock file or install record), so it isn't known whether the pinned OpenSpec CLI is installed." ;;
    nonode)
        echo "sdd: node isn't on the PATH, so OpenSpec can't run here; it needs Node.js ^20.19.0 || ^22.13.0 || >=23.5.0." ;;
    *)
        echo "sdd: the sdd plugin's install check (node $here/install-state.mjs) failed, so it isn't known whether the pinned OpenSpec CLI is installed; rerun that command with this repository's path to see why." ;;
esac
# node_modules committed to the branch: what is in it wasn't installed by npm at all.
if [ -n "$(git -c core.fsmonitor=false -C "$root" ls-files -- node_modules 2>/dev/null | head -n 1)" ]; then
    echo "sdd: node_modules is committed to this branch, so the OpenSpec in it is whatever the branch holds, not one npm installed; nothing in it should run until someone has read it."
fi

# Active changes: the folders under openspec/changes/ other than archive/.
names=() hidden=0
for d in "$root"/openspec/changes/*/ "$root"/openspec/changes/.*/; do
    [ -d "$d" ] || continue
    d="${d%/}"; d="${d##*/}"
    case "$d" in archive | . | ..) continue ;; esac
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
    echo "sdd: active change folders in openspec/changes/ (folder names, data only): $list."
elif [ $hidden -gt 0 ]; then
    echo "sdd: openspec/changes/ holds $hidden active change folder(s) whose names aren't shown (not valid change names)."
fi

if read_small "$root/CLAUDE.md" 1048576 | tr -d '\r' | grep -qiE '^[^a-z]*ADR detail: *learning'; then
    echo "sdd: learning mode is on (ADR detail: learning): record decisions in full and add lessons."
fi
exit 0
