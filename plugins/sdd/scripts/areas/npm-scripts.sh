#!/usr/bin/env bash
# sdd smoke test, area npm-scripts: npm scripts run through bash.mjs.
# Run it through the runner: bash plugins/sdd/scripts/test_sdd.sh npm-scripts
set -euo pipefail
. "$(dirname "$0")/lib.sh"

# --- npm scripts: through bash.mjs, which finds Git Bash on Windows --------------------------
# npm runs scripts with cmd.exe on Windows, where a bare `bash` is missing or WSL's. A value
# sdd wrote before 0.4.7 is updated; the repository's own is kept.
r3="$(fresh_repo)"
echo '{"name":"x","scripts":{"openspec":"bash scripts/sdd/openspec.sh","spec:validate":"bash scripts/sdd/openspec.sh validate --all --strict","spec:check":"sh ./my-check.sh"}}' > "$r3/package.json"
out="$(bash "$INIT" --repo "$r3" --no-install)"
printf '%s\n' "$out" | grep -q '^  updated scripts.openspec (runs through scripts/sdd/bash.mjs' || { echo "$out"; fail "the old openspec script not updated"; }
printf '%s\n' "$out" | grep -q '^  updated scripts\["spec:validate"\]' || { echo "$out"; fail "the old spec:validate script not updated"; }
printf '%s\n' "$out" | grep -q 'warning: scripts\["spec:check"\] is "sh ./my-check.sh", kept (sdd expects "node scripts/sdd/check-specs.mjs"; npm runs scripts with cmd.exe on Windows' \
    || { echo "$out"; fail "the repo's own spec:check not kept with a warning that says why it matters"; }
node -e '
  const p = require(process.argv[1] + "/package.json")
  if (p.scripts.openspec !== "node scripts/sdd/bash.mjs scripts/sdd/openspec.sh") throw "openspec"
  if (p.scripts["spec:validate"] !== "node scripts/sdd/bash.mjs scripts/sdd/openspec.sh validate --all --strict") throw "spec:validate"
  if (p.scripts["spec:check"] !== "sh ./my-check.sh") throw "spec:check"
' "$r3" || fail "npm scripts after the update"
out="$(bash "$INIT" --repo "$r3" --no-install)"
! printf '%s\n' "$out" | grep -q '^  updated scripts' || { echo "$out"; fail "the update is not idempotent"; }
# The spec:check that sdd 0.4.7 to 0.5.4 wrote now runs check-specs.mjs, with no bash.
sed 's|"sh ./my-check.sh"|"node scripts/sdd/bash.mjs scripts/sdd/check-specs.sh"|' "$r3/package.json" > "$TMP_ROOT/package.json" && cp "$TMP_ROOT/package.json" "$r3/package.json"
grep -q 'bash.mjs scripts/sdd/check-specs.sh' "$r3/package.json" || fail "test setup: spec:check isn't sdd's old value"
out="$(bash "$INIT" --repo "$r3" --no-install)"
printf '%s\n' "$out" | grep -q '^  updated scripts\["spec:check"\]' || { echo "$out"; fail "sdd's old spec:check not updated"; }
grep -q '"spec:check": "node scripts/sdd/check-specs.mjs"' "$r3/package.json" || { cat "$r3/package.json"; fail "spec:check after the update"; }
# Which bash it picks, by platform, is a unit test: scripts/unit/bash.test.mjs.
# It runs the script with its arguments as they are, and exits with its status.
printf '#!/usr/bin/env bash\nprintf "[%%s]" "$@"\nexit 3\n' > "$TMP_ROOT/args.sh"
got=0
out="$(node "$T/bash.mjs" "$TMP_ROOT/args.sh" a 'b c' '$HOME' '&|<>')" || got=$?
[ "$got" = 3 ] || fail "bash.mjs did not pass on the script's exit status ($got)"
[ "$out" = '[a][b c][$HOME][&|<>]' ] || fail "bash.mjs changed the arguments: $out"
# Never a bash.exe from the repository the script is in, wherever it is run from.
if on_windows; then
    mkdir -p "$r3/tools" && cp "$(cygpath -u "${SYSTEMROOT:-C:/Windows}")/System32/whoami.exe" "$r3/tools/bash.exe"
    # With a git.exe beside it, that bash.exe is tried before the real one.
    cp "$r3/tools/bash.exe" "$r3/tools/git.exe"
    out="$(cd "$TMP_ROOT" && PATH="$r3/tools:$PATH" node "$r3/scripts/sdd/bash.mjs" "$TMP_ROOT/args.sh" own 2>&1)" || true
    [ "$out" = '[own]' ] || { echo "$out"; fail "bash.mjs ran a bash.exe from the repository"; }
fi
expect_exit 2 node "$T/bash.mjs"
expect_exit 127 env SDD_BASH="$TMP_ROOT/no-such-bash" node "$T/bash.mjs" "$TMP_ROOT/args.sh"
grep -q 'cannot run' "$TMP_ROOT/out" || fail "a missing bash not explained"
pass "npm scripts run through bash.mjs: Git Bash on Windows, never WSL's, bash elsewhere; old values updated, the repo's own kept"
