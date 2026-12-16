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
# Azure DevOps computes the PR's merge against the new tip.
atip="$(git -C "$ao" rev-parse main)"
ado_scenario "$ahead"
expect_exit 1 apr merge --default main --pr 7
ends behind "a branch behind the tip"
no_patch "a branch behind the tip"
# git failing is a failure, never a branch behind, and every failure exits 1.
REAL_GIT="$(command -v git)" && export REAL_GIT
gitshim="$TMP_ROOT/gitshim" && mkdir -p "$gitshim"
cat > "$gitshim/git" <<'SHIM'
#!/usr/bin/env bash
# Fails one git command as git does on a broken repository: exit 128.
for a in "$@"; do
    case "$GIT_SHIM_FAIL:$a" in
        merge-base:merge-base) echo "fatal: shim" >&2; exit 128 ;;
        archive-head:refs/sdd/archive-pr-*) [ "$3" != rev-parse ] || { echo "fatal: shim" >&2; exit 128; } ;;
    esac
done
exec "$REAL_GIT" "$@"
SHIM
chmod +x "$gitshim/git"
shimmed() { # what fails, then the merge
    (cd "$awc" && PATH="$gitshim:$azbin:$PATH" GIT_SHIM_FAIL="$1" SDD_AZ_POLL=1 SDD_AZ_WAIT_MERGE=0 bash "$APR" merge --default main --pr 7)
}
ado_scenario "$ahead"
expect_exit 1 shimmed merge-base
ends failed "git merge-base failing"
grep -q 'cannot tell whether .* (git merge-base exited 128)' "$TMP_ROOT/out" && grep -q '^  | fatal: shim' "$TMP_ROOT/out" || fail "a failing merge-base not explained"
no_patch "git merge-base failing"
ado_scenario "$ahead"
expect_exit 1 shimmed archive-head
ends failed "git rev-parse failing"
grep -q 'cannot read the fetched head' "$TMP_ROOT/out" && grep -q '^  | fatal: shim' "$TMP_ROOT/out" || fail "a failing rev-parse not explained"
no_patch "git rev-parse failing"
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
# origin's organization, project and repository must each be read, or nothing is called.
REAL_NODE="$(command -v node)" && export REAL_NODE
nodeshim="$TMP_ROOT/nodeshim" && mkdir -p "$nodeshim"
printf '#!/usr/bin/env bash\n# Fails reading one field of the remote, as a failing node would.\n[ "${1:-}" = -e ] && [ "${4:-}" = organization ] && exit 1\nexec "$REAL_NODE" "$@"\n' > "$nodeshim/node"
chmod +x "$nodeshim/node"
ado_scenario "$ahead"
expect_exit 1 env PATH="$nodeshim:$azbin:$PATH" SDD_AZ_WAIT_MERGE=0 bash -c 'cd "$1" && bash "$2" merge --default main --pr 7' _ "$awc" "$APR"
ends failed "an unread organization"
grep -q "cannot read origin's organization, project and repository" "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "an unread organization not explained"; }
! grep -q '^repos ' "$AZ_LOG" || { cat "$AZ_LOG"; fail "az was called without an organization"; }
pass "sdd-azure-pr merge runs only the lock's OpenSpec from a clean checkout of the tip, stops on a moved tip or failing git, and refuses bad usage"
