#!/usr/bin/env bash
# Smoke test for start-work.sh — usage error, slug validation, clean-tree refusal,
# happy-path branch creation, --no-worktree mode, --base override, idempotency refusal,
# --base validation (leading '-' or '+', invalid ref names, dotted names still accepted),
# options given without a value, and spec-driven repositories (the new checkout prepared,
# an active change on the default base refused).
#
# Uses a real local git repo as the fixture so we exercise actual `git worktree add`
# and `git checkout -b` behavior. Sets `origin` to a bare repo on the same host.

set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
SUT="$SCRIPT_DIR/start-work.sh"

fail() { echo "FAIL: $*" >&2; exit 1; }
pass() { echo "ok: $*"; }

TMP_ROOT="$(mktemp -d)"
trap 'rm -rf "$TMP_ROOT"' EXIT

# Build a fresh git repo with a bare `origin` and one base commit on `main`.
fresh_repo() {
    local d="$TMP_ROOT/repo.$$.$RANDOM"
    local bare="$TMP_ROOT/origin.$$.$RANDOM.git"
    git init -q --bare "$bare"
    git init -q -b main "$d"
    (
        cd "$d"
        git config user.email "test@example.com"
        git config user.name "Test"
        # Opt out of the team's global pre-push hook for this throwaway test repo
        # (the hook lives in ~/.git-hooks/pre-push and blocks pushes to main).
        : > .allow-push-main
        git remote add origin "$bare"
        echo "seed" > README.md
        git add README.md .allow-push-main
        git commit -q -m "seed"
        git push -q -u origin main
    )
    printf '%s' "$d"
}

# 1. Missing --slug exits with usage.
if bash "$SUT" >/dev/null 2>&1; then
    fail "expected non-zero exit on missing --slug"
fi
pass "usage error on missing --slug"

# 2. Non-kebab-case slug is rejected (uppercase, leading hyphen, etc.).
repo="$(fresh_repo)"
if ( cd "$repo" && bash "$SUT" --slug "BadSlug" >/dev/null 2>&1 ); then
    fail "expected rejection of uppercase slug"
fi
if ( cd "$repo" && bash "$SUT" --slug "-leading-hyphen" >/dev/null 2>&1 ); then
    fail "expected rejection of leading-hyphen slug"
fi
if ( cd "$repo" && bash "$SUT" --slug "trailing-" >/dev/null 2>&1 ); then
    fail "expected rejection of trailing-hyphen slug"
fi
pass "non-kebab-case slug rejected"

# 3. StartWork_InvalidId_RefusedWithMessage
#    Anything but 1-10 digits with no leading zero is refused before any git work,
#    including a value with a newline in it (grep matched such values line by line).
# Arrange
repo="$(fresh_repo)"
slug="valid-slug"
exit_usage=2
newline_id="12
../x"
trailing_newline_id="12
"
tab_id="$(printf '12\t')"
cr_id="$(printf '12\r')"
for bad_id in "bad/id" "abc" "12-34" "7a" "#29" "+5" " 5" "5 " "0" "007" "12345678901" \
              "$newline_id" "$trailing_newline_id" "$tab_id" "$cr_id"; do
    # Act
    rc=0
    err="$( cd "$repo" && bash "$SUT" --slug "$slug" --id "$bad_id" 2>&1 >/dev/null )" || rc=$?
    # Assert
    [ "$rc" -eq "$exit_usage" ] || fail "expected exit $exit_usage for --id $(printf '%q' "$bad_id"), got $rc"
    grep -qF -- "must be a number" <<<"$err" || fail "expected a --id message for $(printf '%q' "$bad_id"), got: $err"
done
[ ! -e "$repo/.claude" ] || fail "expected no .claude directory after rejected ids"
[ -z "$( cd "$repo" && git branch --list 'branches/*' )" ] || fail "expected no branch after rejected ids"
pass "invalid --id values are refused with a message, no directory and no branch"

# 3b. StartWork_SlugWithControlCharacter_RefusedWithMessage
# Arrange
repo="$(fresh_repo)"
id="31"
exit_usage=2
newline_slug="ok
../../escape"
trailing_newline_slug="ok
"
tab_slug="$(printf 'ok\t')"
cr_slug="$(printf 'ok\r')"
for bad_slug in "$newline_slug" "$trailing_newline_slug" "$tab_slug" "$cr_slug"; do
    # Act
    rc=0
    err="$( cd "$repo" && bash "$SUT" --slug "$bad_slug" --id "$id" 2>&1 >/dev/null )" || rc=$?
    # Assert
    [ "$rc" -eq "$exit_usage" ] || fail "expected exit $exit_usage for --slug $(printf '%q' "$bad_slug"), got $rc"
    grep -qF -- "is not kebab-case" <<<"$err" || fail "expected a --slug message for $(printf '%q' "$bad_slug"), got: $err"
done
[ ! -e "$repo/.claude" ] || fail "expected no .claude directory after a rejected slug"
[ -z "$( cd "$repo" && git branch --list 'branches/*' )" ] || fail "expected no branch after a rejected slug"
pass "a --slug with a newline, tab or CR is refused with a message, no directory and no branch"

# 3c. StartWork_BoundaryIds_CreateBranchAndWorktree
#     The shortest (one digit) and longest (ten digits) ids are accepted.
# Arrange
slug="edge-id"
exit_ok=0
for good_id in "5" "9999999999"; do
    repo="$(fresh_repo)"
    # Act
    rc=0
    out="$( cd "$repo" && bash "$SUT" --slug "$slug" --id "$good_id" 2>/dev/null )" || rc=$?
    # Assert
    [ "$rc" -eq "$exit_ok" ] || fail "expected exit $exit_ok for --id $good_id, got $rc"
    grep -qx -- "BRANCH=branches/$good_id-$slug" <<<"$out" || fail "expected a BRANCH line for --id $good_id, got: $out"
    ( cd "$repo" && git show-ref --verify --quiet "refs/heads/branches/$good_id-$slug" ) \
        || fail "expected branch branches/$good_id-$slug to exist"
    [ -d "$repo/.claude/worktrees/$good_id-$slug" ] || fail "expected a worktree for --id $good_id"
done
pass "a one-digit and a ten-digit --id are accepted"

# 4. Dirty working tree is refused.
repo="$(fresh_repo)"
echo "dirt" > "$repo/uncommitted.txt"
( cd "$repo" && git add uncommitted.txt )
if ( cd "$repo" && bash "$SUT" --slug "anything" --id "1" >/dev/null 2>&1 ); then
    fail "expected refusal on dirty tree"
fi
pass "dirty working tree refused"

# 5. Happy path with --id: creates worktree at .claude/worktrees/<id>-<slug>/, branch
#    branches/<id>-<slug>, prints BRANCH= and WORKTREE_PATH= on the last two stdout lines.
repo="$(fresh_repo)"
out="$( cd "$repo" && bash "$SUT" --slug "my-feature" --id "42" 2>/dev/null )"
last="$(printf '%s\n' "$out" | tail -1)"
prev="$(printf '%s\n' "$out" | tail -2 | head -1)"
[ "$last" = "WORKTREE_PATH=.claude/worktrees/42-my-feature" ] \
    || fail "expected WORKTREE_PATH on last line, got: $last"
[ "$prev" = "BRANCH=branches/42-my-feature" ] \
    || fail "expected BRANCH on second-to-last line, got: $prev"
[ -d "$repo/.claude/worktrees/42-my-feature" ] \
    || fail "expected worktree directory to exist"
( cd "$repo/.claude/worktrees/42-my-feature" && [ "$(git branch --show-current)" = "branches/42-my-feature" ] ) \
    || fail "expected worktree to be on branches/42-my-feature"
pass "worktree-mode happy path with --id creates branches/<id>-<slug> at .claude/worktrees/<id>-<slug>"

# 6. Happy path without --id: branch is branches/<slug>, worktree dir matches.
repo="$(fresh_repo)"
out="$( cd "$repo" && bash "$SUT" --slug "no-id-feature" 2>/dev/null )"
last="$(printf '%s\n' "$out" | tail -1)"
prev="$(printf '%s\n' "$out" | tail -2 | head -1)"
[ "$last" = "WORKTREE_PATH=.claude/worktrees/no-id-feature" ] \
    || fail "expected WORKTREE_PATH no-id-feature, got: $last"
[ "$prev" = "BRANCH=branches/no-id-feature" ] \
    || fail "expected BRANCH branches/no-id-feature, got: $prev"
pass "no-id mode produces branches/<slug>"

# 7. --no-worktree mode: branch in-place, no worktree dir, BRANCH= is the only stdout line.
repo="$(fresh_repo)"
out="$( cd "$repo" && bash "$SUT" --slug "in-place" --id "7" --no-worktree 2>/dev/null )"
[ "$out" = "BRANCH=branches/7-in-place" ] \
    || fail "expected BRANCH-only output in --no-worktree mode, got: $out"
[ ! -d "$repo/.claude/worktrees/7-in-place" ] \
    || fail "expected NO worktree directory in --no-worktree mode"
( cd "$repo" && [ "$(git branch --show-current)" = "branches/7-in-place" ] ) \
    || fail "expected current branch to be branches/7-in-place after --no-worktree"
pass "--no-worktree mode creates branch in place, no worktree dir"

# 8. --base override: create branch from a non-main base.
repo="$(fresh_repo)"
( cd "$repo" \
    && git checkout -q -b feature/long-lived \
    && echo "feature seed" > feature.txt \
    && git add feature.txt \
    && git commit -q -m "feature seed" \
    && git push -q -u origin feature/long-lived \
    && git checkout -q main )
out="$( cd "$repo" && bash "$SUT" --slug "subfeature" --id "99" --base "feature/long-lived" 2>/dev/null )"
last="$(printf '%s\n' "$out" | tail -1)"
[ "$last" = "WORKTREE_PATH=.claude/worktrees/99-subfeature" ] \
    || fail "expected --base override to still produce expected worktree path, got: $last"
# Verify the new branch's parent is the feature branch tip, not main.
( cd "$repo/.claude/worktrees/99-subfeature" \
    && git merge-base --is-ancestor "origin/feature/long-lived" HEAD ) \
    || fail "expected new branch to be rooted at origin/feature/long-lived"
pass "--base <branch> roots the new branch off the specified base"

# 9. Idempotency refusal: re-running with the same slug+id (worktree already exists) errors.
repo="$(fresh_repo)"
( cd "$repo" && bash "$SUT" --slug "idem" --id "11" >/dev/null 2>&1 )
if ( cd "$repo" && bash "$SUT" --slug "idem" --id "11" >/dev/null 2>&1 ); then
    fail "expected refusal on second run with same slug+id"
fi
pass "second run with same slug+id is refused (no silent overwrite)"

# 10. Refusal when branch already exists locally even without a worktree.
repo="$(fresh_repo)"
( cd "$repo" && git branch branches/55-pre-existing )
if ( cd "$repo" && bash "$SUT" --slug "pre-existing" --id "55" --no-worktree >/dev/null 2>&1 ); then
    fail "expected refusal when target branch already exists locally"
fi
pass "refuses to clobber existing local branch"

# 11. --base that doesn't exist on origin → clear error.
repo="$(fresh_repo)"
if ( cd "$repo" && bash "$SUT" --slug "x" --id "1" --base "no-such-branch" >/dev/null 2>&1 ); then
    fail "expected non-zero exit when --base doesn't exist on origin"
fi
pass "non-existent --base is rejected"

# 12. Branch already exists on origin (but not locally) → refuse with a coordination hint.
#     A second clone of the same origin pushes the target branch, then the script tries
#     to create the same branch in the first clone — should refuse rather than silently
#     create a divergent local copy.
repo="$(fresh_repo)"
# Find this repo's bare origin so we can clone a second working copy that pushes the conflict.
bare_origin="$( cd "$repo" && git remote get-url origin )"
collaborator="$TMP_ROOT/collab.$$.$RANDOM"
git clone -q "$bare_origin" "$collaborator"
( cd "$collaborator" \
    && git config user.email "collab@example.com" \
    && git config user.name "Collab" \
    && : > .allow-push-main \
    && git checkout -q -b branches/77-conflicting \
    && echo "collab work" > collab.txt \
    && git add collab.txt \
    && git commit -q -m "collab seed" \
    && git push -q -u origin branches/77-conflicting )
err="$( cd "$repo" && bash "$SUT" --slug "conflicting" --id "77" 2>&1 >/dev/null || true )"
echo "$err" | grep -qi "already exists on origin" \
    || fail "expected origin-side collision error, got: $err"
# And no worktree should have been created locally as a side effect.
[ ! -d "$repo/.claude/worktrees/77-conflicting" ] \
    || fail "expected NO worktree to be created when origin already has the branch"
pass "branch already on origin (but not local) is refused"

# 13. Regression (#155): running from INSIDE an existing worktree must create the new
#     worktree as a SIBLING under the MAIN repo's .claude/worktrees/, not NESTED inside
#     the current worktree. Pre-fix, REPO_ROOT was resolved via `git rev-parse
#     --show-toplevel`, which returns the *current* worktree's root, so starting story B
#     from within story A's worktree produced
#     <repo>/.claude/worktrees/<A>/.claude/worktrees/<B>.
repo="$(fresh_repo)"
# Story A: create the first worktree from the main checkout.
( cd "$repo" && bash "$SUT" --slug "story-a" --id "100" >/dev/null 2>&1 ) \
    || fail "setup: expected story-a worktree creation to succeed"
wt_a="$repo/.claude/worktrees/100-story-a"
[ -d "$wt_a" ] || fail "setup: expected story-a worktree to exist"
# Story B: run the script with cwd INSIDE story A's worktree.
out="$( cd "$wt_a" && bash "$SUT" --slug "story-b" --id "200" 2>/dev/null )"
last="$(printf '%s\n' "$out" | tail -1)"
[ "$last" = "WORKTREE_PATH=.claude/worktrees/200-story-b" ] \
    || fail "expected sibling WORKTREE_PATH for story-b, got: $last"
[ -d "$repo/.claude/worktrees/200-story-b" ] \
    || fail "expected story-b worktree as a SIBLING under the main repo root"
[ ! -e "$wt_a/.claude/worktrees/200-story-b" ] \
    || fail "story-b worktree was NESTED inside story-a's worktree (bug #155 regression)"
( cd "$repo/.claude/worktrees/200-story-b" \
    && [ "$(git branch --show-current)" = "branches/200-story-b" ] ) \
    || fail "expected story-b worktree on branches/200-story-b"
pass "worktree from inside an existing worktree lands as a sibling, not nested (#155)"

# 14. Regression (#155): --no-worktree run from INSIDE an existing worktree must switch
#     THAT worktree onto the new branch (its documented "current checkout" semantics), not
#     the main checkout. The fix resolves REPO_ROOT via --show-toplevel for in-place mode,
#     so `git checkout -b` acts on the worktree the user is in — using the main root would
#     silently switch the main checkout's branch instead.
repo="$(fresh_repo)"
( cd "$repo" && bash "$SUT" --slug "host-a" --id "300" >/dev/null 2>&1 ) \
    || fail "setup: expected host-a worktree creation to succeed"
wt_host="$repo/.claude/worktrees/300-host-a"
[ -d "$wt_host" ] || fail "setup: expected host-a worktree to exist"
out="$( cd "$wt_host" && bash "$SUT" --slug "child-b" --id "301" --no-worktree 2>/dev/null )"
[ "$out" = "BRANCH=branches/301-child-b" ] \
    || fail "expected BRANCH-only output for --no-worktree from inside a worktree, got: $out"
# The CURRENT worktree (host-a) must now be on the new branch...
( cd "$wt_host" && [ "$(git branch --show-current)" = "branches/301-child-b" ] ) \
    || fail "expected host-a worktree to be switched onto branches/301-child-b"
# ...and the MAIN checkout must be untouched (still on main).
( cd "$repo" && [ "$(git branch --show-current)" = "main" ] ) \
    || fail "main checkout was switched off main by an in-place run from inside a worktree"
# No new worktree directory should have been created.
[ ! -d "$repo/.claude/worktrees/301-child-b" ] \
    || fail "expected NO worktree directory in --no-worktree mode"
pass "--no-worktree from inside a worktree switches the current worktree, not main (#155)"

# 15. StartWork_BaseStartingWithDash_RefusedBeforeGitRunsIt
#     Regression: --base used to reach git unchecked, so a value starting with "-" was read
#     as a git option. The payload has no space, so only the leading-dash check stops it
#     (it is a valid ref name otherwise); the helper it names records whether it ran.
# Arrange
repo="$(fresh_repo)"
id="15"
slug="dash-base"
exit_usage=2
printf '#!/bin/sh\ntouch "$(dirname "$0")/helper-ran"\nexit 1\n' > "$repo/helper.sh"
chmod +x "$repo/helper.sh"
# Act
rc=0
err="$( cd "$repo" && bash "$SUT" --slug "$slug" --id "$id" --base "--upload-pack=./helper.sh" 2>&1 >/dev/null )" || rc=$?
# Assert
[ "$rc" -eq "$exit_usage" ] || fail "expected exit $exit_usage for a --base starting with '-', got $rc"
grep -qF -- "needs a value" <<<"$err" || fail "expected the dash value to be refused as a missing value, got: $err"
[ ! -e "$repo/helper-ran" ] || fail "a --base starting with '-' reached git as an option"
[ ! -d "$repo/.claude/worktrees/$id-$slug" ] || fail "expected no worktree for a rejected --base"
pass "--base starting with '-' is refused before git sees it"

# 16. StartWork_InvalidBaseNames_RefusedWithMessage
# Arrange
repo="$(fresh_repo)"
id="16"
slug="bad-base"
exit_usage=2
for bad_base in "+main" "a..b" "@{-1}" "has space" "   " "trailing/" "a~1" "a^1" "a:b" \
                "x.lock" ".hidden" "a/.b" "a//b" "a." "*" 'a\b'; do
    # Act
    rc=0
    err="$( cd "$repo" && bash "$SUT" --slug "$slug" --id "$id" --base "$bad_base" 2>&1 >/dev/null )" || rc=$?
    # Assert
    [ "$rc" -eq "$exit_usage" ] || fail "expected exit $exit_usage for --base '$bad_base', got $rc"
    grep -qF -- "is not a valid branch name" <<<"$err" || fail "expected a --base message for '$bad_base', got: $err"
    [ ! -d "$repo/.claude/worktrees/$id-$slug" ] || fail "expected no worktree for --base '$bad_base'"
done
pass "invalid --base names are refused with a message and no worktree"

# 17. StartWork_OptionWithoutValue_RefusedWithMessage
#     Covers the value missing at the end, empty, and replaced by the next flag.
# Arrange
repo="$(fresh_repo)"
slug="no-value"
exit_usage=2
# Each case is "<option that lacks a value>|<arguments>".
while IFS='|' read -r option args; do
    # Act
    rc=0
    # shellcheck disable=SC2086 # word splitting of $args is intended
    err="$( cd "$repo" && bash "$SUT" $args 2>&1 >/dev/null )" || rc=$?
    # Assert
    [ "$rc" -eq "$exit_usage" ] || fail "expected exit $exit_usage for '$args', got $rc"
    grep -qF -- "$option needs a value" <<<"$err" || fail "expected '$option needs a value' for '$args', got: $err"
done <<CASES
--base|--slug $slug --base
--id|--slug $slug --id
--slug|--slug
--base|--slug $slug --base --no-worktree
--id|--slug $slug --id --no-worktree
--slug|--slug --id 5
CASES
# An empty value is a missing value too.
rc=0
err="$( cd "$repo" && bash "$SUT" --slug "$slug" --id "" 2>&1 >/dev/null )" || rc=$?
[ "$rc" -eq "$exit_usage" ] || fail "expected exit $exit_usage for an empty --id, got $rc"
grep -qF -- "--id needs a value" <<<"$err" || fail "expected '--id needs a value' for an empty --id, got: $err"
pass "an option without a value is refused with a clear message"

# 18. StartWork_DottedBaseName_CreatesBranchFromIt
#     Validation must not reject ordinary release-style names.
# Arrange
repo="$(fresh_repo)"
id="18"
slug="from-release"
base="release/1.2"
( cd "$repo" \
    && git checkout -q -b "$base" \
    && echo "release" > release.txt \
    && git add release.txt \
    && git commit -q -m "release seed" \
    && git push -q -u origin "$base" \
    && git checkout -q main )
# Act
out="$( cd "$repo" && bash "$SUT" --slug "$slug" --id "$id" --base "$base" 2>/dev/null )"
# Assert
[ "$(printf '%s\n' "$out" | tail -1)" = "WORKTREE_PATH=.claude/worktrees/$id-$slug" ] \
    || fail "expected a worktree for --base '$base', got: $out"
( cd "$repo/.claude/worktrees/$id-$slug" && git merge-base --is-ancestor "origin/$base" HEAD ) \
    || fail "expected the new branch to be rooted at origin/$base"
pass "a dotted --base like '$base' is accepted"

# Spec-driven fixtures: .claude/sdd-workflow.md marks the repository, and a stub
# scripts/sdd/session-start.sh records the directory it was asked to prepare.
make_sdd() {
    local d="$1"
    shift
    (
        cd "$d"
        mkdir -p .claude scripts/sdd openspec/changes/archive/2026-01-01-old
        echo "# Spec-driven workflow" > .claude/sdd-workflow.md
        cat > scripts/sdd/session-start.sh <<'STUB'
#!/usr/bin/env bash
: > "$1/.sdd-ready"
echo "sdd: stub ready"
STUB
        echo "old" > openspec/changes/archive/2026-01-01-old/proposal.md
        for change in "$@"; do
            mkdir -p "openspec/changes/$change"
            echo "proposal" > "openspec/changes/$change/proposal.md"
        done
        git add .claude scripts openspec
        git commit -q -m "sdd"
        git push -q origin main
    )
}

# 19. StartWork_NotSpecDriven_PrintsNoSddLine
# Arrange
repo="$(fresh_repo)"
# Act
out="$( cd "$repo" && bash "$SUT" --slug "plain-repo" --id "19" 2>/dev/null )"
# Assert
! grep -q '^SDD=' <<<"$out" || fail "expected no SDD= line outside a spec-driven repo, got: $out"
pass "a repository without .claude/sdd-workflow.md gets no SDD= line"

# 20. StartWork_SpecDriven_PreparesTheNewWorktree
# Arrange
repo="$(fresh_repo)"
make_sdd "$repo"
id="20"
slug="sdd-worktree"
# Act
out="$( cd "$repo" && bash "$SUT" --slug "$slug" --id "$id" 2>/dev/null )"
# Assert
[ "$(printf '%s\n' "$out" | tail -1)" = "WORKTREE_PATH=.claude/worktrees/$id-$slug" ] \
    || fail "expected WORKTREE_PATH as the last line, got: $out"
grep -qx 'SDD=spec-driven' <<<"$out" || fail "expected SDD=spec-driven, got: $out"
grep -qx 'sdd: stub ready' <<<"$out" || fail "expected session-start.sh's status on stdout, got: $out"
[ -e "$repo/.claude/worktrees/$id-$slug/.sdd-ready" ] || fail "expected session-start.sh to run in the new worktree"
[ ! -e "$repo/.sdd-ready" ] || fail "expected session-start.sh not to run in the main checkout"
pass "a spec-driven repository's new worktree is prepared with its own session-start.sh"

# 21. StartWork_SpecDrivenNoWorktree_PreparesTheCheckout
# Arrange
repo="$(fresh_repo)"
make_sdd "$repo"
# Act
out="$( cd "$repo" && bash "$SUT" --slug "sdd-in-place" --id "21" --no-worktree 2>/dev/null )"
# Assert
[ "$(printf '%s\n' "$out" | tail -1)" = "BRANCH=branches/21-sdd-in-place" ] || fail "expected BRANCH as the last line, got: $out"
grep -qx 'SDD=spec-driven' <<<"$out" || fail "expected SDD=spec-driven, got: $out"
[ -e "$repo/.sdd-ready" ] || fail "expected session-start.sh to run in the checkout"
pass "--no-worktree in a spec-driven repository prepares the current checkout"

# 22. StartWork_ActiveSpecChangeOnDefaultBase_Refused
# Arrange
repo="$(fresh_repo)"
make_sdd "$repo" "add-cancel-booking"
# Act
rc=0
err="$( cd "$repo" && bash "$SUT" --slug "blocked" --id "22" 2>&1 >/dev/null )" || rc=$?
# Assert
[ "$rc" -eq 1 ] || fail "expected exit 1 with an active change on the default base, got $rc"
grep -qF -- "add-cancel-booking" <<<"$err" || fail "expected the active change named, got: $err"
grep -qF -- "/sdd:archive-pr" <<<"$err" || fail "expected the archive command named, got: $err"
[ -z "$( cd "$repo" && git branch --list 'branches/*' )" ] || fail "expected no branch after the refusal"
[ ! -e "$repo/.claude/worktrees" ] || fail "expected no worktree after the refusal"
pass "an active spec change on the default base is refused before any branch exists"

# 23. StartWork_ActiveSpecChangeWithExplicitBase_Allowed
# Arrange
repo="$(fresh_repo)"
make_sdd "$repo" "add-cancel-booking"
# Act
rc=0
out="$( cd "$repo" && bash "$SUT" --slug "child-task" --id "23" --base main 2>"$TMP_ROOT/err23" )" || rc=$?
# Assert
[ "$rc" -eq 0 ] || fail "expected success with an explicit --base, got $rc: $(cat "$TMP_ROOT/err23")"
grep -qF -- "add-cancel-booking" "$TMP_ROOT/err23" || fail "expected a note naming the active change"
grep -qx 'SDD=spec-driven' <<<"$out" || fail "expected SDD=spec-driven, got: $out"
pass "an explicit --base reports active spec changes instead of refusing"

echo "all smoke tests passed"
