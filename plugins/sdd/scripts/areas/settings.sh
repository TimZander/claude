#!/usr/bin/env bash
# sdd smoke test, area settings: settings: change names, tools, invalid settings.
# Run it through the runner: bash plugins/sdd/scripts/test_sdd.sh settings
set -euo pipefail
. "$(dirname "$0")/lib.sh"

# --- settings: change names, tools, invalid settings --------------------------------------
rn="$(fresh_repo)"
mkdir -p "$rn/scripts" && cp -R "$T" "$rn/scripts/sdd" && install_stub "$rn" && echo node_modules > "$rn/.gitignore"
add_change "$rn" Upper.Case
bash "$rn/scripts/sdd/sdd-archive.sh" active -C "$rn" >/dev/null || fail "default rule refused Upper.Case"
echo '{"sdd":{"changeNames":"lowercase"}}' > "$rn/package.json"
expect_exit 1 bash "$rn/scripts/sdd/sdd-archive.sh" active -C "$rn"
grep -q 'not a valid change name: Upper.Case' "$TMP_ROOT/out" || fail "lowercase rule not applied"
rm -rf "$rn/openspec/changes/Upper.Case" && add_change "$rn" 2026-01-01-dated
expect_exit 1 bash "$rn/scripts/sdd/sdd-archive.sh" active -C "$rn"
rm -rf "$rn/openspec/changes/2026-01-01-dated" && add_change "$rn" "two
lines"
echo '{}' > "$rn/package.json"
expect_exit 1 bash "$rn/scripts/sdd/sdd-archive.sh" active -C "$rn"
rm -rf "$rn/openspec/changes/two
lines"
echo '{"sdd":{"pinz":false}}' > "$rn/package.json"
expect_exit 3 node "$rn/scripts/sdd/sdd-config.mjs" pins
grep -q 'sdd.pinz is not an sdd setting' "$TMP_ROOT/out" || fail "unknown setting not reported"
expect_exit 3 bash "$rn/scripts/sdd/sdd-archive.sh" active -C "$rn"
echo '{"sdd":{"tools":["claude","opencode"]}}' > "$rn/package.json"
: > "$TMP_ROOT/init.log"
CI= STUB_INIT_LOG="$TMP_ROOT/init.log" node "$rn/scripts/sdd/setup-agent-skills.mjs" >/dev/null || fail "setup-agent-skills"
grep -qx 'init --tools claude,opencode --no-animation' "$TMP_ROOT/init.log" || { cat "$TMP_ROOT/init.log"; fail "tools not read from package.json"; }
pass "settings: a stricter change-name rule, a name with a line break, unknown keys, agent tools"
