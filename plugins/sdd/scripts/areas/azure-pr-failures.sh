#!/usr/bin/env bash
# sdd smoke test, area azure-pr-failures: sdd-azure-pr merge says why it failed, and stops right before completing.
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
for call in policies.2 merge-policies.1; do
    ado_scenario "$ahead" && touch "$AZ_FIX/$call.fail"
    expect_exit 1 apr merge --default main --pr 7
    ends failed "$call failing right before completing"
    grep -q "^  | ERROR: stub az: ${call%.*} call ${call#*.} failed" "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "$call failing not explained"; }
    no_patch "$call failing right before completing"
done
# The branches are gone from origin.
ado_scenario "$ahead"
printf 'git -C %s branch -q -D archive/c-one\n' "$ao" > "$AZ_FIX/policies.2.hook"
expect_exit 1 apr merge --default main --pr 7
git -C "$ao" branch -q archive/c-one "$ahead"
ends refused "the PR's branch deleted after the verify"
grep -q "archive/c-one is gone on origin" "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "a deleted source branch not explained"; }
no_patch "the PR's branch deleted after the verify"
expect_exit 1 apr merge --default trunk --pr 7
ends failed "a default branch that origin doesn't have"
grep -q 'origin has no branch trunk' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "a missing default branch not explained"; }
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
pass "sdd-azure-pr merge says why it failed, and stops on a push, a recompute, a requeued build or an az failure right before completing, or a verify that cannot run"
