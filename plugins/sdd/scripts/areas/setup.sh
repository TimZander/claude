#!/usr/bin/env bash
# sdd smoke test, area setup: scripts/sdd/setup.sh, the install step a person runs (no hook):
# npm ci only when the lock file changed, failures shown, status lines, never fails.
# Run it through the runner: bash plugins/sdd/scripts/test_sdd.sh setup
set -euo pipefail
. "$(dirname "$0")/lib.sh"

r6="$(fresh_repo)"
bash "$INIT" --repo "$r6" --no-install >/dev/null
echo '{}' > "$r6/package-lock.json"
nfake="$TMP_ROOT/npmbin"
mkdir -p "$nfake"
cat > "$nfake/npm" <<'EOF2'
#!/bin/bash
echo "npm $*" >> "$NPM_LOG"
if [ -n "${NPM_FAILS:-}" ]; then
    echo "npm ERR! code EUSAGE" >&2
    echo "npm ERR! the lock file is out of sync" >&2
    exit 1
fi
mkdir -p node_modules && touch node_modules/.package-lock.json
EOF2
chmod +x "$nfake/npm"
export NPM_LOG="$TMP_ROOT/npm.log"
# CI= TF_BUILD= : these tests run in CI, where setup-agent-skills.mjs skips on purpose.
ss() { CI= TF_BUILD= PATH="$nfake:$PATH" bash "$r6/scripts/sdd/setup.sh" "$r6"; }

# A failed npm ci is shown, quoted, never swallowed; the script still exits 0.
: > "$NPM_LOG"
out="$(NPM_FAILS=1 ss)" || fail "setup exited non-zero when npm failed"
printf '%s\n' "$out" | grep -qxF 'sdd: warning: `npm ci --ignore-scripts --include=dev` failed:' || { echo "$out"; fail "npm failure not reported"; }
printf '%s\n' "$out" | grep -qxF '  | npm ERR! the lock file is out of sync' || { echo "$out"; fail "npm's own error not shown"; }
[ ! -f "$r6/node_modules/.sdd-lock-sha256" ] || fail "a failed install recorded the lock's hash"
pass "setup shows a failed npm ci's output, quoted, and never fails"

install_stub "$r6"
export STUB_INIT_LOG="$TMP_ROOT/init.log"
: > "$STUB_INIT_LOG"
out="$(ss)"
grep -q '^npm ci' "$NPM_LOG" || fail "setup did not run npm ci on a fresh repo"
if grep '^npm ci' "$NPM_LOG" | grep -vq -- '--ignore-scripts'; then cat "$NPM_LOG"; fail "setup ran npm ci with install scripts"; fi
printf '%s\n' "$out" | grep -q 'installed the pinned OpenSpec CLI' || { echo "$out"; fail "install not reported"; }
grep -qx 'init --tools claude --no-animation' "$STUB_INIT_LOG" || { cat "$STUB_INIT_LOG"; fail "setup did not generate the agent skills"; }
: > "$NPM_LOG"
out="$(ss)"
[ ! -s "$NPM_LOG" ] || fail "setup ran npm ci with node_modules current"
# The lock's content decides, never file times: a newer lock with the same content is current,
# and a changed lock that looks older than the install is not.
touch "$r6/package-lock.json"
out="$(ss)"
[ ! -s "$NPM_LOG" ] || fail "setup ran npm ci for a lock that was only touched"
echo '{"lockfileVersion":3}' > "$r6/package-lock.json"
touch -t 202001010000 "$r6/package-lock.json"
out="$(ss)"
grep -q '^npm ci' "$NPM_LOG" || fail "setup did not rerun npm ci after the lock file changed, with an older time"
pass "setup runs npm ci --ignore-scripts only when the lock file's content changed, then generates skills"

# The skills don't depend on an install being due (issue 328): a failed generation is retried and
# warned about again, and deleted skills come back, with npm ci run only for the install.
gen="$r6/scripts/sdd/setup-agent-skills.mjs"
cp "$gen" "$TMP_ROOT/gen.mjs"
echo 'console.error("no skills today"); process.exit(1)' > "$gen"
echo '{"lockfileVersion":3,"x":1}' > "$r6/package-lock.json"
for run in first second; do
    : > "$NPM_LOG"
    out="$(ss)" || fail "setup exited non-zero when the skill generation failed ($run run)"
    printf '%s\n' "$out" | grep -q "warning: generating OpenSpec's agent skills failed" || { echo "$out"; fail "a failed skill generation not reported ($run run)"; }
    printf '%s\n' "$out" | grep -qxF '  | no skills today' || { echo "$out"; fail "the generation's own error not shown ($run run)"; }
done
[ ! -s "$NPM_LOG" ] || fail "setup reinstalled because the skills failed"
cp "$TMP_ROOT/gen.mjs" "$gen"
: > "$STUB_INIT_LOG"
out="$(ss)"
[ ! -s "$NPM_LOG" ] || fail "setup ran npm ci only to generate the skills"
grep -qx 'init --tools claude --no-animation' "$STUB_INIT_LOG" || fail "setup did not generate missing skills with node_modules current"
[ -z "$out" ] || { echo "$out"; fail "setup reported something with nothing wrong and nothing installed"; }
# Nothing is generated from an install that failed.
: > "$STUB_INIT_LOG"
echo '{"lockfileVersion":3,"x":2}' > "$r6/package-lock.json"
out="$(NPM_FAILS=1 ss)"
[ ! -s "$STUB_INIT_LOG" ] || fail "setup generated skills after a failed npm ci"
pass "setup generates the skills on every run, and warns each time that fails"

# No private temporary file, no log: never one with a guessable name.
mfake="$TMP_ROOT/mktempbin"
mkdir -p "$mfake" "$TMP_ROOT/shared"
printf '#!/bin/bash\nexit 1\n' > "$mfake/mktemp"
chmod +x "$mfake/mktemp"
: > "$NPM_LOG"
out="$(CI= TF_BUILD= TMPDIR="$TMP_ROOT/shared" PATH="$mfake:$nfake:$PATH" bash -c 'mkdir -p "$TMPDIR"; ln -s "$TMPDIR/victim" "$TMPDIR/sdd-setup.$$" 2>/dev/null; exec bash "$0" "$1"' "$r6/scripts/sdd/setup.sh" "$r6")" || fail "setup exited non-zero without mktemp"
printf '%s\n' "$out" | grep -q 'warning: cannot make a temporary file' || { echo "$out"; fail "a failing mktemp not reported"; }
[ ! -s "$NPM_LOG" ] || fail "setup installed without a log file"
[ ! -e "$TMP_ROOT/shared/victim" ] || fail "setup wrote through a guessable log name"
pass "setup stops the install, with a warning, when it can't make a temporary file"

add_change "$r6" pending-one
printf '\nADR detail: learning\n' >> "$r6/CLAUDE.md"
out="$(ss)"
printf '%s\n' "$out" | grep -q 'active change(s) on this branch: pending-one' || { echo "$out"; fail "active change not reported"; }
printf '%s\n' "$out" | grep -q 'learning mode is on' || { echo "$out"; fail "learning mode not reported"; }
rm "$r6/.claude/sdd-workflow.md"
out="$(ss)"
printf '%s\n' "$out" | grep -q "isn't set up for spec-driven development; ask the owner" || { echo "$out"; fail "unset-up repo not reported"; }
pass "setup reports active changes, learning mode, and a repo without sdd"
