#!/usr/bin/env bash
# Tests for branch-images.sh. Offline: local repositories.
# Invoke: bash plugins/craft-pr/scripts/test_branch-images.sh
set -u

SCRIPT="$(cd "$(dirname "$0")" && pwd)/branch-images.sh"
BASE=refs/remotes/origin/main
pass=0
fail=0
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
export TMPDIR="$TMP"

ok() { pass=$((pass + 1)); echo "  PASS $1"; }
bad() { fail=$((fail + 1)); echo "  FAIL $1"; echo "    want: $2"; echo "    got:  $3"; }
assert_eq() { if [ "$1" = "$2" ]; then ok "$3"; else bad "$3" "$1" "$2"; fi; }
# lists <path> <content> <name>: some line has that path and that copy.
lists() {
    local line
    while IFS= read -r line; do
        case "$line" in
            "BRANCH_IMAGE=$1|"*)
                if [ "$(cat "${line##*|}" 2>&1)" = "$2" ]; then ok "$3"; return; fi ;;
        esac
    done <<LIST_LINES
$out
LIST_LINES
    bad "$3" "$1 holding $2" "$out"
}
count() { printf '%s\n' "$out" | grep -c '^BRANCH_IMAGE='; }

REPO="$TMP/work"
mkdir "$REPO" && cd "$REPO" || exit 1
git init -q .
git checkout -q -b main
git config user.email t@example.com
git config user.name t
git config commit.gpgsign false
git config core.autocrlf false
git config core.hooksPath "$TMP/no-hooks"
git config filter.fake.clean 'sed s/^image/pointer/'
git config filter.fake.smudge 'sed s/^pointer/image/'
echo 'lfs.png filter=fake' > .gitattributes
echo base > base.png
echo text > link.png
git add . && git commit -q -m base
git update-ref "$BASE" HEAD

echo "1) usage and git errors"
bash "$SCRIPT" >/dev/null 2>&1; assert_eq 2 $? "--base is required"
bash "$SCRIPT" --base refs/heads/nope >/dev/null 2>&1; assert_eq 1 $? "unknown base"

echo "2) nothing to publish"
git checkout -q -b feature
echo code > a.txt && git add . && git commit -q -m code
out="$(bash "$SCRIPT" --base "$BASE" 2>&1)"; rc=$?
assert_eq "0:" "$rc:$out" "no output, exit 0"

echo "3) every version in the branch's commits"
echo secret1 > 'my shot é.png' && git add . && git commit -q -m add
echo redacted > 'my shot é.png' && git add . && git commit -q -m redact
mkdir d && echo secret2 > d/Gone.PNG && git add . && git commit -q -m folder
git rm -q -r d && git commit -q -m "remove folder"
git mv base.png moved.png && git commit -q -m rename
echo image-lfs > lfs.png && git add . && git commit -q -m lfs
echo doc > spec.pdf && git add . && git commit -q -m pdf
# An image that exists only in a merge commit, and one from the merged side.
git checkout -q -b side HEAD~1
echo side > side.png && git add . && git commit -q -m side
git checkout -q feature
git merge -q --no-commit --no-ff side >/dev/null 2>&1
echo merge > merge.png && git add . && git commit -q -m merge
# Images the base got meanwhile are not the branch's, also after a merge.
git checkout -q main
echo theirs > theirs.png && git add . && git commit -q -m theirs
git update-ref "$BASE" HEAD
git checkout -q feature && git merge -q --no-edit main >/dev/null 2>&1
echo uncommitted > loose.png
out="$(bash "$SCRIPT" --base "$BASE" 2>&1)"; rc=$?
assert_eq 0 "$rc" "exit 0"
lists 'my shot é.png' secret1 "a version that was replaced"
lists 'my shot é.png' redacted "the version that replaced it"
lists d/Gone.PNG secret2 "an image whose folder was deleted"
lists lfs.png image-lfs "filters are applied"
lists spec.pdf doc "a PDF"
lists side.png side "an image from a merged branch"
lists merge.png merge "an image added in a merge commit"
assert_eq 7 "$(count)" "and nothing else: not renamed, merged from the base or uncommitted"

echo
echo "passed: $pass, failed: $fail"
[ "$fail" -eq 0 ]
