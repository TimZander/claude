#!/usr/bin/env bash
# sdd smoke test, area azure-pr-find: sdd-azure-pr: the bypass, autoMerge false, find and open.
# Run it through the runner: bash plugins/sdd/scripts/test_sdd.sh azure-pr-find
set -euo pipefail
. "$(dirname "$0")/lib.sh"
. "$(dirname "$0")/ado-lib.sh"

# A repository that allows the bypass: the whole flow, under a restrictive merge policy.
ado_setup '{"host":"azure-devops","archiveBypassReviewers":true}'
ado_scenario "$ahead"
printf '[%s,%s]' "$(pol $MR queued)" "$(pol $BUILD approved)" > "$AZ_FIX/policies.json"
printf '[%s]' "$(mpol '{"allowRebase":true}')" > "$AZ_FIX/merge-policies.json"
expect_exit 1 apr merge --default main --pr 7
ends review "a bypass not asked for"
out="$(apr merge --default main --pr 7 --bypass-reviewers)" || { echo "$out"; fail "an allowed bypass did not complete"; }
[ "$(printf '%s\n' "$out" | tail -n 1)" = "archive-pr: completed" ] || { echo "$out"; fail "bypass state"; }
body_check "$(cat "$AZ_FIX/body.json")" "b.completionOptions.bypassPolicy === true && b.completionOptions.bypassReason.includes('$ahead') && b.completionOptions.mergeStrategy === 'rebase' && b.lastMergeSourceCommit.commitId === '$ahead'" \
    || fail "bypass body: $(cat "$AZ_FIX/body.json")"
ado_scenario "$ahead" reviewers '[{"displayName":"Ann","vote":-5}]'
printf '[%s]' "$(pol $MR rejected)" > "$AZ_FIX/policies.json"
expect_exit 1 apr merge --default main --pr 7 --bypass-reviewers
ends refused "a bypass past a vote"
no_patch "a bypass past a vote"
# A Required reviewers policy is never bypassed, even where the bypass is allowed.
ado_scenario "$ahead"
printf '[%s,%s,%s]' "$(pol $RR queued)" "$(pol $MR queued)" "$(pol $BUILD approved)" > "$AZ_FIX/policies.json"
expect_exit 1 apr merge --default main --pr 7 --bypass-reviewers
ends review "a bypass past a Required reviewers policy"
no_patch "a bypass past a Required reviewers policy"
# A reviewer policy Azure DevOps reports rejected is never bypassed, even with no vote seen.
ado_scenario "$ahead"
printf '[%s,%s]' "$(pol $MR rejected)" "$(pol $BUILD approved)" > "$AZ_FIX/policies.json"
expect_exit 1 apr merge --default main --pr 7 --bypass-reviewers
ends refused "a bypass past a rejected reviewer policy"
grep -q "waiting won't meet it" "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "a rejected reviewer policy not refused at once"; }
no_patch "a bypass past a rejected reviewer policy"
# A repository that merges by hand: verified, never completed.
ado_setup '{"host":"azure-devops","autoMerge":false}'
ado_scenario "$ahead"
out="$(apr merge --default main --pr 7)" || { echo "$out"; fail "autoMerge false"; }
[ "$(printf '%s\n' "$out" | tail -n 1)" = "archive-pr: verified" ] || { echo "$out"; fail "autoMerge false state"; }
no_patch "autoMerge false"
pass "sdd-azure-pr merge: a bypass only where the settings allow it, never past a vote; autoMerge false stops at verified"

# find and open.
ado_scenario "$ahead"
printf '[{"pullRequestId":3,"sourceRefName":"refs/heads/archive/a","forkSource":null},{"pullRequestId":4,"sourceRefName":"refs/heads/archive/b","forkSource":{"repository":{}}},{"pullRequestId":5,"sourceRefName":"refs/heads/feature","title":"Archive c"},{"pullRequestId":6,"sourceRefName":"refs/heads/feature","title":"Add x"}]' > "$AZ_FIX/list.json"
echo '[]' > "$AZ_FIX/list.2.json"
out="$(apr find --default main)" || fail "find"
# PR 5 is titled "Archive c" from a feature branch: a title alone never makes an archive PR.
[ "$out" = "pr=3" ] || fail "find output: $out"
grep -q '^repos pr list --org https://dev.azure.com/example --project My Project --repository repo --status active --target-branch main --top 1000' "$AZ_LOG" || { cat "$AZ_LOG"; fail "the list call"; }
# Azure DevOps may cap a page below the --top asked for: the list past the first page must be
# empty, or the list is cut short and nothing is printed.
grep -q '^repos pr list .* --skip 4 --top 1000' "$AZ_LOG" || { cat "$AZ_LOG"; fail "the list past the first page not read"; }
printf '[{"pullRequestId":9,"sourceRefName":"refs/heads/archive/z"}]' > "$AZ_FIX/list.2.json"
: > "$AZ_FIX/list.count"
expect_exit 1 apr find --default main
grep -q 'cut short' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "a capped page read as the whole list"; }
! grep -q '^pr=' "$TMP_ROOT/out" || fail "a capped page printed a PR line"
expect_exit 3 node "$AZ" find-archive --after "$AZ_FIX/list.2.json" "$AZ_FIX/list.json"
grep -q 'cut short' "$TMP_ROOT/out" || fail "find-archive --after"
expect_exit 2 node "$AZ" find-archive --after
# Every argument reaches az as it is: Git Bash, when a Windows program starts it, reads a quote, a
# `*` or an `@<file>` in one as its own.
ado_scenario "$ahead"
echo '[]' > "$AZ_FIX/list.json"
git -C "$awc" config remote.origin.url 'https://dev.azure.com/example/%22My%22%20s*%20%25PATH%25/_git/@package.json'
expect_exit 0 apr find --default main
git -C "$awc" config remote.origin.url "$ADO_URL"
grep -qF -- '--project "My" s* %PATH% --repository @package.json --status active' "$AZ_LOG" || { cat "$AZ_LOG"; fail "an argument was changed on its way to az"; }
# An id az prints is a GUID before it reaches a URL.
ado_scenario "$ahead"
printf '{"id":"x/../y","name":"repo","project":{"id":"%s","name":"My Project"}}' "$PROJ_ID" > "$AZ_FIX/repo.json"
printf 'x\n' > "$TMP_ROOT/desc-guid.md"
expect_exit 1 apr open --default main --source archive/c-one --title t --description-file "$TMP_ROOT/desc-guid.md"
grep -q 'no repository or project id' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "a repository id that isn't a GUID used"; }
[ ! -f "$AZ_FIX/rest.log" ] || fail "a PR was opened with an id that isn't a GUID"
ado_scenario "$ahead"
echo '{"pullRequestId":12}' > "$AZ_FIX/created.json"
printf 'Archive c-one\n\nOnly openspec archive output: 100%% "mechanical".\n' > "$TMP_ROOT/desc.md"
out="$(apr open --default main --source archive/c-one --title 'Archive c-one' --description-file "$TMP_ROOT/desc.md" 2>&1)" || { echo "$out"; fail "open"; }
[ "$out" = pr=12 ] || fail "open output: $out"
grep -qx "rest post https://dev.azure.com/example/$PROJ_ID/_apis/git/repositories/$REPO_ID/pullrequests?api-version=7.1" "$AZ_FIX/rest.log" || { cat "$AZ_FIX/rest.log"; fail "the create call"; }
body_check "$(cat "$AZ_FIX/create-body.json")" "b.sourceRefName === 'refs/heads/archive/c-one' && b.targetRefName === 'refs/heads/main' && b.title === 'Archive c-one' && b.description.split('\n').length === 4 && b.description.includes('100% \"mechanical\"') && b.autoCompleteSetBy === undefined" \
    || fail "the create body: $(cat "$AZ_FIX/create-body.json")"
node -e 'process.stdout.write("x".repeat(4001))' > "$TMP_ROOT/desc-long.md"
ado_scenario "$ahead"
expect_exit 1 apr open --default main --source archive/c-one --title t --description-file "$TMP_ROOT/desc-long.md"
grep -q 'at most 4000' "$TMP_ROOT/out" || fail "a description over 4000 characters not refused"
[ ! -f "$AZ_FIX/rest.log" ] || fail "a too-long description was sent"
expect_exit 2 apr open --default main --source 'archive/$(id)' --title t --description-file "$TMP_ROOT/desc.md"
# A title that looks like a path reaches Azure DevOps as written (Git Bash rewrites such an
# argument to a Windows path for a Windows program like node, unless told not to). Only Git
# Bash on Windows can fail this: elsewhere nothing rewrites arguments.
ado_scenario "$ahead" && echo '{"pullRequestId":12}' > "$AZ_FIX/created.json"
apr open --default main --source archive/c-one --title '/c/Archive c-one' --description-file "$TMP_ROOT/desc.md" >/dev/null || fail "open with a path-like title"
body_check "$(cat "$AZ_FIX/create-body.json")" "b.title === '/c/Archive c-one'" || fail "the title was rewritten: $(cat "$AZ_FIX/create-body.json")"
# Whatever OSTYPE says: Git Bash's is `msys`, or `cygwin` in newer versions.
if on_windows; then
    for ostype in msys cygwin; do
        ado_scenario "$ahead" && echo '{"pullRequestId":12}' > "$AZ_FIX/created.json"
        OSTYPE="$ostype" apr open --default main --source archive/c-one --title '/c/Archive c-one' --description-file "$TMP_ROOT/desc.md" >/dev/null || fail "open with OSTYPE=$ostype"
        body_check "$(cat "$AZ_FIX/create-body.json")" "b.title === '/c/Archive c-one'" || fail "the title was rewritten with OSTYPE=$ostype: $(cat "$AZ_FIX/create-body.json")"
    done
fi
# As Azure CLI's Windows installer sets it up: az.cmd in wbin, and the python.exe above it, started
# with no shell between, so every argument arrives as it is. The Scripts folder of a virtual
# environment stands in for the installer's.
if on_windows && python="$(command -v python)" && "$python" -c 'import venv' 2>/dev/null; then
    venv="$TMP_ROOT/Azure CLI (100%)"
    msi="$venv/Scripts" cli="$venv/Lib/site-packages/azure/cli"
    "$python" -m venv --without-pip "$(node_path "$venv")"
    mkdir -p "$msi/wbin" "$cli"
    printf '@echo off\r\nexit /b 9\r\n' > "$msi/wbin/az.cmd"
    cat > "$cli/__main__.py" <<'PY'
import json, os, shutil, sys
args, fix = sys.argv[1:], os.environ["AZ_FIX"]
with open(os.path.join(fix, "calls.json"), "a", encoding="utf-8") as f:
    f.write(json.dumps([args, sys.flags.utf8_mode, os.environ.get("AZ_INSTALLER")]) + "\n")
if args[0] == "rest":
    shutil.copy(args[args.index("--body") + 1][1:], os.path.join(fix, "create-body.json"))
    print('{"pullRequestId":12}')
elif args[0] == "extension":
    print("{}")
else:
    with open(os.path.join(fix, "list.json" if args[2] == "list" else "repo.json"), encoding="utf-8") as f:
        print(f.read())
PY
    : > "$cli/__init__.py"
    ado_scenario "$ahead" && echo '[]' > "$AZ_FIX/list.json"
    title='/c/x "q" * %PATH% & @a.md é'
    (cd "$awc" && PATH="$msi/wbin:$PATH" bash "$APR" open --default main --source archive/c-one --title "$title" --description-file "$TMP_ROOT/desc.md") > "$TMP_ROOT/out" 2>&1 || { cat "$TMP_ROOT/out"; fail "open with the installer's az"; }
    grep -qx pr=12 "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "open's output with the installer's az"; }
    TITLE="$title" MSYS2_ENV_CONV_EXCL=TITLE body_check "$(cat "$AZ_FIX/create-body.json")" "b.title === process.env.TITLE" || fail "the installer's az: $(cat "$AZ_FIX/create-body.json")"
    git -C "$awc" config remote.origin.url 'https://dev.azure.com/example/%22My%22%20s*%20%25PATH%25/_git/@package.json'
    (cd "$awc" && PATH="$msi/wbin:$PATH" bash "$APR" find --default main) > "$TMP_ROOT/out" 2>&1 || { cat "$TMP_ROOT/out"; fail "find with the installer's az"; }
    git -C "$awc" config remote.origin.url "$ADO_URL"
    grep -qF '"--project", "\"My\" s* %PATH%", "--repository", "@package.json"' "$AZ_FIX/calls.json" && ! grep -qv '1, "MSI"\]' "$AZ_FIX/calls.json" || { cat "$AZ_FIX/calls.json"; fail "the installer's az got other arguments"; }
    pass "sdd-azure-pr starts the az of Azure CLI's Windows installer, with every argument as it is"
elif on_windows; then
    echo "skip: no python with venv, so the installer's az isn't tested"
fi
# An az that can't be started when the PR is to be opened: nothing was sent. (On Windows, bash
# starts this az, so its failure is az's own.)
if ! on_windows; then
    mkdir "$TMP_ROOT/gone" && cp "$azbin/az" "$TMP_ROOT/gone/az"
    ado_scenario "$ahead" && echo "rm '$TMP_ROOT/gone/az'" > "$AZ_FIX/repo.1.hook"
    (cd "$awc" && PATH="$TMP_ROOT/gone:$PATH" bash "$APR" open --default main --source archive/c-one --title t --description-file "$TMP_ROOT/desc.md") > "$TMP_ROOT/out" 2>&1 && fail "an open without az succeeded"
    grep -q '^- cannot run .*/gone/az' "$TMP_ROOT/out" && ! grep -q 'may have been opened' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "an open whose az can't be started"; }
fi
# Refused by Azure DevOps: no PR was opened, and nothing says one may be.
ado_scenario "$ahead" && touch "$AZ_FIX/refuse"
expect_exit 1 apr open --default main --source archive/c-one --title t --description-file "$TMP_ROOT/desc.md"
grep -q 'creating the PR failed:' "$TMP_ROOT/out" && ! grep -q 'may have been opened' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "a refused open"; }
# An unreadable answer: one may be open.
ado_scenario "$ahead" && echo 'not json' > "$AZ_FIX/created.json"
expect_exit 1 apr open --default main --source archive/c-one --title t --description-file "$TMP_ROOT/desc.md"
grep -q 'the PR may have been opened: run .find.' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "an open with an unreadable answer"; }
# An az in the repository is never run, though PATH names its folder first.
mkdir -p "$awc/planted" && printf '#!/usr/bin/env bash\ntouch "%s/planted-ran"\n' "$TMP_ROOT" > "$awc/planted/az" && chmod +x "$awc/planted/az"
ado_scenario "$ahead" && echo '[]' > "$AZ_FIX/list.json"
(cd "$awc" && PATH="$awc/planted:$azbin:$PATH" bash "$APR" find --default main) > "$TMP_ROOT/out" 2>&1 || { cat "$TMP_ROOT/out"; fail "find with an az in the repository"; }
[ ! -e "$TMP_ROOT/planted-ran" ] || fail "an az in the repository was run"
rm -r "$awc/planted"
# A full page of PRs may be cut short: a failure (1), said so, never a pr= line.
ado_scenario "$ahead"
node -e 'process.stdout.write(JSON.stringify(Array.from({ length: 1000 }, (_, i) => ({ pullRequestId: i + 1, sourceRefName: "refs/heads/feature", title: "x" }))))' > "$AZ_FIX/list.json"
expect_exit 1 apr find --default main
grep -q 'cut short' "$TMP_ROOT/out" || fail "a full page not explained"
! grep -q '^pr=' "$TMP_ROOT/out" || fail "a full page printed a PR line"
pass "sdd-azure-pr find and open"
