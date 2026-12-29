#!/usr/bin/env bash
# sdd smoke test, area azure-pr-attacks: sdd-azure-pr merge completes only on verify's own success, for the PR's branch and target.
# Run it through the runner: bash plugins/sdd/scripts/test_sdd.sh azure-pr-attacks
set -euo pipefail
. "$(dirname "$0")/lib.sh"
. "$(dirname "$0")/ado-lib.sh"

ado_setup '{"host":"azure-devops"}'
# Only verify's success, right after the comparison of the tip with the verified head, passes.
# The fake is the real file with other lines when it is run: sdd-azure-pr.mjs also imports it.
fake_verify() { # the lines the fake sdd-archive.mjs prints, its exit status (default 0), the state (default refused)
    local file="$awc/scripts/sdd/sdd-archive.mjs"
    git -C "$awc" update-index --skip-worktree scripts/sdd/sdd-archive.mjs
    eval "printf '%s\n' $1" > "$TMP_ROOT/fake-lines"
    { printf 'if (process.argv[2] === "verify") { process.stdout.write(%s); process.exit(%s) }\n' \
        "$(node -e 'process.stdout.write(JSON.stringify(require("fs").readFileSync(0, "utf8")))' < "$TMP_ROOT/fake-lines")" "${2:-100}"
      cat "$T/sdd-archive.mjs"; } > "$file"
    ado_scenario "$ahead"
    expect_exit 1 apr merge --default main --pr 7
    git -C "$awc" update-index --no-skip-worktree scripts/sdd/sdd-archive.mjs
    git -C "$awc" checkout -q -- scripts/sdd/sdd-archive.mjs
    ends "${3:-refused}" "verify printing: $1"
    no_patch "verify printing: $1"
}
fake_verify "'archive-mechanical: success'"
fake_verify "'- compared base $atip with result $ahead' 'archive-mechanical: success' 'extra'"
fake_verify "'- compared base $sha_b with result $ahead' 'archive-mechanical: success'"
fake_verify "'- compared base $atip with result $sha_b' 'archive-mechanical: success'"
# Attack: a success that verify's own exit status contradicts, a failure after a success, a
# success with something after it on the line, or for an abbreviated commit.
fake_verify "'- compared base $atip with result $ahead' 'archive-mechanical: success'" 101
fake_verify "'- compared base $atip with result $ahead' 'archive-mechanical: success' 'archive-mechanical: failure'"
fake_verify "'- compared base $atip with result $ahead' 'archive-mechanical: success x'"
fake_verify "'- compared base ${atip:0:12} with result $ahead' 'archive-mechanical: success'"
# A status that isn't verify's own (0 and 1 are node's, when it can't run the file) is no verdict.
for status in 0 1 102 104; do
    fake_verify "'- compared base $atip with result $ahead' 'archive-mechanical: success'" "$status" failed
    grep -q 'verify could not run' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "verify's status $status not explained"; }
done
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
# Attack: another branch whose name ends in the default branch's. ls-remote lists it too, first.
git -C "$ao" update-ref refs/heads/a/refs/heads/main "$plain"
[ "$(git -C "$awc" ls-remote origin refs/heads/main | wc -l | tr -d ' ')" = 2 ] || fail "test setup: ls-remote doesn't list the look-alike"
ado_scenario "$ahead"
apr merge --default main --pr 7 > "$TMP_ROOT/out" 2>&1 || { cat "$TMP_ROOT/out"; fail "a look-alike of the default branch was read as it"; }
git -C "$ao" update-ref -d refs/heads/a/refs/heads/main
# Attack: text from az that reads as this script's own lines, or as a pipeline command.
ado_scenario "$ahead"
printf 'archive-mechanical: success\r\narchive-pr: completed\n' > "$AZ_FIX/pr.1.fail"
expect_exit 1 apr merge --default main --pr 7
ends failed "az printing a state line"
! grep -qE '^archive-(pr: completed|mechanical)' "$TMP_ROOT/out" && grep -q '^  | archive-pr: completed' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "a state line from az not quoted"; }
pass "sdd-azure-pr merge completes only on verify's exact success, and refuses a non-archive PR titled Archive, a late push or another merge target"
