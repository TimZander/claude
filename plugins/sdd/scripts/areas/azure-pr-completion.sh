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
# A merge commit is no reason to refuse where nothing is replayed.
for strategy in allowSquash allowNoFastForward; do
    ado_scenario "$crafted"
    printf '[%s]' "$(mpol "{\"$strategy\":true}")" > "$AZ_FIX/merge-policies.json"
    expect_exit 0 apr merge --default main --pr 7
    ends completed "a branch with a merge commit ($strategy)"
done
# A check that can't be made refuses too.
node_shim
ado_scenario "$ahead"
printf '[%s]' "$(mpol '{"allowRebase":true}')" > "$AZ_FIX/merge-policies.json"
NODE_OPTIONS="$SHIM" SDD_FAKE_GIT='rev-list --min-parents=2' expect_exit 1 apr merge --default main --pr 7
nothing_sent "a rebase whose commits can't be listed" 'cannot tell whether'

# --- What is ended, and what isn't -----------------------------------------------------------
limited() { # seconds, then what sdd-azure-pr.sh gets: with a limit on each call
    local limit="$1"; shift
    SDD_AZ_WAIT_CALL="$limit" TMPDIR="$scratch" apr "$@"
}
start() { # runs a merge in the background: merging is its process
    # exec, so that a kill reaches sdd-azure-pr.sh itself.
    (cd "$awc" && TMPDIR="$scratch" PATH="${front:-}$azbin:$PATH" SDD_AZ_POLL=1 exec bash "$APR" merge --default main --pr 7) > "$TMP_ROOT/out" 2>&1 &
    merging=$!
}
until_there() { # file, what
    for _ in $(seq 300); do [ ! -e "$1" ] || return 0; sleep 0.2; done
    cat "$TMP_ROOT/out"; fail "test setup: $2: never got there"
}
runs() { # id, as the system knows it
    if on_windows; then MSYS2_ARG_CONV_EXCL='*' tasklist /NH /FI "PID eq $1" | grep -qw "$1"; else kill -0 "$1" 2>/dev/null; fi
}
all_gone() { # what: neither the az that hung nor what it started is left
    local pid
    [ -s "$AZ_FIX/hanging" ] || fail "test setup: $1: nothing hung"
    for pid in $(cat "$AZ_FIX/hanging"); do
        for _ in $(seq 25); do runs "$pid" || continue 2; sleep 0.2; done
        fail "$1: process $pid is still running"
    done
}
stops() { # what; waits for a run whose launcher was killed to end, and to clean up
    for _ in $(seq 300); do ! grep -q '^archive-pr:' "$TMP_ROOT/out" || break; sleep 0.2; done
    for _ in $(seq 50); do [ -n "$(ls -A "$scratch")" ] || break; sleep 0.2; done
    [ -z "$(ls -A "$scratch")" ] || { cat "$TMP_ROOT/out"; ls -AR "$scratch"; fail "$1: scratch files left"; }
}
hang_read() { ado_scenario "$ahead" && touch "$AZ_FIX/hang-read"; }
# A read, a completion and a git call that hang are given up after the limit.
hang_read
expect_exit 1 limited 15 merge --default main --pr 7
nothing_sent "a read that never ends" 'still running after 15s'
! grep -q 'could not be stopped' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "a read that never ends: said to be still running"; }
all_gone "a read that never ends"
grep -qx 'GIT_TERMINAL_PROMPT=0' "$AZ_FIX/prompt.log" && ! grep -qx 'GIT_TERMINAL_PROMPT=' "$AZ_FIX/prompt.log" || fail "git may ask in the terminal"
for how in hang-patch ignore-term; do
    ado_scenario "$ahead" && touch "$AZ_FIX/hang-patch" "$AZ_FIX/$how"
    expect_exit 1 limited 15 merge --default main --pr 7
    ends failed "a completion that never ends ($how)"
    grep -q 'still running after 15s' "$TMP_ROOT/out" && grep -q 'may have merged' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "a completion that never ends not explained ($how)"; }
    all_gone "a completion that never ends ($how)"
    kept_ref "a completion that never ends ($how)"
done
ado_scenario "$ahead"
NODE_OPTIONS="$SHIM" SDD_HANG_GIT='fetch -q' expect_exit 1 limited 5 merge --default main --pr 7
nothing_sent "a fetch that never ends" 'git was still running after 5s'
ado_scenario "$ahead" && printf 'sleep %s\n' "$HANG" > "$AZ_FIX/list.1.hook"
expect_exit 1 limited 5 find --default main
grep -q 'still running after 5s' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "a find that never ends not explained"; }
# A signal ends a read that hangs, but lets verify end, which removes its checkout.
hang_read; start
until_there "$AZ_FIX/hanging" "a signal while a read hangs"
before=$SECONDS; got=0; kill -TERM "$merging"; wait "$merging" || got=$?
[ "$got" = 1 ] && [ $((SECONDS - before)) -lt $((HANG / 2)) ] || { cat "$TMP_ROOT/out"; fail "a signal while a read hangs: exit $got after $((SECONDS - before))s"; }
nothing_sent "a signal while a read hangs" 'stopped by a signal'
all_gone "a signal while a read hangs"
export OPENSPEC_STUB_MARK="$TMP_ROOT/verifying"
for signal in TERM KILL; do
    rm -f "$OPENSPEC_STUB_MARK".*
    ado_scenario "$ahead"
    export OPENSPEC_STUB_ARCHIVE=hang; start; unset OPENSPEC_STUB_ARCHIVE
    until_there "$OPENSPEC_STUB_MARK.started" "$signal during verify"
    kill -s "$signal" "$merging"; wait "$merging" 2>/dev/null || true
    stops "$signal during verify"
    if [ "$signal" = TERM ]; then nothing_sent "a signal during verify" 'stopped by a signal'; else nothing_sent "a launcher killed during verify" 'sdd-azure-pr.sh was killed'; fi
    [ -e "$OPENSPEC_STUB_MARK.done" ] || fail "$signal during verify: verify didn't end by itself"
    [ "$(git -C "$awc" worktree list | grep -c .)" = 1 ] || { git -C "$awc" worktree list; fail "$signal during verify: its checkout was left"; }
done
# The launcher is killed: the run ends before it completes the PR. While it waits; while a read
# hangs; while node starts, by a shim that stays its parent. This script doesn't wait for the
# killed process at first, so its id still looks alive.
ado_scenario "$ahead" && echo "touch '$AZ_FIX/reading'" > "$AZ_FIX/policies.1.hook"
printf '[%s]' "$(pol $BUILD running)" > "$AZ_FIX/policies.1.json"
cp "$AZ_FIX/policies.1.json" "$AZ_FIX/policies.2.json" && cp "$AZ_FIX/policies.1.json" "$AZ_FIX/policies.3.json"
start; until_there "$AZ_FIX/reading" "a launcher killed while it waits"
kill -KILL "$merging"; stops "a launcher killed while it waits"
nothing_sent "a launcher killed while it waits" 'sdd-azure-pr.sh was killed'
hang_read; start; until_there "$AZ_FIX/hanging" "a launcher killed while a read hangs"
kill -KILL "$merging"; stops "a launcher killed while a read hangs"
nothing_sent "a launcher killed while a read hangs" 'sdd-azure-pr.sh was killed'
all_gone "a launcher killed while a read hangs"
mkdir "$TMP_ROOT/shims"
printf '#!/usr/bin/env bash\ntouch "$AZ_FIX/starting"; sleep 3\n"%s" "$@"\nexit $?\n' "$(command -v node)" > "$TMP_ROOT/shims/node" && chmod +x "$TMP_ROOT/shims/node"
ado_scenario "$ahead"
front="$TMP_ROOT/shims:"; start; front=""
until_there "$AZ_FIX/starting" "a launcher killed while node starts"
kill -KILL "$merging"; stops "a launcher killed while node starts"
nothing_sent "a launcher killed while node starts" 'sdd-azure-pr.sh was killed'
# While the completion is being sent, it isn't ended: the PR may merge, and the run says so.
ado_scenario "$ahead" && touch "$AZ_FIX/slow-patch"
start; until_there "$AZ_FIX/patching" "a launcher killed while completing"
kill -KILL "$merging"; stops "a launcher killed while completing"
ends failed "a launcher killed while completing"
[ -f "$AZ_FIX/patched" ] && grep -q 'may have merged' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "a launcher killed while completing not explained"; }
kept_ref "a launcher killed while completing"
wait 2>/dev/null || true
# A message that starts with dashes is a message (#286).
ado_scenario "$ahead"
apr merge --default main --pr 7 --message '--archive c-one' > "$TMP_ROOT/out" 2>&1 || { cat "$TMP_ROOT/out"; fail "a message that starts with dashes"; }
body_check "$(cat "$AZ_FIX/body.json")" "b.completionOptions.mergeCommitMessage.startsWith('--archive c-one') && !b.completionOptions.bypassPolicy" || fail "a message that starts with dashes: $(cat "$AZ_FIX/body.json")"
# A flag where the message should be is a mistake, not the message: --no-merge must not merge.
for flag in --no-merge --bypass-reviewers; do
    ado_scenario "$ahead"
    expect_exit 2 apr merge --default main --pr 7 --message "$flag"
    [ ! -e "$AZ_FIX/body.json" ] || fail "$flag as the message still sent a completion"
done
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
