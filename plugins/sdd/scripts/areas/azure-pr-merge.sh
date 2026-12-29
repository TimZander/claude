#!/usr/bin/env bash
# sdd smoke test, area azure-pr-merge: sdd-azure-pr merge: completes a verified archive PR, and waits.
# Run it through the runner: bash plugins/sdd/scripts/test_sdd.sh azure-pr-merge
set -euo pipefail
. "$(dirname "$0")/lib.sh"
. "$(dirname "$0")/ado-lib.sh"

ado_setup '{"host":"azure-devops"}'
ado_scenario "$ahead"
out="$(apr merge --default main --pr 7 --message 'Archive c-one')" || { echo "$out"; cat "$AZ_LOG"; fail "a verified archive PR did not complete"; }
[ "$(printf '%s\n' "$out" | tail -n 1)" = "archive-pr: completed" ] || { echo "$out"; fail "merge state"; }
printf '%s\n' "$out" | grep -qx 'archive-mechanical: success' || fail "merge did not run verify"
[ "$(cat "$AZ_FIX/rest.log")" = "rest patch $PATCH_URL" ] || { cat "$AZ_FIX/rest.log"; fail "the completion is not a PATCH to the repository's pullrequests/<id>"; }
grep -q -- "^rest --method patch --resource 499b84ac-1321-427f-aa17-267ca6975798 --url $PATCH_URL " "$AZ_LOG" || { cat "$AZ_LOG"; fail "az rest's arguments"; }
grep -qx 'repos pr show --org https://dev.azure.com/example --id 7 -o json' "$AZ_LOG" || { cat "$AZ_LOG"; fail "pr show takes only --org and --id"; }
grep -qx "repos policy list --org https://dev.azure.com/example --project $PROJ_ID --repository-id $REPO_ID --branch main -o json" "$AZ_LOG" || { cat "$AZ_LOG"; fail "the merge policies are not the branch's"; }
body_check "$(cat "$AZ_FIX/body.json")" "b.lastMergeSourceCommit.commitId === '$ahead' && b.completionOptions.mergeStrategy === 'squash' && b.completionOptions.mergeCommitMessage === 'Archive c-one' && b.completionOptions.bypassPolicy === undefined" || fail "completion body: $(cat "$AZ_FIX/body.json")"
# A message that looks like a path reaches the merge commit as written, and an inherited
# SDD_ARCHIVE_EXIT_BASE doesn't run sdd-archive.mjs's command line when it is imported.
ado_scenario "$ahead"
SDD_ARCHIVE_EXIT_BASE=100 apr merge --default main --pr 7 --message '/c/Archive c-one' > "$TMP_ROOT/out" 2>&1 || { cat "$TMP_ROOT/out"; fail "a path-like message"; }
body_check "$(cat "$AZ_FIX/body.json")" "b.completionOptions.mergeCommitMessage === '/c/Archive c-one'" || fail "the message was rewritten: $(cat "$AZ_FIX/body.json")"
! grep -q 'usage: sdd-archive' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "sdd-archive.mjs's command line ran"; }
# A merge policy as az repos policy list prints it: no-fast-forward only.
ado_scenario "$ahead"
printf '[%s]' "$(mpol '{"allowNoFastForward":true,"scope":[{"matchKind":"Exact","refName":"refs/heads/main","repositoryId":"r"}]}')" > "$AZ_FIX/merge-policies.json"
apr merge --default main --pr 7 >/dev/null || fail "a no-fast-forward-only branch"
body_check "$(cat "$AZ_FIX/body.json")" "b.completionOptions.mergeStrategy === 'noFastForward'" || fail "the branch's merge policy not used"
# az output that starts with a byte order mark.
ado_scenario "$ahead" && touch "$AZ_FIX/bom"
apr merge --default main --pr 7 >/dev/null || fail "BOM-prefixed az output"
# az on Windows writes in the console's code page unless told otherwise: every call asks for UTF-8.
[ -s "$AZ_FIX/env.log" ] && ! grep -vqx 'PYTHONIOENCODING=utf-8' "$AZ_FIX/env.log" || { cat "$AZ_FIX/env.log"; fail "az not asked for UTF-8 output"; }
pass "sdd-azure-pr merge: verifies with the checkout's scripts, completes pinned with a PATCH to the repository's PR, confirms both commits"

# Waits: a merge being computed, a PR naming an older head than its branch, a running build.
ado_scenario "$ahead"
sha_a="$ahead" pr_json sourceRefName '"refs/heads/archive/c-one"' mergeStatus '"queued"' > "$AZ_FIX/pr.1.json"
WM=30 apr merge --default main --pr 7 >/dev/null || fail "a queued merge was not waited for"
ado_scenario "$ahead" mergeStatus '"queued"'
expect_exit 1 apr merge --default main --pr 7
ends timeout "a merge never computed"
no_patch "a queued merge"
ado_scenario "$ahead"
sha_a="$plain" pr_json sourceRefName '"refs/heads/archive/c-one"' > "$AZ_FIX/pr.1.json"
WM=30 apr merge --default main --pr 7 >/dev/null || fail "a PR naming an older head was not read again"
# A merge Azure DevOps computed against an older commit than the tip: it recomputes shortly.
ado_scenario "$ahead"
sha_a="$ahead" tgt_a="$sha_b" pr_json sourceRefName '"refs/heads/archive/c-one"' > "$AZ_FIX/pr.1.json"
WM=30 apr merge --default main --pr 7 >/dev/null || fail "a merge computed against another target was not read again"
ado_scenario "$ahead"
sha_a="$ahead" tgt_a="$sha_b" pr_json sourceRefName '"refs/heads/archive/c-one"' > "$AZ_FIX/pr.json"
expect_exit 1 apr merge --default main --pr 7
ends timeout "a merge never computed against the tip"
grep -q "compute the PR's merge against main's tip $atip (it says $sha_b" "$TMP_ROOT/out" || fail "the target wait not explained"
! grep -q '^archive-mechanical:' "$TMP_ROOT/out" || fail "verify ran before the merge was computed against the tip"
ado_scenario "$ahead"
sha_a="$plain" pr_json sourceRefName '"refs/heads/archive/c-one"' > "$AZ_FIX/pr.json"
expect_exit 1 apr merge --default main --pr 7
ends timeout "a PR that never names its branch's head"
grep -q "to name its branch's head ($ahead; it says $plain)" "$TMP_ROOT/out" || fail "the head mismatch not explained"
ado_scenario "$ahead"
printf '[%s]' "$(pol $BUILD running)" > "$AZ_FIX/policies.1.json"
WP=30 apr merge --default main --pr 7 >/dev/null || fail "a build that finished during the wait"
ado_scenario "$ahead"
printf '[%s]' "$(pol $BUILD running)" > "$AZ_FIX/policies.json"
expect_exit 1 apr merge --default main --pr 7
ends timeout "a build that never finishes"
no_patch "a running build"
# The completion was sent, and then something other than a refusal: the PR may have merged.
maybe_merged() { # what, a line it gives
    ends failed "$1"
    grep -qF "$2" "$TMP_ROOT/out" && grep -q 'so the PR may have merged' "$TMP_ROOT/out" && ! grep -q 'refused the completion' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "$1: doesn't say the PR may have merged"; }
}
ado_scenario "$ahead" && touch "$AZ_FIX/lost"
expect_exit 1 apr merge --default main --pr 7
maybe_merged "a connection lost after the completion" 'the completion call failed:'
ado_scenario "$ahead" && touch "$AZ_FIX/done.1.fail"
expect_exit 1 apr merge --default main --pr 7
maybe_merged "a failing read after the completion" 'az repos pr show failed:'
ado_scenario "$ahead" && touch "$AZ_FIX/refuse"
expect_exit 1 apr merge --default main --pr 7
grep -q 'Azure DevOps refused the completion:' "$TMP_ROOT/out" && ! grep -q 'may have merged' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "a refused completion"; }
# INT to the starter, as Ctrl+C sends it. On Windows, node itself never gets this one.
ado_scenario "$ahead" mergeStatus '"queued"'
set -m # else bash starts it with INT ignored
(cd "$awc" && PATH="$azbin:$PATH" SDD_AZ_POLL=1 SDD_AZ_WAIT_MERGE=60 exec bash "$APR" merge --default main --pr 7) > "$TMP_ROOT/out" 2>&1 &
merging=$!
set +m
for _ in $(seq 100); do [ ! -s "$AZ_LOG" ] || break; sleep 0.2; done
got=0; kill -INT "$merging"; wait "$merging" || got=$?
[ "$got" = 1 ] && grep -q 'stopped by a signal' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "an INT didn't stop the merge (exit $got)"; }
ends failed "an interrupted merge"
no_patch "an interrupted merge"
# Node ended after the completion was sent: the PR may have merged, whatever status it ended
# with, and the state line still comes last. This fake notes it itself: the area
# azure-pr-completion kills the real sdd-azure-pr.mjs.
mkdir -p "$TMP_ROOT/killed" && cp "$APR" "$TMP_ROOT/killed/"
fake_pr() { # JavaScript
    printf 'import { existsSync, writeFileSync } from "node:fs"\nconst note = x => `${process.env.SDD_AZURE_PR_NOTES}/${x}`\n%s\n' "$1" > "$TMP_ROOT/killed/sdd-azure-pr.mjs"
}
fake_pr 'writeFileSync(note("sent"), "the PR may have merged"); console.log("started"); setTimeout(() => process.kill(process.pid, "SIGKILL"), 5000)'
bash "$TMP_ROOT/killed/sdd-azure-pr.sh" merge --default main --pr 7 > "$TMP_ROOT/out" 2>&1 &
merging=$!
for _ in $(seq 100); do ! grep -q started "$TMP_ROOT/out" || break; sleep 0.2; done
got=0; kill -TERM "$merging"; wait "$merging" || got=$?
[ "$got" = 1 ] || { cat "$TMP_ROOT/out"; fail "a killed merge exited $got"; }
ends failed "a killed merge"
grep -q 'the PR may have merged' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "a killed merge doesn't say the PR may have merged"; }
# Node alone ended from outside: Windows gives it status 1.
fake_pr 'writeFileSync(note("sent"), "the PR may have merged"); process.kill(process.pid, "SIGKILL")'
expect_exit 1 bash "$TMP_ROOT/killed/sdd-azure-pr.sh" merge --default main --pr 7
grep -q 'the PR may have merged' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "node ended alone: nothing says the PR may have merged"; }
expect_exit 1 bash "$TMP_ROOT/killed/sdd-azure-pr.sh" open --default main
grep -qx -- '- the PR may have merged' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "node ended alone: the note not repeated"; }
for status in 1 5 13 127; do
    fake_pr "writeFileSync(note('sent'), 'the PR may have merged'); process.exit($status)"
    expect_exit 1 bash "$TMP_ROOT/killed/sdd-azure-pr.sh" merge --default main --pr 7
    ends failed "node ending with $status after the completion was sent"
    grep -q 'the PR may have merged' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "node ending with $status: nothing says the PR may have merged"; }
done
# Nothing was sent: nothing says that something may have happened.
for ending in 'process.exit(1)' 'process.kill(process.pid, "SIGKILL")' 'not javascript'; do
    fake_pr "$ending"
    for mode in merge open; do
        expect_exit 1 bash "$TMP_ROOT/killed/sdd-azure-pr.sh" "$mode" --default main
        grep -q '^- node stopped with status' "$TMP_ROOT/out" && ! grep -q 'the PR may' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "$mode ended by $ending before it sent anything"; }
    done
done
# What a killed run leaves is cleaned up: its scratch files, and its ref unless a completion was sent.
mkdir "$TMP_ROOT/scratch" && git init -q "$TMP_ROOT/killed"
git -C "$TMP_ROOT/killed" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m x
for sent in '' 'writeFileSync(note("sent"), "x")'; do
    git -C "$TMP_ROOT/killed" update-ref refs/sdd/archive-pr-7-1 HEAD
    fake_pr "writeFileSync(note('ref'), 'refs/sdd/archive-pr-7-1'); $sent; process.kill(process.pid, 'SIGKILL')"
    TMPDIR="$TMP_ROOT/scratch" expect_exit 1 bash "$TMP_ROOT/killed/sdd-azure-pr.sh" merge --default main --pr 7
    [ -z "$(ls -A "$TMP_ROOT/scratch")" ] || { ls -A "$TMP_ROOT/scratch"; fail "a killed run left its scratch files"; }
    left="$(git -C "$TMP_ROOT/killed" for-each-ref refs/sdd/)"
    if [ -z "$sent" ]; then
        [ -z "$left" ] || fail "a run killed before it sent anything left its ref"
    else
        [ -n "$left" ] && grep -q 'commit is in refs/sdd/archive-pr-7-1 ' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "a run killed after the completion was sent kept or named no ref"; }
    fi
done
# A signal is noted for a node that misses it.
fake_pr 'process.on("SIGINT", () => {}); process.on("SIGTERM", () => {}); console.log("started"); const until = Date.now() + 20000; const see = () => { if (existsSync(note("signal"))) { console.log("noted"); process.exit(101) } if (Date.now() > until) { process.exit(101) } setTimeout(see, 50) }; see()'
set -m
bash "$TMP_ROOT/killed/sdd-azure-pr.sh" merge --default main --pr 7 > "$TMP_ROOT/out" 2>&1 &
merging=$!
set +m
for _ in $(seq 100); do ! grep -q started "$TMP_ROOT/out" || break; sleep 0.2; done
got=0; kill -INT "$merging"; wait "$merging" || got=$?
[ "$got" = 1 ] && grep -q noted "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "a signal wasn't noted (exit $got)"; }
# Without a folder for the notes, it stops before it starts anything.
TMPDIR="$TMP_ROOT/no such folder" expect_exit 1 bash "$TMP_ROOT/killed/sdd-azure-pr.sh" merge --default main --pr 7
ends failed "no temporary folder"
grep -q '^- cannot make a temporary folder' "$TMP_ROOT/out" && ! grep -q started "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "a missing temporary folder not explained"; }
pass "sdd-azure-pr merge waits for a merge, a PR's head and a build, and times out"
