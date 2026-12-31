#!/usr/bin/env bash
# Smoke test for create-pr.sh.
# Runs a small set of scenarios and asserts exit code + stderr pattern.
# Invoke: bash scripts/test_create-pr.sh
#
# Coverage: syntax, usage errors, platform detection, branch-safety
# guards, base-branch existence check, and creating the PR (with and without
# images) against stubbed gh and az. NOT covered: the real gh and az calls,
# which need authentication and network access; test them manually when
# touching the pre-flight or PR-create sections.

set -u

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="$SCRIPT_DIR/create-pr.sh"

fail=0
pass=0

TEST_TMPDIR=""
trap 'if [ -n "$TEST_TMPDIR" ]; then rm -rf "$TEST_TMPDIR"; fi' EXIT

assert_exit() {
    local want="$1" got="$2" label="$3"
    if [ "$want" = "$got" ]; then
        pass=$((pass + 1))
        echo "  PASS $label"
    else
        fail=$((fail + 1))
        echo "  FAIL $label: want exit $want, got $got"
    fi
}

assert_contains() {
    local needle="$1" out="$2" label="$3"
    case "$out" in
        *"$needle"*) pass=$((pass + 1)); echo "  PASS $label" ;;
        *) fail=$((fail + 1)); echo "  FAIL $label: output missing '$needle'"; echo "    got: $out" ;;
    esac
}

# Create a working repo + bare "origin" pair. The bare path contains a
# platform marker ("github.com" by default; pass "dev.azure.com" to
# exercise the ADO branch) so the script classifies PLATFORM correctly;
# ls-remote works against the local bare repo, letting us exercise the
# base-exists check without network access.
#
# Any git failure during setup is reported to stderr and returns non-zero
# so tests don't silently run against a half-built fixture.
setup_repo() {
    local base="$1"
    local marker="${2:-github.com}"
    local bare="$base/test-${marker}-fake.git"
    local work="$base/work"
    if ! git init --bare --initial-branch=main "$bare" >/dev/null 2>&1; then
        echo "setup_repo: git init --bare failed for $bare" >&2
        return 1
    fi
    if ! git init --initial-branch=main "$work" >/dev/null 2>&1; then
        echo "setup_repo: git init failed for $work" >&2
        return 1
    fi
    if ! (
        set -e
        cd "$work"
        git config user.email "test@example.com"
        git config user.name "Test"
        git config commit.gpgsign false
        git config core.autocrlf false
        # Opt out of the global pre-push hook that blocks pushes to main;
        # this test fixture legitimately pushes main to its own local bare
        # "origin". See ~/.git-hooks/pre-push for the opt-out mechanism.
        touch .allow-push-main
        echo hello > README
        git add README
        git commit -m "init" >/dev/null 2>&1
        git remote add origin "$bare"
        git push -u origin main >/dev/null 2>&1
    ); then
        echo "setup_repo: workdir setup failed for $work" >&2
        return 1
    fi
    echo "$work"
}

# Create a body tmp file inside TEST_TMPDIR so the EXIT trap cleans it
# up even if a test aborts. Using TMPDIR=... keeps the call portable
# across GNU and BSD mktemp (which disagree on the -p flag).
make_body() {
    local f
    f="$(TMPDIR="$TEST_TMPDIR" mktemp)"
    echo "body" > "$f"
    echo "$f"
}

# Guard against a footgun: on Git Bash, `cd ""` silently stays put
# rather than erroring. If setup_repo ever returns empty (e.g., a
# silent git failure), `(cd "$REPO" && git checkout ...)` would then
# run the checkout in the REAL repo containing this test, leaking
# branches into the developer's worktree. require_repo aborts the
# specific test cleanly instead.
require_repo() {
    local repo="$1" label="$2"
    if [ -z "$repo" ]; then
        fail=$((fail + 1))
        echo "  FAIL $label: setup_repo returned empty path (skipping test)"
        return 1
    fi
    return 0
}

TEST_TMPDIR="$(mktemp -d)"

echo "1) script is syntactically valid bash"
if bash -n "$SCRIPT"; then
    pass=$((pass + 1)); echo "  PASS bash -n parses the script"
else
    fail=$((fail + 1)); echo "  FAIL bash -n reported a syntax error"
fi

echo "2) --title is required"
out=$(bash "$SCRIPT" 2>&1); rc=$?
assert_exit 1 "$rc" "exit 1 when --title missing"
assert_contains "--title is required" "$out" "usage message surfaced"

echo "3) --body-file is required"
out=$(bash "$SCRIPT" --title "t" 2>&1); rc=$?
assert_exit 1 "$rc" "exit 1 when --body-file missing"
assert_contains "--body-file is required" "$out" "usage message surfaced"

echo "4) body file must exist"
out=$(bash "$SCRIPT" --title "t" --body-file "$TEST_TMPDIR/nonexistent" 2>&1); rc=$?
assert_exit 1 "$rc" "exit 1 when body file missing"
assert_contains "Body file not found" "$out" "not-found message surfaced"

echo "5) unknown flag rejected"
B=$(make_body)
out=$(bash "$SCRIPT" --title "t" --body-file "$B" --bogus 2>&1); rc=$?
assert_exit 1 "$rc" "exit 1 on unknown arg"
assert_contains "Unknown argument" "$out" "unknown-arg message surfaced"
rm -f "$B"

echo "6) no origin remote"
B=$(make_body)
EMPTY_REPO="$TEST_TMPDIR/empty-repo"
git init --initial-branch=main "$EMPTY_REPO" >/dev/null 2>&1
out=$(cd "$EMPTY_REPO" && bash "$SCRIPT" --title "t" --body-file "$B" 2>&1); rc=$?
assert_exit 1 "$rc" "exit 1 when origin missing"
assert_contains "No 'origin' remote" "$out" "missing-origin message surfaced"
rm -f "$B"

echo "7) unrecognized hosting platform"
B=$(make_body)
PLAIN_REPO="$TEST_TMPDIR/plain-repo"
if ! git init --initial-branch=main "$PLAIN_REPO" >/dev/null 2>&1; then
    fail=$((fail + 1)); echo "  FAIL test 7 setup: git init"
elif ! (cd "$PLAIN_REPO" && git remote add origin "$TEST_TMPDIR/not-a-real-host.git"); then
    fail=$((fail + 1)); echo "  FAIL test 7 setup: git remote add"
else
    out=$(cd "$PLAIN_REPO" && bash "$SCRIPT" --title "t" --body-file "$B" 2>&1); rc=$?
    assert_exit 1 "$rc" "exit 1 on unrecognized platform"
    assert_contains "Could not determine hosting platform" "$out" "platform diagnostic surfaced"
fi
rm -f "$B"

echo "8) refuses to push from main"
B=$(make_body)
REPO=$(setup_repo "$TEST_TMPDIR/r8")
if require_repo "$REPO" "test 8"; then
    out=$(cd "$REPO" && bash "$SCRIPT" --title "t" --body-file "$B" 2>&1); rc=$?
    assert_exit 1 "$rc" "exit 1 when on main"
    assert_contains "Refusing to push to 'main'" "$out" "refuse-main diagnostic surfaced"
fi
rm -f "$B"

echo "9) refuses when current branch equals base"
B=$(make_body)
REPO=$(setup_repo "$TEST_TMPDIR/r9")
if require_repo "$REPO" "test 9"; then
    (cd "$REPO" && git checkout -b feat/x >/dev/null 2>&1)
    out=$(cd "$REPO" && bash "$SCRIPT" --title "t" --body-file "$B" --base feat/x 2>&1); rc=$?
    assert_exit 1 "$rc" "exit 1 when branch equals base"
    assert_contains "same as the base branch" "$out" "same-branch diagnostic surfaced"
fi
rm -f "$B"

echo "10) base branch must exist on origin"
B=$(make_body)
REPO=$(setup_repo "$TEST_TMPDIR/r10")
if require_repo "$REPO" "test 10"; then
    (cd "$REPO" && git checkout -b feat/y >/dev/null 2>&1)
    out=$(cd "$REPO" && bash "$SCRIPT" --title "t" --body-file "$B" --base nonexistent-xyz 2>&1); rc=$?
    assert_exit 1 "$rc" "exit 1 when base missing on remote"
    assert_contains "does not exist on 'origin'" "$out" "missing-base diagnostic surfaced"
fi
rm -f "$B"

echo "11) ls-remote network/auth failure distinguished from missing branch"
B=$(make_body)
REPO=$(setup_repo "$TEST_TMPDIR/r11")
if require_repo "$REPO" "test 11"; then
    # Point origin at a nonexistent bare path (keeping "github.com" in the URL
    # so platform detection still classifies as GitHub). ls-remote will exit
    # with code 128 (fatal: not a git repository), exercising the *) branch.
    (cd "$REPO" && git checkout -b feat/z >/dev/null 2>&1 \
        && git remote set-url origin "$TEST_TMPDIR/bogus-github.com-nope.git")
    out=$(cd "$REPO" && bash "$SCRIPT" --title "t" --body-file "$B" --base main 2>&1); rc=$?
    assert_exit 1 "$rc" "exit 1 on ls-remote non-2 failure"
    assert_contains "Could not verify base branch" "$out" "network-failure diagnostic surfaced"
    # "fatal:" is how git prefixes its own error messages — presence proves
    # we relayed git's stderr rather than just printing our own wrapper.
    assert_contains "fatal:" "$out" "underlying git stderr surfaced"
fi
rm -f "$B"

echo "12) ADO platform classified from dev.azure.com URL"
B=$(make_body)
REPO=$(setup_repo "$TEST_TMPDIR/r12" "dev.azure.com")
if require_repo "$REPO" "test 12"; then
    (cd "$REPO" && git checkout -b feat/ado >/dev/null 2>&1)
    # Current branch equals base, so we reach the branch-equals-base guard
    # (which fires AFTER platform detection). A success here proves the
    # dev.azure.com URL was recognized and the script didn't bail with
    # "Could not determine hosting platform."
    out=$(cd "$REPO" && bash "$SCRIPT" --title "t" --body-file "$B" --base feat/ado 2>&1); rc=$?
    assert_exit 1 "$rc" "exit 1 on ADO path"
    assert_contains "same as the base branch" "$out" "ADO path reaches branch-equals-base guard"
    case "$out" in
        *"Could not determine hosting platform"*)
            fail=$((fail + 1)); echo "  FAIL ADO URL misclassified as unknown platform" ;;
        *)
            pass=$((pass + 1)); echo "  PASS ADO URL classified correctly" ;;
    esac
fi
rm -f "$B"

# --- Creating the PR, with gh and az stubbed. ---
# The gh stub follows gh's source (internal/attachments, pr/create): it refuses
# empty and duplicate files, uploads in order, stops at the first failure,
# creates no PR when nothing uploaded, and else replaces what did upload,
# prints the PR's URL and fails. It keeps its arguments and the PR's body.
# GH_VERSION: old (no --attach), cwd (2.99.0 to 2.102.1: looks for the body's
# images in the current folder, and adds those it can't match at the end) or
# new. GH_UPLOADS=<n> makes every upload after the nth fail; GH_DOWN=1 makes
# every pr create fail; GH_VIEW=fail makes reading the PR back fail.
# GH_GRAPHQL=refused acts as a Claude Code cloud session does: GraphQL, and so
# every `gh pr` command, fails, and `gh api` REST calls work. A REST call's
# arguments go to api-args (the create) or api-list (the search for an open
# PR); GH_EXISTING=<url> is the open PR the search finds, GH_REST=down makes
# every REST call fail, GH_REST=nocreate only the create.
STUB="$TEST_TMPDIR/bin"
mkdir "$STUB"
cat > "$STUB/gh" <<'STUB_EOF'
#!/usr/bin/env bash
if [ "${GH_GRAPHQL:-}" = refused ]; then
    case "$1 $2" in
        "api graphql"|"pr "*) echo "gh: GitHub GraphQL is not available (HTTP 403)" >&2; exit 1 ;;
    esac
fi
if [ "$1" = api ]; then
    [ "$2" = graphql ] && exit 0
    [ "${GH_REST:-}" != down ] || { echo "gh: HTTP 401" >&2; exit 1; }
    case "$*" in
        "api -X GET "*/pulls" "*)
            printf '%s\n' "$@" > "$STUB_LOG/api-list"
            [ -z "${GH_EXISTING:-}" ] || echo "$GH_EXISTING"
            exit 0 ;;
        "api repos/"*/pulls" "*)
            printf '%s\n' "$@" > "$STUB_LOG/api-args"
            [ "${GH_REST:-}" != nocreate ] || { echo "gh: Validation Failed (HTTP 422)" >&2; exit 1; }
            for a in "$@"; do case "$a" in body=@*) cat "${a#body=@}" > "$STUB_LOG/body" ;; esac; done
            echo "https://github.com/contoso/app/pull/2"
            exit 0 ;;
        "api repos/"*) exit 0 ;;
    esac
    exit 1
fi
case "$1 $2" in
    "pr list") [ -z "${GH_EXISTING:-}" ] || echo "$GH_EXISTING"; exit 0 ;;
    "pr view") [ "${GH_VIEW:-}" != fail ] || exit 1; cat "$STUB_LOG/body"; exit 0 ;;
esac
case "$*" in
    *--help*)
        case "${GH_VERSION:-old}" in
            cwd) echo "  --attach file" ;;
            new) echo "  --attach file"; echo "  paths in --body-file are relative to its directory, falling back" ;;
        esac
        exit 0 ;;
esac
printf '%s\n' "$@" > "$STUB_LOG/args"
[ "${GH_DOWN:-}" != 1 ] || exit 1
bodyfile=""
files=()
while [ $# -gt 0 ]; do
    case "$1" in
        --body-file) bodyfile="$2"; shift ;;
        --attach)
            [ -s "$2" ] || { echo "$2 is empty" >&2; exit 1; }
            for f in ${files[@]+"${files[@]}"}; do
                [ "$f" != "$2" ] || { echo "same file" >&2; exit 1; }
            done
            files+=("$2"); shift ;;
    esac
    shift
done
body="$(cat "$bodyfile")"
n=0
rc=0
for f in ${files[@]+"${files[@]}"}; do
    if [ "$n" -ge "${GH_UPLOADS:-99}" ]; then rc=1; break; fi
    n=$((n + 1))
    ref="(./${f##*/})"
    if [ "$GH_VERSION" = new ] && [ "$(dirname "$f")" = "$(dirname "$bodyfile")" ] && [[ "$body" == *"$ref"* ]]; then
        body="${body//"$ref"/(https://up.example/$n)}"
    else
        body="$body
![stray](https://up.example/$n)"
    fi
done
[ "$rc" -eq 0 ] || [ "$n" -gt 0 ] || exit 1
printf '%s\n' "$body" > "$STUB_LOG/body"
echo "https://github.com/contoso/app/pull/1"
exit "$rc"
STUB_EOF
cat > "$STUB/az" <<'STUB_EOF'
#!/usr/bin/env bash
case "$*" in
    *"pr create"*"See PR body"*) echo 7; exit 0 ;;
    *"pr create"*|*"pr update"*)
        [ "${AZ_FAIL:-}" != 1 ] || exit 1
        case "$*" in *"pr create"*) [ "${AZ_FAIL:-}" != create ] || exit 1 ;; esac
        for a in "$@"; do case "$a" in @*) cat "${a#@}" > "$STUB_LOG/body" ;; esac; done ;;
esac
exit 0
STUB_EOF
chmod +x "$STUB/gh" "$STUB/az"
export STUB_LOG="$TEST_TMPDIR/log"
mkdir "$STUB_LOG" "$TEST_TMPDIR/tmp"
IMG="$TEST_TMPDIR/home.png"
echo img > "$IMG"
echo img > "$TEST_TMPDIR/UPPER.JPG"
echo img > "$TEST_TMPDIR/spec.pdf"
: > "$TEST_TMPDIR/empty.png"
dd if=/dev/zero of="$TEST_TMPDIR/big.png" bs=1000001 count=10 2>/dev/null
N=0
# new_pr <github.com|dev.azure.com>: a fresh branch and a body with two image
# places. Sets REPO and B.
new_pr() {
    N=$((N + 1))
    REPO=$(setup_repo "$TEST_TMPDIR/c$N" "$1")
    require_repo "$REPO" "PR $N" || return 1
    (cd "$REPO" && git checkout -q -b feat/c)
    B=$(make_body)
    printf '| Home | _Attach: Home before_ | _Attach: Home after_ |\n\n_last line_\n' > "$B"
    cp "$B" "$STUB_LOG/want"
    rm -f "$STUB_LOG/body" "$STUB_LOG/args" "$STUB_LOG/api-args" "$STUB_LOG/api-list"
}
# run [create-pr.sh args]: sets out and rc. TMPDIR shows what is left behind.
run() {
    out=$(cd "$REPO" && TMPDIR="$TEST_TMPDIR/tmp" PATH="$STUB:$PATH" bash "$SCRIPT" --title "My title" --body-file "$B" "$@" 2>&1); rc=$?
}
# create <host> [args]. --skip-dirty-check: setup_repo leaves .allow-push-main
# untracked.
create() { new_pr "$1" || return 1; shift; run --skip-dirty-check "$@"; }
check() { # <name> <command...>: passes when the command succeeds
    local name="$1"; shift
    if "$@"; then pass=$((pass + 1)); echo "  PASS $name"; else fail=$((fail + 1)); echo "  FAIL $name"; printf '%s\n' "$out" | sed 's/^/    | /'; fi
}
body_unchanged() { cmp -s "$STUB_LOG/want" "$STUB_LOG/body"; }
out_lacks() { case "$out" in *"$1"*) return 1 ;; esac; }
pushed() { (cd "$REPO" && git ls-remote --exit-code --heads origin feat/c >/dev/null 2>&1); }
# Refused before the push, so that the same body file can be used again.
stopped() { ! pushed && [ -f "$B" ] && [ ! -e "$STUB_LOG/args" ]; }
nothing_left() { [ -z "$(ls -A "$TEST_TMPDIR/tmp")" ] && [ ! -e "$B" ]; }
TWO=(--attach "Home before" "$IMG" --attach "Home after" "$IMG")
unset GH_VERSION GH_UPLOADS GH_DOWN GH_VIEW AZ_FAIL GH_GRAPHQL GH_REST GH_EXISTING

echo "13) PR created without images"
create github.com --draft
assert_exit 0 "$rc" "GitHub happy path"
check "body sent unchanged" body_unchanged
assert_contains "pull/1" "$out" "PR URL shown"
assert_contains "$(printf '%s\n' --base main --title "My title")" "$(cat "$STUB_LOG/args")" "base and title passed on"
assert_contains "--draft" "$(cat "$STUB_LOG/args")" "draft passed on"

echo "14) gh that can upload"
export GH_VERSION=new
create github.com --draft "${TWO[@]}"
assert_exit 0 "$rc" "exit 0"
assert_contains "| Home | ![Home before](https://up.example/1) | ![Home after](https://up.example/2) |" "$(cat "$STUB_LOG/body")" "places become images, same file used twice"
assert_contains "_last line_" "$(cat "$STUB_LOG/body")" "rest of the body kept"
assert_contains "$(printf '%s\n' --base main --title "My title")" "$(cat "$STUB_LOG/args")" "base and title passed on"
assert_contains "--draft" "$(cat "$STUB_LOG/args")" "draft passed on"
assert_contains "pull/1" "$out" "PR URL shown"
check "nothing is left to attach" out_lacks ATTACH_BY_HAND
check "body file and copies deleted" nothing_left

echo "15) images gh cannot take don't stop the others"
create github.com --attach "Home before" "$TEST_TMPDIR/UPPER.JPG" --attach "Home after" "$TEST_TMPDIR/spec.pdf" --attach "Not in body" "$IMG"
assert_exit 0 "$rc" "exit 0"
assert_contains "| ![Home before](https://up.example/1) | _Attach: Home after_ |" "$(cat "$STUB_LOG/body")" "good one uploaded, the other's place kept"
assert_contains "ATTACH_BY_HAND=Home after|$TEST_TMPDIR/spec.pdf" "$out" "unsupported type listed"
assert_contains "ATTACH_BY_HAND=Not in body|" "$out" "label missing from the body listed"
check "uploaded one not listed" out_lacks "ATTACH_BY_HAND=Home before"
for f in empty big; do
    create github.com --attach "Home before" "$TEST_TMPDIR/$f.png" --attach "Home after" "$IMG"
    assert_exit 0 "$rc" "$f image: exit 0"
    assert_contains "| _Attach: Home before_ | ![Home after](https://up.example/1) |" "$(cat "$STUB_LOG/body")" "$f image: the good one uploaded"
    assert_contains "ATTACH_BY_HAND=Home before|" "$out" "$f image listed"
done

echo "16) failed uploads"
export GH_UPLOADS=0
create github.com "${TWO[@]}"
assert_exit 0 "$rc" "none uploaded: PR created without images"
check "places restored" body_unchanged
assert_contains "ATTACH_BY_HAND=Home before|$IMG" "$out" "first listed"
assert_contains "ATTACH_BY_HAND=Home after|$IMG" "$out" "second listed"
export GH_UPLOADS=1
create github.com "${TWO[@]}"
assert_exit 0 "$rc" "one uploaded: PR exists, so not an error"
assert_contains "not every image uploaded" "$out" "partial upload reported"
assert_contains "pull/1" "$out" "PR URL shown"
assert_contains "ATTACH_BY_HAND=Home after|$IMG" "$out" "failed one listed"
check "uploaded one not listed" out_lacks "ATTACH_BY_HAND=Home before"
export GH_VIEW=fail
create github.com "${TWO[@]}"
assert_contains "ATTACH_BY_HAND=Home before|$IMG" "$out" "all listed when the PR can't be read back"
unset GH_UPLOADS GH_VIEW
export GH_DOWN=1
create github.com "${TWO[@]}"
assert_exit 1 "$rc" "no PR at all is an error"
check "nothing to attach without a PR" out_lacks ATTACH_BY_HAND
unset GH_DOWN

echo "17) gh too old to upload"
for v in old cwd; do
    export GH_VERSION=$v
    create github.com "${TWO[@]}"
    assert_exit 0 "$rc" "$v: exit 0"
    check "$v: body sent unchanged" body_unchanged
    assert_contains "ATTACH_BY_HAND=Home before|$IMG" "$out" "$v: images listed"
done

echo "18) Azure DevOps"
create dev.azure.com "${TWO[@]}"
assert_exit 0 "$rc" "exit 0"
check "body sent unchanged" body_unchanged
assert_contains "ATTACH_BY_HAND=Home before|$IMG" "$out" "images listed"
export AZ_FAIL=create
create dev.azure.com "${TWO[@]}"
assert_exit 0 "$rc" "description set afterwards"
check "body sent unchanged" body_unchanged
assert_contains "ATTACH_BY_HAND=Home before|$IMG" "$out" "images listed"
export AZ_FAIL=1
create dev.azure.com "${TWO[@]}"
assert_exit 1 "$rc" "description could not be set"
assert_contains "ATTACH_BY_HAND=Home before|$IMG" "$out" "images still listed, since the PR exists"
unset AZ_FAIL

echo "19) bad --attach arguments stop before the push"
new_pr github.com
# refused <message> <name> [args]
refused() {
    local want="$1" name="$2"; shift 2
    run --skip-dirty-check "$@"
    assert_exit 1 "$rc" "$name"
    assert_contains "$want" "$out" "$name: message"
    check "$name: nothing pushed, body file kept" stopped
}
refused "needs a label and a file" "file missing from the arguments" --attach "Home before"
for l in "" "a|b" "a]b" "a_b" 'a`b' "a
b"; do
    refused "letters, digits, spaces and hyphens" "label '$l'" --attach "$l" "$IMG"
done
refused "file not found" "file that does not exist" --attach "Home before" "$TEST_TMPDIR/none.png"
refused "two --attach images" "duplicate label" --attach "Same" "$IMG" --attach "Same" "$IMG"

echo "20) images in the branch's commits"
export GH_VERSION=new
new_pr github.com
(cd "$REPO" && echo secret > shot.png && git add shot.png && git commit -q -m shot && git rm -q shot.png && git commit -q -m "remove shot")
run --skip-dirty-check
assert_exit 5 "$rc" "exit 5"
assert_contains "BRANCH_IMAGE=shot.png|" "$out" "image listed, though a later commit deleted it"
check "nothing pushed, body file kept" stopped
run --images-checked "${TWO[@]}"
assert_exit 2 "$rc" "uncommitted changes still asked about"
check "nothing pushed, body file kept" stopped
run --images-checked --skip-dirty-check "${TWO[@]}"
assert_exit 0 "$rc" "goes ahead once checked, with the same body file"
check "pushed" pushed
# Without branch-images.sh beside it, the script cannot know, so it stops.
mkdir "$TEST_TMPDIR/alone" && cp "$SCRIPT" "$TEST_TMPDIR/alone/"
KEEP_SCRIPT="$SCRIPT"
SCRIPT="$TEST_TMPDIR/alone/create-pr.sh"
create github.com
assert_exit 5 "$rc" "exit 5 when the images can't be listed"
assert_contains "could not be listed" "$out" "and says so"
check "nothing pushed, body file kept" stopped
SCRIPT="$KEEP_SCRIPT"

echo "21) GraphQL refused: the PR is found and opened over REST"
# Section 20 left the image copies branch-images.sh keeps for a person to look at.
rm -rf "$TEST_TMPDIR/tmp"/*
export GH_VERSION=new GH_GRAPHQL=refused
create github.com --draft "${TWO[@]}"
assert_exit 0 "$rc" "exit 0"
check "body sent unchanged" body_unchanged
assert_contains "pull/2" "$out" "PR URL shown"
assert_contains "using its REST API for c$N/test-github.com-fake" "$out" "says it uses REST, for origin's owner/repo"
API="$(cat "$STUB_LOG/api-args" 2>/dev/null)"
assert_contains "repos/c$N/test-github.com-fake/pulls" "$API" "created in origin's repository"
assert_contains "$(printf '%s\n' -f "title=My title" -f head=feat/c -f base=main)" "$API" "title, head and base passed on"
assert_contains "$(printf '%s\n' -F draft=true)" "$API" "draft passed on"
assert_contains "$(printf '%s\n' -f head=c$N:feat/c -f base=main -f state=open)" "$(cat "$STUB_LOG/api-list" 2>/dev/null)" "open PR looked for by owner:branch and base"
assert_contains "ATTACH_BY_HAND=Home before|$IMG" "$out" "first image listed"
assert_contains "ATTACH_BY_HAND=Home after|$IMG" "$out" "second image listed"
check "body file deleted" nothing_left
create github.com
check "not a draft unless asked" out_lacks "draft"
case "$(cat "$STUB_LOG/api-args" 2>/dev/null)" in
    *draft*) fail=$((fail + 1)); echo "  FAIL draft sent without --draft" ;;
    *) pass=$((pass + 1)); echo "  PASS no draft without --draft" ;;
esac
export GH_EXISTING=https://github.com/contoso/app/pull/9
create github.com
assert_exit 1 "$rc" "an open PR stops it"
assert_contains "already exists for this branch: https://github.com/contoso/app/pull/9" "$out" "and names it"
check "nothing pushed" eval '! pushed'
unset GH_EXISTING
export GH_REST=nocreate
create github.com
assert_exit 1 "$rc" "a refused create is an error"
assert_contains "PR creation failed" "$out" "and says so"
export GH_REST=down
create github.com
assert_exit 1 "$rc" "neither GraphQL nor REST: not authenticated"
assert_contains "gh auth login" "$out" "and says how to log in"
check "nothing pushed" eval '! pushed'
unset GH_REST GH_GRAPHQL

echo "22) the instructions and the script agree"
MD="$(dirname "$SCRIPT")/../commands/craft-pr.md"
check "text that marks an image's place" grep -qF '`_Attach: <label>_`' "$MD"
check "attribution line" grep -qF '_PR created with the [craft-pr](https://github.com/TimZander/claude/tree/main/plugins/craft-pr) skill._' "$MD"

echo
echo "passed: $pass, failed: $fail"
[ "$fail" -eq 0 ]
