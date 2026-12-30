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
# What node and this script tell each other, one file each, in a folder that is deleted at the end:
#   signal  a signal that arrived. node reads it before and after each program it runs, and every
#           second: it misses one that arrives while it starts, and on Windows `kill` can't
#           send it one.
#   sent    what the request being sent may have done, or that the PR has completed; empty when
#           nothing came of it
#   ref     the ref node fetches the PR's head into
# node keeps its scratch files there too, so none are left when it is killed. If this script is
# killed instead, node deletes the folder.
notes="$(mktemp -d "${TMPDIR:-/tmp}/sdd-azure-pr-XXXXXX" 2>/dev/null)" && [ -d "$notes" ] \
    || cannot_run "cannot make a temporary folder in ${TMPDIR:-/tmp}"
trap 'rm -rf "$notes" 2>/dev/null' EXIT
SDD_AZURE_PR_NOTES="$notes"
[ -z "$windows" ] || SDD_AZURE_PR_NOTES="$(windows_path "$notes")"
export SDD_AZURE_PR_NOTES
# A pipe that only this script holds the writing end of (3): node sees it closed if this script is
# killed, and stops too.
SDD_AZURE_PR_PIPE="$notes/pipe"
[ -z "$windows" ] || SDD_AZURE_PR_PIPE=stdin
export SDD_AZURE_PR_PIPE
child="" caught=""
forward() {
    caught="$1"
    echo "$1" > "$notes/signal"
    # On Windows, a `kill` with INT would only make bash lose track of node, and any other signal
    # would end node at once, before it cleans up. node finds the note within a second or so.
    [ -z "$windows" ] || return 0
    [ -z "$child" ] || kill -s "$1" "$child" 2>/dev/null
}
for signal in HUP INT TERM; do
    # shellcheck disable=SC2064
    trap "forward $signal" "$signal"
done
if [ -n "$windows" ]; then
    # Node can't read Git Bash's named pipes, and bash 3.2 (macOS) can't wait for the process here.
    exec 3> >(exec node "$script" "$@" 3>&-)
    child=$!
else
    # Opened for both, since opening one end waits for the other.
    { mkfifo "$notes/pipe" && exec 3<>"$notes/pipe"; } 2>/dev/null \
        || cannot_run "cannot make a pipe in ${TMPDIR:-/tmp}"
    node "$script" "$@" </dev/null 3>&- &
    child=$!
fi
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
# node crashed, was killed or never started the script: the notes say how far it got.
ref="" sent=""
[ ! -s "$notes/ref" ] || IFS= read -r ref < "$notes/ref" || true
[ ! -s "$notes/sent" ] || IFS= read -r sent < "$notes/sent" || true
[ -z "$sent" ] || echo "- $sent"
case "$ref" in
    refs/sdd/archive-pr-*)
        # In this script's own repository, as sdd-azure-pr.mjs does.
        unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_CONFIG
        if [ -z "$sent" ]; then
            git -C "${script%/*}" update-ref -d "$ref" 2>/dev/null || echo "- cannot delete $ref: delete it with \`git update-ref -d $ref\`"
        elif git -C "${script%/*}" rev-parse --verify -q --end-of-options "$ref" >/dev/null 2>&1; then
            echo "- the verified commit is in $ref in this repository; delete the ref with \`git update-ref -d $ref\` once the PR is settled"
        fi ;;
esac
cannot_run "node stopped with status $status before sdd-azure-pr.mjs finished"
