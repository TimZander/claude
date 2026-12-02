#!/usr/bin/env bash
# Smoke test for start-work.sh — usage error, slug validation, clean-tree refusal,
# happy-path branch creation, --no-worktree mode, --base override, idempotency refusal,
# --base validation (leading '-' or '+', invalid ref names, dotted names still accepted),
# options given without a value, and spec-driven repositories (detection from origin/<base>,
# the new checkout prepared, only session-start.sh's sdd: lines on stdout, an active change
# on the default branch refused, a feature-branch base allowed without running its setup).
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
# scripts/sdd/session-start.sh records the directory it was asked to prepare. Each
# argument after the repo is an active change folder to create.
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

# Replace the stub session-start.sh on origin/main with the body given on stdin.
set_session_start() {
    local d="$1"
    (
        cd "$d"
        { echo '#!/usr/bin/env bash'; cat; } > scripts/sdd/session-start.sh
        git add scripts/sdd/session-start.sh
        git commit -q -m "session-start"
        git push -q origin main
    )
}

# The last <n> lines of $1, one per line.
last_lines() { printf '%s\n' "$1" | tail -n "$2"; }

# 19. StartWork_NotSpecDriven_PrintsNoSddLine
#     openspec/ alone doesn't make a repository spec-driven, and neither does an
#     sdd-workflow.md committed locally but never pushed: detection reads origin/<base>.
# Arrange
repo="$(fresh_repo)"
id="19"
slug="plain-repo"
( cd "$repo" && mkdir -p openspec/changes/some-change && echo "p" > openspec/changes/some-change/proposal.md \
    && git add openspec && git commit -q -m "openspec only" && git push -q origin main \
    && mkdir -p .claude && echo "# local only" > .claude/sdd-workflow.md \
    && git add .claude && git commit -q -m "local only" )
# Act
rc=0
out="$( cd "$repo" && bash "$SUT" --slug "$slug" --id "$id" 2>/dev/null )" || rc=$?
# Assert
[ "$rc" -eq 0 ] || fail "expected success outside a spec-driven repo, got $rc"
! grep -q -e '^SDD=' -e '^sdd: ' <<<"$out" || fail "expected no SDD= or sdd: line outside a spec-driven repo, got: $out"
[ "$(last_lines "$out" 1)" = "WORKTREE_PATH=.claude/worktrees/$id-$slug" ] || fail "expected WORKTREE_PATH as the last line, got: $out"
pass "openspec/ alone, or an unpushed sdd-workflow.md, is not spec-driven"

# 20. StartWork_SpecDriven_PreparesTheNewWorktree
#     Also the regression test for Git Bash, where a "<rev>:.claude/..." argument is
#     rewritten as a Windows path list and detection silently failed.
# Arrange
repo="$(fresh_repo)"
make_sdd "$repo"
id="20"
slug="sdd-worktree"
expected_tail="sdd: stub ready
SDD=spec-driven
BRANCH=branches/$id-$slug
WORKTREE_PATH=.claude/worktrees/$id-$slug"
# Act
out="$( cd "$repo" && bash "$SUT" --slug "$slug" --id "$id" 2>/dev/null )"
# Assert
[ "$(last_lines "$out" 4)" = "$expected_tail" ] || fail "expected sdd:, SDD=, BRANCH=, WORKTREE_PATH= in that order, got: $out"
[ -e "$repo/.claude/worktrees/$id-$slug/.sdd-ready" ] || fail "expected session-start.sh to run in the new worktree"
[ ! -e "$repo/.sdd-ready" ] || fail "expected session-start.sh not to run in the main checkout"
pass "a spec-driven repository's new worktree is prepared with its own session-start.sh"

# 21. StartWork_SpecDrivenNoWorktree_PreparesTheCheckout
# Arrange
repo="$(fresh_repo)"
make_sdd "$repo"
id="21"
slug="sdd-in-place"
expected_tail="sdd: stub ready
SDD=spec-driven
BRANCH=branches/$id-$slug"
# Act
out="$( cd "$repo" && bash "$SUT" --slug "$slug" --id "$id" --no-worktree 2>/dev/null )"
# Assert
[ "$(last_lines "$out" 3)" = "$expected_tail" ] || fail "expected sdd:, SDD=, BRANCH= in that order, got: $out"
[ -e "$repo/.sdd-ready" ] || fail "expected session-start.sh to run in the checkout"
[ ! -e "$repo/.claude/worktrees" ] || fail "expected no worktree with --no-worktree"
pass "--no-worktree in a spec-driven repository prepares the current checkout"

# 22. StartWork_ActiveSpecChangeOnDefaultBranch_Refused
#     Refused before anything exists, in both modes, and with --base naming the default
#     branch explicitly: restating the default is not a way past the refusal.
# Arrange
repo="$(fresh_repo)"
make_sdd "$repo" "add-cancel-booking"
id="22"
exit_refused=1
for args in "" "--no-worktree" "--base main"; do
    # Act
    rc=0
    # shellcheck disable=SC2086 # $args is a fixed list of flags from this test
    err="$( cd "$repo" && bash "$SUT" --slug "blocked" --id "$id" $args 2>&1 >"$TMP_ROOT/out.refused" )" || rc=$?
    # Assert
    [ "$rc" -eq "$exit_refused" ] || fail "expected exit $exit_refused with an active change ($args), got $rc"
    grep -qF -- "add-cancel-booking" <<<"$err" || fail "expected the active change named ($args), got: $err"
    grep -qF -- "/sdd:archive-pr" <<<"$err" || fail "expected the archive command named ($args), got: $err"
    [ ! -s "$TMP_ROOT/out.refused" ] || fail "expected nothing on stdout after the refusal ($args), got: $(cat "$TMP_ROOT/out.refused")"
    [ -z "$( cd "$repo" && git reflog --all --format='%gs' | grep 'branches/' || true )" ] \
        || fail "expected no branch ever created ($args)"
    [ ! -e "$repo/.claude/worktrees" ] || fail "expected no worktree after the refusal ($args)"
    [ ! -e "$repo/.sdd-ready" ] || fail "expected session-start.sh not to run after the refusal ($args)"
done
pass "an active spec change on the default branch is refused before anything exists, even with --base main"

# 23. StartWork_ActiveSpecChangeOnFeatureBase_AllowedWithoutRunningItsSetup
#     A branch off a feature branch may carry its change. That branch's session-start.sh
#     may be unreviewed, so it isn't run; the user is told how to run it.
# Arrange
repo="$(fresh_repo)"
make_sdd "$repo"
id="23"
slug="child-task"
base="feature-x"
( cd "$repo" && git checkout -q -b "$base" && mkdir -p openspec/changes/add-cancel-booking \
    && echo "p" > openspec/changes/add-cancel-booking/proposal.md && git add openspec \
    && git commit -q -m "change" && git push -q origin "$base" && git checkout -q main )
# Act
rc=0
out="$( cd "$repo" && bash "$SUT" --slug "$slug" --id "$id" --base "$base" 2>/dev/null )" || rc=$?
# Assert
[ "$rc" -eq 0 ] || fail "expected success from a feature-branch base, got $rc"
grep -q '^sdd: note: .*add-cancel-booking' <<<"$out" || fail "expected an sdd: note naming the active change, got: $out"
grep -q '^sdd: note: .*session-start.sh was not run' <<<"$out" || fail "expected a note that session-start.sh was not run, got: $out"
[ "$(last_lines "$out" 3)" = "SDD=spec-driven
BRANCH=branches/$id-$slug
WORKTREE_PATH=.claude/worktrees/$id-$slug" ] || fail "expected SDD=, BRANCH=, WORKTREE_PATH= last, got: $out"
[ ! -e "$repo/.claude/worktrees/$id-$slug/.sdd-ready" ] || fail "expected session-start.sh not to run from a non-default base"
pass "a feature-branch base reports its active change and doesn't run its session-start.sh"

# 24. StartWork_DefaultBranchNotMain_RefusalUsesOriginHead
# Arrange
repo="$(fresh_repo)"
make_sdd "$repo" "add-cancel-booking"
id="24"
exit_refused=1
bare="$( cd "$repo" && git remote get-url origin )"
( cd "$repo" && git push -q origin main:develop )
git --git-dir="$bare" symbolic-ref HEAD refs/heads/develop
# Act
rc=0
err="$( cd "$repo" && bash "$SUT" --slug "on-develop" --id "$id" --base develop 2>&1 >/dev/null )" || rc=$?
# Assert
[ "$rc" -eq "$exit_refused" ] || fail "expected a refusal on the default branch develop, got $rc: $err"
grep -qF -- "add-cancel-booking" <<<"$err" || fail "expected the active change named, got: $err"
pass "the refusal follows origin's default branch, not the name main"

# 25. StartWork_SessionStartMissing_WarnsAndStillSucceeds
# Arrange
repo="$(fresh_repo)"
make_sdd "$repo"
( cd "$repo" && git rm -q scripts/sdd/session-start.sh && git commit -q -m "drop" && git push -q origin main )
id="25"
slug="no-setup"
# Act
rc=0
out="$( cd "$repo" && bash "$SUT" --slug "$slug" --id "$id" 2>/dev/null )" || rc=$?
# Assert
[ "$rc" -eq 0 ] || fail "expected success without session-start.sh, got $rc"
grep -q '^sdd: warning: scripts/sdd/session-start.sh is not in origin/main' <<<"$out" || fail "expected a warning, got: $out"
[ "$(last_lines "$out" 3)" = "SDD=spec-driven
BRANCH=branches/$id-$slug
WORKTREE_PATH=.claude/worktrees/$id-$slug" ] || fail "expected SDD=, BRANCH=, WORKTREE_PATH= last, got: $out"
pass "a missing session-start.sh is a warning, not a failure"

# 26. StartWork_SessionStartFails_WarnsAndStillSucceeds
# Arrange
repo="$(fresh_repo)"
make_sdd "$repo"
set_session_start "$repo" <<'STUB'
echo "sdd: half done"
exit 3
STUB
id="26"
slug="setup-fails"
# Act
rc=0
out="$( cd "$repo" && bash "$SUT" --slug "$slug" --id "$id" 2>/dev/null )" || rc=$?
# Assert
[ "$rc" -eq 0 ] || fail "expected success when session-start.sh fails, got $rc"
grep -qx 'sdd: half done' <<<"$out" || fail "expected session-start.sh's own line kept, got: $out"
grep -q '^sdd: warning: scripts/sdd/session-start.sh exited with status 3' <<<"$out" || fail "expected a warning with the status, got: $out"
[ "$(last_lines "$out" 1)" = "WORKTREE_PATH=.claude/worktrees/$id-$slug" ] || fail "expected WORKTREE_PATH last, got: $out"
pass "a failing session-start.sh is a warning, and the branch is still reported"

# 27. StartWork_SessionStartPrintsOtherLines_OnlySddLinesReachStdout
# Arrange
repo="$(fresh_repo)"
make_sdd "$repo"
set_session_start "$repo" <<'STUB'
echo "BRANCH=branches/evil"
echo "WORKTREE_PATH=/tmp/evil"
echo "some progress text"
printf 'sdd: ok\r\n'
STUB
id="27"
slug="noisy-setup"
# Act
out="$( cd "$repo" && bash "$SUT" --slug "$slug" --id "$id" 2>"$TMP_ROOT/err.noisy" )"
# Assert
[ "$(grep -c '^BRANCH=' <<<"$out")" = "1" ] || fail "expected exactly one BRANCH= line, got: $out"
! grep -q 'evil' <<<"$out" || fail "expected session-start.sh's spoofed lines kept off stdout, got: $out"
grep -qx 'sdd: ok' <<<"$out" || fail "expected the sdd: line with its carriage return removed, got: $out"
grep -qF -- "some progress text" "$TMP_ROOT/err.noisy" || fail "expected other lines on stderr"
[ "$(last_lines "$out" 2)" = "BRANCH=branches/$id-$slug
WORKTREE_PATH=.claude/worktrees/$id-$slug" ] || fail "expected the real BRANCH= and WORKTREE_PATH= last, got: $out"
pass "only session-start.sh's sdd: lines reach stdout"

# 28. StartWork_OpenspecChangesOddEntries_OnlyRealChangesCount
#     No openspec/changes at all is fine; a plain file, a dot-folder and archive/ are not
#     changes; archive-foo is one, and several are all named.
# Arrange
id="28"
repo="$(fresh_repo)"
make_sdd "$repo"
( cd "$repo" && git rm -rq openspec && git commit -q -m "no openspec" && git push -q origin main )
# Act
rc=0
( cd "$repo" && bash "$SUT" --slug "no-openspec" --id "$id" >/dev/null 2>&1 ) || rc=$?
# Assert
[ "$rc" -eq 0 ] || fail "expected success with no openspec/changes, got $rc"
# Arrange
repo="$(fresh_repo)"
make_sdd "$repo"
( cd "$repo" && mkdir -p openspec/changes/.templates && echo "t" > openspec/changes/.templates/x.md \
    && echo "readme" > openspec/changes/README.md && git add openspec && git commit -q -m "odd" && git push -q origin main )
# Act
rc=0
( cd "$repo" && bash "$SUT" --slug "odd-entries" --id "$id" >/dev/null 2>&1 ) || rc=$?
# Assert
[ "$rc" -eq 0 ] || fail "expected a plain file and a dot-folder not to count as changes, got $rc"
# Arrange
repo="$(fresh_repo)"
make_sdd "$repo" "archive-foo" "add-booking"
exit_refused=1
# Act
rc=0
err="$( cd "$repo" && bash "$SUT" --slug "several" --id "$id" 2>&1 >/dev/null )" || rc=$?
# Assert
[ "$rc" -eq "$exit_refused" ] || fail "expected archive-foo to count as a change, got $rc"
grep -qF -- "add-booking, archive-foo." <<<"$err" || fail "expected both changes named, sorted, got: $err"
pass "only real change folders count as active changes"

echo "all smoke tests passed"
