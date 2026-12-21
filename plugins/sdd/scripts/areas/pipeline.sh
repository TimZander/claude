#!/usr/bin/env bash
# sdd smoke test, area pipeline: Azure DevOps: the pipeline template.
# Run it through the runner: bash plugins/sdd/scripts/test_sdd.sh pipeline
set -euo pipefail
. "$(dirname "$0")/lib.sh"

# --- Azure DevOps: the pipeline template ----------------------------------------------------
AP="$SCRIPT_DIR/../template/.azure-pipelines/sdd-checks.yml"
grep -v '^#' "$AP" | grep -qi 'AccessToken' && fail "the pipeline hands a step the access token"
grep -qx '    persistCredentials: false' "$AP" || fail "the pipeline keeps credentials"
grep -qx '    fetchDepth: 0' "$AP" || fail "the pipeline fetches shallow: the merge commit's parents are needed"
[ "$(grep -c "condition: and(succeededOrFailed(), eq(variables\['SDD_REFS'\], 'ok'))" "$AP")" = 4 ] || fail "each check should run only after the refs step"
# A step's script: the `bash: |` block whose step has the given line (its name or displayName).
step_script() {
    awk -v key="$1" '
        /^  - bash: \|$/ { buf = ""; f = 1; next }
        f && /^    [A-Za-z]/ { if ($0 == key) { printf "%s", buf; exit } f = 0 }
        f { l = $0; sub(/^      /, "", l); buf = buf l "\n" }
    ' "$AP"
}
step_script '    name: refs' > "$TMP_ROOT/refs.sh"
grep -q 'HEAD\^2' "$TMP_ROOT/refs.sh" || fail "could not extract the refs step"
grep -q 'npm ci --ignore-scripts --include=dev' "$TMP_ROOT/refs.sh" || fail "the refs step doesn't install the CLI"
# The verdict lines a stopped step prints are written once (found in review: three copies).
[ "$(grep -c 'requirements-through-change' "$AP")" = 1 ] || fail "the failure verdict lines are repeated in the pipeline"
# An npm that fails, or succeeds without doing anything, for the steps below.
npmfake="$TMP_ROOT/npmfake" && mkdir -p "$npmfake" && printf '#!/bin/bash\necho "npm $*" >> "$NPM_LOG"\n[ -z "${NPM_FAILS:-}" ]\n' > "$npmfake/npm" && chmod +x "$npmfake/npm"
export NPM_LOG="$TMP_ROOT/ap-npm.log" PATH="$npmfake:$PATH"
wa="$TMP_ROOT/ap-repo"
git init -q -b main "$wa" && git -C "$wa" -c user.email=t@e -c user.name=t commit -q --allow-empty -m base
git -C "$wa" checkout -q -b pr-head && git -C "$wa" -c user.email=t@e -c user.name=t commit -q --allow-empty -m head
git -C "$wa" checkout -q main && git -C "$wa" -c user.email=t@e -c user.name=t commit -q --allow-empty -m moved
git -C "$wa" -c user.email=t@e -c user.name=t merge -q --no-ff --no-edit pr-head
ap_head="$(git -C "$wa" rev-parse pr-head)"
# Run as the Bash task runs a script: no errexit.
out="$(cd "$wa" && HEAD_SHA="$ap_head" bash "$TMP_ROOT/refs.sh")" || { echo "$out"; fail "refs step failed on a PR merge commit"; }
printf '%s\n' "$out" | grep -qx '##vso\[task.setvariable variable=SDD_REFS\]ok' || { echo "$out"; fail "refs step did not mark the refs ok"; }
printf '%s\n' "$out" | grep -qx "##vso\[task.setvariable variable=SDD_BASE\]$(git -C "$wa" rev-parse HEAD^1)" || { echo "$out"; fail "refs step base"; }
printf '%s\n' "$out" | grep -qx "##vso\[task.setvariable variable=SDD_RESULT\]$(git -C "$wa" rev-parse HEAD)" || fail "refs step result"
refs_step() { cd "$wa" && HEAD_SHA="$1" bash "$TMP_ROOT/refs.sh"; }
# A failed npm ci still prints every check's verdict.
expect_exit 1 env NPM_FAILS=1 bash -c "cd '$wa' && HEAD_SHA='$ap_head' bash '$TMP_ROOT/refs.sh'"
for check in spec-checks requirements-through-change main-spec-diff archive-mechanical; do
    grep -qx "$check: failure" "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "no $check verdict when npm ci fails"; }
done
grep -qx -- '- reason: npm ci failed, so no check ran' "$TMP_ROOT/out" || fail "npm ci's failure not given as the reason"
grep -q 'SDD_REFS' "$TMP_ROOT/out" && fail "refs step marked the refs ok when npm ci failed"
: > "$NPM_LOG"
expect_exit 1 refs_step "$(git -C "$wa" rev-parse HEAD^1)"
[ ! -s "$NPM_LOG" ] || fail "npm ci ran for a merge commit that isn't the PR's"
cd "$SCRIPT_DIR"
grep -qx 'archive-mechanical: failure' "$TMP_ROOT/out" || fail "no verdict when the merge isn't the PR's head"
grep -q 'SDD_REFS' "$TMP_ROOT/out" && fail "refs step marked a wrong merge commit ok"
expect_exit 1 refs_step '$(System.PullRequest.SourceCommitId)'
cd "$SCRIPT_DIR"
grep -q 'not a PR build' "$TMP_ROOT/out" || fail "a manual run not explained"
# The whole value must be a commit id: one that only holds a line like it is refused, and not printed.
: > "$NPM_LOG"
expect_exit 1 refs_step "$ap_head"$'\n''##vso[task.setvariable variable=SDD_REFS]ok'
cd "$SCRIPT_DIR"
grep -q 'not a PR build' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "a value with a commit id on one line passed for a commit id"; }
grep -q 'SDD_REFS' "$TMP_ROOT/out" && fail "the refs step printed a logging command from its input"
# Text from a PR can't issue an Azure Pipelines logging command.
out="$(SPECS="$T/sdd-specs.mjs" node -e 'import(require("url").pathToFileURL(process.env.SPECS).href).then(m => process.stdout.write(m.clean("##vso[task.complete result=Succeeded] ##VSO[x]")))')"
printf '%s' "$out" | grep -qi '##vso\[' && fail "clean() kept ##vso[: $out"
printf '%s' "$out" | grep -q 'vso\[task.complete result=Succeeded\] .*VSO\[x\]' || fail "clean() lost the text: $out"
pass "the Azure Pipelines template: no token, full history, checks gated on the PR's own merge commit; clean() breaks ##vso["
