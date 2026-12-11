#!/usr/bin/env bash
# sdd smoke test, area azure-pr-refusals: sdd-azure-pr merge refuses before completing.
# Run it through the runner: bash plugins/sdd/scripts/test_sdd.sh azure-pr-refusals
set -euo pipefail
. "$(dirname "$0")/lib.sh"
. "$(dirname "$0")/ado-lib.sh"

ado_setup '{"host":"azure-devops"}'
# Refusals, each before completing.
ado_scenario "$outside"
expect_exit 1 apr merge --default main --pr 7
ends refused "a non-mechanical PR"
grep -q 'changed outside openspec/: README.md' "$TMP_ROOT/out" || fail "verify's reason not shown"
no_patch "a failed verify"
ado_scenario "$plain"
expect_exit 1 apr merge --default main --pr 7
grep -qx 'archive-mechanical: not-an-archive-pr' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "verify did not run on a plain PR"; }
ends refused "a PR that isn't an archive"
no_patch "not an archive PR"
for problem in "from a fork|forkSource|{\"repository\":{}}" "auto-complete is set|autoCompleteSetBy|{\"displayName\":\"Ann\"}" "is a draft|isDraft|true"; do
    ado_scenario "$ahead" "$(printf '%s' "$problem" | cut -d'|' -f2)" "$(printf '%s' "$problem" | cut -d'|' -f3)"
    expect_exit 1 apr merge --default main --pr 7
    ends refused "a PR $(printf '%s' "$problem" | cut -d'|' -f1)"
    grep -qF -- "$(printf '%s' "$problem" | cut -d'|' -f1)" "$TMP_ROOT/out" || fail "not said: $problem"
    no_patch "$problem"
done
ado_scenario "$ahead"
printf '[%s]' "$(pol $MR queued)" > "$AZ_FIX/policies.json"
expect_exit 1 apr merge --default main --pr 7
ends review "an unmet reviewer policy"
no_patch "a PR that needs a review"
expect_exit 1 apr merge --default main --pr 7 --bypass-reviewers
grep -q 'archiveBypassReviewers is not true' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "--bypass-reviewers bypassed without the setting"; }
ends refused "a bypass without the setting"
no_patch "a bypass without the setting"
# A Required reviewers policy still waiting (BgvMore: one approval from a group) is met by an
# approval: `review`, saying whose approval and to run again, and never "waiting won't meet it".
ado_scenario "$ahead"
printf '[%s,%s]' "$(pol $RR queued)" "$(pol $BUILD approved)" > "$AZ_FIX/policies.json"
expect_exit 1 apr merge --default main --pr 7
ends review "a Required reviewers policy waiting for an approval"
grep -q 'needs an approval from the reviewers its Required reviewers policy names' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "the Required reviewers message"; }
grep -q 'run again once it has one' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "no re-run said"; }
grep -q "waiting won't meet it" "$TMP_ROOT/out" && { cat "$TMP_ROOT/out"; fail "a Required reviewers policy said waiting won't meet it"; }
no_patch "a Required reviewers policy"
for unmet in "$(pol $BUILD rejected)" "$(pol $RR rejected)" "$(pol $STATUS_POLICY running)"; do
    ado_scenario "$ahead"
    printf '[%s]' "$unmet" > "$AZ_FIX/policies.json"
    expect_exit 1 apr merge --default main --pr 7
    ends refused "a blocking policy: $unmet"
    grep -q "waiting won't meet it" "$TMP_ROOT/out" || fail "not refused at once: $unmet"
    no_patch "$unmet"
done
ado_scenario "$ahead" reviewers '[{"displayName":"Ann","vote":-10}]'
expect_exit 1 apr merge --default main --pr 7
ends refused "a Reject vote with approved policies"
grep -q 'Ann voted Reject' "$TMP_ROOT/out" || fail "the vote not named"
no_patch "a Reject vote"
ado_scenario "$ahead" reviewers '[{"displayName":"Cy","vote":0,"isRequired":true}]'
expect_exit 1 apr merge --default main --pr 7
ends refused "an unapproved required reviewer"
no_patch "an unapproved required reviewer"
ado_scenario "$ahead"
out="$(apr merge --default main --pr 7 --no-merge)" || { echo "$out"; fail "--no-merge"; }
[ "$(printf '%s\n' "$out" | tail -n 1)" = "archive-pr: verified" ] || fail "--no-merge state"
no_patch "--no-merge"
pass "sdd-azure-pr merge refuses before completing: verify, a PR problem, a review, a policy, a vote, --no-merge"
