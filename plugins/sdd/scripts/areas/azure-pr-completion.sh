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
