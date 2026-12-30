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
CI= TF_BUILD= OPENSPEC_STUB_INIT_LOG="$TMP_ROOT/init.log" node "$rn/scripts/sdd/setup-agent-skills.mjs" >/dev/null || fail "setup-agent-skills"
grep -qx 'init --tools claude,opencode --no-animation' "$TMP_ROOT/init.log" || { cat "$TMP_ROOT/init.log"; fail "tools not read from package.json"; }
# Skipped in CI: GitHub Actions and most CIs set CI, Azure Pipelines sets TF_BUILD=True.
for ci in "CI=true TF_BUILD=" "CI=1 TF_BUILD=" "CI= TF_BUILD=True" "CI=false TF_BUILD=True"; do
    : > "$TMP_ROOT/init.log"
    said="$(env $ci OPENSPEC_STUB_INIT_LOG="$TMP_ROOT/init.log" node "$rn/scripts/sdd/setup-agent-skills.mjs")" || fail "setup-agent-skills with $ci"
    [ ! -s "$TMP_ROOT/init.log" ] || fail "setup-agent-skills ran OpenSpec with $ci"
    printf '%s\n' "$said" | grep -Eqx 'setup-agent-skills: skipped: (CI|TF_BUILD) is set \(CI\)' || { echo "$said"; fail "setup-agent-skills skipped silently with $ci"; }
done
# Both unset (not just empty), and "false" in any case, run it.
: > "$TMP_ROOT/init.log"
env -u CI -u TF_BUILD OPENSPEC_STUB_INIT_LOG="$TMP_ROOT/init.log" node "$rn/scripts/sdd/setup-agent-skills.mjs" >/dev/null || fail "setup-agent-skills with CI and TF_BUILD unset"
[ -s "$TMP_ROOT/init.log" ] || fail "setup-agent-skills skipped with CI and TF_BUILD unset"
for ci in "CI=false TF_BUILD=" "CI=0 TF_BUILD=False" "CI= TF_BUILD=0" "CI=FALSE TF_BUILD=" "CI=False TF_BUILD=FALSE"; do
    : > "$TMP_ROOT/init.log"
    env $ci OPENSPEC_STUB_INIT_LOG="$TMP_ROOT/init.log" node "$rn/scripts/sdd/setup-agent-skills.mjs" >/dev/null || fail "setup-agent-skills with $ci"
    [ -s "$TMP_ROOT/init.log" ] || fail "setup-agent-skills skipped with $ci"
done
# OpenSpec gets settings of its own, never the user's file: from files left on disk it would save a
# narrower profile there, for every repository on the machine. What the user chose is passed on.
cfg="$TMP_ROOT/user-config" && mkdir -p "$cfg/openspec"
given() { # what the stub was given, as compact JSON; "$1": the user's config.json, or nothing
    rm -f "$cfg/openspec/config.json" "$TMP_ROOT/given.json"
    [ -z "$1" ] || printf '%s' "$1" > "$cfg/openspec/config.json"
    CI= TF_BUILD= XDG_CONFIG_HOME="$cfg" OPENSPEC_STUB_INIT_FILES="$TMP_ROOT/given.json" node "$rn/scripts/sdd/setup-agent-skills.mjs" >/dev/null || fail "setup-agent-skills with user settings: $1"
    [ "$(cat "$cfg/openspec/config.json" 2>/dev/null || true)" = "$1" ] || fail "setup-agent-skills changed the user's OpenSpec settings"
    node -e '
      const g = JSON.parse(require("fs").readFileSync(process.argv[1], "utf8"))
      if (require("path").resolve(g.dir) === require("path").resolve(process.argv[2])) { throw new Error("OpenSpec was given the user settings folder") }
      if (require("fs").existsSync(g.dir)) { throw new Error("the private settings folder was left behind: " + g.dir) }
      process.stdout.write(JSON.stringify(g.config))' "$TMP_ROOT/given.json" "$cfg"
}
[ "$(given '')" = '{"profile":"core","delivery":"both"}' ] || fail "no user settings: $(given '')"
[ "$(given 'not json')" = '{"profile":"core","delivery":"both"}' ] || fail "unreadable user settings: $(given 'not json')"
for odd in '["x"]' '"abc"' 'null'; do
    [ "$(given "$odd")" = '{"profile":"core","delivery":"both"}' ] || fail "user settings $odd: $(given "$odd")"
done
[ "$(given '{"delivery":"skills"}')" = '{"profile":"core","delivery":"skills"}' ] || fail "the user's delivery without a profile: $(given '{"delivery":"skills"}')"
mine='{"profile":"custom","delivery":"commands","workflows":["propose"]}'
[ "$(given "$mine")" = "$mine" ] || fail "the user's own profile: $(given "$mine")"
# Skills that were generated are not a failure because the private folder can't be deleted.
cat > "$TMP_ROOT/no-rm.cjs" <<'EOF2'
const fs = require('node:fs')
const { rmSync } = fs
fs.rmSync = (dir, options) => {
  if (!/sdd-openspec-/.test(String(dir))) { return rmSync(dir, options) }
  if (!(options?.maxRetries > 0)) { throw new Error('no retries asked for') }
  throw new Error('EBUSY: refused by the test')
}
require('node:module').syncBuiltinESMExports()
EOF2
mkdir -p "$TMP_ROOT/private-tmp"
ptmp="$(node_path "$TMP_ROOT/private-tmp")"
out="$(CI= TF_BUILD= XDG_CONFIG_HOME="$TMP_ROOT/none" TMPDIR="$ptmp" TEMP="$ptmp" TMP="$ptmp" NODE_OPTIONS="--require=$(node_path "$TMP_ROOT/no-rm.cjs")" node "$rn/scripts/sdd/setup-agent-skills.mjs" 2>&1)" \
    || { echo "$out"; fail "a private folder that can't be deleted failed the generation"; }
printf '%s\n' "$out" | grep -q '^setup-agent-skills: warning: could not delete .*sdd-openspec-.*EBUSY' || { echo "$out"; fail "the folder left behind not reported"; }
pass "setup-agent-skills gives OpenSpec private settings: the core profile, or the user's own, whose file it never writes"
pass "settings: a stricter change-name rule, a name with a line break, unknown keys, agent tools, skipped under CI or TF_BUILD"
