#!/usr/bin/env bash
# Smoke test for scripts/wsl-sync.sh, against throwaway git repositories. Runs anywhere bash
# and git do; it needs no WSL.
#
# Invoke: bash scripts/test_wsl-sync.sh

set -u

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
SUT="$SCRIPT_DIR/wsl-sync.sh"

fail=0
pass=0

TEST_TMPDIR="$(cd "$(mktemp -d)" && pwd)"
trap 'rm -rf "$TEST_TMPDIR"' EXIT
# The user's own config, which the sync must ignore: CRLF checkouts and a template with a hook.
mkdir -p "$TEST_TMPDIR/template/hooks"
printf '#!/bin/sh\ntouch "$TEST_TMPDIR/hook-ran"\n' > "$TEST_TMPDIR/template/hooks/post-checkout"
chmod +x "$TEST_TMPDIR/template/hooks/post-checkout"
export TEST_TMPDIR
export GIT_CONFIG_GLOBAL="$TEST_TMPDIR/gitconfig"
printf '[user]\n\tname = T\n\temail = t@example.com\n[core]\n\tautocrlf = true\n\tsafecrlf = false\n[init]\n\ttemplateDir = %s\n' \
    "$TEST_TMPDIR/template" > "$GIT_CONFIG_GLOBAL"
# And an attributes file in the default place git looks for one.
mkdir -p "$TEST_TMPDIR/xdg/git"
echo '* text eol=crlf' > "$TEST_TMPDIR/xdg/git/attributes"
export XDG_CONFIG_HOME="$TEST_TMPDIR/xdg"

check() {
    local label="$1"; shift
    if "$@"; then pass=$((pass + 1)); echo "  PASS $label"
    else fail=$((fail + 1)); echo "  FAIL $label"; fi
}
contains() { case "$1" in *"$2"*) return 0 ;; *) return 1 ;; esac; }
run_sync() { OUT="$(bash "$SUT" "$@" 2>&1)"; CODE=$?; }
no_cr() { ! grep -q "$(printf '\r')" "$1"; }

SRC="$TEST_TMPDIR/src"
git init -q --template= "$SRC"
echo one > "$SRC/a.txt"; echo keep > "$SRC/b.txt"; echo 'ignored.txt' > "$SRC/.gitignore"
git -C "$SRC" add . && git -C "$SRC" commit -q -m first && git -C "$SRC" tag v1
echo two > "$SRC/a.txt"
git -C "$SRC" commit -q -am second
HEAD1="$(git -C "$SRC" rev-parse HEAD)"
DEST="$TEST_TMPDIR/clone"

echo "1) usage"
run_sync
check "no arguments exits 2" [ "$CODE" = 2 ]
run_sync "$SRC/.git" "$HEAD1"
check "two arguments exits 2" [ "$CODE" = 2 ]
run_sync "$SRC/.git" HEAD "$DEST"
check "a commit that is not a full SHA exits 2" [ "$CODE" = 2 ]
run_sync "$SRC/.git" --upload-pack=x "$DEST"
check "an option in place of the commit exits 2" [ "$CODE" = 2 ]
run_sync "$SRC/.git" "$(printf 'a%.0s' $(seq 64))" "$DEST"
check "a SHA-256 commit exits 2" [ "$CODE" = 2 ]
run_sync "$SRC/.git" "$HEAD1" "$DEST" a b
check "five arguments exits 2" [ "$CODE" = 2 ]
run_sync "$TEST_TMPDIR/nowhere" "$HEAD1" "$DEST"
check "a source that is not a git directory exits 1" [ "$CODE" = 1 ]
run_sync "$SRC/.git" "$(printf 'f%.0s' $(seq 40))" "$DEST"
check "a commit the source does not hold exits 1" [ "$CODE" = 1 ]
run_sync "$SRC/.git" "$HEAD1" "$DEST" "$TEST_TMPDIR/no-such.patch"
check "a missing patch file exits 1" [ "$CODE" = 1 ]
check "and creates nothing" [ ! -e "$DEST" ]

echo "2) first sync, no patch"
run_sync "$SRC/.git" "$HEAD1" "$DEST"
check "exits 0" [ "$CODE" = 0 ]
check "the clone is at the commit" [ "$(git -C "$DEST" rev-parse HEAD)" = "$HEAD1" ]
check "with the files" [ "$(cat "$DEST/a.txt")" = two ]
check "with the full history" [ "$(git -C "$DEST" rev-list --count HEAD)" = 2 ]
check "and the tags" git -C "$DEST" rev-parse -q --verify refs/tags/v1
check "the clone is marked" [ -f "$DEST/.git/run-all-tests-clone" ]
check "the user's core.autocrlf does not apply" no_cr "$DEST/a.txt"
check "nor the user's attributes file" no_cr "$DEST/b.txt"
check "the user's template hooks do not apply" [ ! -e "$TEST_TMPDIR/hook-ran" ]
check "says where it is" contains "$OUT" "0 changed file(s)"

echo "3) a later sync with a patch"
echo three > "$SRC/c.txt"
git -C "$SRC" add c.txt && git -C "$SRC" commit -q -m third && git -C "$SRC" tag -f v1 >/dev/null
HEAD2="$(git -C "$SRC" rev-parse HEAD)"
echo stray > "$DEST/stray.txt"; echo edited > "$DEST/b.txt"; echo junk > "$DEST/ignored.txt"
git init -q --template= "$DEST/nested"
cat > "$TEST_TMPDIR/p.patch" <<'ENDOFPATCH'
diff --git a/a.txt b/a.txt
--- a/a.txt
+++ b/a.txt
@@ -1 +1 @@
-two
+two, edited
diff --git a/new.txt b/new.txt
new file mode 100644
--- /dev/null
+++ b/new.txt
@@ -0,0 +1 @@
+untracked
ENDOFPATCH
run_sync "$SRC/.git" "$HEAD2" "$DEST" "$TEST_TMPDIR/p.patch"
check "exits 0" [ "$CODE" = 0 ]
check "moves to the new commit" [ -f "$DEST/c.txt" ]
check "a moved tag follows the source" [ "$(git -C "$DEST" rev-parse v1)" = "$HEAD2" ]
check "applies the patch's edit" [ "$(cat "$DEST/a.txt")" = "two, edited" ]
check "and its new file" [ "$(cat "$DEST/new.txt")" = untracked ]
check "a new file is tracked, as it will be once committed" [ -n "$(git -C "$DEST" ls-files new.txt)" ]
check "discards edits made in the clone" [ "$(cat "$DEST/b.txt")" = keep ]
check "and files left in it" [ ! -e "$DEST/stray.txt" ]
check "and ignored files" [ ! -e "$DEST/ignored.txt" ]
check "and nested repositories" [ ! -e "$DEST/nested" ]
check "reports the changed files" contains "$OUT" "2 changed file(s)"

echo "4) an empty patch is no change"
: > "$TEST_TMPDIR/empty.patch"
run_sync "$SRC/.git" "$HEAD1" "$DEST" "$TEST_TMPDIR/empty.patch"
check "exits 0" [ "$CODE" = 0 ]
check "and leaves the clone at the commit" [ "$(git -C "$DEST" rev-parse HEAD)" = "$HEAD1" ]

echo "5) relative paths are taken from where it started"
cp "$TEST_TMPDIR/p.patch" "$TEST_TMPDIR/rel.patch"
OUT="$(cd "$TEST_TMPDIR" && bash "$SUT" src/.git "$HEAD2" clone rel.patch 2>&1)"; CODE=$?
check "exits 0" [ "$CODE" = 0 ]
check "syncs the clone named relative to the start" [ "$(cat "$DEST/a.txt")" = "two, edited" ]
# Invoke-TestsInWsl.ps1 starts this from the Windows checkout, whose working copy is what the
# patch holds: the patch must go to the clone, not be checked against the files around it.
echo "two, edited" > "$SRC/a.txt"; echo untracked > "$SRC/new.txt"; echo mine > "$SRC/ignored.txt"
OUT="$(cd "$SRC" && bash "$SUT" "$SRC/.git" "$HEAD2" "$DEST" "$TEST_TMPDIR/p.patch" 2>&1)"; CODE=$?
check "started from the source's working copy, exits 0" [ "$CODE" = 0 ]
check "and patches the clone" [ "$(cat "$DEST/new.txt" 2>/dev/null)" = untracked ]
check "and leaves the source's index alone" [ -z "$(git -C "$SRC" diff --cached --name-only)" ]
check "and its untracked and ignored files" [ -f "$SRC/new.txt" -a -f "$SRC/ignored.txt" ]
git -C "$SRC" checkout -q -- a.txt; rm -f "$SRC/new.txt" "$SRC/ignored.txt"

echo "6) a linked worktree's commit, from the common git directory"
git -C "$SRC" worktree add -q --detach "$TEST_TMPDIR/wt" 2>/dev/null
echo wt > "$TEST_TMPDIR/wt/w.txt"
git -C "$TEST_TMPDIR/wt" add w.txt && git -C "$TEST_TMPDIR/wt" commit -q -m in-worktree
WT_HEAD="$(git -C "$TEST_TMPDIR/wt" rev-parse HEAD)"
COMMON="$(cd "$TEST_TMPDIR/wt" && cd "$(git rev-parse --git-common-dir)" && pwd)"
run_sync "$COMMON" "$WT_HEAD" "$DEST"
check "exits 0" [ "$CODE" = 0 ]
check "the clone is at the worktree's commit, which no branch points to" [ "$(git -C "$DEST" rev-parse HEAD)" = "$WT_HEAD" ]
# Started from inside a Windows worktree, as WSL sees it: its .git file holds a Windows path,
# which git here takes as relative and cannot follow. The sync must not depend on it.
WINWT="$TEST_TMPDIR/winwt"
mkdir -p "$WINWT/sub"
echo 'gitdir: C:/Users/u/repo/.git/worktrees/winwt' > "$WINWT/.git"
OUT="$(cd "$WINWT/sub" && bash "$SUT" "$COMMON" "$WT_HEAD" "$DEST" 2>&1)"; CODE=$?
check "started inside a worktree whose .git file git cannot follow, exits 0" [ "$CODE" = 0 ]
check "and syncs the clone" [ "$(git -C "$DEST" rev-parse HEAD)" = "$WT_HEAD" ]
check "and says nothing about the worktree around it" eval '! contains "$OUT" "not a git repository"'
mkdir -p "$TEST_TMPDIR/winwt-rel"
cp "$TEST_TMPDIR/p.patch" "$WINWT/rel.patch"
OUT="$(cd "$WINWT" && bash "$SUT" "$COMMON" "$HEAD2" ../winwt-rel rel.patch 2>&1)"; CODE=$?
check "relative paths from there still exit 0" [ "$CODE" = 0 ]
check "and name places from the start" [ "$(cat "$TEST_TMPDIR/winwt-rel/new.txt" 2>/dev/null)" = untracked ]

echo "7) refusals"
mkdir -p "$TEST_TMPDIR/precious"; echo mine > "$TEST_TMPDIR/precious/work.txt"
run_sync "$SRC/.git" "$HEAD1" "$TEST_TMPDIR/precious"
check "a directory it did not make exits 1" [ "$CODE" = 1 ]
check "and is left alone" [ "$(cat "$TEST_TMPDIR/precious/work.txt")" = mine ]
git init -q --template= "$TEST_TMPDIR/other-repo"; echo x > "$TEST_TMPDIR/other-repo/f"
run_sync "$SRC/.git" "$HEAD1" "$TEST_TMPDIR/other-repo"
check "a repository it did not make exits 1" [ "$CODE" = 1 ]
mkdir -p "$TEST_TMPDIR/empty-dir"
run_sync "$SRC/.git" "$HEAD1" "$TEST_TMPDIR/empty-dir"
check "an empty directory is taken over" [ "$CODE" = 0 ]
: > "$TEST_TMPDIR/a-file"
run_sync "$SRC/.git" "$HEAD1" "$TEST_TMPDIR/a-file"
check "a regular file exits 1" [ "$CODE" = 1 ]
mkdir -p "$TEST_TMPDIR/linked"; echo mine > "$TEST_TMPDIR/linked/work.txt"
ln -s "$DEST/.git" "$TEST_TMPDIR/linked/.git" 2>/dev/null
if [ -L "$TEST_TMPDIR/linked/.git" ]; then
    run_sync "$SRC/.git" "$HEAD1" "$TEST_TMPDIR/linked"
    check "a directory whose .git links to a clone's exits 1" [ "$CODE" = 1 ]
    check "and is left alone" [ "$(cat "$TEST_TMPDIR/linked/work.txt")" = mine ]
else
    echo "  (no symlinks here; skipping the linked .git case)"
fi
mkdir -p "$TEST_TMPDIR/locked"; echo mine > "$TEST_TMPDIR/locked/work.txt"; chmod 000 "$TEST_TMPDIR/locked"
if ! ls "$TEST_TMPDIR/locked" >/dev/null 2>&1; then
    run_sync "$SRC/.git" "$HEAD1" "$TEST_TMPDIR/locked"
    check "a directory it cannot read exits 1" [ "$CODE" = 1 ]
else
    echo "  (permissions are not enforced here; skipping the unreadable case)"
fi
chmod 755 "$TEST_TMPDIR/locked"
mkdir -p "$TEST_TMPDIR/oldgit"
printf '#!/bin/sh\ncase "$1" in --version) echo "git version 2.25.1" ;; config) case "$*" in *--file*) exit 0 ;; esac; echo x ;; esac\n' > "$TEST_TMPDIR/oldgit/git"
chmod +x "$TEST_TMPDIR/oldgit/git"
OUT="$(PATH="$TEST_TMPDIR/oldgit:$PATH" bash "$SUT" "$SRC/.git" "$HEAD1" "$TEST_TMPDIR/never" 2>&1)"; CODE=$?
check "a git that ignores GIT_CONFIG_GLOBAL exits 2" [ "$CODE" = 2 ]
check "and names the version needed" contains "$OUT" "git 2.32 or later"
check "and creates nothing" [ ! -e "$TEST_TMPDIR/never" ]
printf 'diff --git a/zzz.txt b/zzz.txt\n--- a/zzz.txt\n+++ b/zzz.txt\n@@ -1 +1 @@\n-nope\n+x\n' > "$TEST_TMPDIR/bad.patch"
run_sync "$SRC/.git" "$HEAD1" "$DEST" "$TEST_TMPDIR/bad.patch"
check "a patch that does not apply exits 1" [ "$CODE" = 1 ]
check "and says so" contains "$OUT" "did not apply"
check "and leaves the clone clean at the commit" [ -z "$(git -C "$DEST" status --porcelain)" ]

echo "8) a damaged clone inside another repository resets nothing outside it"
PARENT="$TEST_TMPDIR/parent"
git init -q --template= "$PARENT"; echo precious > "$PARENT/p.txt"
git -C "$PARENT" add p.txt && git -C "$PARENT" commit -q -m p
echo uncommitted > "$PARENT/p.txt"
run_sync "$SRC/.git" "$HEAD1" "$PARENT/clone"
check "the inner clone syncs" [ "$CODE" = 0 ]
rm -rf "$PARENT/clone/.git/objects" "$PARENT/clone/.git/HEAD"
run_sync "$SRC/.git" "$HEAD1" "$PARENT/clone"
check "a damaged clone fails" [ "$CODE" = 1 ]
check "and the parent repository keeps its uncommitted change" [ "$(cat "$PARENT/p.txt")" = uncommitted ]

echo
echo "passed: $pass, failed: $fail"
[ "$fail" -eq 0 ]
