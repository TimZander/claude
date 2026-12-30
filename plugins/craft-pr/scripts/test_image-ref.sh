#!/usr/bin/env bash
# Tests for image-ref.sh. Offline: local repositories, with a made-up origin
# URL that is only ever parsed.
# Invoke: bash plugins/craft-pr/scripts/test_image-ref.sh
set -u

SCRIPT="$(cd "$(dirname "$0")" && pwd)/image-ref.sh"
BASE=refs/remotes/origin/main
pass=0
fail=0
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
# The script's own temporary files land here too.
export TMPDIR="$TMP"

ok() { pass=$((pass + 1)); echo "  PASS $1"; }
bad() { fail=$((fail + 1)); echo "  FAIL $1"; echo "    want: $2"; echo "    got:  $3"; }
assert_eq() { if [ "$1" = "$2" ]; then ok "$3"; else bad "$3" "$1" "$2"; fi; }
assert_has() { case "$2" in *"$1"*) ok "$3" ;; *) bad "$3" "$1" "$2" ;; esac; }
assert_lacks() { case "$2" in *"$1"*) bad "$3" "no '$1'" "$2" ;; *) ok "$3" ;; esac; }
ref() { bash "$SCRIPT" --base "$BASE" "$@" 2>&1; }

REPO="$TMP/work"
mkdir "$REPO" && cd "$REPO" || exit 1
git init -q .
git checkout -q -b main
git config user.email t@example.com
git config user.name t
git config commit.gpgsign false
git config core.autocrlf false
git config core.hooksPath "$TMP/no-hooks"
git remote add origin https://github.com/contoso/app.git
mkdir -p shots gone
echo old > shots/home.png
echo del > gone/away.png
echo same > shots/same.png
git add . && git commit -q -m base
MB="$(git rev-parse HEAD)"
git update-ref "$BASE" HEAD
git checkout -q -b feature
echo new > shots/home.png
echo x > 'shots/My page (1)#é.png'
git rm -q gone/away.png
echo secret > shots/leak.png
git add . && git commit -q -m change
git rm -q shots/leak.png && git commit -q -m "remove leak"
HEAD_ID="$(git rev-parse HEAD)"
URL=https://github.com/contoso/app/blob

echo "1) usage errors"
bash "$SCRIPT" shots/home.png >/dev/null 2>&1; assert_eq 2 $? "--base is required"
bash "$SCRIPT" --base "$BASE" >/dev/null 2>&1; assert_eq 2 $? "an image is required"
bash "$SCRIPT" --base "$BASE" --bogus a.png >/dev/null 2>&1; assert_eq 2 $? "unknown flag"
bash "$SCRIPT" --base refs/heads/nope shots/home.png >/dev/null 2>&1; assert_eq 1 $? "unknown base"

echo "2) committed images on GitHub"
out="$(ref shots/home.png)"
assert_has "URL=$URL/$HEAD_ID/shots/home.png?raw=true" "$out" "after uses HEAD"
assert_has "PUSHED=false" "$out" "an unpushed commit is reported"
assert_has "COMMITTED=true" "$out" "the branch's own image is reported"
out="$(ref --before shots/home.png)"
assert_has "URL=$URL/$MB/shots/home.png?raw=true" "$out" "before uses the merge base for an image edited in place"
assert_lacks "PUSHED=false" "$out" "the merge base is on origin"
assert_has "URL=$URL/$MB/gone/away.png?raw=true" "$(ref --before gone/away.png)" "before finds an image the branch deleted"
assert_eq "IMAGE=missing" "$(ref gone/away.png)" "after does not"
assert_lacks "COMMITTED" "$(ref shots/same.png)" "an unchanged image is not the branch's"
assert_has "COMMITTED=true" "$(ref shots/leak.png)" "an image a later commit deleted is still in the branch"
assert_has "/shots/My%20page%20%281%29%23%C3%A9.png?raw=true" "$(ref 'shots/My page (1)#é.png')" "path is encoded, slashes kept"
assert_has "$HEAD_ID/shots/My%20page" "$(ref --before 'shots/My page (1)#é.png')" "before falls back to HEAD for an image only the branch has"
assert_has "/shots/home.png?raw=true" "$(cd shots && ref home.png)" "path from a subfolder"
git update-ref refs/remotes/origin/feature HEAD
assert_lacks "PUSHED=false" "$(ref shots/home.png)" "a pushed commit is not reported"

echo "3) origin forms"
for o in git@github.com:contoso/app.git ssh://git@github.com/contoso/app https://user:s3cret@github.com/contoso/app; do
    git remote set-url origin "$o"
    out="$(ref shots/home.png)"
    assert_has "URL=$URL/$HEAD_ID/" "$out" "slug from $o"
    assert_lacks "s3cret" "$out" "no credential printed"
done
for o in https://dev.azure.com/contoso/p/_git/app https://github.com.evil.example/contoso/app https://evil.example/github.com/contoso/app; do
    git remote set-url origin "$o"
    assert_has "IMAGE=attach" "$(ref shots/home.png)" "not GitHub: $o"
done
out="$(ref --before shots/home.png)"
assert_eq old "$(cat "$(printf '%s\n' "$out" | sed -n 's/^FILE=//p')")" "before is written out with its old content"
git remote remove origin
# Removing the remote also drops its refs.
git update-ref "$BASE" "$MB"
assert_has "IMAGE=attach" "$(ref shots/home.png)" "no origin"
git remote add origin https://github.com/contoso/app.git

echo "4) files that are not committed"
echo loose > shots/loose.png
out="$(ref shots/loose.png)"
assert_has "IMAGE=attach" "$out" "untracked file"
assert_lacks "COMMITTED" "$out" "untracked is not committed"
echo outside > "$TMP/outside.png"
assert_has "IMAGE=attach" "$(ref "$TMP/outside.png")" "file outside the repository"
echo edited > shots/home.png
assert_has "IMAGE=attach" "$(ref shots/home.png)" "uncommitted edit wins over HEAD"
git checkout -q -- shots/home.png
assert_eq "IMAGE=missing" "$(ref shots/none.png)" "missing file"
assert_eq "IMAGE=missing" "$(ref shots)" "a folder is not an image"

echo "5) URLs"
assert_has "IMAGE=embed" "$(ref https://img.example.com/a.png)" "direct image"
assert_has "IMAGE=embed" "$(ref https://github.com/user-attachments/assets/0a1b)" "GitHub attachment"
assert_eq "URL=$URL/main/a.png?raw=true" "$(ref "$URL/main/a.png" | tail -n 1)" "blob page gets raw=true"
assert_has "a%281%29%7C.png" "$(ref 'https://img.example.com/a(1)|.png')" "link-breaking characters are encoded"
for u in 'https://www.figma.com/design/abc/Home?node-id=1-2' https://contoso.sharepoint.com/a.png https://dev.azure.com/contoso/_apis/wit/attachments/1?fileName=a.png https://example.com/page http://localhost:3000/a.png; do
    assert_has "IMAGE=link" "$(ref "$u")" "link only: $u"
done
for u in 'https://x.blob.core.windows.net/c/a.png?sv=1&sig=SECRET' 'https://s3.example.com/a.png?X-Amz-Signature=SECRET' 'https://raw.githubusercontent.com/o/r/main/a.png?token=SECRET' 'https://u:SECRET@example.com/a.png' 'https://example.com/a.png?w=1&custom=SECRET'; do
    out="$(ref "$u")"
    assert_has "REASON=credential" "$out" "refused: ${u%%SECRET*}"
    assert_lacks "SECRET" "$out" "secret not printed"
done
assert_lacks "SECRET" "$(ref 'https://img.example.com/a.png#SECRET')" "fragment dropped"
for u in 'ftp://example.com/a.png' 'https://example.com/a b.png' 'https:///a.png'; do
    assert_has "REASON=invalid" "$(ref "$u")" "invalid: $u"
done

echo
echo "passed: $pass, failed: $fail"
[ "$fail" -eq 0 ]
