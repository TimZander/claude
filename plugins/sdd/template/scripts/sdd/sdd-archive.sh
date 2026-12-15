#!/usr/bin/env bash
#
# Installed by the sdd plugin (sdd-init). Re-running sdd-init overwrites this file.
#
# Archive helpers for the OpenSpec change lifecycle: `active`, `run` and `verify`. This only
# starts sdd-archive.mjs, which does the work and documents it. It starts no other process:
# Git Bash on Windows starts them slowly.
#
# /sdd:archive-pr looks for the next line's text here, to tell a verify that compares ignored
# files too (sdd 0.4.3 and later) from an older one:
#   git add -A -f -- openspec

case "$0" in
    */*) script="${0%/*}/sdd-archive.mjs" ;;
    *) script="./sdd-archive.mjs" ;;
esac

why=""
command -v node >/dev/null 2>&1 || why="node is not installed"
[ -f "$script" ] || why="$script is missing: re-run /sdd:init"
if [ -n "$why" ]; then
    echo "sdd-archive: $why" >&2
    # verify ends with a verdict line, whatever stops it.
    if [ "${1:-}" = verify ]; then
        echo "- reason: $why"
        echo "archive-mechanical: failure"
    fi
    exit 3
fi
exec node "$script" "$@"
