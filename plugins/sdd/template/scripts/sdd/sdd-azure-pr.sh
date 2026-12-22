#!/usr/bin/env bash
#
# Installed by the sdd plugin (sdd-init). Re-running sdd-init overwrites this file.
#
# /sdd:archive-pr on Azure DevOps: `find`, `open` and `merge`. This only starts sdd-azure-pr.mjs,
# which does the work and documents it. It starts no other program: Git Bash on Windows starts
# them slowly.

mode="${1:-}"
self="$0"
# Git Bash also runs a script by a path with backslashes.
case "${OSTYPE:-}" in msys*|cygwin*) self="${self//\\//}" ;; esac
case "$self" in
    */*) script="${self%/*}/sdd-azure-pr.mjs" ;;
    *) script="./sdd-azure-pr.mjs" ;;
esac

# merge ends with a state line, whatever stops it.
cannot_run() {
    echo "- $1"
    [ "$mode" != merge ] || echo "archive-pr: failed"
    exit 1
}
command -v node >/dev/null 2>&1 || cannot_run "node is not installed: install Node.js, then run again"
[ -f "$script" ] || cannot_run "$script is missing: re-run /sdd:init"

# Git Bash rewrites an argument that looks like a path for a Windows program: a title such as
# `/c/x` too. So that is turned off, and the two paths among them are converted here.
case "${OSTYPE:-}" in
    msys*)
        windows_path() {
            local folder
            case "$1" in
                /*) folder="${1%/*}"; folder="$(cd "${folder:-/}" 2>/dev/null && pwd -W)" && printf '%s/%s' "${folder%/}" "${1##*/}" || printf '%s' "$1" ;;
                *) printf '%s' "$1" ;;
            esac
        }
        script="$(windows_path "$script")"
        before=""
        for x in "$@"; do
            shift
            [ "$before" != --description-file ] || x="$(windows_path "$x")"
            set -- "$@" "$x"
            before="$x"
        done
        export MSYS2_ARG_CONV_EXCL='*' ;;
esac

# Node can stop before the script runs (a broken NODE_OPTIONS, a damaged file) with status 1.
# With 100 added, the script's own statuses (0 to 2) can't be taken for node's. It also tells
# sdd-azure-pr.mjs that it is run, not imported.
export SDD_AZURE_PR_EXIT_BASE=100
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
    [ -n "$caught" ] && [ "$status" -gt 128 ] || break
done
case "$status" in
    100|101|102) exit $((status - 100)) ;;
esac
cannot_run "node stopped with status $status before sdd-azure-pr.mjs finished"
