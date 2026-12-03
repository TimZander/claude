#!/usr/bin/env bash
# sdd smoke test, area spec-pin: sdd-init: spec:pin, unpinned active changes.
# Run it through the runner: bash plugins/sdd/scripts/test_sdd.sh spec-pin
set -euo pipefail
. "$(dirname "$0")/lib.sh"

# --- sdd-init: spec:pin, unpinned active changes -------------------------------------------
ri="$(fresh_repo)"
add_change "$ri" pinned
add_change "$ri" unpinned && rm "$ri/openspec/changes/unpinned/base-pins.json"
out="$(bash "$INIT" --repo "$ri" --no-install)"
printf '%s\n' "$out" | grep -q 'warning: active change unpinned has no base-pins.json' || { echo "$out"; fail "unpinned change not reported"; }
printf '%s\n' "$out" | grep -q 'active change pinned has' && fail "pinned change reported"
grep -q '"spec:pin": "node scripts/sdd/sdd-specs.mjs pin"' "$ri/package.json" || fail "spec:pin script"
pass "init adds spec:pin and reports active changes without pins"
