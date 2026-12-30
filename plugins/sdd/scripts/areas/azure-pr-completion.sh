#!/usr/bin/env bash
# sdd smoke test, area azure-pr-completion: sdd-azure-pr merge: every end but completed keeps the verified commit by a named ref.
# Run it through the runner: bash plugins/sdd/scripts/test_sdd.sh azure-pr-completion
set -euo pipefail
. "$(dirname "$0")/lib.sh"
. "$(dirname "$0")/ado-lib.sh"

ado_setup '{"host":"azure-devops"}'
# The completion: refused, abandoned, failed, still pending, or landing something else.
# Once the PATCH is sent, the PR may complete whatever this run sees: every end but completed
# keeps the verified commit, by a ref the output names.
clear_refs() { git -C "$awc" for-each-ref --format='%(refname)' refs/sdd/ | while read -r x; do git -C "$awc" update-ref -d "$x"; done; }
kept_ref() { # what: exactly one ref kept, at the verified head, and named
    local kept
    kept="$(git -C "$awc" for-each-ref --format='%(refname) %(objectname)' refs/sdd/)"
    [ "$(printf '%s\n' "$kept" | grep -c .)" = 1 ] && [ "${kept#* }" = "$ahead" ] || { echo "$kept"; fail "$1: no ref kept to the verified commit"; }
    grep -qF "kept as ${kept% *}" "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "$1: the kept ref not named"; }
    grep -qF 'since completing deletes the source branch when it is an archive/ branch' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "$1: why the ref is kept"; }
    clear_refs
}
clear_refs
ado_scenario "$ahead" && touch "$AZ_FIX/refuse"
expect_exit 1 apr merge --default main --pr 7
grep -q '^  | ERROR: .*TF401181' "$TMP_ROOT/out" || fail "az's refusal not shown"
ends failed "a refused completion"
kept_ref "a refused completion"
# A step after the PATCH that stops the script (set -e) still names the kept ref.
ado_scenario "$ahead"
echo 'not json' > "$AZ_FIX/done.json"
expect_exit 1 apr merge --default main --pr 7
ends failed "a PR read that fails after the PATCH"
kept_ref "a PR read that fails after the PATCH"
ado_scenario "$ahead"
sha_a="$ahead" pr_json status '"abandoned"' > "$AZ_FIX/done.json"
expect_exit 1 apr merge --default main --pr 7
ends refused "an abandoned PR"
kept_ref "an abandoned PR"
for status in failure conflicts rejectedByPolicy; do
    ado_scenario "$ahead"
    sha_a="$ahead" pr_json mergeStatus "\"$status\"" > "$AZ_FIX/done.json"
    expect_exit 1 apr merge --default main --pr 7
    ends failed "a merge that ends in $status"
    grep -q "merge status $status" "$TMP_ROOT/out" && ! grep -q 'may have merged' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "a merge that ends in $status not explained"; }
    kept_ref "a merge that ends in $status"
done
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
# A push that lands with the merge: another source commit, or none named.
for source in "{\"commitId\":\"$sha_b\"}" null; do
    ado_scenario "$ahead"
    pr_json status '"completed"' lastMergeTargetCommit "{\"commitId\":\"$atip\"}" lastMergeSourceCommit "$source" > "$AZ_FIX/done.json"
    expect_exit 1 apr merge --default main --pr 7
    ends unverified "a completion of the source $source"
    grep -q "UNVERIFIED: it completed with source .* but $ahead was verified" "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "a completion of the source $source not explained"; }
    kept_ref "a completion of the source $source"
done
# Node killed from outside, in the real script: what is said, and what is left, follow what had
# been sent. TMPDIR is a folder of its own, so a leftover is seen.
die_shim
scratch="$TMP_ROOT/scratch" && mkdir "$scratch"
killed() { # what, then the variables to set
    local what="$1"; shift
    TMPDIR="$scratch" NODE_OPTIONS="$DIE" expect_exit 1 env "$@" bash -c 'cd "$1" && PATH="$2:$PATH" SDD_AZ_POLL=1 exec bash "$3" merge --default main --pr 7' _ "$awc" "$azbin" "$APR"
    grep -q '^- node stopped with status' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "test setup: $what: node wasn't killed"; }
    ends failed "$what"
    [ -z "$(ls -A "$scratch")" ] || { ls -AR "$scratch"; fail "$what: scratch files left"; }
}
no_ref() { [ -z "$(git -C "$awc" for-each-ref refs/sdd/)" ] || { git -C "$awc" for-each-ref refs/sdd/; fail "$1: its ref was left"; }; }
ado_scenario "$ahead" && touch "$AZ_FIX/die"
killed "node killed while completing" X=1
grep -q 'so the PR may have merged' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "node killed while completing: doesn't say the PR may have merged"; }
left="$(git -C "$awc" for-each-ref --format='%(refname)' refs/sdd/)"
[ -n "$left" ] && grep -qF "$left" "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "node killed while completing: no ref kept, or not named"; }
clear_refs
ado_scenario "$ahead" && echo "touch '$AZ_FIX/kill-node'; sleep 2" > "$AZ_FIX/policies.1.hook"
killed "node killed before completing" X=1
! grep -q 'may have merged' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "node killed before completing: says the PR may have merged"; }
no_ref "node killed before completing"
no_patch "node killed before completing"
ado_scenario "$ahead"
killed "node killed after the PR was completed" SDD_DIE_AT_CLEANUP=1
grep -q '^- the PR has completed' "$TMP_ROOT/out" && ! grep -q 'may have merged' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "node killed after the PR was completed: doesn't say it has"; }
clear_refs
# Nothing was sent: nothing says that something may have happened, and the ref goes.
nothing_sent() { # what, a line it gives
    ends failed "$1"
    grep -qF "$2" "$TMP_ROOT/out" && ! grep -qE 'may have merged|is kept as' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "$1: reported as if something had been sent"; }
    no_patch "$1"
    no_ref "$1"
}
# A folder in a file's place can't be written.
for file in work/request.json sent; do
    ado_scenario "$ahead" && echo "for x in '$scratch'/sdd-azure-pr-*; do mkdir \"\$x/$file\"; done" > "$AZ_FIX/policies.2.hook"
    TMPDIR="$scratch" expect_exit 1 apr merge --default main --pr 7
    nothing_sent "a run that can't write $file" 'EISDIR'
done
ado_scenario "$ahead" && touch "$AZ_FIX/signed-out"
expect_exit 1 apr merge --default main --pr 7
nothing_sent "az not signed in" "ERROR: Please run 'az login'"
# A signal during the last reads.
ado_scenario "$ahead"
printf 'for _ in $(seq 100); do [ ! -s "%s/pid" ] || break; sleep 0.1; done\nkill -TERM "$(cat "%s/pid")"\nsleep 1\n' "$TMP_ROOT" "$TMP_ROOT" > "$AZ_FIX/policies.2.hook"
(cd "$awc" && PATH="$azbin:$PATH" SDD_AZ_POLL=1 exec bash "$APR" merge --default main --pr 7) > "$TMP_ROOT/out" 2>&1 &
merging=$!; echo "$merging" > "$TMP_ROOT/pid"
got=0; wait "$merging" || got=$?
[ "$got" = 1 ] || { cat "$TMP_ROOT/out"; fail "a signal during the last reads exited $got"; }
nothing_sent "a signal during the last reads" 'stopped by a signal'
# An az that can't be started. (On Windows, bash starts this az, so its failure is az's own.)
if ! on_windows; then
    mkdir "$TMP_ROOT/gone" && cp "$azbin/az" "$TMP_ROOT/gone/az"
    ado_scenario "$ahead" && echo "sleep 1; rm '$TMP_ROOT/gone/az'" > "$AZ_FIX/policies.2.hook"
    expect_exit 1 env PATH="$TMP_ROOT/gone:$PATH" bash -c 'cd "$1" && exec bash "$2" merge --default main --pr 7' _ "$awc" "$APR"
    nothing_sent "an az that can't be started" 'cannot run'
fi
# A rebase replays each commit and drops merge commits. So a file that only a merge commit removes
# lands, though the head that verify passed doesn't hold it: such a branch is never rebased.
git -C "$ao" checkout -q -b beside main && git -C "$ao" commit -q --allow-empty -m beside
git -C "$ao" checkout -q -b archive/crafted main && echo planted > "$ao/planted.js"
git -C "$ao" add -A && git -C "$ao" commit -q -m planted
git -C "$ao" merge -q --no-commit --no-ff beside >/dev/null 2>&1
git -C "$ao" rm -q -r -f . && git -C "$ao" checkout -q archive/c-one -- . && git -C "$ao" commit -q -m merged
crafted="$(git -C "$ao" rev-parse HEAD)"
git -C "$ao" checkout -q main
[ "$(git -C "$ao" rev-parse "$crafted^{tree}")" = "$(git -C "$ao" rev-parse "$ahead^{tree}")" ] || fail "test setup: the crafted head isn't the archive"
for strategy in allowRebase allowRebaseMerge; do
    ado_scenario "$crafted"
    printf '[%s]' "$(mpol "{\"$strategy\":true}")" > "$AZ_FIX/merge-policies.json"
    expect_exit 1 apr merge --default main --pr 7
    ends refused "a rebase of a branch with a merge commit ($strategy)"
    grep -q 'has a merge commit' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "a rebase of a merge commit not explained ($strategy)"; }
    no_patch "a rebase of a branch with a merge commit ($strategy)"
    no_ref "a rebase of a branch with a merge commit ($strategy)"
    # Without one, a rebase lands the verified tree.
    ado_scenario "$ahead"
    printf '[%s]' "$(mpol "{\"$strategy\":true}")" > "$AZ_FIX/merge-policies.json"
    expect_exit 0 apr merge --default main --pr 7
    ends completed "a rebase of a linear branch ($strategy)"
done
ado_scenario "$crafted"
expect_exit 0 apr merge --default main --pr 7
ends completed "a squash of a branch with a merge commit"
# az never ends: a read is given up after its limit, and a completion too, saying what may be.
ado_scenario "$ahead" && echo "sleep $HANG" > "$AZ_FIX/policies.1.hook"
expect_exit 1 env SDD_AZ_WAIT_CALL=15 bash -c 'cd "$1" && PATH="$2:$PATH" exec bash "$3" merge --default main --pr 7' _ "$awc" "$azbin" "$APR"
nothing_sent "a read that never ends" 'still running after 15s'
ado_scenario "$ahead" && touch "$AZ_FIX/hang-patch"
expect_exit 1 env SDD_AZ_WAIT_CALL=15 bash -c 'cd "$1" && PATH="$2:$PATH" exec bash "$3" merge --default main --pr 7' _ "$awc" "$azbin" "$APR"
ends failed "a completion that never ends"
grep -q 'still running after 15s' "$TMP_ROOT/out" && grep -q 'may have merged' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "a completion that never ends not explained"; }
clear_refs
# A signal ends a read that hangs, and killing the launcher ends the run before it completes the PR.
started() { # what: waits for the hook of the first policies call
    for _ in $(seq 300); do [ ! -f "$AZ_FIX/reading" ] || return 0; sleep 0.2; done
    cat "$TMP_ROOT/out"; fail "test setup: $1: the policies were never read"
}
ado_scenario "$ahead" && echo "touch '$AZ_FIX/reading'; sleep $HANG" > "$AZ_FIX/policies.1.hook"
(cd "$awc" && TMPDIR="$scratch" PATH="$azbin:$PATH" exec bash "$APR" merge --default main --pr 7) > "$TMP_ROOT/out" 2>&1 &
merging=$!
started "a signal while a read hangs"
before=$SECONDS; got=0; kill -TERM "$merging"; wait "$merging" || got=$?
[ "$got" = 1 ] && [ $((SECONDS - before)) -lt $((HANG / 2)) ] || { cat "$TMP_ROOT/out"; fail "a signal while a read hangs: exit $got after $((SECONDS - before))s"; }
nothing_sent "a signal while a read hangs" 'stopped by a signal'
ado_scenario "$ahead" && echo "touch '$AZ_FIX/reading'" > "$AZ_FIX/policies.1.hook"
printf '[%s]' "$(pol $BUILD running)" > "$AZ_FIX/policies.1.json"
(cd "$awc" && TMPDIR="$scratch" PATH="$azbin:$PATH" SDD_AZ_POLL=5 exec bash "$APR" merge --default main --pr 7) > "$TMP_ROOT/out" 2>&1 &
merging=$!
started "a killed launcher"
kill -KILL "$merging"; wait "$merging" 2>/dev/null || true
for _ in $(seq 300); do ! grep -q '^archive-pr:' "$TMP_ROOT/out" || break; sleep 0.2; done
nothing_sent "a killed launcher" 'sdd-azure-pr.sh was killed'
for _ in $(seq 25); do [ -n "$(ls -A "$scratch")" ] || break; sleep 0.2; done
[ -z "$(ls -A "$scratch")" ] || { ls -AR "$scratch"; fail "a killed launcher left its scratch files"; }
# A message that starts with dashes is a message (#286).
ado_scenario "$ahead"
apr merge --default main --pr 7 --message '--bypass-reviewers' > "$TMP_ROOT/out" 2>&1 || { cat "$TMP_ROOT/out"; fail "a message that starts with dashes"; }
body_check "$(cat "$AZ_FIX/body.json")" "b.completionOptions.mergeCommitMessage.startsWith('--bypass-reviewers') && !b.completionOptions.bypassPolicy" || fail "a message that starts with dashes: $(cat "$AZ_FIX/body.json")"
# A ref that can't be deleted is named, and the state still comes last.
node_shim
ado_scenario "$ahead" mergeStatus '"queued"'
sha_a="$ahead" tgt_a="$sha_b" pr_json sourceRefName '"refs/heads/archive/c-one"' > "$AZ_FIX/pr.json"
NODE_OPTIONS="$SHIM" SDD_FAKE_GIT='update-ref -d' expect_exit 1 apr merge --default main --pr 7
ends timeout "a run whose ref can't be deleted"
left="$(git -C "$awc" for-each-ref --format='%(refname)' refs/sdd/)"
[ -n "$left" ] && grep -qF "cannot delete $left" "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "a ref left behind not named"; }
clear_refs
# A run's ref is its own: a ref already there, by the name earlier versions used, is never
# touched, and a completed run leaves nothing behind.
git -C "$awc" update-ref refs/sdd/archive-head "$plain"
ado_scenario "$ahead"
apr merge --default main --pr 7 >/dev/null || fail "a run with refs/sdd/archive-head already there"
[ "$(git -C "$awc" for-each-ref --format='%(refname) %(objectname)' refs/sdd/)" = "refs/sdd/archive-head $plain" ] \
    || { git -C "$awc" for-each-ref refs/sdd/; fail "a run touched another ref, or left its own"; }
git -C "$awc" update-ref -d refs/sdd/archive-head
pass "sdd-azure-pr merge keeps the verified commit by a named ref when a completion is refused, abandoned, failed, pending or unverified, and touches no other ref"
