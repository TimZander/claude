#!/usr/bin/env bash
# sdd smoke test, area azure-init: Azure DevOps: the install path.
# Run it through the runner: bash plugins/sdd/scripts/test_sdd.sh azure-init
set -euo pipefail
. "$(dirname "$0")/lib.sh"

# --- Azure DevOps: the install path -------------------------------------------------------
ra="$(fresh_repo)"
git -C "$ra" remote add origin 'https://example.visualstudio.com/My%20Project/_git/repo'
out="$(bash "$INIT" --repo "$ra" --no-install)"
printf '%s\n' "$out" | sed -n 1p | grep -q '(host: azure-devops, from the origin remote)$' || { echo "$out"; fail "host not read from an Azure Repos origin"; }
[ -f "$ra/.azure-pipelines/sdd-checks.yml" ] || fail "no Azure Pipelines template on an Azure DevOps repo"
[ -f "$ra/scripts/sdd/sdd-azure.mjs" ] || fail "sdd-azure.mjs not installed"
[ ! -e "$ra/.github" ] || fail "the GitHub workflow was installed on an Azure DevOps repo"
[ "$(node -e 'process.stdout.write(require(process.argv[1]).sdd.host)' "$ra/package.json")" = azure-devops ] || fail "sdd.host not recorded"
[ "$(node "$ra/scripts/sdd/sdd-config.mjs" host)" = azure-devops ] || fail "sdd-config does not read the host"
# Its workflow doc has the Azure DevOps rule, and none of GitHub's.
wf="$ra/.claude/sdd-workflow.md"
grep -qF '**On Azure DevOps (' "$wf" || fail "an Azure DevOps repo's workflow doc lacks its rule"
for t in 'On GitHub, read check verdicts' 'On GitHub, CI checks a PR' 'A prototype comes before the change' 'branch-preview.yml'; do
    grep -qF "$t" "$wf" && fail "an Azure DevOps repo's workflow doc has GitHub-only text: $t"
done
grep -qE '^<!-- sdd:(host|end)' "$wf" && fail "the workflow doc kept its host markers"
# Exactly the template minus GitHub's blocks: the shared rules all stay.
expected_doc "$SCRIPT_DIR/../template/.claude/sdd-workflow.md" azure-devops > "$TMP_ROOT/want-azure.md"
cmp -s "$TMP_ROOT/want-azure.md" "$wf" || { diff "$TMP_ROOT/want-azure.md" "$wf" | head -n 20; fail "the Azure DevOps workflow doc isn't the template minus GitHub's blocks"; }
for t in "Installing is a person's decision, unless" 'required approvals included, unless' 'A UAT costs the owner'; do
    tr '\r\n' '  ' < "$wf" | sed 's/  */ /g' | grep -qF "$t" || fail "an Azure DevOps repo's workflow doc lost a shared rule: $t"
done
echo '{}' > "$ra/package-lock.json"
out="$(bash "$INIT" --repo "$ra" --no-install)"
if printf '%s\n' "$out" | grep -Eq '^  (added|updated|set|warning)'; then echo "$out"; fail "second Azure DevOps run changed files"; fi
printf '%s\n' "$out" | sed -n 1p | grep -q 'from package.json)$' || { echo "$out"; fail "second run did not take the host from package.json"; }
expect_exit 1 bash "$INIT" --repo "$ra" --no-install --host github
grep -q "contradicts package.json's sdd.host (azure-devops)" "$TMP_ROOT/out" || fail "a contradicting --host not explained"
expect_exit 2 bash "$INIT" --repo "$ra" --no-install --host gitlab
# An SSH remote, and --host on a repository with no remote; --no-ci installs no pipeline.
rs="$(fresh_repo)"
git -C "$rs" remote add origin git@ssh.dev.azure.com:v3/org/Proj/repo
bash "$INIT" --repo "$rs" --no-install --no-ci >/dev/null
[ ! -e "$rs/.azure-pipelines" ] || fail "--no-ci installed the pipeline"
grep -q '"host": "azure-devops"' "$rs/package.json" || fail "host not read from an SSH remote"
rh="$(fresh_repo)"
bash "$INIT" --repo "$rh" --no-install --host azure-devops >/dev/null
[ -f "$rh/.azure-pipelines/sdd-checks.yml" ] || fail "--host azure-devops ignored"
# Every Azure Repos form /sdd:archive-pr can read is detected, and nothing else.
for url in https://dev.azure.com/org/Proj/_git/repo https://Org@DEV.AZURE.COM/org/Proj/_git/repo \
           https://dev.azure.com/org/_git/repo https://org.visualstudio.com/DefaultCollection/_git/repo \
           ssh://git@ssh.dev.azure.com:22/v3/org/Proj/repo org@vs-ssh.visualstudio.com:v3/org/Proj/repo; do
    rd="$(fresh_repo)" && git -C "$rd" remote add origin "$url"
    out="$(bash "$INIT" --repo "$rd" --no-install --no-ci)"
    printf '%s\n' "$out" | sed -n 1p | grep -q '(host: azure-devops, from the origin remote)$' || fail "not detected as Azure DevOps: $url"
done
for url in https://git.example.com/dev.azure.com/org/p/_git/r https://foodev.azure.com/org/p/_git/r; do
    rd="$(fresh_repo)" && git -C "$rd" remote add origin "$url"
    out="$(bash "$INIT" --repo "$rd" --no-install --no-ci)"
    printf '%s\n' "$out" | sed -n 1p | grep -q '(host: github, from the default)$' || fail "detected as Azure DevOps: $url"
done
# An explicit --host github on an Azure Repos origin sticks.
rk="$(fresh_repo)" && git -C "$rk" remote add origin https://dev.azure.com/org/Proj/_git/repo
bash "$INIT" --repo "$rk" --no-install --host github >/dev/null
grep -q '"host": "github"' "$rk/package.json" || fail "--host github not recorded"
out="$(bash "$INIT" --repo "$rk" --no-install)"
printf '%s\n' "$out" | sed -n 1p | grep -q '(host: github, from package.json)$' || { echo "$out"; fail "--host github was detected away"; }
[ ! -e "$rk/.azure-pipelines" ] || fail "the pipeline was installed after --host github"
# A GitHub repository keeps no host setting, and is warned about a leftover pipeline.
rg="$(fresh_repo)"
git -C "$rg" remote add origin https://github.com/o/r.git
mkdir -p "$rg/.azure-pipelines" && echo old > "$rg/.azure-pipelines/sdd-checks.yml"
out="$(bash "$INIT" --repo "$rg" --no-install)"
[ -f "$rg/.github/workflows/sdd-checks.yml" ] || fail "no GitHub workflow on a GitHub repo"
grep -q '"sdd"' "$rg/package.json" && fail "a GitHub repo got an sdd.host setting"
printf '%s\n' "$out" | grep -q 'warning: .azure-pipelines/sdd-checks.yml is for Azure DevOps' || { echo "$out"; fail "leftover pipeline not reported"; }
# The other way round: a GitHub workflow left in an Azure DevOps repository.
mkdir -p "$ra/.github/workflows" && echo old > "$ra/.github/workflows/sdd-checks.yml"
out="$(bash "$INIT" --repo "$ra" --no-install)"
printf '%s\n' "$out" | grep -q 'warning: .github/workflows/sdd-checks.yml is for GitHub' || { echo "$out"; fail "leftover workflow not reported"; }
pass "init on Azure DevOps: host from the remote or --host, the pipeline template, sdd.host recorded, idempotent"
