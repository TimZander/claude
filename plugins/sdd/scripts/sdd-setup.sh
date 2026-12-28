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
# Its last line, and exit status:
#   sdd-setup: ready            0  set up
#   sdd-setup: left-to-person   1  not run: the `- ` lines above say why
#   sdd-setup: incomplete       3  setup.sh ran, with `sdd: warning:` lines above
#   sdd-setup: failed           3  the check couldn't be made; nothing from the checkout ran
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
root="$(git rev-parse --show-toplevel 2>/dev/null)" && [ -n "$root" ] || failed "git can't read the checkout at $(pwd)"
[ -f .claude/sdd-workflow.md ] || failed "this repository isn't set up for spec-driven development"

# On Windows, programs started from here must not run a git.exe or node.exe of the checkout.
export NoDefaultCurrentDirectoryInExePath=1

# A submodule's origin is one the branch that holds it chose.
[ -z "$(git rev-parse --show-superproject-working-tree 2>/dev/null)" ] \
    || left_to_person "this is a submodule, so its origin is one that the repository holding it names"

answer="$(bash "$here/sdd-default-branch.sh")" || failed "the default branch couldn't be read"
case "$answer" in
    default=*$'\n'source=origin$'\n'*) default="${answer%%$'\n'*}"; default="${default#default=}" ;;
    *) left_to_person "origin didn't say which branch is the default branch, so there is nothing to compare this checkout with" ;;
esac

# The branch as origin has it now. No prompt, and no git hook: core.hooksPath can name a folder of
# the checkout. The full names keep a local branch or tag called origin/<default> out of it.
tracking="refs/remotes/origin/$default"
limit=()
if timeout 1 true >/dev/null 2>&1; then limit=(timeout 120); fi
if ! said="$(GIT_TERMINAL_PROMPT=0 GIT_ASKPASS='' SSH_ASKPASS='' ${limit[@]+"${limit[@]}"} \
    git -c core.hooksPath=/dev/null -c credential.interactive=never \
    fetch --quiet --no-tags --no-recurse-submodules origin "+refs/heads/$default:$tracking" 2>&1 </dev/null)"; then
    printf '%s\n' "$said" | tail -n 3 | sed 's/^/  | /'
    left_to_person "the default branch, $default, couldn't be fetched, so there is nothing to compare this checkout with"
fi

rc=0
node "$here/sdd-setup-check.mjs" "$root" "$tracking" || rc=$?
case "$rc" in
    0) ;;
    1) echo "sdd-setup: left-to-person"; exit 1 ;;
    *) failed "the check of this checkout's install files failed" ;;
esac

echo "sdd: this checkout's install files are $default's; running scripts/sdd/setup.sh"
# setup.sh keeps an install whose lock file is current. Not here: on Windows a branch can hold
# NODE_M~1/, the short name of node_modules, and checking it out writes into an install that is
# there. Without its record setup.sh runs `npm ci`, which starts from an empty folder.
rm -f node_modules/.sdd-lock-sha256
out="$(bash scripts/sdd/setup.sh "$root" 2>&1 </dev/null)" || rc=$?
[ -z "$out" ] || printf '%s\n' "$out"
# No pipe to grep -q: with pipefail, a long output after the warning would hide it.
if [ "$rc" -ne 0 ] || [[ $'\n'"$out" == *$'\n''sdd: warning: '* ]]; then
    echo "sdd-setup: incomplete"
    exit 3
fi
echo "sdd-setup: ready"
