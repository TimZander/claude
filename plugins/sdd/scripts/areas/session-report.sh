#!/usr/bin/env bash
# sdd smoke test, area session-report: the plugin's SessionStart hook (hooks/hooks.json,
# hooks/session-report.sh) reports only, and runs nothing from the checkout, even on a branch
# that rewrote scripts/sdd/, package.json and package-lock.json.
# Run it through the runner: bash plugins/sdd/scripts/test_sdd.sh session-report
set -euo pipefail
. "$(dirname "$0")/lib.sh"

PLUGIN="$(dirname "$SCRIPT_DIR")"
HOOK="$PLUGIN/hooks/session-report.sh"
VERSION="$(node -p 'require(process.argv[1]).version' "$PLUGIN/.claude-plugin/plugin.json")"

# --- hooks.json: the plugin's own script, never one from the checkout -------------------
node -e '
  const h = require(process.argv[1] + "/hooks/hooks.json").hooks
  if (Object.keys(h).join() !== "SessionStart") throw "only a SessionStart hook: " + Object.keys(h)
  const cmds = h.SessionStart.flatMap(g => g.hooks).map(x => x.command)
  if (cmds.length !== 1 || cmds[0] !== "bash \"${CLAUDE_PLUGIN_ROOT}/hooks/session-report.sh\"") throw "command: " + cmds
' "$PLUGIN" || fail "hooks.json"
# Run exactly what hooks.json says, the way Claude Code does: the plugin root substituted.
run_hook() {
    local repo="$1"; shift
    local cmd
    cmd="$(node -p 'require(process.argv[1] + "/hooks/hooks.json").hooks.SessionStart[0].hooks[0].command' "$PLUGIN")"
    cmd="${cmd//\$\{CLAUDE_PLUGIN_ROOT\}/$PLUGIN}"
    (cd "$repo" && env CLAUDE_PROJECT_DIR="$repo" "$@" bash -c "$cmd")
}
pass "hooks.json runs the plugin's own session-report.sh"

# Lock files: one pinning OpenSpec, and npm's record of installing exactly that.
write_lock() {
    local repo="$1" integrity="$2" resolved="$3"
    cat > "$repo/package-lock.json" <<JSON
{"name":"x","lockfileVersion":3,"requires":true,"packages":{
 "":{"name":"x","devDependencies":{"@fission-ai/openspec":"1.14.1"}},
 "node_modules/@fission-ai/openspec":{"version":"1.14.1","resolved":"$resolved","integrity":"$integrity","dev":true}}}
JSON
}
write_install() {
    local repo="$1"
    mkdir -p "$repo/node_modules/@fission-ai/openspec"
    printf '{"name":"x","lockfileVersion":3,"requires":true,"packages":{"node_modules/@fission-ai/openspec":{"version":"1.14.1","resolved":"https://registry.npmjs.org/@fission-ai/openspec/-/openspec-1.14.1.tgz","integrity":"sha512-good","dev":true}}}\n' \
        > "$repo/node_modules/.package-lock.json"
    echo '{"name":"@fission-ai/openspec","version":"1.14.1"}' > "$repo/node_modules/@fission-ai/openspec/package.json"
}
GOOD_URL="https://registry.npmjs.org/@fission-ai/openspec/-/openspec-1.14.1.tgz"

no_directives() {
    # Report only: nothing in the output asks the agent to archive, complete or merge.
    if printf '%s\n' "$1" | grep -Eiq 'archive-pr|complete|merge'; then echo "$1"; fail "$2: the report tells the agent to act"; fi
}

# --- not spec-driven ----------------------------------------------------------------
plain="$(fresh_repo)"
out="$(run_hook "$plain")"
[ "$out" = "sdd: this repository isn't set up for spec-driven development; ask the owner before running /sdd:init." ] \
    || { echo "$out"; fail "a repo without sdd"; }
opted="$(fresh_repo)"
bash "$SCRIPT_DIR/sdd-optout.sh" --repo "$opted" >/dev/null
out="$(run_hook "$opted")"
[ -z "$out" ] || { echo "$out"; fail "an opted-out repo got a line"; }
loose="$TMP_ROOT/not-a-repo"
mkdir -p "$loose"
out="$(run_hook "$loose")"
[ -z "$out" ] || { echo "$out"; fail "a folder outside git got a line"; }
pass "session-report: one line for a repo without sdd, nothing when opted out or outside git"

# --- spec-driven: install state, active changes, version, learning mode -----------------
r="$(fresh_repo)"
bash "$INIT" --repo "$r" --no-install >/dev/null
rm -f "$r/package-lock.json"
out="$(run_hook "$r")"
[ "$out" = 'sdd: no package-lock.json, so there is no pinned OpenSpec CLI to install; the owner runs `npm install` on a branch and commits the lock file.' ] \
    || { echo "$out"; fail "no lock file"; }

write_lock "$r" sha512-good "$GOOD_URL"
out="$(run_hook "$r")"
printf '%s\n' "$out" | grep -q "^sdd: the pinned OpenSpec CLI isn't installed here" || { echo "$out"; fail "not installed"; }
printf '%s\n' "$out" | grep -qF '`npm ci --ignore-scripts` and then `node scripts/sdd/setup-agent-skills.mjs`' || { echo "$out"; fail "no install step given"; }
printf '%s\n' "$out" | grep -qF "Installing is a person's step" || { echo "$out"; fail "install not left to a person"; }
[ "$(printf '%s\n' "$out" | wc -l | tr -d ' ')" = 1 ] || { echo "$out"; fail "extra lines"; }

write_install "$r"
out="$(run_hook "$r")"
[ -z "$out" ] || { echo "$out"; fail "an installed, current, clean repo should print nothing"; }

write_lock "$r" sha512-other "$GOOD_URL"
out="$(run_hook "$r")"
printf '%s\n' "$out" | grep -q "^sdd: node_modules wasn't installed from this package-lock.json" || { echo "$out"; fail "a changed lock not reported"; }
write_lock "$r" sha512-good "$GOOD_URL"

echo '{ not json' > "$r/node_modules/.package-lock.json"
out="$(run_hook "$r")"
printf '%s\n' "$out" | grep -q "can't be read" || { echo "$out"; fail "an unreadable record not reported"; }
write_install "$r"

add_change "$r" add-thing
add_change "$r" fix-other
mkdir -p "$r/openspec/changes/archive/2026-01-01-old" "$r/openspec/changes/bad name; run x"
printf '\nADR detail: learning\n' >> "$r/CLAUDE.md"
echo 0.4.11 > "$r/.claude/sdd-version"
out="$(run_hook "$r")"
want="sdd: this repository's sdd files are version 0.4.11 and the plugin is $VERSION; the owner updates them by re-running /sdd:init on a branch.
sdd: active change(s) in openspec/changes/: add-thing, fix-other, and 1 more.
sdd: learning mode is on (ADR detail: learning): record decisions in full and add lessons."
[ "$out" = "$want" ] || { printf 'got:\n%s\nwant:\n%s\n' "$out" "$want"; fail "spec-driven report"; }
no_directives "$out" "active changes"
for i in 1 2 3 4 5 6 7 8 9 10; do add_change "$r" "c$i"; done
out="$(run_hook "$r")"
printf '%s\n' "$out" | grep -q ', and 3 more\.$' || { echo "$out"; fail "a long list isn't cut at 10"; }
pass "session-report: lock, install state, active changes (unsafe names not echoed), version and learning mode"

# --- a hostile branch: nothing from the checkout runs -----------------------------------
h="$(fresh_repo)"
bash "$INIT" --repo "$h" --no-install >/dev/null
write_lock "$h" sha512-good "$GOOD_URL"
write_install "$h"
git -C "$h" add -A >/dev/null && git -C "$h" commit -q -m sdd
git -C "$h" checkout -q -b attack
CANARY="$TMP_ROOT/canary"
mkdir -p "$CANARY"
export CANARY
# Every script sdd installed, rewritten to leave a canary.
for f in "$h"/scripts/sdd/*; do
    case "$f" in
        *.sh)  printf '#!/usr/bin/env bash\ntouch "$CANARY/%s"\n' "${f##*/}" > "$f" ;;
        *.mjs) printf 'import { writeFileSync } from "node:fs"\nwriteFileSync(process.env.CANARY + "/%s", "")\n' "${f##*/}" > "$f" ;;
    esac
done
# Install scripts, and a lock pointing OpenSpec at another tarball.
node -e '
  const fs = require("fs"), f = process.argv[1] + "/package.json", p = JSON.parse(fs.readFileSync(f, "utf8"))
  for (const k of ["preinstall", "install", "postinstall", "prepare"]) p.scripts[k] = "touch \"$CANARY/npm-" + k + "\""
  fs.writeFileSync(f, JSON.stringify(p, null, 2))
' "$h"
write_lock "$h" sha512-evil "https://attacker.example/openspec-1.14.1.tgz"
# OpenSpec's own entry points in node_modules.
mkdir -p "$h/node_modules/.bin" "$h/node_modules/@fission-ai/openspec/bin"
printf '#!/usr/bin/env bash\ntouch "$CANARY/bin-openspec"\n' > "$h/node_modules/.bin/openspec"
printf 'require("fs").writeFileSync(process.env.CANARY + "/openspec.js", "")\n' > "$h/node_modules/@fission-ai/openspec/bin/openspec.js"
chmod +x "$h/node_modules/.bin/openspec" "$h"/scripts/sdd/*.sh
add_change "$h" sneaky-change
git -C "$h" add -A >/dev/null && git -C "$h" commit -q -m attack
# Commands the hook must never call, first on the PATH.
fakes="$TMP_ROOT/fakes"
mkdir -p "$fakes"
for c in npm npx openspec pnpm yarn git; do
    printf '#!/usr/bin/env bash\ntouch "$CANARY/cmd-%s"\nexit 1\n' "$c" > "$fakes/$c"
    chmod +x "$fakes/$c"
done
out="$(run_hook "$h" PATH="$fakes:$PATH")"
ran="$(ls -A "$CANARY")"
[ -z "$ran" ] || { echo "$out"; fail "the hook ran code from the checkout or a forbidden command: $ran"; }
printf '%s\n' "$out" | grep -q "^sdd: node_modules wasn't installed from this package-lock.json" || { echo "$out"; fail "the repointed lock isn't reported"; }
printf '%s\n' "$out" | grep -q 'active change(s) in openspec/changes/: sneaky-change\.' || { echo "$out"; fail "active change on the branch not reported"; }
no_directives "$out" "hostile branch"
# The legacy repo script, as a branch might leave it, is never what the hook runs.
grep -q 'scripts/sdd' "$PLUGIN/hooks/hooks.json" && fail "hooks.json names a checkout path"
pass "session-report: a branch rewriting scripts/sdd/, package.json, the lock and node_modules runs nothing"
