#!/usr/bin/env bash
# Prints the repository's default branch, for the sdd skills that need it
# (/sdd:archive-pr, /sdd:conformance-review). Run from anywhere inside the repository.
#
#   bash sdd-default-branch.sh
#
# Output, three lines, exit 0:
#   default=<branch>
#   source=origin|clone|fallback
#   reason=<why origin's answer wasn't used: none|no-origin|unreachable|no-symref|invalid-name>
# Not inside a git repository: a message on stderr, nothing on stdout, exit 1. A bad argument:
# this text on stderr, exit 2.
#
# The rule (the same order as start-work's):
#   origin    what origin reports now (git ls-remote --symref origin HEAD). GitHub and Azure
#             DevOps both report it. If origin names a branch that fails the check below, the
#             answer is main (fallback), not the clone's guess.
#   clone     only when origin gave no name: the clone's refs/remotes/origin/HEAD. It is set at
#             clone time and never updated by a fetch, so it goes stale when the default branch
#             is renamed.
#   fallback  main.
# A name is used only if it is a plain branch name: letters, digits, ".", "_", "/" and "-",
# starting with a letter or digit, no "..", "//", trailing "/" or ".lock" (sdd-azure-pr.sh's
# safe_branch), and one `git check-ref-format` accepts. So a name is safe in a shell command
# and can't be an option or a forced refspec.
#
# Reaching origin is non-interactive: no terminal or Git Credential Manager prompt, SSH in batch
# mode (unless GIT_SSH_COMMAND or core.sshCommand is already set), and given up after about 20
# seconds where `timeout` exists (stalled HTTP transfers are cut off by git itself).

set -euo pipefail

usage() {
    sed -n '2,/^$/p' "$0" | sed 's/^# \{0,1\}//' >&2
    exit 2
}

case "$#:${1:-}" in
    0:) ;;
    1:-h | 1:--help) sed -n '2,/^$/p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "sdd-default-branch: unexpected argument: $*" >&2; usage ;;
esac

git rev-parse --git-dir >/dev/null 2>&1 \
    || { echo "sdd-default-branch: $(pwd) is not inside a git repository" >&2; exit 1; }

plain_branch() {
    local LC_ALL=C
    [[ "$1" =~ ^[A-Za-z0-9][A-Za-z0-9._/-]*$ ]] || return 1
    case "$1" in
        *..* | *//* | */ | *.lock) return 1 ;;
    esac
    git check-ref-format "refs/heads/$1"
}

print_and_exit() { printf 'default=%s\nsource=%s\nreason=%s\n' "$1" "$2" "$3"; exit 0; }

# What origin reports, asked without any prompt.
ask_origin() {
    local -a limit=()
    if command -v timeout >/dev/null 2>&1; then
        limit=(timeout 20)
    fi
    if [ -z "${GIT_SSH_COMMAND:-}" ] && [ -z "$(git config --get core.sshCommand || true)" ]; then
        export GIT_SSH_COMMAND='ssh -o BatchMode=yes -o ConnectTimeout=15'
    fi
    GIT_TERMINAL_PROMPT=0 GCM_INTERACTIVE=never "${limit[@]+"${limit[@]}"}" \
        git -c credential.interactive=never -c http.lowSpeedLimit=1 -c http.lowSpeedTime=15 \
        ls-remote --symref origin HEAD 2>/dev/null
}

reason=none
if ! git remote get-url origin >/dev/null 2>&1; then
    reason=no-origin
elif ! answer="$(ask_origin)"; then
    reason=unreachable
else
    ref="$(printf '%s\n' "$answer" \
        | sed -n 's#^ref: refs/heads/\([^[:space:]]*\)[[:space:]][[:space:]]*HEAD$#\1#p' | sed -n '1p')"
    if [ -z "$ref" ]; then
        reason=no-symref
    elif plain_branch "$ref"; then
        print_and_exit "$ref" origin none
    else
        print_and_exit main fallback invalid-name
    fi
fi

ref="$(git symbolic-ref --quiet refs/remotes/origin/HEAD 2>/dev/null || true)"
case "$ref" in
    refs/remotes/origin/*) ref="${ref#refs/remotes/origin/}" ;;
    *) ref="" ;;
esac
if [ -n "$ref" ] && plain_branch "$ref"; then
    print_and_exit "$ref" clone "$reason"
fi

print_and_exit main fallback "$reason"
