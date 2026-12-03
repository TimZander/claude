#!/usr/bin/env bash
# Smoke test for scripts/run-all-tests.sh, against small test lists of its own
# (RUN_ALL_TESTS_MANIFEST), plus two checks that the real lists keep up with the repository:
# every test file is in scripts/all-tests.txt, and every Windows PowerShell 5.1 test CI runs is in
# scripts/Test-InWsl.ps1.
#
# Invoke: bash scripts/test_run-all-tests.sh

set -u

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
SUT="$SCRIPT_DIR/run-all-tests.sh"

fail=0
pass=0

TEST_TMPDIR="$(mktemp -d)"
trap 'rm -rf "$TEST_TMPDIR"' EXIT

check() {
    local label="$1"; shift
    if "$@"; then pass=$((pass + 1)); echo "  PASS $label"
    else fail=$((fail + 1)); echo "  FAIL $label"; fi
}
contains() { case "$1" in *"$2"*) return 0 ;; *) return 1 ;; esac; }
not_contains() { ! contains "$1" "$2"; }

# Runs the runner against list $1 with the remaining arguments; sets OUT and CODE.
run_with() {
    local list="$1"; shift
    OUT="$(RUN_ALL_TESTS_MANIFEST="$list" bash "$SUT" "$@" 2>&1)"
    CODE=$?
}

manifest() { printf '%s\n' "$@" > "$TEST_TMPDIR/list"; printf '%s' "$TEST_TMPDIR/list"; }

echo "1) usage"
L="$(manifest 'a | - | true' 'b | - | true')"
run_with "$L" --list
check "--list exits 0" [ "$CODE" = 0 ]
check "--list prints the names in order" [ "$OUT" = "$(printf 'a\nb')" ]
run_with "$L" nope
check "an unknown name exits 2" [ "$CODE" = 2 ]
check "an unknown name says so" contains "$OUT" "no test named 'nope'"
run_with "$L" --bogus
check "an unknown option exits 2" [ "$CODE" = 2 ]
run_with "$L" --list a
check "--list with a name exits 2" [ "$CODE" = 2 ]
OUT="$(RUN_ALL_TESTS_MANIFEST="$TEST_TMPDIR/none" bash "$SUT" 2>&1)"; CODE=$?
check "a missing list exits 2" [ "$CODE" = 2 ]

echo "2) a malformed list is refused before anything runs"
run_with "$(manifest 'a | true')"
check "a line without two separators exits 2" [ "$CODE" = 2 ]
run_with "$(manifest 'a | - | touch '"$TEST_TMPDIR/ran" 'a | - | true')"
check "a name listed twice exits 2" [ "$CODE" = 2 ]
check "nothing ran" [ ! -e "$TEST_TMPDIR/ran" ]
run_with "$(manifest 'a | python4 | true')"
check "an unknown requirement exits 2" [ "$CODE" = 2 ]
check "an unknown requirement is named" contains "$OUT" "unknown requirement 'python4'"
run_with "$(manifest ' | - | true')"
check "a line without a name exits 2" [ "$CODE" = 2 ]

echo "3) pass, fail and skip"
mkdir -p "$TEST_TMPDIR/oldnode"
printf '#!/bin/sh\necho v18.20.8\n' > "$TEST_TMPDIR/oldnode/node"
chmod +x "$TEST_TMPDIR/oldnode/node"
L="$(manifest '# a comment' '' 'good | - | echo fine' \
    'bad | - | echo first-line; echo the-reason-it-failed; exit 3' \
    'new-node | node22 | echo should-not-run')"
OUT="$(PATH="$TEST_TMPDIR/oldnode:$PATH" RUN_ALL_TESTS_MANIFEST="$L" bash "$SUT" 2>&1)"; CODE=$?
check "a failure exits 1" [ "$CODE" = 1 ]
check "the passing test is reported" contains "$OUT" "PASS  good"
check "the failing test is reported" contains "$OUT" "FAIL  bad"
check "the failing test's output is shown" contains "$OUT" "the-reason-it-failed"
check "a missing requirement skips, with the reason" contains "$OUT" "SKIP  new-node: needs node 22 or later, found node 18.20.8"
check "a skipped test does not run" not_contains "$OUT" "should-not-run"
check "the summary counts each" contains "$OUT" "1 passed, 1 failed, 1 skipped"
logs="$(printf '%s\n' "$OUT" | sed -n 's/^  logs: *//p')"
check "the logs are kept after a failure" [ -f "$logs/bad.log" ]
rm -rf "$logs"

echo "4) what a test sees"
mkdir -p "$TEST_TMPDIR/home"
printf '[user]\n\temail = me@example.com\n[core]\n\thooksPath = /no/such/hooks\n' > "$TEST_TMPDIR/home/.gitconfig"
L="$(manifest \
    'pipes | - | echo a | grep -q a || exit 1; false || true' \
    'root | - | test -f scripts/all-tests.txt' \
    'identity | - | test "$(git config --get user.email)" = ci@example.com' \
    'no-hooks | - | test -z "$(git config --get core.hooksPath)"' \
    'no-stdin | - | ! read -r x')"
OUT="$(cd "$TEST_TMPDIR" && HOME="$TEST_TMPDIR/home" RUN_ALL_TESTS_MANIFEST="$L" bash "$SUT" 2>&1)"; CODE=$?
check "all pass, exit 0" [ "$CODE" = 0 ]
check "a command keeps its | and ||" contains "$OUT" "PASS  pipes"
check "tests run from the repository root, wherever the runner starts" contains "$OUT" "PASS  root"
check "git sees the CI identity, not the user's" contains "$OUT" "PASS  identity"
check "git sees no core.hooksPath from the user's config" contains "$OUT" "PASS  no-hooks"
check "a test's stdin is empty" contains "$OUT" "PASS  no-stdin"
check "no logs are left when everything passed" not_contains "$OUT" "logs:"

echo "5) selecting tests"
L="$(manifest 'a | - | echo ran-a' 'b | - | echo ran-b' 'c | - | echo ran-c')"
run_with "$L" c a
check "only the named tests run" not_contains "$OUT" "PASS  b"
check "they run in the order given" [ "$(printf '%s\n' "$OUT" | grep -E '^PASS' | cut -c7-7 | tr -d '\n')" = ca ]

echo "6) a CRLF list"
# A carriage return left on a command would make `true` the unknown command `true\r`.
printf 'a | - | true\r\nb | - | test x = x\r\n' > "$TEST_TMPDIR/crlf"
run_with "$TEST_TMPDIR/crlf"
check "a CRLF list runs, without carriage returns in commands" [ "$CODE" = 0 ]

echo "7) the real lists keep up with the repository"
run_with "$SCRIPT_DIR/all-tests.txt" --list
check "scripts/all-tests.txt parses" [ "$CODE" = 0 ]
listed="$(tr -d '\r' < "$SCRIPT_DIR/all-tests.txt")"
missing_files=""
for f in $(cd "$REPO_ROOT" && git ls-files | grep -E '(^|/)test[-_][^/]*\.(sh|py|ps1)$' \
        | grep -vE '^plugins/sdd/scripts/(areas|unit)/'); do
    contains "$listed" " $f" || missing_files="$missing_files $f"
done
[ -z "$missing_files" ] || echo "    not in scripts/all-tests.txt:$missing_files"
check "every test file in the repository is in scripts/all-tests.txt" [ -z "$missing_files" ]
inwsl="$(tr -d '\r' < "$SCRIPT_DIR/Test-InWsl.ps1")"
missing_win=""
for f in $(awk '/shell: powershell$/ { want = 1; next } want && /run:/ { sub(/.*run: *\.\//, ""); print; want = 0 }' \
        "$REPO_ROOT/.github/workflows/"*.yml | tr -d '\r'); do
    contains "$inwsl" "'$f'" || missing_win="$missing_win $f"
done
[ -z "$missing_win" ] || echo "    not in Test-InWsl.ps1:$missing_win"
check "every Windows PowerShell 5.1 test CI runs is in Test-InWsl.ps1" [ -z "$missing_win" ]

echo
echo "passed: $pass, failed: $fail"
[ "$fail" -eq 0 ]
