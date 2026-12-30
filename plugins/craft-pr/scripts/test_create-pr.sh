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
# The gh stub keeps its arguments and the last --body-file's text. GH_ATTACH=1
# makes its help offer --attach; GH_FAIL=all fails a call that attaches before
# a PR exists, GH_FAIL=some fails it after printing the PR's URL.
STUB="$TEST_TMPDIR/bin"
mkdir "$STUB"
cat > "$STUB/gh" <<'STUB_EOF'
#!/usr/bin/env bash
case "$1 $2" in
    "auth status"|"pr list") exit 0 ;;
esac
case "$*" in
    *--help*) [ "${GH_ATTACH:-}" != 1 ] || echo "  --attach file"; exit 0 ;;
esac
printf '%s\n' "$@" > "$STUB_LOG/args"
attached=false
while [ $# -gt 0 ]; do
    case "$1" in
        --body-file) cat "$2" > "$STUB_LOG/body"; shift ;;
        --attach) attached=true; [ -f "$2" ] || exit 9; shift ;;
    esac
    shift
done
if [ "$attached" = true ] && [ "${GH_FAIL:-}" = all ]; then exit 1; fi
echo "https://github.com/contoso/app/pull/1"
if [ "$attached" = true ] && [ "${GH_FAIL:-}" = some ]; then exit 1; fi
exit 0
STUB_EOF
cat > "$STUB/az" <<'STUB_EOF'
#!/usr/bin/env bash
case "$*" in
    *"pr create"*"See PR body"*) echo 7; exit 0 ;;
    *"pr create"*|*"pr update"*)
        [ "${AZ_FAIL:-}" != 1 ] || exit 1
        for a in "$@"; do case "$a" in @*) cat "${a#@}" > "$STUB_LOG/body" ;; esac; done ;;
esac
exit 0
STUB_EOF
chmod +x "$STUB/gh" "$STUB/az"
export STUB_LOG="$TEST_TMPDIR/log"
mkdir "$STUB_LOG"
echo img > "$TEST_TMPDIR/home.png"
echo img > "$TEST_TMPDIR/spec.pdf"
IMG="$TEST_TMPDIR/home.png"
N=0
# create <github.com|dev.azure.com> [create-pr.sh args]: a fresh branch and a
# body with two image places, then the script. Sets out, rc and B.
# --skip-dirty-check: setup_repo leaves .allow-push-main untracked.
create() {
    local marker="$1"; shift
    N=$((N + 1))
    REPO=$(setup_repo "$TEST_TMPDIR/c$N" "$marker")
    require_repo "$REPO" "create $N" || return 1
    (cd "$REPO" && git checkout -q -b feat/c)
    B=$(make_body)
    printf '| Home | _Attach: Home before_ | _Attach: Home after_ |\n\n_last line_\n' > "$B"
    cp "$B" "$STUB_LOG/want"
    rm -f "$STUB_LOG/body" "$STUB_LOG/args"
    out=$(cd "$REPO" && PATH="$STUB:$PATH" bash "$SCRIPT" --title t --body-file "$B" --skip-dirty-check "$@" 2>&1); rc=$?
}
assert_body_unchanged() {
    if cmp -s "$STUB_LOG/want" "$STUB_LOG/body"; then
        pass=$((pass + 1)); echo "  PASS $1"
    else
        fail=$((fail + 1)); echo "  FAIL $1: the body that was sent differs"
    fi
}
TWO=(--attach "Home before" "$IMG" --attach "Home after" "$IMG")

echo "13) PR created without images"
create github.com
assert_exit 0 "$rc" "GitHub happy path"
assert_body_unchanged "body sent unchanged"

echo "14) gh that can upload"
export GH_ATTACH=1
create github.com "${TWO[@]}"
assert_exit 0 "$rc" "exit 0"
assert_contains "| Home | ![Home before](./image-0.png) | ![Home after](./image-1.png) |" "$(cat "$STUB_LOG/body")" "places become images, same file used twice"
assert_contains "_last line_" "$(cat "$STUB_LOG/body")" "rest of the body kept"
case "$out" in *ATTACH_BY_HAND*) fail=$((fail + 1)); echo "  FAIL nothing is left to attach" ;; *) pass=$((pass + 1)); echo "  PASS nothing is left to attach" ;; esac

echo "15) images gh cannot take stay for the user"
create github.com --attach "Home before" "$IMG" --attach "Home after" "$TEST_TMPDIR/spec.pdf" --attach "Not in body" "$IMG"
assert_contains "ATTACH_BY_HAND=Home after|$TEST_TMPDIR/spec.pdf" "$out" "unsupported type listed"
assert_contains "ATTACH_BY_HAND=Not in body|" "$out" "label missing from the body listed, not uploaded"
assert_contains "_Attach: Home after_" "$(cat "$STUB_LOG/body")" "its place is kept"

echo "16) failed uploads"
export GH_FAIL=all
create github.com "${TWO[@]}"
assert_exit 0 "$rc" "PR created without images"
assert_body_unchanged "places restored"
assert_contains "ATTACH_BY_HAND=Home after|$IMG" "$out" "images listed"
export GH_FAIL=some
create github.com "${TWO[@]}"
assert_exit 0 "$rc" "PR exists, so not an error"
assert_contains "not every image uploaded" "$out" "partial upload reported"
assert_contains "pull/1" "$out" "PR URL shown"
unset GH_FAIL GH_ATTACH

echo "17) gh too old to upload"
create github.com "${TWO[@]}"
assert_exit 0 "$rc" "exit 0"
assert_body_unchanged "body sent unchanged"
assert_contains "ATTACH_BY_HAND=Home before|$IMG" "$out" "images listed"

echo "18) Azure DevOps"
create dev.azure.com "${TWO[@]}"
assert_exit 0 "$rc" "exit 0"
assert_body_unchanged "body sent unchanged"
assert_contains "ATTACH_BY_HAND=Home before|$IMG" "$out" "images listed"
export AZ_FAIL=1
create dev.azure.com "${TWO[@]}"
assert_exit 1 "$rc" "description could not be set"
assert_contains "ATTACH_BY_HAND=Home before|$IMG" "$out" "images still listed, since the PR exists"
unset AZ_FAIL

echo "19) bad --attach arguments stop before the push"
create github.com --attach "Home before"
assert_contains "needs a label and a file" "$out" "file missing from the arguments"
create github.com --attach "a|b" "$IMG"
assert_exit 1 "$rc" "label that would break the table"
create github.com --attach "Home before" "$TEST_TMPDIR/none.png"
assert_contains "file not found" "$out" "file that does not exist"
create github.com --attach "Same" "$IMG" --attach "Same" "$IMG"
assert_contains "two --attach images" "$out" "duplicate label"
if [ -f "$B" ] && ! (cd "$REPO" && git ls-remote --exit-code --heads origin feat/c >/dev/null 2>&1); then
    pass=$((pass + 1)); echo "  PASS nothing pushed, body file kept"
else
    fail=$((fail + 1)); echo "  FAIL nothing pushed, body file kept"
fi

echo
echo "passed: $pass, failed: $fail"
[ "$fail" -eq 0 ]
