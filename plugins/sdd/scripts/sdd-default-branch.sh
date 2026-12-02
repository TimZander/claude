#!/usr/bin/env bash
# Prints the repository's default branch, for the sdd skills that need it
# (/sdd:archive-pr, /sdd:conformance-review). Run from inside the repository.
#
#   bash sdd-default-branch.sh
#
# Output, two lines:
#   default=<branch>
#   source=origin|clone|fallback
#
# The rule, in order:
#   origin    what origin reports now (git ls-remote --symref origin HEAD). GitHub and
#             Azure DevOps both report it.
#   clone     the clone's refs/remotes/origin/HEAD. It is set at clone time and never
#             updated by a fetch, so it goes stale when the default branch is renamed;
#             used only when origin doesn't answer.
#   fallback  main.
# A name is used only if it is a plain branch name: not an option ("-"), not a forced
# refspec ("+"), and one `git check-ref-format` accepts. Otherwise the next source is tried.
# Always exits 0 outside a usage error; reaching origin never prompts for credentials.

set -euo pipefail

case "${1:-}" in
    "") ;;
    -h|--help) sed -n '2,8p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "sdd-default-branch: unknown argument: $1" >&2; exit 2 ;;
esac

valid_branch_name() {
    case "$1" in
        "" | -* | +*) return 1 ;;
        *) git check-ref-format "refs/heads/$1" ;;
    esac
}

emit() { printf 'default=%s\nsource=%s\n' "$1" "$2"; exit 0; }

ref="$( { GIT_TERMINAL_PROMPT=0 git ls-remote --symref origin HEAD 2>/dev/null || true; } \
    | sed -n 's#^ref: refs/heads/\([^[:space:]]*\)[[:space:]]*HEAD$#\1#p' | sed -n '1p')"
if valid_branch_name "$ref"; then
    emit "$ref" origin
fi

ref="$(git symbolic-ref --quiet refs/remotes/origin/HEAD 2>/dev/null || true)"
case "$ref" in
    refs/remotes/origin/*) ref="${ref#refs/remotes/origin/}" ;;
    *) ref="" ;;
esac
if valid_branch_name "$ref"; then
    emit "$ref" clone
fi

emit main fallback
