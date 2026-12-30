#!/usr/bin/env bash
# Sets this checkout up for spec-driven development, for /sdd:setup, when everything that would
# run is the default branch's. Run from anywhere inside the checkout; it takes no arguments.
#
#   bash sdd-setup.sh
#
# The checkout's scripts/sdd/setup.sh installs the OpenSpec CLI its lock file pins, and runs it.
# On a branch nobody has read, that is the branch's code with your credentials. So this script,
# the plugin's own, first fetches origin's default branch and has sdd-setup-check.mjs compare the
# files that decide what runs, as they are on disk, with that branch's (its header lists them).
# Only when they are the same does it run setup.sh. Where the branch is, and what else it
# changes, doesn't matter. When they differ, nothing from the checkout runs.
#
# It trusts origin: its default branch is taken as reviewed. In a clone of somebody else's fork,
# that is their word alone, so it prints which origin it compared with.
#
# setup.sh installs with `npm ci`, which replaces the checkout's whole node_modules.
#
# Its last line, and exit status:
#   sdd-setup: ready            0  OpenSpec is installed and its commands generated, those the
#                                  user's OpenSpec settings ask for; a `sdd: warning:` line above
#                                  is about something else
#   sdd-setup: left-to-person   1  not run: the `- ` lines above say what a person has to look at
#   sdd-setup: incomplete       3  setup.sh ran, and OpenSpec or its commands are missing: the
#                                  `sdd: warning:` and `- ` lines above say why
#   sdd-setup: failed           3  the check couldn't be made, for the reason in the `- ` line;
#                                  nothing from the checkout ran
# A bad argument: this text on stderr, exit 2.

set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

if [ $# -gt 0 ]; then
    echo "sdd-setup: unexpected argument: $*" >&2
    sed -n '2,/^$/p' "$0" | sed 's/^# \{0,1\}//' >&2
    exit 2
fi

failed() { echo "- $1"; echo "sdd-setup: failed"; exit 3; }
left_to_person() { echo "- $1"; echo "sdd-setup: left-to-person"; exit 1; }
# What a program said, on one line, for a `- ` line.
one_line() { printf '%s' "$1" | tail -n 3 | tr '\r\n\t' '   ' | tr -cd '\40-\176'; }
# An answer is read from stdout alone: bash warns on stderr of a locale the machine lacks, and git
# of much else. This is where stderr goes, to be given as the reason of a failure.
tmp="$(mktemp -d)" || failed "no temporary folder could be made"
trap 'rm -rf "$tmp"' EXIT

command -v node >/dev/null 2>&1 || failed "node isn't on the PATH; sdd needs Node.js ^22.13.0 || >=23.5.0"
# The checkout is the nearest folder up with .git, a name no branch can hold. Git isn't asked from
# here: a branch's folder can itself look like a repository (HEAD, objects/, refs/, config), and
# git would then obey that config, its ssh command included.
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_CONFIG
root="$(pwd -P)"
while [ ! -e "$root/.git" ]; do
    up="${root%/*}"
    [ -n "$up" ] && [ "$up" != "$root" ] || failed "$(pwd) is not in a git checkout"
    root="$up"
done
cd "$root"
root="$(git rev-parse --show-toplevel 2>"$tmp/err")" && [ -n "$root" ] || failed "git can't read the checkout at $(pwd): $(one_line "$(cat "$tmp/err")")"
[ -f .claude/sdd-workflow.md ] || failed "this repository isn't set up for spec-driven development"

# On Windows, programs started from here must not run a git.exe or node.exe of the checkout.
export NoDefaultCurrentDirectoryInExePath=1

# A submodule's origin is one the branch that holds it chose. Git knows a submodule only by asking
# the folder above, which misses a linked worktree of one, one whose branch is no longer checked
# out, and one in a folder that looks like a repository. But git also keeps a submodule's git
# folder in modules/ of the git folder it belongs to, with its core.worktree set.
in_submodule() { # its common git folder
    local above f
    above="$(git rev-parse --show-superproject-working-tree 2>/dev/null)" && [ -z "$above" ] || return 0
    for f in "$1/config" "$1/config.worktree"; do
        [ -z "$(git config --file "$f" --get core.worktree 2>/dev/null || true)" ] || return 0
    done
    above="$1"
    while [[ "$above" == */modules/* ]]; do
        above="${above%/modules/*}"
        [ ! -e "$above/HEAD" ] || return 0
    done
    return 1
}
common="$(git rev-parse --git-common-dir 2>/dev/null)" && common="$(cd "$common" && pwd -P)" || failed "git can't say where this checkout's git folder is"
if in_submodule "$common"; then
    left_to_person "this is a submodule (or has core.worktree set), so its origin may be one that another repository's branch names"
fi

answer="$(bash "$here/sdd-default-branch.sh" 2>"$tmp/err")" || failed "the default branch couldn't be read: $(one_line "$(cat "$tmp/err")")"
case "$answer" in
    default=*$'\n'source=origin$'\n'*) default="${answer%%$'\n'*}"; default="${default#default=}" ;;
    *) failed "origin couldn't be asked for its default branch (${answer##*reason=}), so there is nothing to compare this checkout with" ;;
esac

# For every program that may ask origin something: git and ssh can't prompt. As in
# sdd-default-branch.sh, an ssh that the user set up is left as it is, and may.
quiet=(env GIT_TERMINAL_PROMPT=0 GIT_ASKPASS= SSH_ASKPASS=)
if [ -z "${GIT_SSH_COMMAND:-}${GIT_SSH:-}${GIT_SSH_VARIANT:-}" ] \
    && [ -z "$(git config --get core.sshCommand || true)$(git config --get ssh.variant || true)" ]; then
    quiet+=("GIT_SSH_COMMAND=ssh -o BatchMode=yes -o ConnectTimeout=15 -o ServerAliveInterval=15 -o ServerAliveCountMax=4")
fi
# The branch as origin has it now. No git hook: core.hooksPath can name a folder of
# the checkout. The full names keep a local branch or tag called origin/<default> out of it.
# Without a working `timeout` (stock macOS), a transfer that stalls is still cut off.
tracking="refs/remotes/origin/$default"
limit=()
if timeout 1 true >/dev/null 2>&1; then limit=(timeout 120); fi
fetched=0
said="$("${quiet[@]}" ${limit[@]+"${limit[@]}"} \
    git -c core.hooksPath=/dev/null -c credential.interactive=never -c http.lowSpeedLimit=1 -c http.lowSpeedTime=30 \
    fetch --quiet --no-tags --no-recurse-submodules origin "+refs/heads/$default:$tracking" 2>&1 </dev/null)" || fetched=$?
if [ "$fetched" -ne 0 ]; then
    [ "$fetched" -ne 124 ] || said="no answer within 120 seconds"
    failed "the default branch, $default, couldn't be fetched, so there is nothing to compare this checkout with: $(one_line "$said")"
fi

# Node starts in the plugin's folder: a version manager's node obeys files of the folder it starts
# in, and those aren't checked yet. `same` has to be said: a damaged script can exit 0, too.
rc=0
said="$(cd "$here" && "${quiet[@]}" node ./sdd-setup-check.mjs "$root" "$tracking" </dev/null)" || rc=$?
case "$rc:$said" in
    0:same) ;;
    20:"- "*) printf '%s\n' "$said"; echo "sdd-setup: left-to-person"; exit 1 ;;
    3:"- "*) printf '%s\n' "$said"; echo "sdd-setup: failed"; exit 3 ;;
    *) failed "the check of this checkout's install files broke off (exit status $rc; any error is above). The sdd plugin may be damaged: reinstall it" ;;
esac

# openspec init deletes old prompts from the user's own Codex folder when the checkout seems to
# replace them, so it gets an empty one.
mkdir "$tmp/codex"
# setup.sh keeps an install whose lock file is current. Not here: on Windows a branch can hold
# NODE_M~1/, the short name of node_modules, and checking it out writes into an install that is
# there. Without its record setup.sh runs `npm ci`, which starts from an empty folder. It writes
# the record again once npm has succeeded.
record=node_modules/.sdd-lock-sha256
said="$(rm -rf "$record" 2>&1)" || failed "$record couldn't be deleted, so an old install could be kept: $(one_line "$said")"

# The address without a user name, a password or a query, which can hold a token.
from="$(git remote get-url origin 2>/dev/null | sed -E 's#^([A-Za-z0-9+.-]+://)[^/]*@#\1#; s/[?#].*//' | tr -cd '\40-\176')"
echo "sdd: this checkout's install files are those of $default at $from; running scripts/sdd/setup.sh"
[ ! -d node_modules ] || echo "sdd: node_modules is installed again from the lock file; if the project needs its packages' install scripts, a person runs \`npm rebuild\`"
rc=0
out="$(CODEX_HOME="$tmp/codex" bash scripts/sdd/setup.sh "$root" 2>&1 </dev/null)" || rc=$?
[ -z "$out" ] || printf '%s\n' "$out"

# setup.sh is the repository's, of any version since 0.5.2. They all exit 0 and write the record
# after an install, but only later ones say that generating the commands was skipped in CI.
is_set() { case "$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')" in '' | false | 0) return 1 ;; esac; }
missing=0
if [ "$rc" -ne 0 ]; then
    echo "- scripts/sdd/setup.sh ended with exit status $rc"
    missing=1
elif [ ! -f "$record" ]; then
    echo "- OpenSpec wasn't installed"
    missing=1
elif is_set "${CI:-}" || is_set "${TF_BUILD:-}"; then
    echo "- CI or TF_BUILD is set, so OpenSpec's commands weren't generated"
    missing=1
fi
# No pipe to grep -q: with pipefail, a long output after the warning would hide it.
case $'\n'"$out" in
    *$'\n'"sdd: warning: generating OpenSpec's agent skills failed"* | *$'\n'"sdd: warning: OpenSpec's agent skills were not generated"*) missing=1 ;;
esac
if [ $missing -ne 0 ]; then
    echo "sdd-setup: incomplete"
    exit 3
fi
echo "sdd-setup: ready"
