#!/usr/bin/env bash
# sdd smoke test, area init: sdd-init: a fresh repo, idempotent, an earlier opt-out removed, the repo's own values kept.
# Run it through the runner: bash plugins/sdd/scripts/test_sdd.sh init
set -euo pipefail
. "$(dirname "$0")/lib.sh"

# --- sdd-init: fresh repo -----------------------------------------------------
r="$(fresh_repo)"
out="$(bash "$INIT" --repo "$r" --no-install)"
[ "$(printf '%s\n' "$out" | tail -n 1)" = "sdd-init: done, 1 warnings" ] || { echo "$out"; fail "init did not finish cleanly"; }
printf '%s\n' "$out" | grep -q 'warning: no package-lock.json' || fail "no warning about the missing lock file"
pass "init warns that CI needs a lock file"
echo '{}' > "$r/package-lock.json"
for f in scripts/sdd/openspec.sh scripts/sdd/sdd-archive.sh scripts/sdd/check-specs.sh \
         scripts/sdd/session-start.sh scripts/sdd/setup-agent-skills.mjs scripts/sdd/bash.mjs .claude/sdd-workflow.md .github/workflows/sdd-checks.yml \
         scripts/sdd/sdd-github.mjs scripts/sdd/sdd-azure.mjs scripts/sdd/sdd-azure-pr.sh \
         .claude/sdd-version openspec/conventions.md docs/decisions/README.md CLAUDE.md package.json; do
    [ -f "$r/$f" ] || fail "init did not create $f"
done
# A repository with no remote is set up for GitHub, the default, and records no host.
printf '%s\n' "$out" | sed -n 1p | grep -q '(host: github, from the default)$' || fail "a repo with no remote isn't GitHub by default"
[ ! -e "$r/.azure-pipelines" ] || fail "a GitHub repo got the Azure Pipelines template"
grep -q '"sdd"' "$r/package.json" && fail "a GitHub repo got an sdd setting"
[ -x "$r/scripts/sdd/openspec.sh" ] || fail "scripts are not executable"
grep -qxF '@.claude/sdd-workflow.md' "$r/CLAUDE.md" || fail "CLAUDE.md lacks the import"
grep -qxF '.claude/skills/openspec-*/' "$r/.gitignore" || fail ".gitignore lacks generated skills"
node -e '
  const p = require(process.argv[1] + "/package.json"), s = require(process.argv[1] + "/.claude/settings.json")
  if (p.devDependencies["@fission-ai/openspec"] !== "1.14.1") throw "pin"
  if ("prepare" in p.scripts) throw "init wrote a prepare script: a plain npm install would run OpenSpec"
  if (p.engines.node !== "^20.19.0 || ^22.13.0 || >=23.5.0") throw "engines.node"
  if (p.overrides["cross-spawn"] !== "^7.1.1") throw "overrides cross-spawn"
  if (p.scripts.openspec !== "node scripts/sdd/bash.mjs scripts/sdd/openspec.sh") throw "openspec"
  if (p.scripts["spec:validate"] !== "node scripts/sdd/bash.mjs scripts/sdd/openspec.sh validate --all --strict") throw "spec:validate"
  if (p.scripts["spec:check"] !== "node scripts/sdd/bash.mjs scripts/sdd/check-specs.sh") throw "spec:check"
  if (s.env.OPENSPEC_TELEMETRY !== "0") throw "telemetry"
  if (s.enabledPlugins["sdd@tzander-skills"] !== true) throw "enabled"
  if (s.extraKnownMarketplaces["tzander-skills"].source.repo !== "TimZander/claude") throw "marketplace"
  if (s.hooks !== undefined) throw "init wrote hooks into the repo: the plugin carries its own"
' "$r" || fail "package.json or settings.json content"
# The workflow doc has GitHub's sections only, and no markers.
wf="$r/.claude/sdd-workflow.md"
grep -qF '**On GitHub, read check verdicts from the job log.**' "$wf" || fail "a GitHub repo's workflow doc lacks the GitHub rules"
grep -qF '**A prototype comes before the change, never inside it.**' "$wf" || fail "a GitHub repo's workflow doc lacks the prototype rule"
grep -qF '**On Azure DevOps (' "$wf" && fail "a GitHub repo's workflow doc has the Azure DevOps rule"
grep -qE '^<!-- sdd:(host|end)' "$wf" && fail "the workflow doc kept its host markers"
grep -qF 'still apply' "$wf" || fail "the workflow doc lost the archive rule"
pass "init sets up a fresh repo"

# --- sdd-init: idempotent ---------------------------------------------------------
out="$(bash "$INIT" --repo "$r" --no-install)"
if printf '%s\n' "$out" | grep -Eq '^  (added|updated|set) '; then echo "$out"; fail "second run changed files"; fi
[ "$(grep -c 'sdd-workflow.md' "$r/CLAUDE.md")" = 1 ] || fail "import line duplicated"

pass "init is idempotent"

# --- sdd-init: removes an earlier opt-out ------------------------------------------
optline="$(cat "$SCRIPT_DIR/optout-line.txt")"
ro="$(fresh_repo)"
printf '# Mine\n\nKeep this.\n\n%s\n\nThe docs tree doesn'"'"'t use spec-driven development (sdd).\n\n%s\r\n' "$optline" "$optline" > "$ro/CLAUDE.md"
out="$(bash "$INIT" --repo "$ro" --no-install)" || { echo "$out"; fail "init on an opted-out repo"; }
printf '%s\n' "$out" | grep -q "removed the sdd opt-out from CLAUDE.md" || { echo "$out"; fail "init did not report removing the opt-out"; }
grep -qxF "$optline" "$ro/CLAUDE.md" && fail "init left the opt-out line"
[ "$(sed -n 1,6p "$ro/CLAUDE.md")" = "$(printf "# Mine\n\nKeep this.\n\nThe docs tree doesn't use spec-driven development (sdd).\n")" ] \
    || { cat -A "$ro/CLAUDE.md"; fail "init removed more than the exact opt-out line, or left a stray blank line"; }
[ "$(sed -n 7p "$ro/CLAUDE.md")" = "## Spec-driven workflow" ] || { cat -A "$ro/CLAUDE.md"; fail "init left a stray blank line where the opt-out ended the file"; }
grep -qxF '@.claude/sdd-workflow.md' "$ro/CLAUDE.md" || fail "init on an opted-out repo did not add the import"

# A CLAUDE.md that was only the opt-out gets the full template.
rt="$(fresh_repo)"
bash "$SCRIPT_DIR/sdd-optout.sh" --repo "$rt" >/dev/null
bash "$INIT" --repo "$rt" --no-install >/dev/null
grep -q '^## Project' "$rt/CLAUDE.md" || { cat "$rt/CLAUDE.md"; fail "init did not give an opt-out-only CLAUDE.md the template"; }
# CRLF: blank lines are "\r", and the cleanup still drops the one the line leaves at the end.
rc="$(fresh_repo)"
printf '# Mine\r\n\r\nKeep.\r\n\r\n%s\r\n' "$optline" > "$rc/CLAUDE.md"
bash "$INIT" --repo "$rc" --no-install >/dev/null
[ "$(sed -n 4p "$rc/CLAUDE.md")" = "" ] && [ "$(sed -n 5p "$rc/CLAUDE.md")" = "## Spec-driven workflow" ] \
    || { cat -A "$rc/CLAUDE.md"; fail "init left a stray CRLF blank line"; }
# A quoted copy inside a fenced block is the repository's own text, not an opt-out.
rf="$(fresh_repo)"
printf '# Mine\n\n```\n%s\n```\n' "$optline" > "$rf/CLAUDE.md"
bash "$INIT" --repo "$rf" --no-install >/dev/null
grep -qxF "$optline" "$rf/CLAUDE.md" || fail "init removed a quoted opt-out inside a code fence"
pass "init removes exactly the opt-out line, CRLF or not, keeps fenced quotes, and templates an opt-out-only CLAUDE.md"

# --- sdd-init: keeps the repo's own values, restores owned files -------------------
r2="$(fresh_repo)"
echo '{"name":"x","scripts":{"prepare":"node other.mjs"},"devDependencies":{"@fission-ai/openspec":"1.14.0"}}' > "$r2/package.json"
printf '# Mine\n\nUse /opsx:propose.\n' > "$r2/CLAUDE.md"
mkdir -p "$r2/openspec" && echo mine > "$r2/openspec/conventions.md"
mkdir -p "$r2/.claude" && echo '{"hooks":{"SessionStart":[{"hooks":[{"type":"command","command":"echo mine"}]}]}}' > "$r2/.claude/settings.json"
out="$(bash "$INIT" --repo "$r2" --no-install)"
[ "$(printf '%s\n' "$out" | tail -n 1)" = 'sdd-init: done, 4 warnings' ] || { echo "$out"; fail "expected 4 warnings"; }
printf '%s\n' "$out" | grep -q 'from 1.14.1, `validate --strict` fails any requirement whose text is over 500 characters' \
    || { echo "$out"; fail "no warning about 1.14.1's requirement-length rule"; }
grep -q '"node other.mjs"' "$r2/package.json" || fail "overwrote the repo's prepare script"
printf '%s\n' "$out" | grep -q 'prepare' && { echo "$out"; fail "the repo's own prepare script was reported"; }
grep -q '"1.14.0"' "$r2/package.json" || fail "overwrote the repo's OpenSpec pin"
[ "$(cat "$r2/openspec/conventions.md")" = mine ] || fail "overwrote repo-owned conventions"
head -n 1 "$r2/CLAUDE.md" | grep -q '# Mine' || fail "rewrote CLAUDE.md"
grep -q '"echo mine"' "$r2/.claude/settings.json" || fail "dropped the repo's own SessionStart hook"
grep -q 'session-start.sh' "$r2/.claude/settings.json" && fail "init added a hook that runs the checkout's session-start.sh"
echo tampered > "$r2/.claude/sdd-workflow.md"
out="$(bash "$INIT" --repo "$r2" --no-install)"
printf '%s\n' "$out" | grep -q 'updated .claude/sdd-workflow.md' || fail "owned file not restored"
pass "init keeps repo values and restores plugin files"

# --- sdd-init: removes the pre-0.5.0 SessionStart hook, keeps the repo's own -----------
old='bash \"$CLAUDE_PROJECT_DIR/scripts/sdd/session-start.sh\"'
r3="$(fresh_repo)"
mkdir -p "$r3/.claude"
cat > "$r3/.claude/settings.json" <<JSON
{"hooks":{"SessionStart":[{"hooks":[{"type":"command","command":"echo mine"},{"type":"command","command":"$old"}]},
 {"matcher":"startup","hooks":[{"type":"command","command":"$old"}]}],
 "Stop":[{"hooks":[{"type":"command","command":"echo stop"}]}]}}
JSON
out="$(bash "$INIT" --repo "$r3" --no-install)"
printf '%s\n' "$out" | grep -q '^  removed hooks.SessionStart (scripts/sdd/session-start.sh)' || { echo "$out"; fail "init did not report removing the old hook"; }
node -e '
  const s = require(process.argv[1] + "/.claude/settings.json")
  const want = { SessionStart: [{ hooks: [{ type: "command", command: "echo mine" }] }], Stop: [{ hooks: [{ type: "command", command: "echo stop" }] }] }
  if (JSON.stringify(s.hooks) !== JSON.stringify(want)) throw JSON.stringify(s.hooks)
' "$r3" || fail "init removed more or less than the old hook"
out="$(bash "$INIT" --repo "$r3" --no-install)"
if printf '%s\n' "$out" | grep -q 'removed hooks'; then echo "$out"; fail "second run removed something again"; fi
# Only the old hook: its group, SessionStart and hooks all go; other settings stay.
r4="$(fresh_repo)"
mkdir -p "$r4/.claude"
printf '{"env":{"X":"1"},"hooks":{"SessionStart":[{"hooks":[{"type":"command","command":"%s"}]}]}}\n' "$old" > "$r4/.claude/settings.json"
bash "$INIT" --repo "$r4" --no-install >/dev/null
node -e '
  const s = require(process.argv[1] + "/.claude/settings.json")
  if ("hooks" in s) throw "hooks left: " + JSON.stringify(s.hooks)
  if (s.env.X !== "1") throw "env lost"
' "$r4" || fail "init left an empty hooks object, or dropped other settings"
pass "init removes the pre-0.5.0 SessionStart hook, keeps the repo's own hooks and drops what it empties"

# A repository's own command that runs the script (a compound, a wrapper) is kept, with a
# warning; a matcher group keeps its matcher when only sdd's hook leaves it.
r5="$(fresh_repo)"
mkdir -p "$r5/.claude"
cat > "$r5/.claude/settings.json" <<JSON
{"hooks":{"SessionStart":[{"matcher":"startup","hooks":[{"type":"command","command":"$old"},{"type":"command","command":"bash scripts/sdd/session-start.sh && ./my-setup.sh"}]}]}}
JSON
out="$(bash "$INIT" --repo "$r5" --no-install)"
printf '%s\n' "$out" | grep -q '^  removed hooks.SessionStart' || { echo "$out"; fail "sdd's own hook next to a compound one not removed"; }
printf '%s\n' "$out" | grep -qF "warning: hooks.SessionStart command \"bash scripts/sdd/session-start.sh && ./my-setup.sh\" runs the checkout's scripts/sdd/session-start.sh, kept" \
    || { echo "$out"; fail "a repo's own command that runs session-start.sh not warned about"; }
node -e '
  const s = require(process.argv[1] + "/.claude/settings.json")
  const want = [{ matcher: "startup", hooks: [{ type: "command", command: "bash scripts/sdd/session-start.sh && ./my-setup.sh" }] }]
  if (JSON.stringify(s.hooks.SessionStart) !== JSON.stringify(want)) throw JSON.stringify(s.hooks)
' "$r5" || fail "init removed a repo's own command, or dropped a matcher"
# Shapes it doesn't own are left alone.
r6="$(fresh_repo)"
mkdir -p "$r6/.claude"
echo '{"hooks":{"SessionStart":{"not":"an array"}}}' > "$r6/.claude/settings.json"
out="$(bash "$INIT" --repo "$r6" --no-install)" || { echo "$out"; fail "init failed on an unusual hooks shape"; }
grep -q '"not": "an array"' "$r6/.claude/settings.json" || fail "init changed a hooks shape it doesn't own"
pass "init keeps a repo's own session-start command with a warning, keeps matchers, and leaves unusual shapes alone"

# --- sdd-init: removes the prepare script sdd wrote before 0.5.1; engines.node -----------
# Only the exact value is removed; a repository's own value that runs the skill setup is kept,
# with a warning; any other is left alone. engines.node is added, or kept with a warning.
rp5="$(fresh_repo)"
echo '{"name":"x","scripts":{"prepare":"node scripts/sdd/setup-agent-skills.mjs"}}' > "$rp5/package.json"
out="$(bash "$INIT" --repo "$rp5" --no-install)"
printf '%s\n' "$out" | grep -qF '  removed scripts.prepare (node scripts/sdd/setup-agent-skills.mjs)' || { echo "$out"; fail "sdd's old prepare script not removed"; }
node -e 'const p = require(process.argv[1] + "/package.json"); if ("prepare" in p.scripts) throw "prepare kept"' "$rp5" || fail "prepare still in package.json"
out="$(bash "$INIT" --repo "$rp5" --no-install)"
printf '%s\n' "$out" | grep -q 'prepare' && { echo "$out"; fail "the removal is not idempotent"; }
echo '{"name":"x","scripts":{"prepare":"husky && node scripts/sdd/setup-agent-skills.mjs"},"engines":{"node":">=18"}}' > "$rp5/package.json"
out="$(bash "$INIT" --repo "$rp5" --no-install)"
printf '%s\n' "$out" | grep -qF 'warning: scripts.prepare is "husky && node scripts/sdd/setup-agent-skills.mjs", kept (it runs setup-agent-skills.mjs' || { echo "$out"; fail "a repo prepare that runs the skill setup not warned about"; }
printf '%s\n' "$out" | grep -qF 'warning: engines.node is ">=18", kept (sdd expects "^20.19.0 || ^22.13.0 || >=23.5.0"' || { echo "$out"; fail "a different engines.node not warned about"; }
node -e '
  const p = require(process.argv[1] + "/package.json")
  if (p.scripts.prepare !== "husky && node scripts/sdd/setup-agent-skills.mjs") throw "prepare"
  if (p.engines.node !== ">=18") throw "engines"
' "$rp5" || fail "the repo's own prepare or engines.node changed"
pass "init removes only the prepare script sdd wrote, warns about one that runs the skill setup, and adds engines.node"

# --- sdd-init: overrides cross-spawn to ^7.1.1; a lock with an affected one is flagged -------
rx="$(fresh_repo)"
echo '{"name":"x","overrides":{"cross-spawn":"7.0.6"}}' > "$rx/package.json"
out="$(bash "$INIT" --repo "$rx" --no-install)"
printf '%s\n' "$out" | grep -qF 'warning: overrides["cross-spawn"] is "7.0.6", kept (sdd expects "^7.1.1"' || { echo "$out"; fail "a repo's own cross-spawn override not warned about"; }
grep -q '"7.0.6"' "$rx/package.json" || fail "the repo's own cross-spawn override changed"
echo '{"name":"x"}' > "$rx/package.json"
for v in 7.0.6 7.1.0; do
    printf '{"lockfileVersion":3,"packages":{"node_modules/cross-spawn":{"version":"%s"}}}\n' "$v" > "$rx/package-lock.json"
    out="$(bash "$INIT" --repo "$rx" --no-install)"
    printf '%s\n' "$out" | grep -qF "warning: package-lock.json has cross-spawn $v, which overrides[\"cross-spawn\"] (^7.1.1) replaces: regenerate the lock" \
        || { echo "$out"; fail "a lock with cross-spawn $v not flagged"; }
done
for v in 7.1.1 7.1.2; do
    printf '{"lockfileVersion":3,"packages":{"node_modules/cross-spawn":{"version":"%s"}}}\n' "$v" > "$rx/package-lock.json"
    out="$(bash "$INIT" --repo "$rx" --no-install)"
    printf '%s\n' "$out" | grep -q 'cross-spawn' && { echo "$out"; fail "a lock with cross-spawn $v flagged"; }
done
pass "init overrides cross-spawn to ^7.1.1, keeps a repo's own override with a warning, and flags a lock with an affected cross-spawn"

