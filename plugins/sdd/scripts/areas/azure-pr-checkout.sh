#!/usr/bin/env bash
# sdd smoke test, area azure-pr-checkout: sdd-azure-pr merge: the lock's OpenSpec, a clean checkout of the tip, git failing, usage, the az extension.
# Run it through the runner: bash plugins/sdd/scripts/test_sdd.sh azure-pr-checkout
set -euo pipefail
. "$(dirname "$0")/lib.sh"
. "$(dirname "$0")/ado-lib.sh"

ado_setup '{"host":"azure-devops"}'
# OpenSpec must be the one the tip's package-lock.json pins: never one a PR branch installed.
os_refused() { # what
    expect_exit 1 apr merge --default main --pr 7
    ends failed "$1"
    grep -q 'npm ci --ignore-scripts' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "$1: no remedy given"; }
    ! grep -q '^archive-mechanical:' "$TMP_ROOT/out" || fail "$1: verify ran"
    no_patch "$1"
    stamp_install "$awc" "$OS_GOOD,$DEP_GOOD" 1.14.1
}
ado_scenario "$ahead"
stamp_install "$awc" "$(lock_entry @fission-ai/openspec 1.14.1 sha512-evil),$DEP_GOOD" 1.14.1
os_refused "OpenSpec installed from another lock"
grep -q '@fission-ai/openspec: installed integrity sha512-evil, the lock pins sha512-good' "$TMP_ROOT/out" || fail "the integrity mismatch not named"
stamp_install "$awc" "$OS_GOOD,$(lock_entry dep 9.9.9 sha512-dep)" 1.14.1
os_refused "a dependency installed from another lock"
stamp_install "$awc" "$OS_GOOD,$DEP_GOOD,$(lock_entry extra 1.0.0 sha512-x)" 1.14.1
os_refused "a package the lock doesn't name"
stamp_install "$awc" "$OS_GOOD,$DEP_GOOD" 1.15.0
os_refused "an OpenSpec whose own version differs"
rm "$awc/node_modules/.package-lock.json"
os_refused "no record of an npm install"
grep -q 'node_modules has no record of an npm install' "$TMP_ROOT/out" || fail "the missing record not named"
grep -q '^repos pr show' "$AZ_LOG" && fail "the PR was read before the install was checked"
# The lock is the tip's commit's, never the working tree's: a lock edited under skip-worktree
# to match a PR's install doesn't pass.
ado_scenario "$ahead"
git -C "$awc" update-index --skip-worktree package-lock.json
lock_file "$awc" "$(lock_entry @fission-ai/openspec 1.14.1 sha512-evil),$DEP_GOOD"
stamp_install "$awc" "$(lock_entry @fission-ai/openspec 1.14.1 sha512-evil),$DEP_GOOD" 1.14.1
os_refused "a working-tree lock that isn't the tip's"
git -C "$awc" update-index --no-skip-worktree package-lock.json
git -C "$awc" checkout -q -- package-lock.json
# A record npm 6 wrote, or one that isn't JSON: the helper fails, and the remedy says so.
ado_scenario "$ahead"
echo 'not json' > "$awc/node_modules/.package-lock.json"
os_refused "an unreadable install record"
grep -q 'sdd-azure.mjs installed failed' "$TMP_ROOT/out" && grep -q 'npm 7 or later' "$TMP_ROOT/out" || fail "the helper failure's remedy"
# npm ci prefers npm-shrinkwrap.json, so its pins count, not package-lock.json's. No lock at all
# pins nothing.
relock() { # what to do in the origin's main, commit message
    (cd "$ao" && eval "$1" && git add -A && git commit -q -m "$2")
    git -C "$awc" pull -q
}
relock 'cp package-lock.json npm-shrinkwrap.json' shrinkwrap
lock_file "$ao" "$(lock_entry @fission-ai/openspec 1.14.1 sha512-evil),$DEP_GOOD"
relock : 'another package-lock.json'
ado_scenario "$ahead"
expect_exit 1 apr merge --default main --pr 7
ends behind "an install from npm-shrinkwrap.json"
relock 'git rm -q npm-shrinkwrap.json' 'no shrinkwrap'
ado_scenario "$ahead"
os_refused "an install from a lock that only npm-shrinkwrap.json pinned"
relock 'git rm -q package-lock.json' 'no lock'
ado_scenario "$ahead"
expect_exit 1 apr merge --default main --pr 7
ends failed "no lock file"
grep -q 'main has no package-lock.json, so nothing pins the OpenSpec CLI' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "a missing lock not explained"; }
ado_setup '{"host":"azure-devops"}'
# Only from a clean checkout of the tip.
ado_scenario "$ahead"
echo dirty > "$awc/dirty.txt"
expect_exit 1 apr merge --default main --pr 7
grep -q 'clean checkout of main' "$TMP_ROOT/out" || fail "a dirty checkout ran"
ends failed "a dirty checkout"
# GIT_DIR and GIT_WORK_TREE naming a clean clone don't make this checkout a clean one.
git clone -q "$ao" "$TMP_ROOT/clean-clone"
ado_scenario "$ahead"
(
    GIT_DIR="$(node_path "$TMP_ROOT/clean-clone/.git")" GIT_WORK_TREE="$(node_path "$TMP_ROOT/clean-clone")"
    export GIT_DIR GIT_WORK_TREE
    expect_exit 1 apr merge --default main --pr 7
)
grep -q 'clean checkout of main' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "GIT_WORK_TREE hid a dirty checkout"; }
ends failed "a dirty checkout, with GIT_WORK_TREE naming a clean one"
rm "$awc/dirty.txt"
# A failing ls-remote is a failure, not a branch behind.
ado_scenario "$ahead"
mv "$ao" "$ao.away"
expect_exit 1 apr merge --default main --pr 7
mv "$ao.away" "$ao"
ends failed "an unreadable origin"
grep -q 'cannot read origin' "$TMP_ROOT/out" || fail "an unreadable origin not explained"
# The default branch moves while the policies are read; then the archive branch is behind it.
ado_scenario "$ahead"
printf 'echo more > %s/more.txt && git -C %s add more.txt && git -C %s commit -q -m more\n' "$ao" "$ao" "$ao" > "$AZ_FIX/policies.2.hook"
expect_exit 1 apr merge --default main --pr 7
ends behind "the tip moving before completing"
grep -q 'main moved since the verify' "$TMP_ROOT/out" || fail "the moved tip not explained"
no_patch "a moved tip"
git -C "$awc" pull -q
# Azure DevOps leaves the PR's merge computed against the old tip: said at once, with no wait.
ado_scenario "$ahead"
WM=60 expect_exit 1 apr merge --default main --pr 7
ends behind "a branch behind the tip, its merge not recomputed"
grep -q 'behind main .*merge main into it, push, and run again' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "a branch behind the tip: no remedy"; }
[ "$(cat "$AZ_FIX/pr.count")" = 1 ] || fail "a branch behind the tip was waited for"
# Azure DevOps computes the PR's merge against the new tip.
atip="$(git -C "$ao" rev-parse main)"
ado_scenario "$ahead"
expect_exit 1 apr merge --default main --pr 7
ends behind "a branch behind the tip"
no_patch "a branch behind the tip"
# git failing is a failure, never a branch behind, and every failure exits 1.
node_shim
shimmed() { # the git arguments that fail, then the merge
    NODE_OPTIONS="$SHIM" SDD_FAKE_GIT="$1" apr merge --default main --pr 7
}
ado_scenario "$ahead"
expect_exit 1 shimmed merge-base
ends failed "git merge-base failing"
grep -q 'cannot tell whether .* (git merge-base exited 128)' "$TMP_ROOT/out" && grep -q '^  | fatal: merge-base refused' "$TMP_ROOT/out" || fail "a failing merge-base not explained"
no_patch "git merge-base failing"
ado_scenario "$ahead"
expect_exit 1 shimmed 'rev-parse --verify --end-of-options'
ends failed "git rev-parse failing"
grep -q 'cannot read the fetched head' "$TMP_ROOT/out" && grep -q '^  | fatal: rev-parse .* refused' "$TMP_ROOT/out" || fail "a failing rev-parse not explained"
no_patch "git rev-parse failing"
# Neither is a dirty checkout: git's own reason is given.
for words in 'rev-list -1 --end-of-options HEAD' 'status --porcelain'; do
    ado_scenario "$ahead"
    expect_exit 1 shimmed "$words"
    ends failed "git $words failing"
    grep -q "^  | fatal: $words refused" "$TMP_ROOT/out" && ! grep -q 'clean checkout of' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "a failing git $words not explained"; }
    no_patch "git $words failing"
done
expect_exit 2 apr merge --default main
expect_exit 2 apr merge --default 'main;x' --pr 7
SDD_AZ_POLL=0 expect_exit 2 bash -c 'cd "$1" && SDD_AZ_POLL=0 bash "$2" merge --default main --pr 7' _ "$awc" "$APR"
grep -q 'SDD_AZ_POLL must be a whole number of seconds, at least 1' "$TMP_ROOT/out" || fail "a zero poll interval accepted"
# A wait is bounded, and a number too large for bash is a usage error, not a crash.
for setting in SDD_AZ_POLL=99999999999999999999 SDD_AZ_WAIT_POLICIES=86401; do
    expect_exit 2 env PATH="$azbin:$PATH" "$setting" bash -c 'cd "$1" && bash "$2" merge --default main --pr 7' _ "$awc" "$APR"
    grep -q "${setting%%=*} must be a whole number of seconds, at least [01] and at most 86400" "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "not refused as a usage error: $setting"; }
done
# Options belong to a mode, once each; branch names follow the helper's rule.
expect_exit 2 apr merge --default main --pr 7 --title x
expect_exit 2 apr merge --default main --pr 7 --pr 8
expect_exit 2 apr find --default main --pr 7
expect_exit 2 apr find --default main --bypass-reviewers
expect_exit 2 apr find --default main --default main
expect_exit 2 apr open --default main --source archive/x --title t --description-file "$APR" --no-merge
for name in 'a..b' 'a//b' 'main/' 'main.lock'; do
    expect_exit 2 apr merge --default "$name" --pr 7
    expect_exit 2 apr open --default main --source "$name" --title t --description-file "$APR"
done
# Before anything else, az's azure-devops extension: without it, a warning with the remedy, and
# the run goes on (az may install it on first use).
ado_scenario "$ahead" && touch "$AZ_FIX/no-extension"
apr merge --default main --pr 7 > "$TMP_ROOT/out" 2>&1 || true
grep -q '^repos pr show' "$AZ_LOG" || { cat "$TMP_ROOT/out"; fail "a missing extension stopped the run"; }
grep -q "^- warning: az's azure-devops extension is not installed.*az extension add --name azure-devops" "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "the missing extension's remedy"; }
[ "$(sed -n 1p "$AZ_LOG")" = 'extension show --name azure-devops -o json' ] || { cat "$AZ_LOG"; fail "the extension not checked first"; }
echo '[]' > "$AZ_FIX/list.json"
expect_exit 0 apr find --default main
grep -q 'az extension add --name azure-devops' "$TMP_ROOT/out" || fail "find without the extension"
# An empty first page needs no second read: pr=none.
[ "$(tail -n 1 "$TMP_ROOT/out")" = pr=none ] || { cat "$TMP_ROOT/out"; fail "an empty list is not pr=none"; }
[ "$(grep -c '^repos pr list' "$AZ_LOG")" = 1 ] || { cat "$AZ_LOG"; fail "an empty first page read again"; }
# origin must be an Azure Repos remote, or nothing is called.
ado_scenario "$ahead"
git -C "$awc" config remote.origin.url "$ao"
expect_exit 1 apr merge --default main --pr 7
git -C "$awc" config remote.origin.url "$ADO_URL"
ends failed "an origin that isn't on Azure Repos"
grep -q 'origin is not an Azure Repos remote' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "another origin not explained"; }
! grep -q '^repos ' "$AZ_LOG" || { cat "$AZ_LOG"; fail "az was called for another origin"; }
# az not on PATH, a node that can't start the script, and a missing script: each is said, and
# merge still ends with its state line.
expect_exit 1 env PATH="$(dirname "$(command -v node)"):$(dirname "$(command -v git)")" "$BASH" "$APR" merge --default main --pr 7
if grep -q 'az is not installed' "$TMP_ROOT/out"; then ends failed "az not installed"; else echo "note: az is in the same folder as node or git here: its absence isn't tested"; fi
expect_exit 1 env NODE_OPTIONS=--no-such-option bash "$APR" merge --default main --pr 7
ends failed "a node that can't start"
grep -q '^- node stopped with status' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "a node that can't start not explained"; }
mkdir -p "$TMP_ROOT/alone" && cp "$APR" "$TMP_ROOT/alone/"
expect_exit 1 bash "$TMP_ROOT/alone/sdd-azure-pr.sh" merge --default main --pr 7
ends failed "a missing sdd-azure-pr.mjs"
grep -q 'is missing: re-run /sdd:init' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "a missing sdd-azure-pr.mjs not explained"; }
# A signal while it waits: the state line comes last, and the ref it fetched into is gone.
# A fresh origin: the archive branch above is behind its default branch by now.
ado_setup '{"host":"azure-devops"}'
ado_scenario "$ahead"
printf '[%s]' "$(pol $BUILD running)" > "$AZ_FIX/policies.json"
(cd "$awc" && PATH="$azbin:$PATH" SDD_AZ_POLL=60 SDD_AZ_WAIT_POLICIES=600 exec bash "$APR" merge --default main --pr 7) > "$TMP_ROOT/out" 2>&1 &
merging=$!
for _ in $(seq 100); do [ ! -f "$AZ_FIX/policies.count" ] || break; sleep 0.2; done
[ -f "$AZ_FIX/policies.count" ] || { cat "$TMP_ROOT/out"; fail "test setup: the merge never waited for the build"; }
[ -n "$(git -C "$awc" for-each-ref refs/sdd/)" ] || fail "test setup: the merge fetched no ref"
sleep 1; kill -TERM "$merging"
got=0; wait "$merging" || got=$?
[ "$got" = 1 ] || { cat "$TMP_ROOT/out"; fail "a stopped merge exited $got"; }
ends failed "a merge stopped by a signal"
[ -z "$(git -C "$awc" for-each-ref refs/sdd/)" ] || fail "a stopped merge left its ref"
! grep -q 'may have merged' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "a merge stopped before the completion says it may have merged"; }
no_patch "a merge stopped while it waits"
# While az completes the PR: that ends first, and the output says the PR may have merged.
ado_scenario "$ahead"
sed 's/^            patch)$/            patch) touch "$F\/patching"; sleep 2/' "$azbin/az" > "$TMP_ROOT/slow-az" && cp "$TMP_ROOT/slow-az" "$azbin/az"
grep -q patching "$azbin/az" || fail "test setup: az's completion isn't slow"
(cd "$awc" && PATH="$azbin:$PATH" SDD_AZ_POLL=1 exec bash "$APR" merge --default main --pr 7) > "$TMP_ROOT/out" 2>&1 &
merging=$!
for _ in $(seq 100); do [ ! -f "$AZ_FIX/patching" ] || break; sleep 0.2; done
kill -TERM "$merging"
got=0; wait "$merging" || got=$?
[ "$got" = 1 ] && [ -f "$AZ_FIX/patched" ] || { cat "$TMP_ROOT/out"; fail "a merge stopped while completing exited $got, or stopped az"; }
ends failed "a merge stopped while completing"
grep -q 'the completion was being sent or had been, so the PR may have merged' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "a merge stopped while completing doesn't say so"; }
# While az opens a PR.
ado_scenario "$ahead" && touch "$AZ_FIX/slow" && echo '{"pullRequestId":12}' > "$AZ_FIX/created.json"
echo x > "$TMP_ROOT/desc.md"
(cd "$awc" && PATH="$azbin:$PATH" exec bash "$APR" open --default main --source archive/c-one --title t --description-file "$TMP_ROOT/desc.md") > "$TMP_ROOT/out" 2>&1 &
opening=$!
for _ in $(seq 100); do [ ! -f "$AZ_FIX/posting" ] || break; sleep 0.2; done
kill -TERM "$opening"
got=0; wait "$opening" || got=$?
[ "$got" = 1 ] && grep -q 'stopped by a signal' "$TMP_ROOT/out" && grep -q 'the PR may have been opened: run .find.' "$TMP_ROOT/out" && [ -f "$AZ_FIX/create-body.json" ] || { cat "$TMP_ROOT/out"; fail "an open stopped while opening doesn't say the PR may be open"; }
[ -n "$(git -C "$awc" for-each-ref refs/sdd/)" ] || fail "a merge stopped while completing kept no ref"
pass "sdd-azure-pr merge runs only the lock's OpenSpec from a clean checkout of the tip, stops on a moved tip or failing git, and refuses bad usage"
