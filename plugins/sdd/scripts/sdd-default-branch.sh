#!/usr/bin/env bash
# Prints the repository's default branch, for the sdd skills that need it
# (/sdd:archive-pr, /sdd:conformance-review) and for sdd-setup.sh (/sdd:setup).
# Run from anywhere inside the repository.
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
# The rule (the same as start-work's):
#   origin    what origin reports now (git ls-remote --symref origin HEAD). GitHub and Azure
#             DevOps both report it. If origin names a branch that fails the check below, the
#             answer is main (fallback), not the clone's guess.
#   clone     only when origin can't be asked or gave no name: the clone's
#             refs/remotes/origin/HEAD. It is set at clone time and never updated by a fetch,
#             so it goes stale when the default branch is renamed.
#   fallback  main.
# A name is used only if it is a plain branch name: letters, digits, ".", "_", "/" and "-",
# starting with a letter or digit, and one `git check-ref-format` accepts. So a name is safe in
# a shell command and can't be an option or a forced refspec.
#
# Origin is asked with credential and askpass prompts turned off, SSH in batch mode unless you
# set up your own ssh command or variant (which may still prompt), and a 20 second limit where
# `timeout` works (not stock macOS; stalled HTTP transfers are cut off by git itself).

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

# reported_branch_name and ask_origin_head are kept identical to the start-work plugin's
# scripts/start-work.sh; both test suites compare them.
#
# A branch name origin or the clone reports, safe in a git argument, a message or a shell
# command an agent copies: letters, digits, ".", "_", "/" and "-", starting with a letter or
# digit, and one `git check-ref-format` accepts (which refuses "..", "//", a trailing "/" and
# ".lock"). check-ref-format alone accepts "$(id)", ";id" and "a|b".
reported_branch_name() {
    local LC_ALL=C
    [[ "$1" =~ ^[A-Za-z0-9][A-Za-z0-9._/-]*$ ]] || return 1
    git check-ref-format "refs/heads/$1"
}

# `git ls-remote --symref origin HEAD`, asked so that git itself can't prompt: no terminal
# prompt, no askpass program (GIT_ASKPASS set empty also skips core.askPass and
# SSH_ASKPASS), Git Credential Manager told not to interact. SSH runs in batch mode with a
# connect timeout, unless the user chose their own ssh (GIT_SSH_COMMAND, GIT_SSH,
# GIT_SSH_VARIANT, core.sshCommand or ssh.variant), which is left as it is and may still
# prompt. Given up after 20 seconds where a working `timeout` exists (not stock macOS);
# without one, only a stalled HTTP transfer is cut off. Nothing is exported, so later git
# calls keep the user's settings.
ask_origin_head() {
    local -a run=(env GIT_TERMINAL_PROMPT=0 GIT_ASKPASS= SSH_ASKPASS=)
    if [ -z "${GIT_SSH_COMMAND:-}${GIT_SSH:-}${GIT_SSH_VARIANT:-}" ] \
        && [ -z "$(git config --get core.sshCommand || true)$(git config --get ssh.variant || true)" ]; then
        run+=("GIT_SSH_COMMAND=ssh -o BatchMode=yes -o ConnectTimeout=15")
    fi
    if timeout 1 true >/dev/null 2>&1; then
        run+=(timeout 20)
    fi
    "${run[@]}" git -c credential.interactive=never -c http.lowSpeedLimit=1 -c http.lowSpeedTime=15 \
        ls-remote --symref origin HEAD 2>/dev/null
}

print_and_exit() { printf 'default=%s\nsource=%s\nreason=%s\n' "$1" "$2" "$3"; exit 0; }

reason=none
if ! git remote get-url origin >/dev/null 2>&1; then
    reason=no-origin
elif ! answer="$(ask_origin_head)"; then
    reason=unreachable
else
    ref="$(printf '%s\n' "$answer" \
        | sed -n 's#^ref: refs/heads/\([^[:space:]]*\)[[:space:]][[:space:]]*HEAD$#\1#p' | sed -n '1p')"
    if [ -z "$ref" ]; then
        reason=no-symref
    elif reported_branch_name "$ref"; then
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
if [ -n "$ref" ] && reported_branch_name "$ref"; then
    print_and_exit "$ref" clone "$reason"
fi

print_and_exit main fallback "$reason"
