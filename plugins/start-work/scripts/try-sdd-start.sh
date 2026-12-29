#!/usr/bin/env bash
# Try start-work's spec-driven flow against a real repository, in one command, without
# touching that repository, its cards or origin.
#
# Usage:
#   try-sdd-start.sh <path-to-a-checkout> [--base <branch>] [--keep]
#
# It makes a throwaway clone of the checkout in a temporary directory, points the clone's
# origin at the checkout's real origin (so the default-branch lookup and the fetch talk to
# the real server, read-only), and runs this directory's start-work.sh the way /start-work
# does: first to create a branch in a new worktree, then `--sdd-setup` inside it, which
# installs the pinned OpenSpec CLI with npm ci and generates the /opsx:* commands. Nothing
# is pushed, no work item is read or changed, and the checkout you pass is only read.
#
# It prints what start-work printed, then one line per check, and a last line
# `RESULT=pass`, `RESULT=refused` (start-work refused, for example because the default
# branch has an active change; its reason is shown), `RESULT=left` (setup was left to the
# user, because of files in the main checkout or above it, for example a package.json with
# workspaces; the note names them) or `RESULT=fail`. The temporary directory is removed unless --keep is given, in which case its path is printed.
#
# Exit codes: 0 pass, 1 fail, 2 a usage problem, 3 refused, 4 left.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
START_WORK="$SCRIPT_DIR/start-work.sh"

usage() {
    echo "usage: $0 <path-to-a-checkout> [--base <branch>] [--keep]" >&2
}

REPO=""
BASE=""
KEEP=0
while [ "$#" -gt 0 ]; do
    case "$1" in
        --base)
            if [ "$#" -lt 2 ] || [ -z "$2" ]; then usage; exit 2; fi
            BASE="$2"; shift 2 ;;
        --keep) KEEP=1; shift ;;
        -h | --help) usage; exit 0 ;;
        -*) echo "unknown arg: $1" >&2; usage; exit 2 ;;
        *)
            if [ -n "$REPO" ]; then usage; exit 2; fi
            REPO="$1"; shift ;;
    esac
done
if [ -z "$REPO" ]; then
    usage
    exit 2
fi

if ! REPO_TOP="$(git -C "$REPO" rev-parse --show-toplevel 2>/dev/null)"; then
    echo "error: $REPO is not inside a git checkout" >&2
    exit 2
fi
if ! ORIGIN_URL="$(git -C "$REPO_TOP" remote get-url origin 2>/dev/null)"; then
    echo "error: $REPO_TOP has no origin remote" >&2
    exit 2
fi

# Never show the origin URL: it can carry a user name and a token.
redact() { sed 's#://[^/@]*@#://***@#g'; }

TMP="$(mktemp -d)"
cleanup() {
    if [ "$KEEP" -eq 1 ]; then
        echo "kept: $TMP"
    else
        rm -rf "$TMP"
    fi
}
trap cleanup EXIT

RESULT=pass
check() {
    # check <pass|fail|info> <message>
    echo "$1: $2"
    if [ "$1" = fail ]; then RESULT=fail; fi
}

# A local clone is quick and only reads the checkout. Its origin then points at the real
# server, and the clone's own origin/HEAD (copied from the checkout, so possibly any branch)
# is replaced with what the server says, as a fresh clone of the server would have it.
CLONE="$TMP/repo"
git clone -q "$REPO_TOP" "$CLONE"
git -C "$CLONE" remote set-url origin "$ORIGIN_URL"
git -C "$CLONE" remote set-head origin --delete >/dev/null 2>&1 || true
GIT_TERMINAL_PROMPT=0 git -C "$CLONE" remote set-head origin --auto >/dev/null 2>&1 || true
# The clone starts on the checkout's branch. Its files are above the new worktree, so leave it
# for the default branch, as the server has it.
GIT_TERMINAL_PROMPT=0 git -C "$CLONE" fetch -q origin >/dev/null 2>&1 || true
git -C "$CLONE" checkout -q --detach refs/remotes/origin/HEAD >/dev/null 2>&1 || true

SLUG="try-sdd-$(date +%Y%m%d%H%M%S)"
echo "== start-work.sh --slug $SLUG${BASE:+ --base $BASE}"
rc=0
out="$( cd "$CLONE" && bash "$START_WORK" --slug "$SLUG" ${BASE:+--base "$BASE"} 2>"$TMP/err" )" || rc=$?
printf '%s\n' "$out"
if [ "$rc" -ne 0 ]; then
    redact <"$TMP/err" >&2
    if grep -q 'has active spec change' "$TMP/err"; then
        echo "refused: start-work refused to start, as shown above"
        echo "RESULT=refused"
        exit 3
    fi
    check fail "start-work.sh exited with $rc"
    echo "RESULT=$RESULT"
    exit 1
fi

if grep -qx 'SDD=spec-driven' <<<"$out"; then
    check pass "the repository is detected as spec-driven"
else
    check fail "SDD=spec-driven missing: .claude/sdd-workflow.md isn't on the base branch"
fi
WORKTREE_LINE="$(grep '^WORKTREE_PATH=' <<<"$out" || true)"
if [ -z "$WORKTREE_LINE" ]; then
    check fail "no WORKTREE_PATH= line"
    echo "RESULT=$RESULT"
    exit 1
fi
WORKTREE="$CLONE/${WORKTREE_LINE#WORKTREE_PATH=}"
check pass "a new worktree was created"

echo "== start-work.sh --sdd-setup (npm ci may take a few minutes)"
rc=0
setup_out="$( cd "$WORKTREE" && bash "$START_WORK" --sdd-setup 2>"$TMP/setup-err" )" || rc=$?
printf '%s\n' "$setup_out"
if [ "$rc" -ne 0 ]; then
    redact <"$TMP/setup-err" >&2
    check fail "--sdd-setup exited with $rc"
elif grep -q '^sdd: note: setup is left to you, because files outside this branch' <<<"$setup_out"; then
    check info "setup was left to the user because of the files the note above names"
    if [ "$RESULT" = pass ]; then RESULT=left; fi
elif grep -q '^sdd: note: setup is left to you' <<<"$setup_out"; then
    check info "setup was left to the user (see the note above); expected only off the default branch"
    if [ -z "$BASE" ]; then
        check fail "setup was skipped from the default base; the note above says why"
    fi
elif grep -q '^sdd: warning:' <<<"$setup_out"; then
    redact <"$TMP/setup-err" >&2
    check fail "setup printed a warning (see above)"
else
    check pass "setup ran without warnings"
    if [ -n "$(cd "$WORKTREE" && find .claude -iname '*propose*' 2>/dev/null | head -n 1)" ]; then
        check pass "/opsx:propose was generated in the worktree"
    else
        check fail "no /opsx:propose command or skill under .claude in the worktree"
    fi
fi

echo "RESULT=$RESULT"
if [ "$RESULT" = pass ]; then exit 0; fi
if [ "$RESULT" = left ]; then exit 4; fi
exit 1
