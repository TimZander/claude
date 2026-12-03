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

TEST_TMPDIR="$(mktemp -d)"
trap 'rm -rf "$TEST_TMPDIR"' EXIT
export GIT_CONFIG_GLOBAL="$TEST_TMPDIR/gitconfig"
printf '[user]\n\tname = T\n\temail = t@example.com\n' > "$GIT_CONFIG_GLOBAL"

check() {
    local label="$1"; shift
    if "$@"; then pass=$((pass + 1)); echo "  PASS $label"
    else fail=$((fail + 1)); echo "  FAIL $label"; fi
}
contains() { case "$1" in *"$2"*) return 0 ;; *) return 1 ;; esac; }
sync() { OUT="$(bash "$SUT" "$@" 2>&1)"; CODE=$?; }

SRC="$TEST_TMPDIR/src"
git init -q "$SRC"
echo one > "$SRC/a.txt"; echo keep > "$SRC/b.txt"
git -C "$SRC" add . && git -C "$SRC" commit -q -m first && git -C "$SRC" tag v1
echo two > "$SRC/a.txt"
git -C "$SRC" commit -q -am second
DEST="$TEST_TMPDIR/clone"

echo "1) usage"
sync
check "no arguments exits 2" [ "$CODE" = 2 ]
sync a b c d
check "four arguments exits 2" [ "$CODE" = 2 ]
sync "$TEST_TMPDIR/nowhere" "$DEST"
check "a source that is not a repository exits 1" [ "$CODE" = 1 ]
sync "$SRC" "$DEST" "$TEST_TMPDIR/no-such.patch"
check "a missing patch file exits 1" [ "$CODE" = 1 ]
check "and creates nothing" [ ! -e "$DEST" ]

echo "2) first sync, no patch"
sync "$SRC" "$DEST"
check "exits 0" [ "$CODE" = 0 ]
check "the clone is at the source's HEAD" [ "$(git -C "$DEST" rev-parse HEAD)" = "$(git -C "$SRC" rev-parse HEAD)" ]
check "with the files" [ "$(cat "$DEST/a.txt")" = two ]
check "with the full history" [ "$(git -C "$DEST" rev-list --count HEAD)" = 2 ]
check "and the tags" git -C "$DEST" rev-parse -q --verify refs/tags/v1
check "says where it is" contains "$OUT" "0 changed file(s)"

echo "3) a later sync with a patch"
echo three > "$SRC/c.txt"
git -C "$SRC" add c.txt && git -C "$SRC" commit -q -m third
echo stray > "$DEST/stray.txt"; echo edited > "$DEST/b.txt"; mkdir -p "$DEST/ignored-dir"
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
sync "$SRC" "$DEST" "$TEST_TMPDIR/p.patch"
check "exits 0" [ "$CODE" = 0 ]
check "moves to the new HEAD" [ -f "$DEST/c.txt" ]
check "applies the patch's edit" [ "$(cat "$DEST/a.txt")" = "two, edited" ]
check "and its new file" [ "$(cat "$DEST/new.txt")" = untracked ]
check "discards edits made in the clone" [ "$(cat "$DEST/b.txt")" = keep ]
check "and files left in it" [ ! -e "$DEST/stray.txt" ]
check "reports the changed files" contains "$OUT" "2 changed file(s)"

echo "4) an empty patch is no change"
: > "$TEST_TMPDIR/empty.patch"
sync "$SRC" "$DEST" "$TEST_TMPDIR/empty.patch"
check "exits 0" [ "$CODE" = 0 ]
check "and leaves the clone at HEAD" [ "$(cat "$DEST/a.txt")" = two ]

echo "5) refusals"
mkdir -p "$TEST_TMPDIR/precious"; echo mine > "$TEST_TMPDIR/precious/work.txt"
sync "$SRC" "$TEST_TMPDIR/precious"
check "a directory it did not make exits 1" [ "$CODE" = 1 ]
check "and is left alone" [ "$(cat "$TEST_TMPDIR/precious/work.txt")" = mine ]
git init -q "$TEST_TMPDIR/other-repo"
sync "$SRC" "$TEST_TMPDIR/other-repo"
check "a repository it did not make exits 1" [ "$CODE" = 1 ]
printf 'diff --git a/zzz.txt b/zzz.txt\n--- a/zzz.txt\n+++ b/zzz.txt\n@@ -1 +1 @@\n-nope\n+x\n' > "$TEST_TMPDIR/bad.patch"
sync "$SRC" "$DEST" "$TEST_TMPDIR/bad.patch"
check "a patch that does not apply exits 1" [ "$CODE" = 1 ]
check "and says so" contains "$OUT" "did not apply"

echo
echo "passed: $pass, failed: $fail"
[ "$fail" -eq 0 ]
