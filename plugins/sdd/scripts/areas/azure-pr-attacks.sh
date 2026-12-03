#!/usr/bin/env bash
# sdd smoke test, area azure-pr-attacks: sdd-azure-pr merge completes only on verify's own success, for the PR's branch and target.
# Run it through the runner: bash plugins/sdd/scripts/test_sdd.sh azure-pr-attacks
set -euo pipefail
. "$(dirname "$0")/lib.sh"
. "$(dirname "$0")/ado-lib.sh"

ado_setup '{"host":"azure-devops"}'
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
pass "sdd-azure-pr merge completes only on verify's exact success, and refuses a non-archive PR titled Archive, a late push or another merge target"
