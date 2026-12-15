#!/usr/bin/env bash
#
# Installed by the sdd plugin (sdd-init). Re-running sdd-init overwrites this file.
#
# Archive helpers for the OpenSpec change lifecycle: `active`, `run` and `verify`. This only
# starts sdd-archive.mjs, which does the work and documents it. It starts no other program:
# Git Bash on Windows starts them slowly.
#
# /sdd:archive-pr looks for the next line's text here, to tell a verify that compares ignored
# files too (sdd 0.4.3 and later) from an older one:
#   git add -A -f -- openspec

command="${1:-}"
self="$0"
# Git Bash also runs a script by a path with backslashes.
case "${OSTYPE:-}" in msys*|cygwin*) self="${self//\\//}" ;; esac
case "$self" in
    */*) script="${self%/*}/sdd-archive.mjs" ;;
    *) script="./sdd-archive.mjs" ;;
esac

# verify ends with a verdict line, whatever stops it.
cannot_run() {
    echo "sdd-archive: $1" >&2
    if [ "$command" = verify ]; then
        echo "- reason: $1"
        echo "archive-mechanical: failure"
    fi
    exit 3
}
command -v node >/dev/null 2>&1 || cannot_run "node is not installed"
[ -f "$script" ] || cannot_run "$script is missing: re-run /sdd:init"

# SDD_ARCHIVE_EXIT_BASE tells sdd-archive.mjs that it is run, not imported, and is added to its
# exit status.
export SDD_ARCHIVE_EXIT_BASE=0
[ "$command" = verify ] || exec node "$script" "$@"

# Node can stop before the script runs (a broken NODE_OPTIONS, a damaged file) with status 1,
# which from verify would mean the PR failed. With 100 added, the script's own statuses (0 to 3,
# and 129, 130 or 143 for a signal) can't be taken for node's.
SDD_ARCHIVE_EXIT_BASE=100
child="" caught=""
forward() {
    caught="$1"
    [ -z "$child" ] || kill -s "$1" "$child" 2>/dev/null
}
for signal in HUP INT TERM; do
    # shellcheck disable=SC2064
    trap "forward $signal" "$signal"
done
node "$script" "$@" &
child=$!
[ -z "$caught" ] || forward "$caught"
while :; do
    caught=""
    wait "$child"
    status=$?
    # A signal ends the wait early, while the script cleans up: wait for it again.
    [ -n "$caught" ] && [ "$status" -gt 128 ] && [ "$status" -lt 200 ] || break
done
case "$status" in
    100|101|102|103|229|230|243) exit $((status - 100)) ;;
esac
cannot_run "node stopped with status $status before verify finished"
