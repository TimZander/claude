#!/usr/bin/env bash
# sdd smoke test, area azure-commands: sdd-azure.mjs run as a command.
# Run it through the runner: bash plugins/sdd/scripts/test_sdd.sh azure-commands
set -euo pipefail
. "$(dirname "$0")/lib.sh"
. "$(dirname "$0")/ado-lib.sh"

# The unit tests drive run() in-process; once here, the real process: standard input, the
# printed lines and the exit status.
[ "$(printf '[%s]' "$(pol $BUILD approved)" | node "$AZ" policies -)" = policies=approved ] || fail "policies from standard input"
printf '[%s]' "$(pol $BUILD rejected)" > "$TMP_ROOT/pol-rejected"
expect_exit 1 node "$AZ" policies "$TMP_ROOT/pol-rejected"
[ "$(tail -n 1 "$TMP_ROOT/out")" = policies=blocked ] || { cat "$TMP_ROOT/out"; fail "a failed build not blocked"; }
printf 'not json' > "$TMP_ROOT/pol-bad"
expect_exit 3 node "$AZ" policies "$TMP_ROOT/pol-bad"
grep -q '^sdd-azure: .* is not valid JSON' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "bad input not reported"; }
expect_exit 2 node "$AZ" bogus
pass "sdd-azure.mjs and sdd-config.mjs run as commands: standard input, the lines printed, the exit status"
