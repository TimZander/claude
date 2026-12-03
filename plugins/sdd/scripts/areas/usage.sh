#!/usr/bin/env bash
# sdd smoke test, area usage: usage errors exit 2.
# Run it through the runner: bash plugins/sdd/scripts/test_sdd.sh usage
set -euo pipefail
. "$(dirname "$0")/lib.sh"

# --- usage errors -----------------------------------------------------------
expect_exit 2 bash "$INIT" --bogus
expect_exit 2 bash "$INIT" --openspec-version 1.14
expect_exit 2 bash "$T/openspec.sh"
expect_exit 2 bash "$T/sdd-archive.sh"
expect_exit 2 bash "$T/sdd-archive.sh" verify --base HEAD
expect_exit 2 bash "$T/check-specs.sh" --bogus
expect_exit 2 node "$T/sdd-specs.mjs" bogus
expect_exit 2 node "$T/sdd-specs.mjs" pin
expect_exit 2 node "$T/sdd-config.mjs" nonsense
pass "usage errors exit 2"
