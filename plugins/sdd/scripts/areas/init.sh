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
for f in scripts/sdd/openspec.sh scripts/sdd/sdd-archive.sh scripts/sdd/sdd-archive.mjs scripts/sdd/check-specs.sh scripts/sdd/check-specs.mjs \
         scripts/sdd/setup.sh scripts/sdd/setup-agent-skills.mjs scripts/sdd/bash.mjs .claude/sdd-workflow.md .github/workflows/sdd-checks.yml \
         scripts/sdd/sdd-github.mjs scripts/sdd/sdd-verdict.sh scripts/sdd/sdd-azure.mjs scripts/sdd/sdd-azure-pr.sh scripts/sdd/sdd-azure-pr.mjs \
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
  if (p.engines.node !== "^22.13.0 || >=23.5.0") throw "engines.node"
  if (p.overrides["@fission-ai/openspec"]["cross-spawn"] !== "^7.1.1" || "cross-spawn" in p.overrides) throw "overrides cross-spawn"
  if (p.scripts.openspec !== "node scripts/sdd/bash.mjs scripts/sdd/openspec.sh") throw "openspec"
  if (p.scripts["spec:validate"] !== "node scripts/sdd/bash.mjs scripts/sdd/openspec.sh validate --all --strict") throw "spec:validate"
  if (p.scripts["spec:check"] !== "node scripts/sdd/check-specs.mjs") throw "spec:check"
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
# Only the exact value is removed; a repository's own install script that runs the skill setup
# is kept, with a warning; any other is left alone. engines.node is added, or kept with a warning.
rp5="$(fresh_repo)"
echo '{"name":"x","scripts":{"prepare":"node scripts/sdd/setup-agent-skills.mjs"}}' > "$rp5/package.json"
out="$(bash "$INIT" --repo "$rp5" --no-install)"
printf '%s\n' "$out" | grep -qF '  removed scripts.prepare (node scripts/sdd/setup-agent-skills.mjs)' || { echo "$out"; fail "sdd's old prepare script not removed"; }
node -e 'const p = require(process.argv[1] + "/package.json"); if ("prepare" in p.scripts) throw "prepare kept"' "$rp5" || fail "prepare still in package.json"
out="$(bash "$INIT" --repo "$rp5" --no-install)"
printf '%s\n' "$out" | grep -q 'prepare' && { echo "$out"; fail "the removal is not idempotent"; }
printf '%s\n' "$out" | grep -Eq '^  (added|updated|removed) ' && { echo "$out"; fail "the second run after the prepare removal changed something"; }
echo '{"name":"x","scripts":{"prepare":"husky && node scripts/sdd/setup-agent-skills.mjs"},"engines":{"node":">=18"}}' > "$rp5/package.json"
out="$(bash "$INIT" --repo "$rp5" --no-install)"
printf '%s\n' "$out" | grep -qF 'warning: scripts.prepare is "husky && node scripts/sdd/setup-agent-skills.mjs", kept (it runs setup-agent-skills.mjs' || { echo "$out"; fail "a repo prepare that runs the skill setup not warned about"; }
printf '%s\n' "$out" | grep -qF 'warning: engines.node is ">=18", kept (sdd expects "^22.13.0 || >=23.5.0"' || { echo "$out"; fail "a different engines.node not warned about"; }
node -e '
  const p = require(process.argv[1] + "/package.json")
  if (p.scripts.prepare !== "husky && node scripts/sdd/setup-agent-skills.mjs") throw "prepare"
  if (p.engines.node !== ">=18") throw "engines"
' "$rp5" || fail "the repo's own prepare or engines.node changed"
# The range sdd wrote before 0.5.13 is updated, once.
echo '{"name":"x","engines":{"node":"^20.19.0 || ^22.13.0 || >=23.5.0","npm":">=10"}}' > "$rp5/package.json"
out="$(bash "$INIT" --repo "$rp5" --no-install)"
printf '%s\n' "$out" | grep -qxF "  updated engines.node to ^22.13.0 || >=23.5.0 (drops Node 20, which sdd's scripts refuse on Windows)" || { echo "$out"; fail "sdd's old engines.node not updated"; }
printf '%s\n' "$out" | grep -q 'warning: engines.node' && { echo "$out"; fail "sdd's old engines.node warned about"; }
node -e 'const e = require(process.argv[1] + "/package.json").engines; if (e.node !== "^22.13.0 || >=23.5.0" || e.npm !== ">=10") throw JSON.stringify(e)' "$rp5" || fail "engines after the update"
cp "$rp5/package.json" "$TMP_ROOT/updated.json"
out="$(bash "$INIT" --repo "$rp5" --no-install)" || fail "the run after the engines.node update failed"
printf '%s\n' "$out" | grep -q 'engines.node' && { echo "$out"; fail "engines.node updated twice"; }
cmp -s "$TMP_ROOT/updated.json" "$rp5/package.json" || fail "the run after the engines.node update changed package.json"
# A range of the repository's own that only looks like sdd's old one is kept, with a warning.
own='^20.19.0 || ^22.13.0 || >=23.5.0 || ^18.20.0'
printf '{"name":"x","engines":{"node":"%s"}}\n' "$own" > "$rp5/package.json"
out="$(bash "$INIT" --repo "$rp5" --no-install)"
printf '%s\n' "$out" | grep -qF "warning: engines.node is \"$own\", kept (sdd expects \"^22.13.0 || >=23.5.0\"; OpenSpec's dependencies also support" || { echo "$out"; fail "a range like sdd's old one not warned about"; }
[ "$(node -p 'require(process.argv[1]).engines.node' "$(node_path "$rp5")/package.json")" = "$own" ] || fail "a range like sdd's old one changed"
# Other install scripts that run it, and a ./ path, are warned about too; a value that only
# looks similar, or isn't a string, is left alone and not reported.
echo '{"name":"x","scripts":{"prepare":"node ./scripts/sdd/setup-agent-skills.mjs","postinstall":"node scripts/sdd/setup-agent-skills.mjs","preinstall":"./my-setup-agent-skills.sh"}}' > "$rp5/package.json"
out="$(bash "$INIT" --repo "$rp5" --no-install)"
printf '%s\n' "$out" | grep -qF 'warning: scripts.prepare is "node ./scripts/sdd/setup-agent-skills.mjs", kept' || { echo "$out"; fail "a ./ prepare not warned about"; }
printf '%s\n' "$out" | grep -qF 'warning: scripts.postinstall is "node scripts/sdd/setup-agent-skills.mjs", kept' || { echo "$out"; fail "a postinstall that runs the skill setup not warned about"; }
printf '%s\n' "$out" | grep -q 'preinstall' && { echo "$out"; fail "an unrelated preinstall reported"; }
grep -q '"postinstall": "node scripts/sdd/setup-agent-skills.mjs"' "$rp5/package.json" || fail "the repo's own postinstall was removed"
echo '{"name":"x","scripts":{"prepare":7}}' > "$rp5/package.json"
out="$(bash "$INIT" --repo "$rp5" --no-install)"
printf '%s\n' "$out" | grep -q 'prepare' && { echo "$out"; fail "a non-string prepare reported"; }
grep -q '"prepare": 7' "$rp5/package.json" || fail "a non-string prepare changed"
pass "init removes only the prepare script sdd wrote, warns about any install script that runs the skill setup, and adds engines.node or updates the range it wrote"

# --- sdd-init: a non-object engines or overrides is kept, with a warning ------------------
rn="$(fresh_repo)"
echo '{"name":"x","engines":["node >= 18"],"overrides":"none"}' > "$rn/package.json"
out="$(bash "$INIT" --repo "$rn" --no-install)"
printf '%s\n' "$out" | grep -qF 'warning: engines is ["node >= 18"], kept (not an object, so sdd did not add engines.node)' || { echo "$out"; fail "an array engines not warned about"; }
printf '%s\n' "$out" | grep -qF 'warning: overrides is "none", kept (not an object, so sdd did not add overrides["@fission-ai/openspec"]["cross-spawn"])' || { echo "$out"; fail "a string overrides not warned about"; }
node -e '
  const p = require(process.argv[1] + "/package.json")
  if (JSON.stringify(p.engines) !== JSON.stringify(["node >= 18"])) throw "engines " + JSON.stringify(p.engines)
  if (p.overrides !== "none") throw "overrides " + JSON.stringify(p.overrides)
' "$rn" || fail "a non-object engines or overrides was replaced"
echo '{"name":"x","overrides":{"@fission-ai/openspec":"1.14.1"}}' > "$rn/package.json"
out="$(bash "$INIT" --repo "$rn" --no-install)"
printf '%s\n' "$out" | grep -qF 'warning: overrides["@fission-ai/openspec"] is "1.14.1", kept (not an object' || { echo "$out"; fail "a string OpenSpec override not warned about"; }
grep -q '"@fission-ai/openspec": "1.14.1"' "$rn/package.json" || fail "a string OpenSpec override was replaced"
# The same for devDependencies, scripts and the settings keys, through the JSON helper.
echo '{"name":"x","devDependencies":"none","scripts":["build"]}' > "$rn/package.json"
out="$(node "$SCRIPT_DIR/sdd-init-json.mjs" package "$rn/package.json" 1.14.1)"
printf '%s\n' "$out" | grep -qF 'warning: devDependencies is "none", kept (not an object' || { echo "$out"; fail "a string devDependencies not warned about"; }
printf '%s\n' "$out" | grep -qF 'warning: scripts is ["build"], kept (not an object' || { echo "$out"; fail "an array scripts not warned about"; }
node -e '
  const p = require(process.argv[1] + "/package.json")
  if (p.devDependencies !== "none") throw "devDependencies " + JSON.stringify(p.devDependencies)
  if (JSON.stringify(p.scripts) !== JSON.stringify(["build"])) throw "scripts " + JSON.stringify(p.scripts)
' "$rn" || fail "a non-object devDependencies or scripts was replaced"
mkdir -p "$rn/.claude"
echo '{"env":"x","extraKnownMarketplaces":[],"enabledPlugins":"all"}' > "$rn/.claude/settings.json"
out="$(node "$SCRIPT_DIR/sdd-init-json.mjs" settings "$rn/.claude/settings.json" TimZander/claude)"
for k in 'env is "x"' 'extraKnownMarketplaces is []' 'enabledPlugins is "all"'; do
    printf '%s\n' "$out" | grep -qF "warning: $k, kept (not an object" || { echo "$out"; fail "a non-object settings key not warned about: $k"; }
done
grep -qF '"enabledPlugins": "all"' "$rn/.claude/settings.json" || fail "a non-object settings key was replaced"
pass "init keeps a non-object engines, overrides, devDependencies, scripts or settings key, with a warning"

# --- sdd-init: overrides cross-spawn under OpenSpec only ---------------------------------
rx="$(fresh_repo)"
echo '{"name":"x","dependencies":{"cross-spawn":"^6.0.6"}}' > "$rx/package.json"
bash "$INIT" --repo "$rx" --no-install >/dev/null
node -e '
  const p = require(process.argv[1] + "/package.json")
  if ("cross-spawn" in p.overrides) throw "a global cross-spawn override, which npm refuses (EOVERRIDE) next to a direct dependency"
  if (p.overrides["@fission-ai/openspec"]["cross-spawn"] !== "^7.1.1") throw JSON.stringify(p.overrides)
  if (p.dependencies["cross-spawn"] !== "^6.0.6") throw "the direct dependency changed"
' "$rx" || fail "the cross-spawn override isn't scoped to OpenSpec"
echo '{"name":"x","overrides":{"@fission-ai/openspec":{"cross-spawn":"7.0.6"}}}' > "$rx/package.json"
out="$(bash "$INIT" --repo "$rx" --no-install)"
printf '%s\n' "$out" | grep -qF 'warning: overrides["@fission-ai/openspec"]["cross-spawn"] is "7.0.6", kept (sdd expects "^7.1.1"' || { echo "$out"; fail "a repo's own cross-spawn override not warned about"; }
grep -q '"7.0.6"' "$rx/package.json" || fail "the repo's own cross-spawn override changed"
pass "init overrides cross-spawn under OpenSpec only, and keeps a repo's own value with a warning"

# --- the lock check: any cross-spawn under OpenSpec that the override replaces -------------
rl="$TMP_ROOT/lockcheck"
mkdir -p "$rl"
scoped='{"name":"x","devDependencies":{"@fission-ai/openspec":"1.14.1"},"overrides":{"@fission-ai/openspec":{"cross-spawn":"^7.1.1"}}}'
echo "$scoped" > "$rl/package.json"
lockcheck() { node "$SCRIPT_DIR/sdd-init-json.mjs" lock "$rl/package.json"; }
# <file> <json for "packages" beyond OpenSpec>: OpenSpec depends on cross-spawn and execa.
lock_with() {
    printf '{"lockfileVersion":3,"packages":{"":{},"node_modules/@fission-ai/openspec":{"version":"1.14.1","dependencies":{"cross-spawn":"7.0.6","execa":"5.1.1"}},%s}}\n' "$2" > "$rl/$1"
}
for v in 7.0.6 7.1.0 6.0.6 7.1.0-beta.1; do
    lock_with package-lock.json "\"node_modules/cross-spawn\":{\"version\":\"$v\"}"
    out="$(lockcheck)"
    printf '%s\n' "$out" | grep -qF "warning: package-lock.json gives OpenSpec cross-spawn $v at node_modules/cross-spawn, which overrides[\"@fission-ai/openspec\"][\"cross-spawn\"] (^7.1.1) replaces, so \`npm ci\` refuses the lock: regenerate it with" \
        || { echo "$out"; fail "a lock with cross-spawn $v not flagged"; }
done
for v in 7.1.1 7.1.2 7.2.0; do
    lock_with package-lock.json "\"node_modules/cross-spawn\":{\"version\":\"$v\"}"
    [ -z "$(lockcheck)" ] || { lockcheck; fail "a lock with cross-spawn $v flagged"; }
done
# Nested under OpenSpec, where npm puts it when another version is hoisted; and under a
# dependency of OpenSpec's. The repository's own hoisted copy isn't OpenSpec's.
lock_with package-lock.json '"node_modules/cross-spawn":{"version":"6.0.10"},"node_modules/@fission-ai/openspec/node_modules/cross-spawn":{"version":"7.0.6"}'
lockcheck | grep -qF 'cross-spawn 7.0.6 at node_modules/@fission-ai/openspec/node_modules/cross-spawn,' || { lockcheck; fail "a nested cross-spawn under OpenSpec not flagged"; }
lockcheck | grep -q '6.0.10' && fail "the repository's own cross-spawn, which OpenSpec doesn't use, flagged"
lock_with package-lock.json '"node_modules/cross-spawn":{"version":"6.0.10"},"node_modules/@fission-ai/openspec/node_modules/cross-spawn":{"version":"7.1.2"}'
[ -z "$(lockcheck)" ] || { lockcheck; fail "a lock whose only affected cross-spawn isn't OpenSpec's flagged"; }
lock_with package-lock.json '"node_modules/@fission-ai/openspec/node_modules/cross-spawn":{"version":"7.1.2"},"node_modules/execa":{"version":"5.1.1","dependencies":{"cross-spawn":"^7.0.3"}},"node_modules/execa/node_modules/cross-spawn":{"version":"7.0.3"}'
lockcheck | grep -qF 'cross-spawn 7.0.3 at node_modules/execa/node_modules/cross-spawn,' || { lockcheck; fail "a cross-spawn under a dependency of OpenSpec's not flagged"; }
# npm-shrinkwrap.json wins over package-lock.json, as it does for npm ci.
lock_with package-lock.json '"node_modules/cross-spawn":{"version":"7.1.2"}'
lock_with npm-shrinkwrap.json '"node_modules/cross-spawn":{"version":"7.0.6"}'
lockcheck | grep -qF 'warning: npm-shrinkwrap.json gives OpenSpec cross-spawn 7.0.6' || { lockcheck; fail "a stale shrinkwrap not flagged"; }
lock_with npm-shrinkwrap.json '"node_modules/cross-spawn":{"version":"7.1.2"}'
lock_with package-lock.json '"node_modules/cross-spawn":{"version":"7.0.6"}'
[ -z "$(lockcheck)" ] || { lockcheck; fail "package-lock.json read though npm-shrinkwrap.json is there"; }
rm -f "$rl/npm-shrinkwrap.json"
# A lock it can't check is said so, not passed over.
echo '{"lockfileVersion":1,"dependencies":{"cross-spawn":{"version":"7.0.6"}}}' > "$rl/package-lock.json"
lockcheck | grep -qF 'warning: package-lock.json is lockfileVersion 1, which has no "packages" to check its cross-spawn' || { lockcheck; fail "a lockfileVersion 1 lock not reported"; }
echo '{"lockfileVersion":3,' > "$rl/package-lock.json"
lockcheck | grep -qF 'warning: cannot read package-lock.json (' || { lockcheck; fail "an unreadable lock not reported"; }
# A lock that doesn't list OpenSpec yet (--no-install on a repo with its own lock) is out of
# sync for npm ci; a linked OpenSpec is followed to where it lives.
echo '{"lockfileVersion":3,"packages":{"":{},"node_modules/left-pad":{"version":"1.3.0"}}}' > "$rl/package-lock.json"
lockcheck | grep -qF 'warning: package-lock.json has no @fission-ai/openspec, which package.json now lists, so `npm ci` refuses the lock' || { lockcheck; fail "a lock without OpenSpec not reported"; }
lockcheck | grep -qF 'npm 8.3 or later' || { lockcheck; fail "the fix doesn't name the npm that applies overrides"; }
echo '{"lockfileVersion":3,"packages":{"":{},"node_modules/@fission-ai/openspec":{"resolved":"vendor/openspec","link":true},"vendor/openspec":{"version":"1.14.1","dependencies":{"cross-spawn":"7.0.6"}},"node_modules/cross-spawn":{"version":"7.0.6"}}}' > "$rl/package-lock.json"
lockcheck | grep -qF 'cross-spawn 7.0.6 at node_modules/cross-spawn,' || { lockcheck; fail "a linked OpenSpec not followed"; }
# The repository's own value for the override: package mode warned, so the lock isn't judged.
echo '{"name":"x","overrides":{"@fission-ai/openspec":{"cross-spawn":"7.0.6"}}}' > "$rl/package.json"
lock_with package-lock.json '"node_modules/cross-spawn":{"version":"7.0.6"}'
[ -z "$(lockcheck)" ] || { lockcheck; fail "the lock judged against an override the repository set itself"; }
echo "$scoped" > "$rl/package.json"
rm -f "$rl/package-lock.json"
[ -z "$(lockcheck)" ] || { lockcheck; fail "no lock reported by the lock check (sdd-init reports it)"; }
# Through sdd-init: one warning for a stale lock, with --no-install and after an install whose
# npm left the lock as it was (one too old for overrides).
rz="$(fresh_repo)"
echo "$scoped" > "$rz/package.json"
rl="$rz"
lock_with package-lock.json '"node_modules/cross-spawn":{"version":"7.0.6"}'
out="$(bash "$INIT" --repo "$rz" --no-install)"
[ "$(printf '%s\n' "$out" | tail -n 1)" = "sdd-init: done, 1 warnings" ] || { echo "$out"; fail "a stale lock isn't exactly one warning"; }
printf '%s\n' "$out" | grep -qF 'warning: package-lock.json gives OpenSpec cross-spawn 7.0.6' || { echo "$out"; fail "init didn't pass on the lock warning"; }
fakebin="$TMP_ROOT/fake-npm"
mkdir -p "$fakebin"
printf '#!/usr/bin/env bash\nexit 0\n' > "$fakebin/npm"
chmod +x "$fakebin/npm"
out="$(CI= TF_BUILD= PATH="$fakebin:$PATH" bash "$INIT" --repo "$rz")"
printf '%s\n' "$out" | grep -qF 'warning: package-lock.json gives OpenSpec cross-spawn 7.0.6' || { echo "$out"; fail "a lock the install left stale not flagged"; }
printf '%s\n' "$out" | grep -qF "  skipped OpenSpec's skill setup: OpenSpec is not installed (dev dependencies omitted?); run" || { echo "$out"; fail "init said it ran the skill setup when it skipped"; }
out="$(CI=true PATH="$fakebin:$PATH" bash "$INIT" --repo "$rz")"
printf '%s\n' "$out" | grep -qF "  skipped OpenSpec's skill setup: CI is set (CI); run" || { echo "$out"; fail "init said it ran the skill setup under CI"; }
pass "the lock check flags any cross-spawn under OpenSpec the override replaces, prefers the shrinkwrap, reports a lock it can't check, and runs after an install too"

# --- the workflow doc: exactly the template minus the other host's blocks ----------------
expected_doc "$SCRIPT_DIR/../template/.claude/sdd-workflow.md" github > "$TMP_ROOT/want-github.md"
cmp -s "$TMP_ROOT/want-github.md" "$r/.claude/sdd-workflow.md" || { diff "$TMP_ROOT/want-github.md" "$r/.claude/sdd-workflow.md" | head -n 20; fail "the GitHub workflow doc isn't the template minus the Azure DevOps blocks"; }
# A host switch rewrites it with the new host's sections.
rs="$(fresh_repo)"
bash "$INIT" --repo "$rs" --no-install >/dev/null
out="$(bash "$INIT" --repo "$rs" --no-install --host azure-devops)"
printf '%s\n' "$out" | grep -qx '  updated .claude/sdd-workflow.md' || { echo "$out"; fail "a host switch didn't update the workflow doc"; }
expected_doc "$SCRIPT_DIR/../template/.claude/sdd-workflow.md" azure-devops > "$TMP_ROOT/want-azure.md"
cmp -s "$TMP_ROOT/want-azure.md" "$rs/.claude/sdd-workflow.md" || fail "after a host switch the workflow doc isn't Azure DevOps's"
# Readable like every other installed file, not owner-only like a temp file.
case "$(uname -s)" in
    MINGW*|MSYS*|CYGWIN*) ;;
    *) rm "$rs/.claude/sdd-workflow.md"
       (umask 022; bash "$INIT" --repo "$rs" --no-install >/dev/null)
       [ -n "$(find "$rs/.claude/sdd-workflow.md" -perm -044)" ] || { ls -l "$rs/.claude/sdd-workflow.md"; fail "the workflow doc was installed owner-only"; } ;;
esac
pass "the workflow doc is the template minus the other host's blocks, and a host switch rewrites it"

# --- the workflow doc: a malformed template fails, a CRLF one works, nothing is left behind --
plug="$TMP_ROOT/plugin-copy"
mkdir -p "$plug"
cp -R "$SCRIPT_DIR" "$SCRIPT_DIR/../template" "$plug/"
[ ! -d "$SCRIPT_DIR/../.claude-plugin" ] || cp -R "$SCRIPT_DIR/../.claude-plugin" "$plug/"
src="$SCRIPT_DIR/../template/.claude/sdd-workflow.md"
copy_doc="$plug/template/.claude/sdd-workflow.md"
bad_template() {
    local label="$1" want="$2"
    local rb; rb="$(fresh_repo)"
    expect_exit 1 bash "$plug/scripts/sdd-init.sh" --repo "$rb" --no-install
    grep -qF "the plugin's .claude/sdd-workflow.md has $want" "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "$label: not reported"; }
}
last_end="$(grep -n '^<!-- sdd:end -->$' "$src" | tail -n 1 | cut -d: -f1)"
sed "${last_end}d" "$src" > "$copy_doc"
bad_template "a block left open" "an sdd:host block not closed at the end"
sed 's/^<!-- sdd:host azure-devops -->$/<!-- sdd:host azure -->/' "$src" > "$copy_doc"
bad_template "an unknown host" "an unknown host azure at line"
awk '!done && $0 == "<!-- sdd:host github -->" { print "<!--sdd:host github-->"; done = 1; next } { print }' "$src" > "$copy_doc"
bad_template "a malformed marker" "a malformed sdd marker at line"
first_end="$(grep -n '^<!-- sdd:end -->$' "$src" | head -n 1 | cut -d: -f1)"
sed "${first_end}d" "$src" > "$copy_doc"
bad_template "a nested block" "a nested sdd:host at line"
awk '{ printf "%s\r\n", $0 }' "$src" > "$copy_doc"
rcr="$(fresh_repo)"
bash "$plug/scripts/sdd-init.sh" --repo "$rcr" --no-install >/dev/null || fail "a CRLF template failed"
grep -qE '^<!-- *sdd:(host|end)' "$rcr/.claude/sdd-workflow.md" && fail "a CRLF template's markers leaked into the doc"
grep -qF '**On Azure DevOps (' "$rcr/.claude/sdd-workflow.md" && fail "a CRLF template kept the other host's block"
cp "$src" "$copy_doc"
# A run that fails part-way leaves nothing in the temp directory.
tmpd="$TMP_ROOT/init-tmp"
mkdir -p "$tmpd"
rf="$(fresh_repo)"
echo 'not a directory' > "$rf/.claude"
TMPDIR="$tmpd" bash "$INIT" --repo "$rf" --no-install >/dev/null 2>&1 && fail "init passed with .claude a file"
[ -z "$(ls -A "$tmpd")" ] || { ls -A "$tmpd"; fail "a failed init left files in TMPDIR"; }
pass "a malformed workflow template fails init naming the problem, a CRLF one installs cleanly, and a failed run leaves no temp files"

# --- sdd-init: a git too old for --end-of-options, and no node -----------------------------
oldgit="$TMP_ROOT/old-git"
mkdir -p "$oldgit"
realgit="$(command -v git)"
printf '#!/usr/bin/env bash\nif [ "$1" = version ]; then echo "git version 2.25.1"; exit 0; fi\nexec "%s" "$@"\n' "$realgit" > "$oldgit/git"
chmod +x "$oldgit/git"
ro2="$(fresh_repo)"
out="$(PATH="$oldgit:$PATH" bash "$INIT" --repo "$ro2" --no-install)"
printf '%s\n' "$out" | grep -qF 'warning: git version 2.25.1 is older than 2.30, which the sdd scripts need (--end-of-options)' || { echo "$out"; fail "an old git not warned about"; }
out="$(bash "$INIT" --repo "$ro2" --no-install)"
printf '%s\n' "$out" | grep -q 'older than 2.30' && { echo "$out"; fail "a current git warned about"; }
if PATH=/usr/bin:/bin command -v git >/dev/null && ! PATH=/usr/bin:/bin command -v node >/dev/null; then
    expect_exit 1 env PATH=/usr/bin:/bin bash "$INIT" --repo "$ro2" --no-install
    grep -qF 'node (^22.13.0 || >=23.5.0) is required: OpenSpec and sdd' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "no node not reported with the range"; }
    pass "init warns about a git older than 2.30, and names the Node range when there is no node"
else
    pass "init warns about a git older than 2.30 (no PATH without node here to try the other)"
fi

# .gitignore: a line only where the repository's own .gitignore doesn't already ignore what it
# covers (a duplicate `node_modules`, and lines under a blanket `.claude/*`, found in review).
# A personal excludes file doesn't count: other clones don't have it.
rg="$(fresh_repo)"
printf 'node_modules/\n.claude/*\n!.claude/settings.json\n' > "$rg/.gitignore"
git -C "$rg" add .gitignore && git -C "$rg" commit -q -m ignore
bash "$INIT" --repo "$rg" --no-install >/dev/null
[ "$(cat "$rg/.gitignore")" = "$(printf 'node_modules/\n.claude/*\n!.claude/settings.json')" ] || { cat "$rg/.gitignore"; fail "init added .gitignore lines the repository's own rules already cover"; }
rx="$(fresh_repo)"
printf 'node_modules\n' > "$TMP_ROOT/personal-excludes"
git -C "$rx" config core.excludesFile "$TMP_ROOT/personal-excludes"
printf '.claude/commands/\n' >> "$rx/.git/info/exclude"
bash "$INIT" --repo "$rx" --no-install >/dev/null
grep -qxF 'node_modules' "$rx/.gitignore" || { cat "$rx/.gitignore"; fail "a personal excludes file counted as the repository's"; }
grep -qxF '.claude/commands/opsx/' "$rx/.gitignore" || { cat "$rx/.gitignore"; fail ".git/info/exclude counted as the repository's"; }
# A winning `!` rule: check-ignore exits 0 for it too, and it means not ignored.
rn="$(fresh_repo)"
printf '.claude/**\n!.claude/**/\n!.claude/skills/**\n' > "$rn/.gitignore"
bash "$INIT" --repo "$rn" --no-install >/dev/null
grep -qxF '.claude/skills/openspec-*/' "$rn/.gitignore" || { cat "$rn/.gitignore"; fail "a winning negated rule read as ignored"; }
grep -qxF '.claude/commands/opsx/' "$rn/.gitignore" && { cat "$rn/.gitignore"; fail "a path .claude/** ignores got a line anyway"; }
pass "init adds only .gitignore lines the repository's own rules don't already cover"

# .gitattributes: Unix line endings for the shell scripts, which Git for Windows would otherwise
# check out with Windows ones. Only where the repository's own rules don't already give them.
ra="$(fresh_repo)"
printf '*.png binary' > "$ra/.gitattributes"
bash "$INIT" --repo "$ra" --no-install >/dev/null
bash "$INIT" --repo "$ra" --no-install >/dev/null
[ "$(cat "$ra/.gitattributes")" = "$(printf '*.png binary\nscripts/sdd/*.sh text eol=lf')" ] || { cat "$ra/.gitattributes"; fail "init didn't add one line-ending rule on a line of its own"; }
rb="$(fresh_repo)"
printf '*.sh text eol=lf\n' > "$rb/.gitattributes"
bash "$INIT" --repo "$rb" --no-install >/dev/null
[ "$(cat "$rb/.gitattributes")" = '*.sh text eol=lf' ] || { cat "$rb/.gitattributes"; fail "init added a line-ending rule the repository already has"; }
# Personal attributes don't count: other clones don't have them.
rp="$(fresh_repo)"
printf '*.sh text eol=lf\n' > "$TMP_ROOT/personal-attributes"
git -C "$rp" config core.attributesFile "$TMP_ROOT/personal-attributes"
mkdir -p "$rp/.git/info"
cp "$TMP_ROOT/personal-attributes" "$rp/.git/info/attributes"
bash "$INIT" --repo "$rp" --no-install >/dev/null
grep -qxF 'scripts/sdd/*.sh text eol=lf' "$rp/.gitattributes" || fail "personal attributes counted as the repository's"
rt="$(fresh_repo)"
printf '* -text\n' > "$rt/.gitattributes"
bash "$INIT" --repo "$rt" --no-install >/dev/null
[ "$(cat "$rt/.gitattributes")" = '* -text' ] || fail "init added a line-ending rule where git changes no line endings"
# A rule further down the tree wins, so ours does nothing: say so.
rd="$(fresh_repo)"
mkdir -p "$rd/scripts/sdd" && printf '*.sh text eol=crlf\n' > "$rd/scripts/sdd/.gitattributes"
out="$(bash "$INIT" --repo "$rd" --no-install)"
printf '%s\n' "$out" | grep -q 'warning: .*Windows line endings' || { echo "$out"; fail "a rule that overrides ours isn't reported"; }
if ! on_windows; then
    # Git ignores a .gitattributes that is a link, and what it points to isn't the repository's.
    rl="$(fresh_repo)"
    echo '# shared' > "$TMP_ROOT/shared-attributes"
    ln -s "$TMP_ROOT/shared-attributes" "$rl/.gitattributes"
    out="$(bash "$INIT" --repo "$rl" --no-install 2>/dev/null)"
    [ "$(cat "$TMP_ROOT/shared-attributes")" = '# shared' ] || fail "init wrote through a linked .gitattributes"
    printf '%s\n' "$out" | grep -q 'warning: \.gitattributes is a link' || { echo "$out"; fail "a linked .gitattributes isn't reported"; }
fi
pass "init gives scripts/sdd/*.sh Unix line endings, unless the repository's rules already do"

# The GitHub-only scripts are not installed on Azure DevOps, and an earlier sdd's copy is
# removed; a repository's own file of that name is kept. An sdd-installed session-start.sh is
# removed (renamed setup.sh).
ra="$(fresh_repo)"
mkdir -p "$ra/scripts/sdd"
cp "$T/sdd-github.mjs" "$ra/scripts/sdd/sdd-github.mjs"
printf '#!/usr/bin/env bash\n#\n# Installed by the sdd plugin (sdd-init). Re-running sdd-init overwrites this file.\n' > "$ra/scripts/sdd/session-start.sh"
out="$(bash "$INIT" --repo "$ra" --no-install --host azure-devops)"
[ ! -e "$ra/scripts/sdd/sdd-github.mjs" ] || fail "an Azure DevOps repo kept sdd's sdd-github.mjs"
[ ! -e "$ra/scripts/sdd/sdd-verdict.sh" ] || fail "an Azure DevOps repo got sdd-verdict.sh"
[ ! -e "$ra/scripts/sdd/session-start.sh" ] || fail "sdd's session-start.sh was kept"
[ -f "$ra/scripts/sdd/setup.sh" ] || fail "init did not install setup.sh"
printf '%s\n' "$out" | grep -qxF '  removed scripts/sdd/sdd-github.mjs (GitHub only)' || { echo "$out"; fail "the removal of sdd-github.mjs not reported"; }
printf '%s\n' "$out" | grep -qxF '  removed scripts/sdd/session-start.sh (renamed scripts/sdd/setup.sh)' || { echo "$out"; fail "the removal of session-start.sh not reported"; }
echo '// ours' > "$ra/scripts/sdd/sdd-github.mjs"
out="$(bash "$INIT" --repo "$ra" --no-install)"
[ "$(cat "$ra/scripts/sdd/sdd-github.mjs")" = '// ours' ] || fail "init removed a repository's own sdd-github.mjs"
printf '%s\n' "$out" | grep -qF 'warning: scripts/sdd/sdd-github.mjs is not sdd'"'"'s, so it was kept (GitHub only)' || { echo "$out"; fail "a repository's own sdd-github.mjs kept without a warning"; }
# A move from GitHub to Azure DevOps removes both GitHub-only scripts.
rm2="$(fresh_repo)"
bash "$INIT" --repo "$rm2" --no-install >/dev/null
[ -f "$rm2/scripts/sdd/sdd-verdict.sh" ] && [ -f "$rm2/scripts/sdd/sdd-github.mjs" ] || fail "a GitHub repo lacks the GitHub-only scripts"
node -e 'const f=process.argv[1],p=require(f);delete p.sdd;require("fs").writeFileSync(f,JSON.stringify(p,null,2))' "$rm2/package.json"
out="$(bash "$INIT" --repo "$rm2" --no-install --host azure-devops)"
[ ! -e "$rm2/scripts/sdd/sdd-verdict.sh" ] || { echo "$out"; fail "the move to Azure DevOps kept sdd-verdict.sh"; }
[ ! -e "$rm2/scripts/sdd/sdd-github.mjs" ] || { echo "$out"; fail "the move to Azure DevOps kept sdd-github.mjs"; }
printf '%s\n' "$out" | grep -qxF '  removed scripts/sdd/sdd-verdict.sh (GitHub only)' || { echo "$out"; fail "the removal of sdd-verdict.sh not reported"; }
# A SessionStart hook of the repository's own that runs session-start.sh keeps the file.
rk="$(fresh_repo)"
mkdir -p "$rk/scripts/sdd" "$rk/.claude"
printf '#!/usr/bin/env bash\n#\n# Installed by the sdd plugin (sdd-init). Re-running sdd-init overwrites this file.\n' > "$rk/scripts/sdd/session-start.sh"
printf '{"hooks":{"SessionStart":[{"hooks":[{"type":"command","command":"bash scripts/sdd/session-start.sh && ./mine.sh"}]}]}}\n' > "$rk/.claude/settings.json"
out="$(bash "$INIT" --repo "$rk" --no-install)"
[ -f "$rk/scripts/sdd/session-start.sh" ] || { echo "$out"; fail "init removed a session-start.sh a repository hook runs"; }
printf '%s\n' "$out" | grep -qF 'warning: scripts/sdd/session-start.sh kept, because a SessionStart hook in .claude/settings.json runs it' || { echo "$out"; fail "the kept session-start.sh not explained"; }
pass "init installs the GitHub-only scripts on GitHub only, and retires session-start.sh unless a repository hook runs it"

# --- sdd-init: a plugin older than the repository's files ------------------------------------
ro="$(fresh_repo)"
bash "$INIT" --repo "$ro" --no-install > "$TMP_ROOT/out" 2>&1 || { cat "$TMP_ROOT/out"; fail "init for the version check"; }
now="$(cat "$ro/.claude/sdd-version")"
git -C "$ro" add -A && git -C "$ro" commit -q -m sdd
# As numbers, part by part: as text, a patch of 100 is below 16, and in the older versions below a
# later part is higher.
IFS=. read -r major minor patch <<< "$now"
for newer in 99.0.0 "$major.$minor.$((patch + 1))" "$major.$minor.100" "$major.100.0"; do
    echo "$newer" > "$ro/.claude/sdd-version" && git -C "$ro" commit -q -a -m "$newer"
    expect_exit 1 bash "$INIT" --repo "$ro" --no-install
    grep -q "sdd files are version $newer, newer than this plugin's $now.*--allow-older" "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "a newer repository ($newer) not explained"; }
    [ "$(tail -n 1 "$TMP_ROOT/out")" = 'sdd-init: failed' ] && [ -z "$(git -C "$ro" status --porcelain)" ] || { git -C "$ro" status --porcelain; fail "a refused init changed the repository ($newer)"; }
done
expect_exit 0 bash "$INIT" --repo "$ro" --no-install --allow-older
[ "$(cat "$ro/.claude/sdd-version")" = "$now" ] || fail "--allow-older didn't install this version"
# What isn't a version, or isn't newer, doesn't stop it.
for other in 0.0.1 "$major.$((minor - 1)).99" 'not a version' "$now"; do
    echo "$other" > "$ro/.claude/sdd-version"
    expect_exit 0 bash "$INIT" --repo "$ro" --no-install
    [ "$(cat "$ro/.claude/sdd-version")" = "$now" ] || fail "init over version '$other'"
done
pass "init never installs older files over newer ones unless asked to"
