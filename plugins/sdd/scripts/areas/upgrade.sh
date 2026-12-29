#!/usr/bin/env bash
# sdd smoke test, area upgrade: a repository set up by 0.3.6 upgrades.
# Run it through the runner: bash plugins/sdd/scripts/test_sdd.sh upgrade
set -euo pipefail
. "$(dirname "$0")/lib.sh"

# --- GitHub: a repository set up by 0.3.6 upgrades with nothing but plugin files changed ------
# Set up by the real 0.3.6 installer when this checkout has its commit (CI fetches full
# history), else by a stand-in: this installer, minus the files 0.3.6 didn't have.
ru="$(fresh_repo)" && git -C "$ru" remote add origin https://github.com/o/r.git
V036=de0c05a
if git -C "$SCRIPT_DIR" cat-file -e "$V036^{commit}" 2>/dev/null; then
    mkdir -p "$TMP_ROOT/sdd-0.3.6" && git -C "$(git -C "$SCRIPT_DIR" rev-parse --show-toplevel)" archive "$V036" plugins/sdd | tar -x -C "$TMP_ROOT/sdd-0.3.6"
    bash "$TMP_ROOT/sdd-0.3.6/plugins/sdd/scripts/sdd-init.sh" --repo "$ru" --no-install >/dev/null
    grep -qx 0.3.6 "$ru/.claude/sdd-version" || fail "the 0.3.6 installer didn't install 0.3.6"
else
    echo "note: $V036 isn't in this checkout; the 0.3.6 upgrade test uses a stand-in"
    bash "$INIT" --repo "$ru" --no-install >/dev/null
    rm "$ru/scripts/sdd/sdd-azure.mjs" "$ru/scripts/sdd/sdd-azure-pr.sh" "$ru/scripts/sdd/sdd-azure-pr.mjs" && echo 0.3.6 > "$ru/.claude/sdd-version"
    # 0.3.6 wrote this hook, its npm scripts called bash directly, it added a prepare script,
    # and it had no engines.node or overrides; this installer does none of that.
    node -e '
      const fs = require("fs"), f = process.argv[1] + "/.claude/settings.json", s = JSON.parse(fs.readFileSync(f, "utf8"))
      s.hooks = { SessionStart: [{ hooks: [{ type: "command", command: "bash \"$CLAUDE_PROJECT_DIR/scripts/sdd/session-start.sh\"" }] }] }
      fs.writeFileSync(f, JSON.stringify(s, null, 2) + "\n")
      const pf = process.argv[1] + "/package.json", p = JSON.parse(fs.readFileSync(pf, "utf8"))
      for (const k of ["openspec", "spec:validate"]) { p.scripts[k] = p.scripts[k].replace("node scripts/sdd/bash.mjs ", "bash ") }
      p.scripts["spec:check"] = "bash scripts/sdd/check-specs.sh"
      p.scripts.prepare = "node scripts/sdd/setup-agent-skills.mjs"
      delete p.engines; delete p.overrides
      fs.writeFileSync(pf, JSON.stringify(p, null, 2) + "\n")
    ' "$ru"
fi
grep -q 'scripts/sdd/session-start.sh' "$ru/.claude/settings.json" || fail "the 0.3.6 setup has no session hook to remove"
echo '{}' > "$ru/package-lock.json"
git -C "$ru" add -A && git -C "$ru" commit -q -m "sdd 0.3.6"
out="$(bash "$INIT" --repo "$ru" --no-install)"
printf '%s\n' "$out" | sed -n 1p | grep -q '(host: github, from the default)$' || { echo "$out"; fail "the upgrade's host"; }
[ "$(printf '%s\n' "$out" | tail -n 1)" = "sdd-init: done" ] || { echo "$out"; fail "the upgrade warned"; }
printf '%s\n' "$out" | grep -qx '  added scripts/sdd/sdd-azure.mjs' || fail "the upgrade did not add sdd-azure.mjs"
printf '%s\n' "$out" | grep -qx '  added scripts/sdd/sdd-azure-pr.sh' || fail "the upgrade did not add sdd-azure-pr.sh"
printf '%s\n' "$out" | grep -qx '  added scripts/sdd/sdd-azure-pr.mjs' || fail "the upgrade did not add sdd-azure-pr.mjs"
# Only plugin-owned files change: CLAUDE.md and .gitignore don't, and the GitHub workflow only
# where 0.5.11 adds --include=dev to its install (the
# workflow doc is plugin-owned, and 0.5.1 filters it per host), and package.json only where
# 0.4.7 moves sdd's own npm scripts to bash.mjs, 0.5.5 moves spec:check to check-specs.mjs, 0.5.1 removes the prepare script sdd wrote,
# and engines.node and the cross-spawn override under OpenSpec are added. 0.5.1 always changes
# package.json, so the check always runs.
git -C "$ru" diff --quiet -- package.json && fail "the upgrade left package.json as it was: 0.5.1 adds engines.node"
git -C "$ru" show HEAD:package.json > "$TMP_ROOT/ru-before.json"
node -e '
  const [before, after] = process.argv.slice(1).map(f => JSON.parse(require("fs").readFileSync(f, "utf8")))
  const moved = { openspec: "scripts/sdd/openspec.sh", "spec:validate": "scripts/sdd/openspec.sh validate --all --strict" }
  for (const [key, value] of Object.entries(moved)) {
    if (before.scripts[key] !== `bash ${value}` || after.scripts[key] !== `node scripts/sdd/bash.mjs ${value}`) { throw new Error(`scripts["${key}"]: ${before.scripts[key]} -> ${after.scripts[key]}`) }
    delete before.scripts[key]; delete after.scripts[key]
  }
  if (before.scripts["spec:check"] !== "bash scripts/sdd/check-specs.sh" || after.scripts["spec:check"] !== "node scripts/sdd/check-specs.mjs") { throw new Error("spec:check: " + before.scripts["spec:check"] + " -> " + after.scripts["spec:check"]) }
  delete before.scripts["spec:check"]; delete after.scripts["spec:check"]
  if (before.scripts.prepare !== "node scripts/sdd/setup-agent-skills.mjs" || "prepare" in after.scripts) { throw new Error("prepare: " + before.scripts.prepare + " -> " + after.scripts.prepare) }
  delete before.scripts.prepare
  if (after.engines?.node !== "^22.13.0 || >=23.5.0") { throw new Error("engines.node: " + JSON.stringify(after.engines)) }
  delete after.engines
  if (JSON.stringify(after.overrides) !== JSON.stringify({ "@fission-ai/openspec": { "cross-spawn": "^7.1.1" } })) { throw new Error("overrides: " + JSON.stringify(after.overrides)) }
  delete after.overrides
  if (JSON.stringify(before) !== JSON.stringify(after)) { throw new Error("package.json changed beyond the npm scripts, the prepare removal, engines.node and the cross-spawn override") }
    ' "$TMP_ROOT/ru-before.json" "$ru/package.json" || fail "the upgrade changed package.json beyond moving sdd's npm scripts, removing prepare, and adding engines.node and the cross-spawn override"
# .claude/settings.json changes only by 0.5.0 removing the SessionStart hook sdd added before it,
# and that removal always happens.
printf '%s\n' "$out" | grep -q '^  removed hooks.SessionStart (scripts/sdd/session-start.sh)' || { echo "$out"; fail "the upgrade didn't remove the old session hook"; }
grep -q 'scripts/sdd/session-start.sh' "$ru/.claude/settings.json" && fail "the old session hook is still in settings.json"
{
    git -C "$ru" show HEAD:.claude/settings.json > "$TMP_ROOT/ru-settings-before.json"
node -e '
  const [before, after] = process.argv.slice(1).map(f => JSON.parse(require("fs").readFileSync(f, "utf8")))
  if (!JSON.stringify(before.hooks).includes("scripts/sdd/session-start.sh")) { throw new Error("the 0.3.6 settings had no sdd hook") }
  delete before.hooks
  if (JSON.stringify(before) !== JSON.stringify(after)) { throw new Error("settings.json changed beyond the old hook") }
    ' "$TMP_ROOT/ru-settings-before.json" "$ru/.claude/settings.json" || fail "the upgrade changed settings.json beyond removing the old hook"
}
changed="$(git -C "$ru" status --porcelain | sed 's/^...//' | grep -vE '^(scripts/sdd/|\.claude/sdd-workflow\.md$|\.claude/sdd-version$|\.claude/settings\.json$|package\.json$|\.gitattributes$|\.github/workflows/sdd-checks\.yml$)' || true)"
wf=.github/workflows/sdd-checks.yml
[ "$(git -C "$ru" show "HEAD:$wf" | sed 's/^\( *run: npm ci --ignore-scripts\)$/\1 --include=dev/')" = "$(cat "$ru/$wf")" ] || { git -C "$ru" diff -- "$wf"; fail "the upgrade changed the GitHub workflow beyond --include=dev"; }
grep -qx '        run: npm ci --ignore-scripts --include=dev' "$ru/$wf" || fail "the GitHub workflow doesn't run the documented install step"
[ -z "$changed" ] || { git -C "$ru" status --porcelain; fail "the upgrade changed more than plugin files: $changed"; }
# 0.5.16 adds one line-ending rule.
[ "$(cat "$ru/.gitattributes")" = 'scripts/sdd/*.sh text eol=lf' ] || { cat "$ru/.gitattributes"; fail "the upgrade wrote something else into .gitattributes"; }
[ ! -e "$ru/.azure-pipelines" ] || fail "the upgrade installed the Azure Pipelines template"
pass "a GitHub repository set up by 0.3.6 upgrades with only plugin files changed, and its old session hook removed"

# A repository set up by 0.3.6 whose origin is Azure Repos moves to Azure DevOps, with a warning;
# with GitHub-only settings, it is refused rather than left with settings every script rejects.
setup_036() { # repo
    if [ -d "$TMP_ROOT/sdd-0.3.6/plugins/sdd" ]; then
        bash "$TMP_ROOT/sdd-0.3.6/plugins/sdd/scripts/sdd-init.sh" --repo "$1" --no-install --host github >/dev/null 2>&1 \
            || bash "$TMP_ROOT/sdd-0.3.6/plugins/sdd/scripts/sdd-init.sh" --repo "$1" --no-install >/dev/null
    else
        bash "$INIT" --repo "$1" --no-install --host github >/dev/null
        rm "$1/scripts/sdd/sdd-azure.mjs" "$1/scripts/sdd/sdd-azure-pr.sh" "$1/scripts/sdd/sdd-azure-pr.mjs" && echo 0.3.6 > "$1/.claude/sdd-version"
        node -e 'const f = process.argv[1], p = JSON.parse(require("fs").readFileSync(f, "utf8")); delete p.sdd; require("fs").writeFileSync(f, JSON.stringify(p, null, 2) + "\n")' "$1/package.json"
    fi
    echo '{}' > "$1/package-lock.json"
}
ra36="$(fresh_repo)" && setup_036 "$ra36"
git -C "$ra36" remote add origin https://dev.azure.com/org/Proj/_git/repo
out="$(bash "$INIT" --repo "$ra36" --no-install)" || { echo "$out"; fail "an Azure-origin 0.3.6 repository did not upgrade"; }
printf '%s\n' "$out" | grep -q 'warning: this repository was set up for GitHub, and its origin is Azure Repos: moving it to Azure DevOps' || { echo "$out"; fail "the move to Azure DevOps was silent"; }
grep -q '"host": "azure-devops"' "$ra36/package.json" || fail "the moved repository records no host"
[ -f "$ra36/.azure-pipelines/sdd-checks.yml" ] || fail "the moved repository has no pipeline"
rb36="$(fresh_repo)" && setup_036 "$rb36"
git -C "$rb36" remote add origin https://dev.azure.com/org/Proj/_git/repo
node -e 'const f = process.argv[1], p = JSON.parse(require("fs").readFileSync(f, "utf8")); p.sdd = { statuses: true }; require("fs").writeFileSync(f, JSON.stringify(p, null, 2) + "\n")' "$rb36/package.json"
expect_exit 1 bash "$INIT" --repo "$rb36" --no-install
grep -q 'sets GitHub-only sdd settings (statuses)' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "GitHub-only settings not refused on the move"; }
grep -q '"host"' "$rb36/package.json" && fail "a refused move still recorded a host"
bash "$INIT" --repo "$rb36" --no-install --host github >/dev/null || fail "--host github did not keep a GitHub repository with an Azure origin"
# A GitHub-only setting written at its default moves with the repository: Azure DevOps honors it.
rd36="$(fresh_repo)" && setup_036 "$rd36"
git -C "$rd36" remote add origin https://dev.azure.com/org/Proj/_git/repo
node -e 'const f = process.argv[1], p = JSON.parse(require("fs").readFileSync(f, "utf8")); p.sdd = { specDiffComment: true, statuses: false }; require("fs").writeFileSync(f, JSON.stringify(p, null, 2) + "\n")' "$rd36/package.json"
out="$(bash "$INIT" --repo "$rd36" --no-install)" || { echo "$out"; fail "settings at their defaults refused on the move"; }
node "$rd36/scripts/sdd/sdd-config.mjs" host >/dev/null || fail "the moved repository's settings are invalid"
node -e 'const f = process.argv[1], p = JSON.parse(require("fs").readFileSync(f, "utf8")); p.sdd = { specDiffComment: false }; delete p.sdd.host; require("fs").writeFileSync(f, JSON.stringify(p, null, 2) + "\n")' "$rb36/package.json"
expect_exit 1 bash "$INIT" --repo "$rb36" --no-install
grep -q 'sets GitHub-only sdd settings (specDiffComment)' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "specDiffComment false not refused on the move"; }
# An Azure DevOps Server origin stays GitHub, and says so.
rserver="$(fresh_repo)" && git -C "$rserver" remote add origin https://tfs.example.com/tfs/Coll/Proj/_git/repo
out="$(bash "$INIT" --repo "$rserver" --no-install --no-ci)"
printf '%s\n' "$out" | grep -q 'warning: origin looks like Azure DevOps Server' || { echo "$out"; fail "an Azure DevOps Server origin set up silently"; }
pass "an Azure-origin 0.3.6 repository moves to Azure DevOps with a warning, or is refused with GitHub-only settings"
