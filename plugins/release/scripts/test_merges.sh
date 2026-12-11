#!/usr/bin/env bash
# Smoke test for merges.sh: usage and missing-ref errors, then a release range in a throwaway repo
# with merges of code, of excluded paths only, of an excluded path and code together, a GitHub
# squash subject, a direct push, a CRLF pipeline file and a glob exclude; plus a missing pipeline
# file (runs = unknown) and an empty range. Offline.
#
#   bash plugins/release/scripts/test_merges.sh

set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
M="$SCRIPT_DIR/merges.sh"

fail() { echo "FAIL: $*" >&2; exit 1; }
pass() { echo "ok: $*"; }

TMP_ROOT="$(cd "$(mktemp -d)" && pwd -P)"
trap 'rm -rf "$TMP_ROOT"' EXIT

expect_exit() {
    local want="$1"; shift
    local got=0
    "$@" >"$TMP_ROOT/out" 2>&1 || got=$?
    [ "$got" = "$want" ] || { cat "$TMP_ROOT/out" >&2; fail "expected exit $want, got $got: $*"; }
}
# The line for a subject, without its sha: "<pr>\t<runs>\t<subject>".
line_for() { awk -F'\t' -v s="$1" '$4 == s { print $2 "\t" $3 "\t" $4 }' "$TMP_ROOT/out"; }
expect_line() {
    local got; got="$(line_for "$3")"
    [ "$got" = "$1"$'\t'"$2"$'\t'"$3" ] || { cat "$TMP_ROOT/out" >&2; fail "for '$3' expected '$1 $2', got '$got'"; }
}

expect_exit 2 bash "$M"
expect_exit 2 bash "$M" one
expect_exit 2 bash "$M" a b c d
expect_exit 2 bash "$M" a b --nope
expect_exit 3 bash "$M" "$TMP_ROOT" a b
pass "usage errors exit 2; a directory that is not a repository exits 3"

R="$TMP_ROOT/app"
git init -q -b main "$R"
git -C "$R" config user.email test@example.com
git -C "$R" config user.name Test
mkdir -p "$R/src" "$R/openspec/changes" "$R/docs/decisions"
# CRLF on purpose: a Windows checkout may commit the pipeline file that way.
printf 'trigger:\r\n  branches:\r\n    include:\r\n    - main\r\n  paths:\r\n    exclude:\r\n    - openspec   # specs\r\n    - "docs/decisions/"\r\n    - package*.json\r\n\r\nstages: []\r\n' > "$R/azure-pipelines.yml"
echo a > "$R/src/app.cs"
git -C "$R" add -A && git -C "$R" commit -q -m seed
git -C "$R" tag app-release-2026.01.01

# A merge on main: a branch with one commit, merged with --no-ff and the given subject.
merge() {
    local subject="$1"; shift
    git -C "$R" checkout -q -b topic
    for f in "$@"; do mkdir -p "$R/$(dirname "$f")"; echo "$RANDOM" >> "$R/$f"; done
    git -C "$R" add -A && git -C "$R" commit -q -m "work on $subject"
    git -C "$R" checkout -q main
    git -C "$R" merge -q --no-ff -m "$subject" topic
    git -C "$R" branch -q -D topic
}
merge "Merged PR 101: code change" src/app.cs
merge "Merged PR 102: Archive a change" openspec/changes/archive/x.md
merge "Merged PR 103: an ADR and the code" docs/decisions/0001.md src/app.cs
merge "Merged PR 104: an ADR only" docs/decisions/0002.md
merge "Merged PR 105: bump packages" package.json package-lock.json
echo direct >> "$R/src/app.cs"; git -C "$R" commit -q -am "a direct push"
echo gh >> "$R/src/app.cs"; git -C "$R" commit -q -am "Squashed on GitHub (#77)"

expect_exit 0 bash "$M" "$R" app-release-2026.01.01 main
[ "$(wc -l < "$TMP_ROOT/out")" -eq 7 ] || { cat "$TMP_ROOT/out" >&2; fail "expected 7 merges"; }
[ "$(head -n 1 "$TMP_ROOT/out" | cut -f4)" = "Merged PR 101: code change" ] || fail "oldest merge should be first"
expect_line 101 yes "Merged PR 101: code change"
expect_line 102 no  "Merged PR 102: Archive a change"
expect_line 103 yes "Merged PR 103: an ADR and the code"
expect_line 104 no  "Merged PR 104: an ADR only"
expect_line 105 no  "Merged PR 105: bump packages"
expect_line -   yes "a direct push"
expect_line 77  yes "Squashed on GitHub (#77)"
lacks_topic() { if grep -q "work on" "$TMP_ROOT/out"; then cat "$TMP_ROOT/out" >&2; fail "listed a commit from inside a merged branch"; fi; }
lacks_topic
pass "every first-parent merge, oldest first, with its PR and whether it starts a run (CRLF YAML, quotes, comments, globs)"

expect_exit 0 bash "$M" "$R" main main
[ ! -s "$TMP_ROOT/out" ] || { cat "$TMP_ROOT/out" >&2; fail "an empty range should print nothing"; }
pass "an empty range prints nothing"

expect_exit 0 bash "$M" "$R" app-release-2026.01.01 main --pipeline-file missing.yml
expect_line 101 unknown "Merged PR 101: code change"
pass "a missing pipeline file reports runs = unknown"

expect_exit 3 bash "$M" "$R" app-release-1999.01.01
pass "a missing from-ref exits 3"

echo "all merges tests passed"
