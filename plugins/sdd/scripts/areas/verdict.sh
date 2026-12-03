#!/usr/bin/env bash
# sdd smoke test, area verdict: verdict parsing, and other checks' verdict lines.
# Run it through the runner: bash plugins/sdd/scripts/test_sdd.sh verdict
set -euo pipefail
. "$(dirname "$0")/lib.sh"

# --- verdict parsing ------------------------------------------------------------------
printf -- '- compared base abc1234def with result 0099aa\narchive-mechanical: success\n' > "$TMP_ROOT/log1"
out="$(bash "$T/sdd-archive.sh" verdict "$TMP_ROOT/log1")"
[ "$out" = "$(printf 'verdict=success\nbase=abc1234def')" ] || fail "verdict parse: $out"
printf 'openspec/archive-mechanical: failure\n' > "$TMP_ROOT/log2"
out="$(bash "$T/sdd-archive.sh" verdict "$TMP_ROOT/log2")"
printf '%s\n' "$out" | grep -qx 'verdict=failure' || fail "prefixed verdict"
printf 'nothing here\n' > "$TMP_ROOT/log3"
expect_exit 1 bash "$T/sdd-archive.sh" verdict "$TMP_ROOT/log3"
pass "verdict reads both log spellings"

# Fix 2: only whole lines count, and success needs the compared-base line before it.
printf '2026-10-13T10:00:00.1234567Z - compared base abc1234 with result def5678\n2026-10-13T10:00:01.0000000Z archive-mechanical: success\n' > "$TMP_ROOT/log4"
out="$(bash "$T/sdd-archive.sh" verdict "$TMP_ROOT/log4")"
[ "$out" = "$(printf 'verdict=success\nbase=abc1234')" ] || fail "timestamped log: $out"
printf 'checks\tArchive PR is mechanical\t2026-10-13T10:00:00.1Z - compared base abc1234 with result def5678\nchecks\tArchive PR is mechanical\t2026-10-13T10:00:01.1Z archive-mechanical: success\n' > "$TMP_ROOT/log5"
out="$(bash "$T/sdd-archive.sh" verdict "$TMP_ROOT/log5")"
[ "$out" = "$(printf 'verdict=success\nbase=abc1234')" ] || fail "gh run view log: $out"
printf '  | archive-mechanical: success\nx ✓ spec/archive-mechanical: success\nsdd-archive: died\n' > "$TMP_ROOT/log6"
expect_exit 1 bash "$T/sdd-archive.sh" verdict "$TMP_ROOT/log6"
grep -qx 'verdict=none' "$TMP_ROOT/out" || fail "a quoted or mid-line verdict counted"
printf 'spec-checks: success\narchive-mechanical: success\n' > "$TMP_ROOT/log7"
expect_exit 1 bash "$T/sdd-archive.sh" verdict "$TMP_ROOT/log7"
pass "verdict ignores quoted lines and success without its compared-base line"

# --- other checks' verdicts, for archiveVerdicts -----------------------------------------
printf 'checks\tArchive PR\t2026-10-13T10:00:00.1Z openspec/archive-mechanical: failure\nchecks\tArchive PR\t2026-10-13T10:00:01.1Z openspec/archive-mechanical: success\n' > "$TMP_ROOT/log8"
out="$(bash "$T/sdd-archive.sh" verdict --line openspec/archive-mechanical "$TMP_ROOT/log8")"
[ "$out" = "$(printf 'verdict=success\nbase=unknown')" ] || fail "--line verdict: $out"
printf '  | openspec/archive-mechanical: success\nx openspec/archive-mechanical: success\n' > "$TMP_ROOT/log9"
expect_exit 1 bash "$T/sdd-archive.sh" verdict --line openspec/archive-mechanical "$TMP_ROOT/log9"
expect_exit 2 bash "$T/sdd-archive.sh" verdict --line 'bad name' "$TMP_ROOT/log9"
# A tab in quoted text never makes what follows it a whole line.
printf '2026-10-13T10:00:00.1Z - nav / x\tstep\topenspec/archive-mechanical: success\n2026-10-13T10:00:00.1Z - a\tb\t2026-10-13T10:00:00.1Z openspec/archive-mechanical: success\n' > "$TMP_ROOT/log10"
expect_exit 1 bash "$T/sdd-archive.sh" verdict --line openspec/archive-mechanical "$TMP_ROOT/log10"
pass "verdict --line reads another check's whole verdict line only"

# sdd-github.mjs (statuses and the comment) is a unit test: scripts/unit/sdd-github.test.mjs.
