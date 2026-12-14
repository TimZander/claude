#!/usr/bin/env bash
#
# Installed by the sdd plugin (sdd-init). Re-running sdd-init overwrites this file.
#
# Setup, run by a person once they have read this checkout, and by /start-work only at the
# default branch's tip with nothing changed. Not a SessionStart hook: nothing installs at
# session start.
#
#   bash scripts/sdd/session-start.sh [<repo-dir>]
#
# 1. Installs the pinned OpenSpec CLI with `npm ci --ignore-scripts --include=dev`, unless node_modules is
#    current: npm's own record of the last install (node_modules/.package-lock.json) is newer
#    than package-lock.json. Then generates OpenSpec's agent skills with
#    setup-agent-skills.mjs, which runs the OpenSpec CLI just installed.
#    `--ignore-scripts` keeps dependencies' install scripts from running, and nothing more: it
#    doesn't make an unreviewed lock file safe. The lock decides what package `OpenSpec` is,
#    and step 1 then runs it, and this script itself comes from the checkout. So run it only on
#    a checkout whose package.json, package-lock.json, scripts/sdd/ and any .npmrc you have read.
# 2. Prints the repository's sdd state, one `sdd:` line each: active changes waiting to be
#    archived, and whether learning mode is on.
#
# It never fails: every problem is a `sdd: warning:` line, and it always exits 0.

root="${1:-${CLAUDE_PROJECT_DIR:-}}"
[ -n "$root" ] || root="$(git rev-parse --show-toplevel 2>/dev/null || pwd)"
cd "$root" 2>/dev/null || { echo "sdd: warning: cannot enter $root"; exit 0; }

if [ ! -f .claude/sdd-workflow.md ]; then
    echo "sdd: this repository isn't set up for spec-driven development; ask the owner before running /sdd:init."
    exit 0
fi

# 1. The pinned OpenSpec CLI.
if [ ! -f package-lock.json ]; then
    echo "sdd: warning: no package-lock.json, so OpenSpec wasn't installed; the owner creates one with \`npm install --package-lock-only --ignore-scripts\` on a branch and commits it."
elif [ -f node_modules/.package-lock.json ] && [ node_modules/.package-lock.json -nt package-lock.json ]; then
    : # current
elif ! command -v npm >/dev/null 2>&1; then
    echo "sdd: warning: npm not found, so OpenSpec wasn't installed."
elif OPENSPEC_TELEMETRY=0 npm ci --ignore-scripts --include=dev --no-audit --no-fund >/dev/null 2>&1; then
    echo "sdd: installed the pinned OpenSpec CLI (npm ci --ignore-scripts --include=dev; no install scripts ran: if the project needs them, a person runs \`npm rebuild\` once they trust the lock file)."
    if ! OPENSPEC_TELEMETRY=0 node scripts/sdd/setup-agent-skills.mjs >/dev/null 2>&1; then
        echo "sdd: warning: generating OpenSpec's agent skills failed; a person runs \`node scripts/sdd/setup-agent-skills.mjs\` in this checkout to see why."
    fi
else
    echo "sdd: warning: \`npm ci --ignore-scripts --include=dev\` failed; a person runs it in this checkout to see why."
fi

# 2. State.
active="$(bash scripts/sdd/sdd-archive.sh active 2>/dev/null | tr '\n' ' ' | sed 's/ *$//')"
if [ -n "$active" ]; then
    echo "sdd: active change(s) on this branch: $active."
fi
if grep -qiE '^[^a-z]*ADR detail: *learning' CLAUDE.md 2>/dev/null; then
    echo "sdd: learning mode is on (ADR detail: learning): record decisions in full and add lessons."
fi
exit 0
