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

# --- outside a git checkout -------------------------------------------------
# test_sdd.sh starts every area inside this repository, where sdd-specs.mjs finds a checkout
# whatever it is given. Its usage errors must not depend on one, so run them again from a
# directory git can't place in any repository.
outside="$TMP_ROOT/outside"
mkdir "$outside"
(
    cd "$outside"
    unset GIT_DIR GIT_WORK_TREE
    export GIT_CEILING_DIRECTORIES="$TMP_ROOT"
    if git rev-parse --show-toplevel >/dev/null 2>&1; then
        fail "$outside is inside a git checkout"
    fi
    expect_exit 2 node "$T/sdd-specs.mjs" bogus
    expect_exit 2 node "$T/sdd-specs.mjs" pin
    expect_exit 2 node "$T/sdd-specs.mjs" check
    expect_exit 2 node "$T/sdd-specs.mjs" spec-diff --base HEAD --result HEAD
    expect_exit 3 node "$T/sdd-specs.mjs" pin some-change
)
pass "sdd-specs.mjs usage errors exit 2 outside a git checkout"
