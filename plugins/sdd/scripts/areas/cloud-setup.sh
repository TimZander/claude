#!/usr/bin/env bash
# sdd smoke test, area cloud-setup: cloud-setup.sh: sdd, handoff, ci, craft-pr and deep-review only,
# always exits 0.
# Run it through the runner: bash plugins/sdd/scripts/test_sdd.sh cloud-setup
set -euo pipefail
. "$(dirname "$0")/lib.sh"

# --- cloud-setup.sh: its five plugins only, always exits 0, updates an existing marketplace ---------
CS_PLUGINS="sdd handoff ci craft-pr deep-review"
CS="$SCRIPT_DIR/../cloud-setup.sh"
fake="$TMP_ROOT/fakebin"
mkdir -p "$fake"
cat > "$fake/claude" <<'EOF2'
#!/bin/bash
echo "$*" >> "$FAKE_LOG"
case "$*" in
    "plugin marketplace add "*) [ -z "${FAKE_MARKETPLACE_EXISTS:-}" ] || exit 1 ;;
    "plugin install "*) [ -z "${FAKE_INSTALL_FAILS:-}" ] || exit 1 ;;
    "plugin update "*) [ -z "${FAKE_UPDATE_FAILS:-}" ] || exit 1 ;;
esac
exit 0
EOF2
printf '#!/bin/bash\nexit 0\n' > "$fake/apt-get"
chmod +x "$fake/claude" "$fake/apt-get"
export FAKE_LOG="$TMP_ROOT/fake.log"
cs_run() {
    : > "$FAKE_LOG"
    cs_status=0
    cs_out="$(PATH="$fake:$PATH" CLOUD_SETUP_HOME="$TMP_ROOT/cshome" bash "$CS" 2>&1)" || cs_status=$?
}

cs_run
[ "$cs_status" -eq 0 ] || { echo "$cs_out"; fail "cloud-setup exited $cs_status"; }
grep -qx 'plugin marketplace add TimZander/claude' "$FAKE_LOG" || { cat "$FAKE_LOG"; fail "cloud-setup did not add the marketplace"; }
for p in $CS_PLUGINS; do
    grep -qx "plugin install $p@tzander-skills" "$FAKE_LOG" || { cat "$FAKE_LOG"; fail "cloud-setup did not install $p"; }
    # `plugin install` leaves an installed plugin at its old version, so each is updated too.
    grep -qx "plugin update $p@tzander-skills" "$FAKE_LOG" || { cat "$FAKE_LOG"; fail "cloud-setup did not update $p"; }
done
[ "$(grep -c '^plugin install ' "$FAKE_LOG")" = 5 ] || fail "cloud-setup installed more than $CS_PLUGINS"
[ "$(grep -c '^plugin update ' "$FAKE_LOG")" = 5 ] || fail "cloud-setup updated more than $CS_PLUGINS"
grep -q '=== sdd setup finished' "$TMP_ROOT/cshome/setup-script.log" || fail "cloud-setup wrote no log"
pass "cloud-setup installs sdd, handoff, ci, craft-pr and deep-review and nothing else, updates them, and logs it"
md="$TMP_ROOT/cshome/.claude/CLAUDE.md"
[ -f "$md" ] || fail "cloud-setup wrote no ~/.claude/CLAUDE.md"
grep -q 'sdd-workflow.md' "$md" || fail "CLAUDE.md does not point at the sdd workflow"
grep -q 'Never run `/sdd:init` unasked' "$md" || fail "CLAUDE.md does not say to ask before /sdd:init"
grep -qF "$(cat "$SCRIPT_DIR/optout-line.txt")" "$md" || fail "CLAUDE.md does not name the exact opt-out line"
grep -q 'Neither: ask once, at the first change' "$md" || fail "CLAUDE.md does not limit the ask to once"
grep -q '`/sdd:opt-out`' "$md" || fail "CLAUDE.md does not name /sdd:opt-out"
grep -q 'recording decisions as ADRs' "$md" || fail "CLAUDE.md does not point at the ADR rules"
grep -q '`/handoff`' "$md" || fail "CLAUDE.md does not mention /handoff"
grep -q 'passes 300,000 it runs `/handoff:relay`' "$md" || fail "CLAUDE.md does not carry the 300k relay rule"
grep -q '`/ci:minutes <pr>`' "$md" || fail "CLAUDE.md does not say to count CI minutes"
grep -q 'TimZander/ci-recipes' "$md" || fail "CLAUDE.md does not point at ci-recipes"
grep -q 'never run `/ci:init`' "$md" || fail "CLAUDE.md does not say to ask before /ci:init"
grep -q 'high-risk change.*`/deep-review`' "$md" || fail "CLAUDE.md does not name /deep-review for high-risk changes"
grep -q '`/security-review`' "$md" && fail "CLAUDE.md still names /security-review"
grep -q '`/craft-pr`' "$md" || fail "CLAUDE.md does not say /craft-pr writes the PR"
pass "cloud-setup writes a CLAUDE.md that points at the workflow, honors an opt-out, asks once before /sdd:init, carries the relay and CI-minutes rules, and names /deep-review for high-risk changes and /craft-pr for PRs"

FAKE_MARKETPLACE_EXISTS=1 cs_run
grep -qx 'plugin marketplace update tzander-skills' "$FAKE_LOG" || { cat "$FAKE_LOG"; fail "cloud-setup did not update an existing marketplace"; }
pass "cloud-setup updates a marketplace that is already there"

FAKE_INSTALL_FAILS=1 cs_run
[ "$cs_status" -eq 0 ] || fail "cloud-setup exited $cs_status when the install failed"
printf '%s\n' "$cs_out" | grep -q 'WARNING: the sdd plugin did not install' || fail "failed install not reported"
grep -qx 'plugin install handoff@tzander-skills' "$FAKE_LOG" || fail "a failed sdd install stopped the handoff install"
pass "cloud-setup reports a failed install, still installs the rest, and exits 0"

FAKE_UPDATE_FAILS=1 cs_run
[ "$cs_status" -eq 0 ] || fail "cloud-setup exited $cs_status when an update failed"
printf '%s\n' "$cs_out" | grep -q 'WARNING: the sdd plugin did not update' || fail "failed update not reported"
grep -qx 'plugin update ci@tzander-skills' "$FAKE_LOG" || fail "a failed sdd update stopped the ci update"
pass "cloud-setup reports a failed update, still updates the rest, and exits 0"
