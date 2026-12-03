#!/usr/bin/env bash
# sdd smoke test, area azure-pr-failures: sdd-azure-pr merge says why it failed.
# Run it through the runner: bash plugins/sdd/scripts/test_sdd.sh azure-pr-failures
set -euo pipefail
. "$(dirname "$0")/lib.sh"
. "$(dirname "$0")/ado-lib.sh"

ado_setup '{"host":"azure-devops"}'
# Failures: each says why, and ends failed.
ado_scenario "$ahead" && touch "$AZ_FIX/pr.1.fail"
expect_exit 1 apr merge --default main --pr 7
ends failed "az pr show failing"
grep -q 'az repos pr show failed' "$TMP_ROOT/out" && grep -q '^  | ERROR: stub az: pr call 1 failed' "$TMP_ROOT/out" || fail "az's failure not shown"
ado_scenario "$ahead" && echo 'not json' > "$AZ_FIX/pr.json"
expect_exit 1 apr merge --default main --pr 7
ends failed "unreadable PR JSON"
grep -q 'sdd-azure.mjs pr failed' "$TMP_ROOT/out" || fail "the helper's failure not named"
ado_scenario "$ahead"
printf '[{"configuration":{"type":{"id":"%s"}},"status":"approved"}]' "$BUILD" > "$AZ_FIX/policies.json"
expect_exit 1 apr merge --default main --pr 7
ends failed "policies without isBlocking"
grep -q 'sdd-azure.mjs policies failed' "$TMP_ROOT/out" && grep -q 'isBlocking' "$TMP_ROOT/out" || fail "the policies failure not explained"
# Right before completing: a push, a recompute, an az failure.
ado_scenario "$ahead"
sha_a="$sha_b" pr_json sourceRefName '"refs/heads/archive/c-one"' > "$AZ_FIX/pr.2.json"
expect_exit 1 apr merge --default main --pr 7
grep -q "head is no longer $ahead" "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "a push after the verify not refused"; }
ends refused "a push after the verify"
no_patch "a push after the verify"
ado_scenario "$ahead"
sha_a="$ahead" pr_json sourceRefName '"refs/heads/archive/c-one"' mergeStatus '"queued"' > "$AZ_FIX/pr.2.json"
expect_exit 1 apr merge --default main --pr 7
ends behind "a recompute right before completing"
no_patch "a recompute"
ado_scenario "$ahead" && touch "$AZ_FIX/pr.2.fail"
expect_exit 1 apr merge --default main --pr 7
ends failed "az failing right before completing"
no_patch "an az failure right before completing"
# The completion: refused, abandoned, failed, still pending, or landing something else.
# Once the PATCH is sent, the PR may complete whatever this run sees: every end but completed
# keeps the verified commit, by a ref the output names.
clear_refs() { git -C "$awc" for-each-ref --format='%(refname)' refs/sdd/ | while read -r x; do git -C "$awc" update-ref -d "$x"; done; }
kept_ref() { # what: exactly one ref kept, at the verified head, and named
    local kept
    kept="$(git -C "$awc" for-each-ref --format='%(refname) %(objectname)' refs/sdd/)"
    [ "$(printf '%s\n' "$kept" | grep -c .)" = 1 ] && [ "${kept#* }" = "$ahead" ] || { echo "$kept"; fail "$1: no ref kept to the verified commit"; }
    grep -qF "kept as ${kept% *}" "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "$1: the kept ref not named"; }
    clear_refs
}
clear_refs
ado_scenario "$ahead" && touch "$AZ_FIX/refuse"
expect_exit 1 apr merge --default main --pr 7
grep -q '^  | ERROR: TF401181' "$TMP_ROOT/out" || fail "az's refusal not shown"
ends failed "a refused completion"
kept_ref "a refused completion"
ado_scenario "$ahead"
sha_a="$ahead" pr_json status '"abandoned"' > "$AZ_FIX/done.json"
expect_exit 1 apr merge --default main --pr 7
ends refused "an abandoned PR"
clear_refs
ado_scenario "$ahead"
sha_a="$ahead" pr_json mergeStatus '"failure"' > "$AZ_FIX/done.json"
expect_exit 1 apr merge --default main --pr 7
ends failed "a failed merge"
clear_refs
grep -q 'merge status failure' "$TMP_ROOT/out" || fail "the failed merge status not named"
ado_scenario "$ahead"
sha_a="$ahead" pr_json mergeStatus '"queued"' > "$AZ_FIX/done.json"
expect_exit 1 apr merge --default main --pr 7
ends timeout "a completion that never finishes"
kept_ref "a completion that never finishes"
ado_scenario "$ahead"
sha_a="$ahead" pr_json status '"completed"' lastMergeTargetCommit "{\"commitId\":\"$sha_b\"}" > "$AZ_FIX/done.json"
expect_exit 1 apr merge --default main --pr 7
ends unverified "a completion against another target"
kept_ref "an unverified completion"
# A run's ref is its own: a ref already there, by the name earlier versions used, is never
# touched, and a completed run leaves nothing behind.
git -C "$awc" update-ref refs/sdd/archive-head "$plain"
ado_scenario "$ahead"
apr merge --default main --pr 7 >/dev/null || fail "a run with refs/sdd/archive-head already there"
[ "$(git -C "$awc" for-each-ref --format='%(refname) %(objectname)' refs/sdd/)" = "refs/sdd/archive-head $plain" ] \
    || { git -C "$awc" for-each-ref refs/sdd/; fail "a run touched another ref, or left its own"; }
git -C "$awc" update-ref -d refs/sdd/archive-head
# Right before completing, a build queued again is a wait to run again, not a refusal.
ado_scenario "$ahead"
printf '[%s]' "$(pol $BUILD running)" > "$AZ_FIX/policies.2.json"
expect_exit 1 apr merge --default main --pr 7
ends timeout "a build queued again right before completing"
grep -q 'run again once it finishes' "$TMP_ROOT/out" || fail "the requeued build not explained"
no_patch "a build queued again right before completing"
# verify that can't run here is this checkout's failure, never a verdict on the PR.
ado_scenario "$ahead"
mv "$awc/node_modules/@fission-ai/openspec/bin/openspec.js" "$TMP_ROOT/openspec.js.away"
expect_exit 1 apr merge --default main --pr 7
mv "$TMP_ROOT/openspec.js.away" "$awc/node_modules/@fission-ai/openspec/bin/openspec.js"
ends failed "verify unable to run"
grep -q 'OpenSpec is not installed' "$TMP_ROOT/out" && grep -q 'verify could not run' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "a local verify failure not explained"; }
! grep -q 'not a mechanical archive' "$TMP_ROOT/out" || fail "a local verify failure blamed the PR"
no_patch "verify unable to run"
# Only verify's success, right after the comparison of the tip with the verified head, passes.
fake_verify() { # the lines the fake sdd-archive.sh prints, its exit status (default 0)
    git -C "$awc" update-index --skip-worktree scripts/sdd/sdd-archive.sh
    printf '#!/usr/bin/env bash\nprintf "%%s\\n" %s\nexit %s\n' "$1" "${2:-0}" > "$awc/scripts/sdd/sdd-archive.sh"
    ado_scenario "$ahead"
    expect_exit 1 apr merge --default main --pr 7
    git -C "$awc" update-index --no-skip-worktree scripts/sdd/sdd-archive.sh
    git -C "$awc" checkout -q -- scripts/sdd/sdd-archive.sh
    ends refused "verify printing: $1"
    no_patch "verify printing: $1"
}
fake_verify "'archive-mechanical: success'"
fake_verify "'- compared base $atip with result $ahead' 'archive-mechanical: success' 'extra'"
fake_verify "'- compared base $sha_b with result $ahead' 'archive-mechanical: success'"
fake_verify "'- compared base $atip with result $sha_b' 'archive-mechanical: success'"
# Attack: a success that verify's own exit status contradicts, a failure after a success, a
# success with something after it on the line, or for an abbreviated commit.
fake_verify "'- compared base $atip with result $ahead' 'archive-mechanical: success'" 1
fake_verify "'- compared base $atip with result $ahead' 'archive-mechanical: success' 'archive-mechanical: failure'"
fake_verify "'- compared base $atip with result $ahead' 'archive-mechanical: success x'"
fake_verify "'- compared base ${atip:0:12} with result $ahead' 'archive-mechanical: success'"
# Attack: a PR titled "Archive..." from an ordinary branch: find lists it (the title is how a
# hand-opened archive PR is found), and verify, the gate, refuses it.
ado_scenario "$plain" title '"Archive everything"'
expect_exit 1 apr merge --default main --pr 7
grep -qx 'archive-mechanical: not-an-archive-pr' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "a PR titled Archive was not verified"; }
ends refused "a non-archive PR titled Archive"
no_patch "a non-archive PR titled Archive"
# Attack: a push to the PR's branch after the verify, which Azure DevOps doesn't name as the
# PR's head yet: the branch is read from git right before completing.
ado_scenario "$ahead"
printf 'git -C %s checkout -q archive/c-one && echo late > %s/openspec/late.md && git -C %s add -A && git -C %s commit -q -m late && git -C %s checkout -q main\n' "$ao" "$ao" "$ao" "$ao" "$ao" > "$AZ_FIX/policies.2.hook"
expect_exit 1 apr merge --default main --pr 7
late="$(git -C "$ao" rev-parse archive/c-one)"
git -C "$ao" branch -q -f archive/c-one "$ahead"
[ "$late" != "$ahead" ] || fail "the late push didn't land"
grep -qF "the PR's branch refs/heads/archive/c-one is $late on origin, not the verified $ahead" "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "a push the PR doesn't name yet not caught"; }
ends refused "a push after the verify, not yet the PR's head"
no_patch "a push after the verify, not yet the PR's head"
# The target: Azure DevOps computed the PR's merge against another commit than the verified tip
# (the default branch moved, or the remote git reads is a mirror that lags).
ado_scenario "$ahead"
sha_a="$ahead" tgt_a="$sha_b" pr_json sourceRefName '"refs/heads/archive/c-one"' > "$AZ_FIX/pr.2.json"
expect_exit 1 apr merge --default main --pr 7
ends behind "a PR merged against another target"
grep -q "Azure DevOps computed the PR's merge against $sha_b, not the verified $atip" "$TMP_ROOT/out" || fail "the moved target not explained"
no_patch "a PR merged against another target"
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
pass "sdd-azure-pr merge says why it failed, and stops on a push, a recompute, a moved tip or a refused completion"
