#!/usr/bin/env bash
# Tests for image-ref.sh. Offline: local repositories. CI also runs them in
# Git Bash, so keep the number of started programs low.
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
assert_lacks() { case "$2" in *"$1"*) bad "$3" "no '$1'" "$2" ;; *) ok "$3" ;; esac; }
ref() { bash "$SCRIPT" --base "$BASE" "$@" 2>&1; }
# item <n>: the lines of the nth image in $out, without ITEM=.
item() {
    local line on=false
    while IFS= read -r line; do
        case "$line" in
            "ITEM=$1") on=true ;;
            ITEM=*) on=false ;;
            *) if [ "$on" = true ]; then printf '%s\n' "$line"; fi ;;
        esac
    done <<ITEM_LINES
$out
ITEM_LINES
}
# assert_file <n> <content> <name>: image n is a file that holds <content>.
assert_file() {
    local got
    got="$(item "$1")"
    case "$got" in
        IMAGE=file*FILE=*) assert_eq "$2" "$(cat "${got#*FILE=}" 2>&1)" "$3" ;;
        *) bad "$3" "IMAGE=file" "$got" ;;
    esac
}

REPO="$TMP/work"
mkdir "$REPO" && cd "$REPO" || exit 1
git init -q .
git checkout -q -b main
git config user.email t@example.com
git config user.name t
git config commit.gpgsign false
git config core.autocrlf false
git config core.hooksPath "$TMP/no-hooks"
# Stands in for Git LFS: what is stored is not what is shown.
git config filter.fake.clean 'sed s/^image/pointer/'
git config filter.fake.smudge 'sed s/^pointer/image/'
mkdir -p Shots gone/deep
echo old > Shots/Home.png
echo del > gone/deep/away.png
echo glob > 'Shots/[a].png'
echo image-lfs > Shots/big.png
echo 'Shots/big.png filter=fake' > .gitattributes
git add . && git commit -q -m base
git update-ref "$BASE" HEAD
git checkout -q -b feature
echo new > Shots/Home.png
echo newglob > 'Shots/[a].png'
echo image-new > Shots/big.png
echo x > "Shots/It's (1)#é.png"
git rm -q gone/deep/away.png
git add . && git commit -q -m change
echo loose > Shots/loose.png
echo outside > "$TMP/outside.png"

echo "1) usage and git errors"
bash "$SCRIPT" --after a.png >/dev/null 2>&1; assert_eq 2 $? "--base is required"
bash "$SCRIPT" --base "$BASE" >/dev/null 2>&1; assert_eq 2 $? "an image is required"
bash "$SCRIPT" --base "$BASE" --after >/dev/null 2>&1; assert_eq 2 $? "a flag needs a value"
bash "$SCRIPT" --base "$BASE" a.png b.png >/dev/null 2>&1; assert_eq 2 $? "an image needs a side"
bash "$SCRIPT" --base refs/heads/nope --before Shots/Home.png >/dev/null 2>&1; assert_eq 1 $? "unknown base"

echo "2) files"
out="$(ref --before Shots/Home.png --after Shots/Home.png --before gone/deep/away.png \
    --after gone/deep/away.png --before Shots/loose.png --after "$TMP/outside.png" \
    --after "Shots/It's (1)#é.png" --after Shots/none.png --after Shots \
    --before 'Shots/[a].png' --before Shots/big.png --before "$TMP/outside.png")"
assert_file 1 old "before is the old version of an image edited in place"
assert_file 2 new "after is the file on disk"
assert_file 3 del "before finds an image whose folder the branch deleted"
assert_eq IMAGE=missing "$(item 4)" "after does not"
assert_file 5 loose "before is the file itself when the base has no such image"
assert_file 6 outside "file outside the repository"
assert_file 7 x "special characters in the name"
assert_eq IMAGE=missing "$(item 8)" "missing file"
assert_eq IMAGE=missing "$(item 9)" "a folder is not an image"
assert_file 10 glob "a name with glob characters"
assert_file 11 image-lfs "filters are applied to the old version"
assert_file 12 outside "before outside the repository"

echo "3) every way to write a path finds the old version"
# On macOS $REPO goes through a symlink; in Git Bash it starts with /tmp or /c.
out="$(cd Shots && ref --before "$REPO/Shots/Home.png" --before Home.png --before ../Shots/./Home.png \
    --before "$REPO/gone/deep/away.png" --before ../gone/deep/away.png --before ../Shots/home.PNG)"
assert_file 1 old "absolute"
assert_file 2 old "from a subfolder"
assert_file 3 old "with dots"
assert_file 4 del "absolute, deleted folder"
assert_file 5 del "with dots, deleted folder"
if [ -f shots/home.PNG ]; then
    assert_file 6 old "another case, where the file system ignores it"
fi
out="$(HOME="$REPO" ref --before '~/Shots/Home.png')"
assert_file 1 old "from the home folder"
out="$(CDPATH=".:$REPO" ref --after Shots/loose.png)"
assert_file 1 loose "with CDPATH set"
if command -v cygpath >/dev/null 2>&1; then
    out="$(ref --before "$(cygpath -w "$REPO/Shots/Home.png")" --before "$(cygpath -m "$REPO/Shots/Home.png")" \
        --before "$(cygpath -u "$(cygpath -m -l "$REPO")")/Shots/Home.png" --before 'Shots\Home.png')"
    assert_file 1 old "C:\\ path"
    assert_file 2 old "C:/ path"
    assert_file 3 old "/c/ path"
    assert_file 4 old "relative path with a backslash"
fi

echo "4) URLs"
GH=https://github.com/contoso/app
out="$(ref --after "$GH/blob/main/a.PNG" --after "$GH/blob/main/a.png?raw=true" --after https://GitHub.com/user-attachments/assets/0a1b \
    --after "$GH/blob/main/a.txt" --after https://img.example.com/a.png --after 'https://img.example.com/a(1)|.png')"
assert_eq "IMAGE=embed
URL=$GH/blob/main/a.PNG?raw=true" "$(item 1)" "GitHub file page"
assert_eq "IMAGE=embed
URL=$GH/blob/main/a.png?raw=true" "$(item 2)" "raw=true is kept, not reported as removed"
assert_eq "IMAGE=embed
URL=https://GitHub.com/user-attachments/assets/0a1b" "$(item 3)" "GitHub attachment"
assert_eq "IMAGE=link
URL=$GH/blob/main/a.txt" "$(item 4)" "not an image"
assert_eq "IMAGE=link
URL=https://img.example.com/a.png" "$(item 5)" "any other host is a link"
assert_eq "IMAGE=link
URL=https://img.example.com/a%281%29%7C.png" "$(item 6)" "link-breaking characters are encoded"

echo "5) nothing that can hold a token is kept"
set -- 'https://h.example.com/a.png?sig=SECRET' 'https://h.example.com/a.png?w=1;sig=SECRET' 'https://h.example.com/a.png;s=SECRET' \
    'https://h.example.com/a.png#SECRET' 'https://u:SECRET@h.example.com/a.png' "$GH/blob/main/a.png?token=SECRET" 'https://h.example.com?SECRET'
args=()
for u in "$@"; do args+=(--after "$u"); done
out="$(ref "${args[@]}")"
assert_lacks SECRET "$out" "secret not printed"
n=0
for u in "$@"; do
    n=$((n + 1))
    case "$(item $n)" in STRIPPED=true*URL=*) ok "reported: $u" ;; *) bad "reported: $u" STRIPPED=true "$(item $n)" ;; esac
done

echo "6) addresses that cannot be used"
set -- 'ftp://example.com/a.png' 'file:///C:/a.png' 'https://example.com/a b.png' 'https:///a.png' 'https://x.example/a"b' 'https://x.example/a<b' \
    'https://x.example/a\b' 'https://x.example/a`b' 'https://u:p/w@x.example/a.png' 'javascript:/a.png'
args=()
for u in "$@"; do args+=(--after "$u"); done
out="$(ref "${args[@]}")"
n=0
for u in "$@"; do n=$((n + 1)); assert_eq IMAGE=invalid "$(item $n)" "invalid: $u"; done

echo
echo "passed: $pass, failed: $fail"
[ "$fail" -eq 0 ]
