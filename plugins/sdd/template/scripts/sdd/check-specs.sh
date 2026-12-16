#!/usr/bin/env bash
#
# Installed by the sdd plugin (sdd-init). Re-running sdd-init overwrites this file.
#
# Do the specs validate now, and once every active change is archived, and is every active
# change pinned? This only starts check-specs.mjs, which does the work and documents it. It
# starts no other program: Git Bash on Windows starts them slowly.

self="$0"
# Git Bash also runs a script by a path with backslashes.
case "${OSTYPE:-}" in msys*|cygwin*) self="${self//\\//}" ;; esac
case "$self" in
    */*) script="${self%/*}/check-specs.mjs" ;;
    *) script="./check-specs.mjs" ;;
esac

# The last line is a verdict when node or the script is missing, too.
cannot_run() {
    echo "check-specs: $1" >&2
    echo "- reason: $1"
    echo "spec-checks: failure"
    exit 3
}
command -v node >/dev/null 2>&1 || cannot_run "node is not installed"
[ -f "$script" ] || cannot_run "$script is missing: re-run /sdd:init"
exec node "$script" "$@"
