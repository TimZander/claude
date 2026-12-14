#!/usr/bin/env bash
# sdd smoke test, area session-start: scripts/sdd/session-start.sh, the install step a person runs
# (no longer a hook): npm ci only when stale, status lines, never fails.
# Run it through the runner: bash plugins/sdd/scripts/test_sdd.sh session-start
set -euo pipefail
. "$(dirname "$0")/lib.sh"

# --- session-start.sh: npm ci only when stale, status lines, never fails ---------------
r6="$(fresh_repo)"
bash "$INIT" --repo "$r6" --no-install >/dev/null
echo '{}' > "$r6/package-lock.json"
# Older than any install below: bash 3.2 compares -nt in whole seconds on macOS.
touch -t 202001010000 "$r6/package-lock.json"
nfake="$TMP_ROOT/npmbin"
mkdir -p "$nfake"
cat > "$nfake/npm" <<'EOF2'
#!/bin/bash
echo "npm $*" >> "$NPM_LOG"
[ -z "${NPM_FAILS:-}" ] || exit 1
mkdir -p node_modules && touch node_modules/.package-lock.json
EOF2
chmod +x "$nfake/npm"
export NPM_LOG="$TMP_ROOT/npm.log"
# CI= TF_BUILD= : these tests run in CI, where setup-agent-skills.mjs skips on purpose.
ss() { CI= TF_BUILD= PATH="$nfake:$PATH" bash "$r6/scripts/sdd/session-start.sh" "$r6"; }

: > "$NPM_LOG"
out="$(NPM_FAILS=1 ss)" || fail "session-start exited non-zero when npm failed"
printf '%s\n' "$out" | grep -qF 'warning: `npm ci --ignore-scripts --include=dev` failed; a person runs it in this checkout to see why.' || { echo "$out"; fail "npm failure not reported"; }
install_stub "$r6"
export STUB_INIT_LOG="$TMP_ROOT/init.log"
: > "$STUB_INIT_LOG"
out="$(ss)"
grep -q '^npm ci' "$NPM_LOG" || fail "session-start did not run npm ci on a fresh repo"
if grep '^npm ci' "$NPM_LOG" | grep -vq -- '--ignore-scripts'; then cat "$NPM_LOG"; fail "session-start ran npm ci with install scripts"; fi
printf '%s\n' "$out" | grep -q 'installed the pinned OpenSpec CLI' || { echo "$out"; fail "install not reported"; }
grep -qx 'init --tools claude --no-animation' "$STUB_INIT_LOG" || { cat "$STUB_INIT_LOG"; fail "session-start did not generate the agent skills"; }
: > "$NPM_LOG"
out="$(ss)"
[ ! -s "$NPM_LOG" ] || fail "session-start ran npm ci with node_modules current"
sleep 1; touch "$r6/package-lock.json"
out="$(ss)"
grep -q '^npm ci' "$NPM_LOG" || fail "session-start did not rerun npm ci after the lock file changed"
pass "session-start runs npm ci --ignore-scripts only when node_modules is stale, then generates skills, and never fails"

add_change "$r6" pending-one
printf '\nADR detail: learning\n' >> "$r6/CLAUDE.md"
out="$(ss)"
printf '%s\n' "$out" | grep -q 'active change(s) on this branch: pending-one' || { echo "$out"; fail "active change not reported"; }
printf '%s\n' "$out" | grep -q 'learning mode is on' || { echo "$out"; fail "learning mode not reported"; }
rm "$r6/.claude/sdd-workflow.md"
out="$(ss)"
printf '%s\n' "$out" | grep -q "isn't set up for spec-driven development; ask the owner" || { echo "$out"; fail "unset-up repo not reported"; }
pass "session-start reports active changes, learning mode, and a repo without sdd"
