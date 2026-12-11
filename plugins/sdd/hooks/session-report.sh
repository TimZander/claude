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
# reviewed yet (a PR worktree, say), so everything in it is data. The only code that runs is
# this plugin's own: this script and install-state.mjs, which reads npm's records as JSON; and
# `git rev-parse` when no directory is given. Installing is a person's step (README, "Installing
# the pinned OpenSpec CLI"); the lines below say how, and ask the agent to do nothing.
#
# What it reports:
#   - not a spec-driven repository (no .claude/sdd-workflow.md): one line; nothing for a
#     repository that opted out (scripts/optout-line.txt in CLAUDE.md) or a folder outside git;
#   - a spec-driven one: its sdd version when the plugin's differs; OpenSpec not installed, or
#     node_modules not installed from the lock file; the active changes in openspec/changes/,
#     read from the folder; learning mode.
#
# Its output goes into the session's context, so it stays short. It never fails the session:
# it always exits 0.

here="$(cd "$(dirname "$0")" && pwd)"
plugin="$(dirname "$here")"

root="${1:-${CLAUDE_PROJECT_DIR:-}}"
[ -n "$root" ] || root="$(git rev-parse --show-toplevel 2>/dev/null)" || true
{ [ -n "$root" ] && [ -d "$root" ]; } || exit 0

# Change names as sdd-archive.sh accepts them; anything else isn't echoed into the context.
NAME_RE='^[A-Za-z0-9][A-Za-z0-9._-]*$'
VERSION_RE='^[0-9]+\.[0-9]+\.[0-9]+$'

if [ ! -f "$root/.claude/sdd-workflow.md" ]; then
    optout="$(tr -d '\r' < "$plugin/scripts/optout-line.txt" 2>/dev/null)"
    if [ -n "$optout" ] && [ -f "$root/CLAUDE.md" ] && tr -d '\r' < "$root/CLAUDE.md" | grep -qxF -- "$optout"; then
        exit 0
    fi
    [ -e "$root/.git" ] || exit 0
    echo "sdd: this repository isn't set up for spec-driven development; ask the owner before running /sdd:init."
    exit 0
fi

# The version of sdd's files here, when it isn't the plugin's.
have="$(tr -d '\r\n' < "$root/.claude/sdd-version" 2>/dev/null)"
want="$(sed -n 's/^ *"version": *"\([^"]*\)".*/\1/p' "$plugin/.claude-plugin/plugin.json" 2>/dev/null | head -n 1)"
[[ "$have" =~ $VERSION_RE ]] || have="unknown"
if [ -n "$want" ] && [ "$have" != "$want" ]; then
    echo "sdd: this repository's sdd files are version $have and the plugin is $want; the owner updates them by re-running /sdd:init on a branch."
fi

# The pinned OpenSpec CLI: is it installed here, from this lock file?
how="Installing is a person's step, not this session's: once you have read this branch's package.json, package-lock.json and scripts/sdd/, run \`npm ci --ignore-scripts\` and then \`node scripts/sdd/setup-agent-skills.mjs\` in the checkout."
if command -v node >/dev/null 2>&1; then
    state="$(cd "$here" && node install-state.mjs "$root" 2>/dev/null)" || state=unreadable
else
    state=nonode
fi
case "$state" in
    ok) ;;
    nolock)
        echo "sdd: no package-lock.json, so there is no pinned OpenSpec CLI to install; the owner runs \`npm install\` on a branch and commits the lock file." ;;
    missing)
        echo "sdd: the pinned OpenSpec CLI isn't installed here (no node_modules/.package-lock.json), so the /opsx:* commands and the sdd scripts that need OpenSpec won't work yet. $how" ;;
    mismatch*)
        echo "sdd: node_modules wasn't installed from this package-lock.json, so the OpenSpec CLI here may not be the pinned one. $how" ;;
    nonode)
        echo "sdd: node isn't on the PATH, so OpenSpec can't run here; install Node.js 20.19 or later." ;;
    *)
        echo "sdd: package-lock.json or npm's install record (node_modules/.package-lock.json) can't be read, so it isn't known whether the pinned OpenSpec CLI is installed. $how" ;;
esac

# Active changes: the folders under openspec/changes/ other than archive/.
names=() odd=0
for d in "$root"/openspec/changes/*/; do
    [ -d "$d" ] || continue
    d="${d%/}"; d="${d##*/}"
    [ "$d" = archive ] && continue
    if [[ "$d" =~ $NAME_RE ]]; then
        names+=("$d")
    else
        odd=$((odd + 1))
    fi
done
if [ ${#names[@]} -gt 0 ] || [ $odd -gt 0 ]; then
    list=""
    shown=0
    for n in "${names[@]+"${names[@]}"}"; do
        [ $shown -lt 10 ] || break
        list="$list${list:+, }$n"
        shown=$((shown + 1))
    done
    more=$(( ${#names[@]} - shown + odd ))
    [ $more -eq 0 ] || list="$list${list:+, and }$more more"
    echo "sdd: active change(s) in openspec/changes/: $list."
fi

if tr -d '\r' < "$root/CLAUDE.md" 2>/dev/null | grep -qiE '^[^a-z]*ADR detail: *learning'; then
    echo "sdd: learning mode is on (ADR detail: learning): record decisions in full and add lessons."
fi
exit 0
