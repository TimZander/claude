#!/usr/bin/env bash
# Tests the global git hooks in hooks/: pre-push (the main/master block, force pushes and commit
# emails) and pre-commit (runs the repo's own hook). Offline, with real repositories in a
# temporary folder.
#
# Most cases run the hook the way git does, in the repo root with the refs on stdin; the last
# ones go through a real `git push` and `git commit`.
#
# Invoke: bash scripts/test_git-hooks.sh [hooks folder]

set -u

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
HOOKS="$(cd "${1:-$REPO_ROOT/hooks}" && pwd)"
ZERO=0000000000000000000000000000000000000000
TEST_TMPDIR="$(mktemp -d)"
trap 'rm -rf "$TEST_TMPDIR"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
unset GIT_AUTHOR_NAME GIT_AUTHOR_EMAIL GIT_COMMITTER_NAME GIT_COMMITTER_EMAIL

fail=0
pass=0
OUT="$TEST_TMPDIR/out"
check() { # label, 0 when it holds
    if [ "$2" -eq 0 ]; then
        pass=$((pass + 1)); echo "  PASS $1"
    else
        fail=$((fail + 1)); echo "  FAIL $1"; sed 's/^/    | /' "$OUT"
    fi
}
expect() { # label, exit status wanted, text the output holds (or ""), command...
    local label="$1" want="$2" text="$3" got=0; shift 3
    "$@" > "$OUT" 2>&1 || got=$?
    [ "$got" -eq "$want" ] && { [ -z "$text" ] || grep -qF -- "$text" "$OUT"; }; check "$label" $?
}

R="$TEST_TMPDIR/repo"
git init -q --bare "$TEST_TMPDIR/remote.git"
git init -q -b work "$R"
cd "$R" || exit 1
git config user.name Me
git config user.email me@example.test
git remote add origin "$TEST_TMPDIR/remote.git"
commit() { # message, author/committer settings as NAME=value...
    local message="$1"; shift
    env "$@" git commit -q --allow-empty -m "$message" && git rev-parse HEAD
}
push_hook() { printf '%s\n' "$@" | bash "$HOOKS/pre-push" origin url; }
# With the shell that git uses for `#!/bin/sh`, except for the hooks written for bash.
case "$(head -n 1 "$HOOKS/pre-push")" in
    '#!/bin/sh') push_hook() { printf '%s\n' "$@" | sh "$HOOKS/pre-push" origin url; } ;;
esac

base="$(commit base)"
git push -q origin work
git fetch -q origin
next="$(commit next)"

echo "1) main and master"
expect "a push to main is blocked" 1 "Pushing to 'main' is blocked" push_hook "refs/heads/work $next refs/heads/main $base"
expect "a push to master is blocked" 1 "Pushing to 'master' is blocked" push_hook "refs/heads/work $next refs/heads/master $ZERO"
expect "main as the second ref is blocked" 1 "Pushing to 'main' is blocked" push_hook "refs/heads/work $next refs/heads/work $base" "refs/heads/work $next refs/heads/main $base"
expect "deleting main is blocked" 1 "Pushing to 'main' is blocked" push_hook "(delete) $ZERO refs/heads/main $base"
expect "a branch that ends in /main is not main" 0 "" push_hook "refs/heads/work $next refs/heads/feature/main $ZERO"
expect "another branch is allowed" 0 "" push_hook "refs/heads/work $next refs/heads/work $base"
touch .allow-push-main
expect ".allow-push-main allows main" 0 "" push_hook "refs/heads/work $next refs/heads/main $base"
rm .allow-push-main
expect "nothing to push is allowed" 0 "" push_hook ""

echo "2) force pushes"
if (: < /dev/tty) 2>/dev/null; then
    echo "  SKIP force pushes: they would ask on this terminal"
else
    expect "a force push is refused when nobody can answer" 1 "force push blocked" push_hook "refs/heads/work $base refs/heads/work $next"
    expect "so is one over a commit this clone doesn't have" 1 "force push blocked" push_hook "refs/heads/work $next refs/heads/work 1111111111111111111111111111111111111111"
fi
expect "deleting a branch is not a force push" 0 "" push_hook "(delete) $ZERO refs/heads/work $next"

echo "3) commit emails"
EMAIL="don't use an @example.test email"
wrong="$(commit wrong GIT_AUTHOR_EMAIL=me@other.test GIT_COMMITTER_EMAIL=me@other.test)"
expect "without rules, any email is allowed" 0 "" push_hook "refs/heads/work $wrong refs/heads/work $base"
printf '# rules\n\ndomain=example.test\n' > .commit-email-rules
expect "a right email is allowed" 0 "" push_hook "refs/heads/work $next refs/heads/work $base"
expect "a wrong one is refused" 1 "$EMAIL" push_hook "refs/heads/work $wrong refs/heads/work $base"
expect "and its commit and address are named" 1 "$(git rev-parse --short "$wrong")  me@other.test" push_hook "refs/heads/work $wrong refs/heads/work $base"
expect "on a new branch too" 1 "$EMAIL" push_hook "refs/heads/work $wrong refs/heads/new $ZERO"
after="$(commit after)"
expect "and under a right one" 1 "$EMAIL" push_hook "refs/heads/work $after refs/heads/work $base"
for rules in 'domain=example.test' '  domain = example.test  \r\n' 'domain=other.test\ndomain=example.test\n'; do
    # shellcheck disable=SC2059
    printf "$rules" > .commit-email-rules
    expect "rules as $rules: refuses the wrong one" 1 "$EMAIL" push_hook "refs/heads/work $wrong refs/heads/work $base"
    expect "rules as $rules: allows the right one" 0 "" push_hook "refs/heads/work $next refs/heads/work $base"
done
printf '# domain=nowhere.test\n' > .commit-email-rules
expect "a commented rule is none" 0 "" push_hook "refs/heads/work $wrong refs/heads/work $base"
printf 'domain=example.test\n' > .commit-email-rules

git reset -q --hard "$next"
gui="$(commit gui GIT_AUTHOR_EMAIL=me@other.test)"
expect "a wrong author under my own name is refused (a git app sets it)" 1 "$EMAIL" push_hook "refs/heads/work $gui refs/heads/work $base"
git reset -q --hard "$next"
picked="$(commit picked GIT_AUTHOR_NAME=Someone GIT_AUTHOR_EMAIL=someone@other.test)"
expect "a cherry-pick of someone else's commit is allowed" 0 "" push_hook "refs/heads/work $picked refs/heads/work $base"
# Someone else's commits, already on the remote, merged into this branch.
git checkout -q -b theirs "$base"
commit theirs GIT_AUTHOR_NAME=Someone GIT_AUTHOR_EMAIL=s@other.test GIT_COMMITTER_NAME=Someone GIT_COMMITTER_EMAIL=s@other.test > /dev/null
git push -q origin theirs
git checkout -q work && git reset -q --hard "$next" && git merge -q --no-ff -m merge theirs
expect "commits merged from the remote are not judged" 0 "" push_hook "refs/heads/work $(git rev-parse HEAD) refs/heads/work $base"
expect "deleting a branch checks no emails" 0 "" push_hook "(delete) $ZERO refs/heads/work $base"
expect "commits that git can't read are refused" 1 "cannot read the commits being pushed" push_hook "refs/heads/work 1111111111111111111111111111111111111111 refs/heads/new $ZERO"

echo "4) the repo's own hooks"
mkdir -p .git/hooks
printf '#!/bin/sh\necho "own $1 $2"\nwhile read -r line; do echo "got $line"; done\nexit 7\n' > .git/hooks/pre-push
chmod +x .git/hooks/pre-push
two="got refs/heads/work $next refs/heads/b $ZERO"
expect "pre-push: runs with git's arguments, and its status counts" 7 "own origin url" push_hook "refs/heads/work $next refs/heads/a $ZERO" "refs/heads/work $next refs/heads/b $ZERO"
[ "$(grep -c '^got ' "$OUT")" = 2 ] && grep -qxF "$two" "$OUT"; check "pre-push: reads the same refs" $?
expect "pre-push: doesn't run after a block" 1 "is blocked" push_hook "refs/heads/work $next refs/heads/main $base"
! grep -q '^own' "$OUT"; check "pre-push: said nothing after a block" $?
rm .git/hooks/pre-push

echo "5) through git"
installed="$TEST_TMPDIR/installed"
mkdir "$installed" && cp "$HOOKS/pre-push" "$HOOKS/pre-commit" "$installed/" && chmod +x "$installed"/*
git config core.hooksPath "$installed"
expect "git push: a right email goes through" 0 "" git push -q origin work
expect "git commit: doesn't check the email" 0 "" env GIT_AUTHOR_EMAIL=me@other.test GIT_COMMITTER_EMAIL=me@other.test git commit -q --allow-empty -m wrong
expect "git push: a wrong email is refused" 1 "$EMAIL" git push -q origin work
[ "$(git ls-remote origin refs/heads/work | cut -f 1)" = "$(git rev-parse HEAD~1)" ]; check "git push: and nothing was pushed" $?
sha="$(git rev-parse HEAD)"
expect "the fix that the message gives works: rebase" 0 "" git rebase -q "$sha^" --exec "git commit --amend --no-edit --reset-author --allow-empty"
expect "the fix that the message gives works: push" 0 "" git push -q origin work
git reset -q --hard "$sha"
git worktree add -q -b tree "$TEST_TMPDIR/tree" HEAD
expect "git push: refused from a worktree's subfolder" 1 "$EMAIL" sh -c 'cp .commit-email-rules "$1/" && mkdir "$1/sub" && cd "$1/sub" && git push -q origin tree' - "$TEST_TMPDIR/tree"
printf '#!/bin/sh\necho own pre-commit\nexit 1\n' > .git/hooks/pre-commit
chmod +x .git/hooks/pre-commit
expect "git commit: the repo's own hook runs, and can refuse" 1 "own pre-commit" git commit -q --allow-empty -m x
rm .git/hooks/pre-commit

echo ""
echo "Passed: $pass  Failed: $fail"
[ "$fail" -eq 0 ]
