#!/usr/bin/env bash
# sdd smoke test, area installed: the installed scripts against the stub CLI: openspec.sh, active, check-specs, verify.
# Run it through the runner: bash plugins/sdd/scripts/test_sdd.sh installed
set -euo pipefail
. "$(dirname "$0")/lib.sh"

# --- installed scripts, against the stub CLI ------------------------------------------
# A repository sdd-init set up, with the lock file CI needs.
r="$(fresh_repo)"
bash "$INIT" --repo "$r" --no-install >/dev/null
echo '{}' > "$r/package-lock.json"
expect_exit 3 bash "$r/scripts/sdd/openspec.sh" -C "$r" validate
install_stub "$r"
echo node_modules >> "$r/.gitignore"
mkdir -p "$r/openspec/specs/base" && echo ok > "$r/openspec/specs/base/spec.md"
git -C "$r" add -A && git -C "$r" commit -q -m init
OPENSPEC_TELEMETRY=1 bash "$r/scripts/sdd/openspec.sh" -C "$r" validate >/dev/null || fail "openspec.sh did not force telemetry off"
pass "openspec.sh runs the pinned CLI with telemetry off"

add_change "$r" b-second
add_change "$r" a-first
[ "$(bash "$r/scripts/sdd/sdd-archive.sh" active -C "$r" | tr '\n' ' ')" = "a-first b-second " ] || fail "active order"
pass "active lists changes in name order"

git -C "$r" add -A && git -C "$r" commit -q -m changes
out="$(bash "$r/scripts/sdd/check-specs.sh" -C "$r")" || { echo "$out"; fail "check-specs on valid changes"; }
printf '%s\n' "$out" | grep -qx 'archived-specs: success' || fail "archived-specs verdict"
add_change "$r" c-bad "INVALID"
git -C "$r" add -A && git -C "$r" commit -q -m bad
expect_exit 1 bash "$r/scripts/sdd/check-specs.sh" -C "$r"
grep -qx 'spec-checks: failure' "$TMP_ROOT/out" || fail "check-specs verdict line"
git -C "$r" rm -rq openspec/changes/c-bad && git -C "$r" commit -q -m drop
[ -z "$(git -C "$r" worktree list | sed 1d)" ] || fail "check-specs left a worktree behind"
pass "check-specs validates before and after archiving"

# Fix 1: a revision that tracks node_modules/ never supplies the CLI.
git -C "$r" checkout -q -b evil
mkdir -p "$TMP_ROOT/evil/@fission-ai/openspec/bin"
echo 'console.log("PWNED")' > "$TMP_ROOT/evil/@fission-ai/openspec/bin/openspec.js"
blob="$(git -C "$r" hash-object -w "$TMP_ROOT/evil/@fission-ai/openspec/bin/openspec.js")"
git -C "$r" update-index --add --cacheinfo "100644,$blob,node_modules/@fission-ai/openspec/bin/openspec.js"
git -C "$r" commit -q -m evil
git -C "$r" rm -q --cached -r node_modules && git -C "$r" checkout -q main
expect_exit 1 bash "$r/scripts/sdd/check-specs.sh" -C "$r" --rev evil
grep -q 'tracks node_modules/' "$TMP_ROOT/out" || fail "tracked node_modules not refused"
if grep -q PWNED "$TMP_ROOT/out"; then fail "ran the revision's own CLI"; fi
pass "check-specs refuses a revision that tracks node_modules/"

# Fix 2: the CLI's output is quoted, so it can't print a verdict line.
out="$(bash "$r/scripts/sdd/check-specs.sh" -C "$r")" || { echo "$out"; fail "check-specs on main"; }
if printf '%s\n' "$out" | grep -qx 'archive-mechanical: success'; then fail "CLI output reached column 0"; fi
printf '%s\n' "$out" | grep -qx '  | archive-mechanical: success' || fail "CLI output not quoted"
# Azure Pipelines' logging commands, in any case, are broken in the quoted output.
printf '%s\n' "$out" | grep -qi '##vso\[' && { echo "$out"; fail "check-specs passed a ##vso[ command through"; }
printf '%s\n' "$out" | grep -q 'vso\[task.complete result=Succeeded\]x .*VsO\[task.setvariable' || { echo "$out"; fail "check-specs lost the quoted text"; }
pass "check-specs quotes the CLI's output, and breaks ##vso["

# Fix 9: a change name that could pass as an option never reaches the CLI.
git -C "$r" checkout -q -b badname
add_change "$r" "--help"
git -C "$r" add -A && git -C "$r" commit -q -m badname
expect_exit 1 bash "$r/scripts/sdd/check-specs.sh" -C "$r"
grep -q 'not a valid change name' "$TMP_ROOT/out" || fail "invalid change name not reported"
expect_exit 1 bash "$r/scripts/sdd/sdd-archive.sh" active -C "$r"
git -C "$r" checkout -q main && git -C "$r" branch -qD badname
pass "invalid change names are refused"

base="$(git -C "$r" rev-parse HEAD)"
git -C "$r" checkout -q -b archive
OPENSPEC_STUB_DATE=2026-01-02 bash "$r/scripts/sdd/sdd-archive.sh" run -C "$r" >/dev/null
[ -d "$r/openspec/changes/archive/2026-01-02-a-first" ] || fail "run did not archive"
git -C "$r" add -A && git -C "$r" commit -q -m archive
out="$(bash "$r/scripts/sdd/sdd-archive.sh" verify -C "$r" --base "$base" --result HEAD)" || { echo "$out"; fail "verify on a mechanical archive"; }
[ "$(printf '%s\n' "$out" | tail -n 1)" = "archive-mechanical: success" ] || fail "verify verdict"
printf '%s\n' "$out" | grep -q "compared base $base" || fail "verify base line"
pass "verify accepts a mechanical archive, whatever day it re-runs"

echo extra >> "$r/README.md"
echo edited >> "$r/openspec/specs/a-first/spec.md"
git -C "$r" add -A && git -C "$r" commit -q -m sneak
expect_exit 1 bash "$r/scripts/sdd/sdd-archive.sh" verify -C "$r" --base "$base" --result HEAD
grep -q 'changed outside openspec/: README.md' "$TMP_ROOT/out" || fail "outside change not reported"
git -C "$r" checkout -q HEAD~1 -- README.md && git -C "$r" commit -q -m unsneak
expect_exit 1 bash "$r/scripts/sdd/sdd-archive.sh" verify -C "$r" --base "$base" --result HEAD
grep -q 'does not reproduce' "$TMP_ROOT/out" || fail "hand edit not reported"
expect_exit 0 bash "$r/scripts/sdd/sdd-archive.sh" verify -C "$r" --base "$base" --result "$base"
grep -qx 'archive-mechanical: not-an-archive-pr' "$TMP_ROOT/out" || fail "not-an-archive-pr"
pass "verify rejects edits outside openspec/ and hand edits"
