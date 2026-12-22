#!/usr/bin/env bash
#
# Installed by the sdd plugin (sdd-init). Re-running sdd-init overwrites this file.
#
# /sdd:archive-pr on Azure DevOps: `find`, `open` and `merge`. This only starts sdd-azure-pr.mjs,
# which does the work and documents it. It starts few other programs: Git Bash on Windows
# starts them slowly.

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

# An absolute path as a Windows program takes it (`pwd -W` is Git Bash's own; Cygwin has cygpath).
windows_path() {
    local folder
    case "$1" in
        /*) ;;
        *) printf '%s' "$1"; return ;;
    esac
    folder="${1%/*}"
    if folder="$(cd "${folder:-/}" 2>/dev/null && { pwd -W 2>/dev/null || cygpath -am . 2>/dev/null; })"; then
        printf '%s/%s' "${folder%/}" "${1##*/}"
    else
        printf '%s' "$1"
    fi
}

# Git Bash rewrites an argument that looks like a path for a Windows program: a title such as
# `/c/x` too. So that is turned off, and the two paths among them are converted here. Known by
# `pwd -W`, not only by OSTYPE: Git Bash's says `msys` or, from newer versions, `cygwin`.
windows=""
if pwd -W >/dev/null 2>&1; then windows=1; fi
case "${OSTYPE:-}" in cygwin*) windows=1 ;; esac
if [ -n "$windows" ]; then
    script="$(windows_path "$script")"
    before=""
    for x in "$@"; do
        shift
        [ "$before" != --description-file ] || x="$(windows_path "$x")"
        set -- "$@" "$x"
        before="$x"
    done
    export MSYS2_ARG_CONV_EXCL='*'
fi

# sdd-azure-pr.mjs imports sdd-archive.mjs, which would take this for its own command line.
unset SDD_ARCHIVE_EXIT_BASE
# Node can stop before the script runs (a broken NODE_OPTIONS, a damaged file) with status 1.
# With 100 added, the script's own statuses (0 to 2) can't be taken for node's. It also tells
# sdd-azure-pr.mjs that it is run, not imported.
export SDD_AZURE_PR_EXIT_BASE=100
# A signal is noted in this file too, which sdd-azure-pr.mjs reads before and after each program it
# runs: node misses one that arrives while it starts, and on Windows `kill` can't send it an INT.
SDD_AZURE_PR_STOP_FILE=""
if stop_file="$(mktemp 2>/dev/null)"; then
    trap 'rm -f "$stop_file"' EXIT
    SDD_AZURE_PR_STOP_FILE="$stop_file"
    [ -z "$windows" ] || SDD_AZURE_PR_STOP_FILE="$(windows_path "$stop_file")"
fi
export SDD_AZURE_PR_STOP_FILE
child="" caught=""
forward() {
    caught="$1"
    [ -z "$stop_file" ] || echo "$1" > "$stop_file"
    # On Windows, a `kill` with INT would only make bash lose track of node, which gets a Ctrl+C
    # from the console itself. The other signals end node there at once.
    if [ -n "$windows" ] && [ "$1" = INT ]; then return; fi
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
# Ended from outside: over 128, or 1 where Windows itself ended it (Task Manager, taskkill).
ended=""
if [ "$status" -gt 128 ] || { [ -n "$windows" ] && [ "$status" -eq 1 ]; }; then ended=1; fi
if [ "$mode" = open ] && [ -n "$ended" ]; then
    echo "- if it was stopped while opening the PR, the PR may be open: run \`find\` before opening it again"
fi
if [ "$mode" = merge ] && [ -n "$ended" ]; then
    echo "- if it was stopped while completing the PR, the PR may have merged, or still be merging: check it on Azure DevOps before running again. The verified commit may be kept in this repository, under refs/sdd/ (\`git for-each-ref refs/sdd/\`)"
fi
cannot_run "node stopped with status $status before sdd-azure-pr.mjs finished"
