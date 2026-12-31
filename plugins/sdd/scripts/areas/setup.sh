#!/usr/bin/env bash
# sdd smoke test, area setup: scripts/sdd/setup.sh, the install step a person runs (no hook):
# npm ci only when the lock file or the install changed, skills on every run, failures shown,
# status lines, never fails.
# Run it through the runner: bash plugins/sdd/scripts/test_sdd.sh setup
set -euo pipefail
. "$(dirname "$0")/lib.sh"

r6="$(fresh_repo)"
bash "$INIT" --repo "$r6" --no-install >/dev/null
# A lock that pins OpenSpec, with this text in it.
lock() { echo "{\"packages\":{\"node_modules/@fission-ai/openspec\":{\"version\":\"1.0.0\"}},\"x\":\"$1\"}" > "$r6/package-lock.json"; }
lock 0
# Never the settings of whoever runs this.
export XDG_CONFIG_HOME="$TMP_ROOT/xdg"
mkdir -p "$XDG_CONFIG_HOME/openspec"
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
export OPENSPEC_STUB_INIT_LOG="$TMP_ROOT/init.log"
: > "$OPENSPEC_STUB_INIT_LOG"
out="$(ss)"
grep -q '^npm ci' "$NPM_LOG" || fail "setup did not run npm ci on a fresh repo"
if grep '^npm ci' "$NPM_LOG" | grep -vq -- '--ignore-scripts'; then cat "$NPM_LOG"; fail "setup ran npm ci with install scripts"; fi
printf '%s\n' "$out" | grep -q 'installed the pinned OpenSpec CLI' || { echo "$out"; fail "install not reported"; }
grep -qx 'init --tools claude --no-animation' "$OPENSPEC_STUB_INIT_LOG" || { cat "$OPENSPEC_STUB_INIT_LOG"; fail "setup did not generate the agent skills"; }
: > "$NPM_LOG"
out="$(ss)"
[ ! -s "$NPM_LOG" ] || fail "setup ran npm ci with node_modules current"
# The lock's content decides, never file times: a newer lock with the same content is current,
# and a changed lock that looks older than the install is not.
touch "$r6/package-lock.json"
out="$(ss)"
[ ! -s "$NPM_LOG" ] || fail "setup ran npm ci for a lock that was only touched"
lock 1
touch -t 202001010000 "$r6/package-lock.json"
out="$(ss)"
grep -q '^npm ci' "$NPM_LOG" || fail "setup did not rerun npm ci after the lock file changed, with an older time"
pass "setup runs npm ci --ignore-scripts only when the lock file's content changed"

# The skills don't depend on an install being due (issue 328): a failed generation is retried and
# warned about again, and deleted skills come back, with npm ci run only for the install.
gen="$r6/scripts/sdd/setup-agent-skills.mjs"
cp "$gen" "$TMP_ROOT/gen.mjs"
echo 'console.error("no skills today"); process.exit(1)' > "$gen"
lock 2
: > "$NPM_LOG"
for run in first second; do
    out="$(ss)" || fail "setup exited non-zero when the skill generation failed ($run run)"
    printf '%s\n' "$out" | grep -q "warning: generating OpenSpec's agent skills failed" || { echo "$out"; fail "a failed skill generation not reported ($run run)"; }
    printf '%s\n' "$out" | grep -qxF '  | no skills today' || { echo "$out"; fail "the generation's own error not shown ($run run)"; }
    [ "$(grep -c '^npm ci' "$NPM_LOG")" = 1 ] || { cat "$NPM_LOG"; fail "expected one install, in the first run ($run run)"; }
done
cp "$TMP_ROOT/gen.mjs" "$gen"
export OPENSPEC_STUB_INIT_FILES="$TMP_ROOT/init-files.json"
skill="$r6/.claude/skills/openspec-propose/SKILL.md"
: > "$NPM_LOG"
out="$(ss)"
[ -f "$skill" ] || fail "setup did not generate the skills that failed earlier"
rm -r "$r6/.claude/skills"
out="$(ss)"
[ -f "$skill" ] || fail "setup did not bring deleted skills back"
[ ! -s "$NPM_LOG" ] || fail "setup ran npm ci only to generate the skills"
[ -z "$out" ] || { echo "$out"; fail "setup reported something with nothing wrong and nothing installed"; }
# npm is needed only for an install.
rm -r "$r6/.claude/skills"
cat > "$TMP_ROOT/nonpm.env" <<'EOF2'
command() { if [ "$*" = "-v npm" ]; then return 1; fi; builtin command "$@"; }
EOF2
out="$(BASH_ENV="$TMP_ROOT/nonpm.env" ss)"
[ -f "$skill" ] || { echo "$out"; fail "setup needs npm to generate skills from a current install"; }
# A generation that is skipped is said, never silent: the skills may be missing.
rm -r "$r6/.claude/skills"
out="$(CI=true TF_BUILD= PATH="$nfake:$PATH" bash "$r6/scripts/sdd/setup.sh" "$r6")"
printf '%s\n' "$out" | grep -qxF "sdd: warning: OpenSpec's agent skills were not generated: CI is set (CI)" || { echo "$out"; fail "a skipped generation not reported"; }
[ ! -e "$skill" ] || fail "test setup: the skills were generated in CI"
# Nor are skills that the user's own OpenSpec settings leave out: those are kept, with a warning
# that says how to get the rest.
echo '{"profile":"custom","delivery":"commands","workflows":["apply"]}' > "$XDG_CONFIG_HOME/openspec/config.json"
# (OpenSpec's code, loaded for the names, would refuse to with the secret in sight.)
out="$(DB_PASS=secret ss)"
printf '%s\n' "$out" | grep -qF 'sdd: warning: your OpenSpec settings leave out skills and the workflows propose, explore, update, sync, archive: ' || { echo "$out"; fail "a narrowed profile not reported"; }
printf '%s\n' "$out" | grep -qF '`bash scripts/sdd/openspec.sh config profile core`' || { echo "$out"; fail "no remedy for a narrowed profile"; }
echo '{"profile":"custom","delivery":"skills"}' > "$XDG_CONFIG_HOME/openspec/config.json"
out="$(ss)"
printf '%s\n' "$out" | grep -qF 'leave out commands and the workflows propose, explore, apply, update, sync, archive: ' || { echo "$out"; fail "a profile without workflows not reported"; }
echo '{"profile":"custom","workflows":["archive","sync","update","apply","explore","propose","verify"]}' > "$XDG_CONFIG_HOME/openspec/config.json"
out="$(ss)"
[ -z "$out" ] || { echo "$out"; fail "a profile that leaves nothing out was reported"; }
rm "$XDG_CONFIG_HOME/openspec/config.json"
# Nothing is generated from an install that failed.
: > "$OPENSPEC_STUB_INIT_LOG"
: > "$NPM_LOG"
lock 3
out="$(NPM_FAILS=1 ss)"
grep -q '^npm ci' "$NPM_LOG" || fail "test setup: no install was due"
printf '%s\n' "$out" | grep -q 'ignore-scripts --include=dev` failed:' || { echo "$out"; fail "the failed install not reported"; }
[ ! -s "$OPENSPEC_STUB_INIT_LOG" ] || fail "setup generated skills after a failed npm ci"
pass "setup generates the skills on every run, whether or not an install is due, and says so when it can't"

# An install someone else changed is not current, though the lock is: `npm install` on another
# branch keeps files such as the recorded hash, and rewrites npm's record of the install.
out="$(ss)"
: > "$NPM_LOG"
out="$(ss)"
[ ! -s "$NPM_LOG" ] || fail "setup reinstalled with nothing changed"
echo '{"packages":{"node_modules/other":{}}}' > "$r6/node_modules/.package-lock.json"
out="$(ss)"
grep -qx 'npm ci --ignore-scripts --include=dev --no-audit --no-fund' "$NPM_LOG" || { cat "$NPM_LOG"; fail "setup kept an install that another npm command changed"; }
pass "setup reinstalls when something else changed node_modules since its install"

# A lock that doesn't pin OpenSpec: an install wouldn't bring it, so none is run or claimed.
cp "$r6/package-lock.json" "$TMP_ROOT/good-lock.json"
echo '{"packages":{"node_modules/other":{}}}' > "$r6/package-lock.json"
: > "$NPM_LOG"
out="$(ss)"
printf '%s\n' "$out" | grep -qF "sdd: warning: package-lock.json doesn't pin @fission-ai/openspec, so nothing was installed or generated" || { echo "$out"; fail "a lock without OpenSpec not reported"; }
printf '%s\n' "$out" | grep -q 'installed the pinned OpenSpec CLI' && fail "setup says it installed an OpenSpec the lock doesn't hold"
[ ! -s "$NPM_LOG" ] || fail "setup ran npm ci for a lock without OpenSpec"
cp "$TMP_ROOT/good-lock.json" "$r6/package-lock.json"
pass "setup warns about a lock that doesn't pin OpenSpec, and installs nothing from it"

# Without node, one warning says so: the active changes aren't reported as unreadable too.
# Where /usr/bin holds node too, there is no such PATH.
if PATH=/usr/bin:/bin command -v git >/dev/null && ! PATH=/usr/bin:/bin command -v node >/dev/null; then
    out="$(cd "$r6" && PATH=/usr/bin:/bin bash scripts/sdd/setup.sh 2>&1)" || { echo "$out"; fail "setup without node"; }
    without_node="sdd: warning: node not found, so nothing was installed or generated, and the active changes weren't read."
    [ "$(printf '%s\n' "$out" | grep 'warning:')" = "$without_node" ] || { echo "$out"; fail "setup without node: not that one warning"; }
    mv "$r6/package-lock.json" "$TMP_ROOT/kept-lock.json"
    out="$(cd "$r6" && PATH=/usr/bin:/bin bash scripts/sdd/setup.sh 2>&1)" || { echo "$out"; fail "setup without node or a lock"; }
    mv "$TMP_ROOT/kept-lock.json" "$r6/package-lock.json"
    [ "$(printf '%s\n' "$out" | grep 'warning:')" = "$without_node" ] || { echo "$out"; fail "setup without node or a lock: not that one warning"; }
    pass "setup without node says so once"
fi

add_change "$r6" pending-one
printf '\nADR detail: learning\n' >> "$r6/CLAUDE.md"
out="$(ss)"
printf '%s\n' "$out" | grep -q 'active change(s) on this branch: pending-one' || { echo "$out"; fail "active change not reported"; }
printf '%s\n' "$out" | grep -q 'learning mode is on' || { echo "$out"; fail "learning mode not reported"; }
# One it can't read doesn't hide the others.
mkdir -p "$r6/openspec/changes/Bad Name"
echo x > "$r6/openspec/changes/Bad Name/proposal.md"
out="$(ss)"
printf '%s\n' "$out" | grep -qx 'sdd: active change(s) on this branch: pending-one\.' || { echo "$out"; fail "the change beside an invalid name not reported"; }
printf '%s\n' "$out" | grep -q '^sdd: warning: not every active change could be read' || { echo "$out"; fail "an invalid change name not warned about"; }
printf '%s\n' "$out" | grep -qx '  | sdd-archive: not a valid change name: Bad Name' || { echo "$out"; fail "the invalid change name not given as the reason"; }
printf '%s\n' "$out" | grep -qx '  | pending-one' && { echo "$out"; fail "a change quoted as part of the error"; }
rm -r "$r6/openspec/changes/Bad Name"
rm "$r6/.claude/sdd-workflow.md"
out="$(ss)"
printf '%s\n' "$out" | grep -q "isn't set up for spec-driven development; ask the owner" || { echo "$out"; fail "unset-up repo not reported"; }
pass "setup reports active changes, learning mode, and a repo without sdd"
