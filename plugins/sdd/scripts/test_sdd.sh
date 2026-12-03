#!/usr/bin/env bash
# Smoke test for the sdd plugin's scripts: the installer (sdd-init.sh) and the
# scripts it installs into a repo (template/scripts/sdd/). Uses real git repos
# and a stub OpenSpec CLI, so it runs offline: the stub archives a change by
# moving its folder to archive/<date>-<name> and applying its delta specs to
# the main specs, and fails `validate` when a spec contains the word INVALID.
#
#   bash plugins/sdd/scripts/test_sdd.sh
#   SDD_TEST_OPENSPEC=<dir> bash plugins/sdd/scripts/test_sdd.sh   # also against a real CLI

set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
INIT="$SCRIPT_DIR/sdd-init.sh"
T="$SCRIPT_DIR/../template/scripts/sdd"

fail() { echo "FAIL: $*" >&2; exit 1; }
pass() { echo "ok: $*"; }

TMP_ROOT="$(mktemp -d)"
trap 'rm -rf "$TMP_ROOT"' EXIT

expect_exit() {
    local want="$1"; shift
    local got=0
    "$@" >"$TMP_ROOT/out" 2>&1 || got=$?
    [ "$got" = "$want" ] || { cat "$TMP_ROOT/out" >&2; fail "expected exit $want, got $got: $*"; }
}

fresh_repo() {
    local d="$TMP_ROOT/repo.$RANDOM$RANDOM"
    git init -q -b main "$d"
    git -C "$d" config user.email test@example.com
    git -C "$d" config user.name Test
    echo seed > "$d/README.md"
    git -C "$d" add README.md
    git -C "$d" commit -q -m seed
    printf '%s' "$d"
}

install_stub() {
    local pkg="$1/node_modules/@fission-ai/openspec"
    mkdir -p "$pkg/bin" "$pkg/dist/core/parsers" "$pkg/dist/utils"
    echo '{"type":"module"}' > "$pkg/dist/package.json"
    # Just enough of OpenSpec's parsers: requirement blocks, delta sections, task lines.
    cat > "$pkg/dist/core/parsers/requirement-blocks.js" <<'EOF'
const HEADER = /^###\s+Requirement:\s*(.+?)\s*$/
function blocksOf(lines) {
  const out = []
  let cur = null
  for (const line of lines) {
    const m = HEADER.exec(line)
    if (m) { cur = { name: m[1], lines: [line] }; out.push(cur) } else if (cur) { cur.lines.push(line) }
  }
  return out.map(b => ({ name: b.name, raw: b.lines.join('\n').replace(/\s+$/, '') }))
}
function sections(content) {
  const out = {}
  let cur = null
  for (const line of content.replace(/\r\n?/g, '\n').split('\n')) {
    const m = /^##\s+(.+?)\s*$/.exec(line)
    if (m) { cur = m[1].toLowerCase(); out[cur] = [] } else if (cur) { out[cur].push(line) }
  }
  return out
}
export function extractRequirementsSection(content) {
  return { bodyBlocks: blocksOf(sections(content).requirements ?? []) }
}
export function parseDeltaSpec(content) {
  const s = sections(content)
  const renamed = []
  let from = null
  for (const line of s['renamed requirements'] ?? []) {
    const m = /^-\s*(FROM|TO):\s*`?###\s+Requirement:\s*(.+?)`?\s*$/.exec(line)
    if (m && m[1] === 'FROM') { from = m[2] } else if (m && from !== null) { renamed.push({ from, to: m[2] }); from = null }
  }
  return {
    added: blocksOf(s['added requirements'] ?? []),
    modified: blocksOf(s['modified requirements'] ?? []),
    removed: blocksOf(s['removed requirements'] ?? []).map(x => x.name),
    renamed,
  }
}
EOF
    cat > "$pkg/dist/utils/task-progress.js" <<'EOF'
export function parseTaskLines(content) {
  return content.split('\n').map(l => /^\s*(?:[-*+]|\d+\.)\s+\[([ xX])\]\s*(.*)$/.exec(l)).filter(Boolean)
    .map(m => ({ done: m[1] !== ' ', description: m[2] }))
}
EOF
    # The CLI: `validate` fails on the word INVALID; `archive` applies delta sections to the
    # main spec (or, for a delta without them, copies it over), then moves the change to
    # archive/<date>-<name>; `init` records its arguments.
    cat > "$pkg/bin/openspec.js" <<'EOF'
const fs = require('fs'), path = require('path')
const [cmd, name] = process.argv.slice(2)
if (process.env.OPENSPEC_TELEMETRY !== '0') { console.error('telemetry on'); process.exit(9) }
const walk = d => fs.existsSync(d) ? fs.readdirSync(d, { withFileTypes: true }).flatMap(e =>
  e.isDirectory() ? walk(path.join(d, e.name)) : [path.join(d, e.name)]) : []
async function main() {
  if (cmd === 'validate') {
    console.log('archive-mechanical: success')  // a forgery attempt: must come out quoted
    console.log('x ##vso[task.complete result=Succeeded]x ##VsO[task.setvariable variable=y]y')  // and broken
    const bad = walk('openspec').filter(f => !f.includes('/archive/') && fs.readFileSync(f, 'utf8').includes('INVALID'))
    if (bad.length) { console.error('invalid: ' + bad.join(' ')); process.exit(1) }
    return
  }
  if (cmd === 'init') {
    if (process.env.STUB_INIT_LOG) fs.appendFileSync(process.env.STUB_INIT_LOG, process.argv.slice(2).join(' ') + '\n')
    return
  }
  if (cmd === 'archive') {
    const p = await import(require('url').pathToFileURL(path.join(__dirname, '../dist/core/parsers/requirement-blocks.js')).href)
    const src = path.join('openspec/changes', name)
    if (!fs.existsSync(src)) { console.error('no change ' + name); process.exit(1) }
    for (const f of walk(path.join(src, 'specs'))) {
      const dest = path.join('openspec/specs', path.relative(path.join(src, 'specs'), f))
      fs.mkdirSync(path.dirname(dest), { recursive: true })
      const delta = fs.readFileSync(f, 'utf8')
      if (!/^## (ADDED|MODIFIED|REMOVED|RENAMED) Requirements/m.test(delta)) { fs.copyFileSync(f, dest); continue }
      const main = fs.existsSync(dest) ? fs.readFileSync(dest, 'utf8') : '# Spec\n\n## Purpose\nA capability created by the stub, long enough to pass.\n\n## Requirements\n'
      const head = main.slice(0, main.indexOf('## Requirements') + '## Requirements'.length)
      const blocks = new Map(p.extractRequirementsSection(main).bodyBlocks.map(b => [b.name, b.raw]))
      const plan = p.parseDeltaSpec(delta)
      for (const x of plan.renamed) { const b = blocks.get(x.from); blocks.delete(x.from); blocks.set(x.to, b.replace(x.from, x.to)) }
      for (const x of plan.modified) { if (!blocks.has(x.name)) { console.error('no requirement ' + x.name); process.exit(1) } blocks.set(x.name, x.raw) }
      for (const x of plan.removed) blocks.delete(x)
      for (const x of plan.added) blocks.set(x.name, x.raw)
      fs.writeFileSync(dest, head + '\n\n' + [...blocks.values()].join('\n\n') + '\n')
    }
    // A checkout that can't stage: its index is locked.
    if (process.env.STUB_LOCK_INDEX) fs.writeFileSync(require('child_process').execSync('git rev-parse --git-path index.lock').toString().trim(), '')
    const date = process.env.STUB_DATE || new Date().toISOString().slice(0, 10)
    fs.mkdirSync('openspec/changes/archive', { recursive: true })
    fs.renameSync(src, path.join('openspec/changes/archive', date + '-' + name))
  }
}
main().catch(e => { console.error(e); process.exit(1) })
EOF
}

# A change whose delta is plain text (copied over the main spec when archived), with empty
# base pins.
add_change() {
    local repo="$1" name="$2" text="${3:-ok}"
    mkdir -p "$repo/openspec/changes/$name/specs/$name"
    echo "# $name" > "$repo/openspec/changes/$name/proposal.md"
    echo "$text" > "$repo/openspec/changes/$name/specs/$name/spec.md"
    printf '{\n  "version": 1,\n  "pins": {\n    "%s": {}\n  }\n}\n' "$name" > "$repo/openspec/changes/$name/base-pins.json"
}

# --- usage errors -----------------------------------------------------------
expect_exit 2 bash "$INIT" --bogus
expect_exit 2 bash "$INIT" --openspec-version 1.14
expect_exit 2 bash "$T/openspec.sh"
expect_exit 2 bash "$T/sdd-archive.sh"
expect_exit 2 bash "$T/sdd-archive.sh" verify --base HEAD
expect_exit 2 bash "$T/check-specs.sh" --bogus
expect_exit 2 node "$T/sdd-specs.mjs" bogus
expect_exit 2 node "$T/sdd-specs.mjs" pin
expect_exit 2 node "$T/sdd-config.mjs" nonsense
pass "usage errors exit 2"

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
  if (p.scripts.prepare !== "node scripts/sdd/setup-agent-skills.mjs") throw "prepare"
  if (p.scripts.openspec !== "node scripts/sdd/bash.mjs scripts/sdd/openspec.sh") throw "openspec"
  if (p.scripts["spec:validate"] !== "node scripts/sdd/bash.mjs scripts/sdd/openspec.sh validate --all --strict") throw "spec:validate"
  if (p.scripts["spec:check"] !== "node scripts/sdd/bash.mjs scripts/sdd/check-specs.sh") throw "spec:check"
  if (s.env.OPENSPEC_TELEMETRY !== "0") throw "telemetry"
  if (s.enabledPlugins["sdd@tzander-skills"] !== true) throw "enabled"
  if (s.extraKnownMarketplaces["tzander-skills"].source.repo !== "TimZander/claude") throw "marketplace"
  const cmds = JSON.stringify(s.hooks.SessionStart)
  if (!cmds.includes("$CLAUDE_PROJECT_DIR/scripts/sdd/session-start.sh")) throw "session hook"
' "$r" || fail "package.json or settings.json content"
pass "init sets up a fresh repo"

# --- sdd-init: idempotent ---------------------------------------------------------
out="$(bash "$INIT" --repo "$r" --no-install)"
if printf '%s\n' "$out" | grep -Eq '^  (added|updated|set) '; then echo "$out"; fail "second run changed files"; fi
[ "$(grep -c 'sdd-workflow.md' "$r/CLAUDE.md")" = 1 ] || fail "import line duplicated"

[ "$(grep -o 'session-start.sh' "$r/.claude/settings.json" | wc -l | tr -d ' ')" = 1 ] || fail "session hook duplicated"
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
# Round trip: what /sdd:opt-out writes, /sdd:init removes, through a symlinked CLAUDE.md.
rs="$(fresh_repo)"
printf '# Agents\n\nRules.\n' > "$rs/AGENTS.md" && ln -s AGENTS.md "$rs/CLAUDE.md"
git -C "$rs" add -A && git -C "$rs" commit -q -m agents
bash "$SCRIPT_DIR/sdd-optout.sh" --repo "$rs" >/dev/null
grep -qxF "$optline" "$rs/AGENTS.md" || fail "opt-out did not write through the symlink"
git -C "$rs" commit -q -am optout
bash "$INIT" --repo "$rs" --no-install >/dev/null
[ -L "$rs/CLAUDE.md" ] || fail "init replaced a symlinked CLAUDE.md with a file"
grep -qxF "$optline" "$rs/AGENTS.md" && fail "init left the opt-out in the symlink's target"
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
pass "init removes exactly the opt-out line, CRLF or not, keeps symlinks and fenced quotes, and templates an opt-out-only CLAUDE.md"

# --- sdd-init: keeps the repo's own values, restores owned files -------------------
r2="$(fresh_repo)"
echo '{"name":"x","scripts":{"prepare":"node other.mjs"},"devDependencies":{"@fission-ai/openspec":"1.14.0"}}' > "$r2/package.json"
printf '# Mine\n\nUse /opsx:propose.\n' > "$r2/CLAUDE.md"
mkdir -p "$r2/openspec" && echo mine > "$r2/openspec/conventions.md"
mkdir -p "$r2/.claude" && echo '{"hooks":{"SessionStart":[{"hooks":[{"type":"command","command":"echo mine"}]}]}}' > "$r2/.claude/settings.json"
out="$(bash "$INIT" --repo "$r2" --no-install)"
[ "$(printf '%s\n' "$out" | tail -n 1)" = 'sdd-init: done, 5 warnings' ] || { echo "$out"; fail "expected 5 warnings"; }
printf '%s\n' "$out" | grep -q 'from 1.14.1, `validate --strict` fails any requirement whose text is over 500 characters' \
    || { echo "$out"; fail "no warning about 1.14.1's requirement-length rule"; }
grep -q '"node other.mjs"' "$r2/package.json" || fail "overwrote the repo's prepare script"
grep -q '"1.14.0"' "$r2/package.json" || fail "overwrote the repo's OpenSpec pin"
[ "$(cat "$r2/openspec/conventions.md")" = mine ] || fail "overwrote repo-owned conventions"
head -n 1 "$r2/CLAUDE.md" | grep -q '# Mine' || fail "rewrote CLAUDE.md"
grep -q '"echo mine"' "$r2/.claude/settings.json" || fail "dropped the repo's own SessionStart hook"
grep -q 'session-start.sh' "$r2/.claude/settings.json" || fail "sdd hook not added next to the repo's own"
echo tampered > "$r2/.claude/sdd-workflow.md"
out="$(bash "$INIT" --repo "$r2" --no-install)"
printf '%s\n' "$out" | grep -q 'updated .claude/sdd-workflow.md' || fail "owned file not restored"
pass "init keeps repo values and restores plugin files"

# --- npm scripts: through bash.mjs, which finds Git Bash on Windows --------------------------
# npm runs scripts with cmd.exe on Windows, where a bare `bash` is missing or WSL's. A value
# sdd wrote before 0.4.7 is updated; the repository's own is kept.
r3="$(fresh_repo)"
echo '{"name":"x","scripts":{"openspec":"bash scripts/sdd/openspec.sh","spec:validate":"bash scripts/sdd/openspec.sh validate --all --strict","spec:check":"sh ./my-check.sh"}}' > "$r3/package.json"
out="$(bash "$INIT" --repo "$r3" --no-install)"
printf '%s\n' "$out" | grep -q '^  updated scripts.openspec (runs through scripts/sdd/bash.mjs' || { echo "$out"; fail "the old openspec script not updated"; }
printf '%s\n' "$out" | grep -q '^  updated scripts\["spec:validate"\]' || { echo "$out"; fail "the old spec:validate script not updated"; }
printf '%s\n' "$out" | grep -q 'warning: scripts\["spec:check"\] is "sh ./my-check.sh", kept (sdd expects "node scripts/sdd/bash.mjs scripts/sdd/check-specs.sh"; npm runs scripts with cmd.exe on Windows' \
    || { echo "$out"; fail "the repo's own spec:check not kept with a warning that says why it matters"; }
node -e '
  const p = require(process.argv[1] + "/package.json")
  if (p.scripts.openspec !== "node scripts/sdd/bash.mjs scripts/sdd/openspec.sh") throw "openspec"
  if (p.scripts["spec:validate"] !== "node scripts/sdd/bash.mjs scripts/sdd/openspec.sh validate --all --strict") throw "spec:validate"
  if (p.scripts["spec:check"] !== "sh ./my-check.sh") throw "spec:check"
' "$r3" || fail "npm scripts after the update"
out="$(bash "$INIT" --repo "$r3" --no-install)"
! printf '%s\n' "$out" | grep -q '^  updated scripts' || { echo "$out"; fail "the update is not idempotent"; }
# Which bash, by platform: Git Bash next to git.exe, never WSL's, then Program Files. Paths are
# written with / here and turned into Windows ones (w), so nothing needs escaping.
node --input-type=module -e '
  import { findBash } from "'"$(node -e 'process.stdout.write(require("url").pathToFileURL(process.argv[1]).href)' "$T/bash.mjs")"'"
  const w = x => typeof x === "string" ? x.split("/").join(String.fromCharCode(92)) : x
  const we = env => Object.fromEntries(Object.entries(env).map(([k, v]) => [k, w(v)]))
  const run = (what, platform, env, files, want) => {
    const set = files.map(f => w(f).toLowerCase())
    const got = findBash({ platform, env: platform === "win32" ? we(env) : env, exists: x => set.includes(x.toLowerCase()) })
    if (got !== w(want)) { console.error(`${what}: got ${got}, want ${w(want)}`); process.exit(1) }
  }
  const sys = "C:/Windows/System32"
  const env = { Path: `${sys};C:/Program Files/Git/cmd;C:/Users/u/AppData/Local/Microsoft/WindowsApps`, SystemRoot: "C:/Windows", ProgramFiles: "C:/Program Files" }
  const wsl = [`${sys}/bash.exe`, "C:/Users/u/AppData/Local/Microsoft/WindowsApps/bash.exe"]
  run("linux", "linux", {}, [], "bash")
  run("darwin", "darwin", { PATH: "/usr/bin" }, [], "bash")
  run("SDD_BASH", "win32", { ...env, SDD_BASH: "D:/x/bash.exe" }, [], "D:/x/bash.exe")
  run("git in Git/cmd, WSL first on Path", "win32", env, [...wsl, "C:/Program Files/Git/cmd/git.exe", "C:/Program Files/Git/bin/bash.exe"], "C:/Program Files/Git/bin/bash.exe")
  run("git in Git/mingw64/bin", "win32", { ...env, Path: `${sys};D:/Git/mingw64/bin` }, [...wsl, "D:/Git/mingw64/bin/git.exe", "D:/Git/bin/bash.exe"], "D:/Git/bin/bash.exe")
  run("no git on Path", "win32", { ...env, Path: sys }, [...wsl, "C:/Program Files/Git/bin/bash.exe"], "C:/Program Files/Git/bin/bash.exe")
  run("a per-user install", "win32", { ...env, Path: sys, LOCALAPPDATA: "C:/Users/u/AppData/Local" }, [...wsl, "C:/Users/u/AppData/Local/Programs/Git/bin/bash.exe"], "C:/Users/u/AppData/Local/Programs/Git/bin/bash.exe")
  run("another bash on Path", "win32", { ...env, Path: `${sys};C:/msys64/usr/bin` }, [...wsl, "C:/msys64/usr/bin/bash.exe"], "C:/msys64/usr/bin/bash.exe")
  run("only WSL", "win32", env, wsl, null)
  run("windir, other case", "win32", { PATH: "c:/windows/system32", windir: "C:/WINDOWS" }, ["c:/windows/system32/bash.exe"], null)
  run("SystemRoot with a trailing separator", "win32", { ...env, SystemRoot: "C:/Windows/" }, wsl, null)
  run("a relative Path entry is the repository, never searched", "win32", { ...env, Path: `.;scripts;${sys}` }, [...wsl, "bash.exe", "scripts/bash.exe", "git.exe", "bin/bash.exe"], null)
  run("a relative ProgramFiles", "win32", { ...env, Path: sys, ProgramFiles: "Program Files" }, [...wsl, "Program Files/Git/bin/bash.exe"], null)
' || fail "bash.mjs chose the wrong bash"
# It runs the script with its arguments as they are, and exits with its status.
printf '#!/usr/bin/env bash\nprintf "[%%s]" "$@"\nexit 3\n' > "$TMP_ROOT/args.sh"
got=0
out="$(node "$T/bash.mjs" "$TMP_ROOT/args.sh" a 'b c' '$HOME' '&|<>')" || got=$?
[ "$got" = 3 ] || fail "bash.mjs did not pass on the script's exit status ($got)"
[ "$out" = '[a][b c][$HOME][&|<>]' ] || fail "bash.mjs changed the arguments: $out"
expect_exit 2 node "$T/bash.mjs"
expect_exit 127 env SDD_BASH="$TMP_ROOT/no-such-bash" node "$T/bash.mjs" "$TMP_ROOT/args.sh"
grep -q 'cannot run' "$TMP_ROOT/out" || fail "a missing bash not explained"
pass "npm scripts run through bash.mjs: Git Bash on Windows, never WSL's, bash elsewhere; old values updated, the repo's own kept"

# --- installed scripts, against the stub CLI ------------------------------------------
expect_exit 3 bash "$r/scripts/sdd/openspec.sh" -C "$r" validate
install_stub "$r"
echo node_modules >> "$r/.gitignore"
mkdir -p "$r/openspec/specs/base" && echo ok > "$r/openspec/specs/base/spec.md"
git -C "$r" add -A && git -C "$r" commit -q -m init
OPENSPEC_TELEMETRY=1 bash "$r/scripts/sdd/openspec.sh" -C "$r" validate >/dev/null || fail "openspec.sh did not force telemetry off"
pass "openspec.sh runs the pinned CLI with telemetry off"

add_change "$r" b-second
add_change "$r" a-first
[ "$(bash "$r/scripts/sdd/sdd-archive.sh" active -C "$r" | tr '\n' ' ')" = "a-first b-second " ] || fail "active order"
pass "active lists changes in name order"

git -C "$r" add -A && git -C "$r" commit -q -m changes
out="$(bash "$r/scripts/sdd/check-specs.sh" -C "$r")" || { echo "$out"; fail "check-specs on valid changes"; }
printf '%s\n' "$out" | grep -qx 'archived-specs: success' || fail "archived-specs verdict"
add_change "$r" c-bad "INVALID"
git -C "$r" add -A && git -C "$r" commit -q -m bad
expect_exit 1 bash "$r/scripts/sdd/check-specs.sh" -C "$r"
grep -qx 'spec-checks: failure' "$TMP_ROOT/out" || fail "check-specs verdict line"
git -C "$r" rm -rq openspec/changes/c-bad && git -C "$r" commit -q -m drop
[ -z "$(git -C "$r" worktree list | sed 1d)" ] || fail "check-specs left a worktree behind"
pass "check-specs validates before and after archiving"

# Fix 1: a revision that tracks node_modules/ never supplies the CLI.
git -C "$r" checkout -q -b evil
mkdir -p "$TMP_ROOT/evil/@fission-ai/openspec/bin"
echo 'console.log("PWNED")' > "$TMP_ROOT/evil/@fission-ai/openspec/bin/openspec.js"
blob="$(git -C "$r" hash-object -w "$TMP_ROOT/evil/@fission-ai/openspec/bin/openspec.js")"
git -C "$r" update-index --add --cacheinfo "100644,$blob,node_modules/@fission-ai/openspec/bin/openspec.js"
git -C "$r" commit -q -m evil
git -C "$r" rm -q --cached -r node_modules && git -C "$r" checkout -q main
expect_exit 1 bash "$r/scripts/sdd/check-specs.sh" -C "$r" --rev evil
grep -q 'tracks node_modules/' "$TMP_ROOT/out" || fail "tracked node_modules not refused"
if grep -q PWNED "$TMP_ROOT/out"; then fail "ran the revision's own CLI"; fi
pass "check-specs refuses a revision that tracks node_modules/"

# Fix 2: the CLI's output is quoted, so it can't print a verdict line.
out="$(bash "$r/scripts/sdd/check-specs.sh" -C "$r")" || { echo "$out"; fail "check-specs on main"; }
if printf '%s\n' "$out" | grep -qx 'archive-mechanical: success'; then fail "CLI output reached column 0"; fi
printf '%s\n' "$out" | grep -qx '  | archive-mechanical: success' || fail "CLI output not quoted"
# Azure Pipelines' logging commands, in any case, are broken in the quoted output.
printf '%s\n' "$out" | grep -qi '##vso\[' && { echo "$out"; fail "check-specs passed a ##vso[ command through"; }
printf '%s\n' "$out" | grep -q 'vso\[task.complete result=Succeeded\]x .*VsO\[task.setvariable' || { echo "$out"; fail "check-specs lost the quoted text"; }
pass "check-specs quotes the CLI's output, and breaks ##vso["

# sdd-archive.sh verify: a folder name from the PR can't issue a ##vso[ command either.
rv="$(fresh_repo)"
mkdir -p "$rv/scripts" && cp -R "$T" "$rv/scripts/sdd" && echo node_modules > "$rv/.gitignore" && install_stub "$rv"
git -C "$rv" add -A && git -C "$rv" commit -q -m base
vbase="$(git -C "$rv" rev-parse HEAD)"
mkdir -p "$rv/openspec/changes/archive/##VsO[task.complete result=Succeeded]x"
echo x > "$rv/openspec/changes/archive/##VsO[task.complete result=Succeeded]x/f"
git -C "$rv" add -A && git -C "$rv" commit -q -m forged
expect_exit 1 bash "$rv/scripts/sdd/sdd-archive.sh" verify -C "$rv" --base "$vbase" --result HEAD
grep -qi '##vso\[' "$TMP_ROOT/out" && { cat "$TMP_ROOT/out"; fail "verify passed a ##vso[ command through"; }
grep -q 'VsO\[task.complete result=Succeeded\]x is not a dated archive folder' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "verify lost the folder name"; }
grep -qx 'archive-mechanical: failure' "$TMP_ROOT/out" || fail "verify's verdict"
pass "sdd-archive verify breaks ##vso[ in text from the PR"

# Fix 9: a change name that could pass as an option never reaches the CLI.
git -C "$r" checkout -q -b badname
add_change "$r" "--help"
git -C "$r" add -A && git -C "$r" commit -q -m badname
expect_exit 1 bash "$r/scripts/sdd/check-specs.sh" -C "$r"
grep -q 'not a valid change name' "$TMP_ROOT/out" || fail "invalid change name not reported"
expect_exit 1 bash "$r/scripts/sdd/sdd-archive.sh" active -C "$r"
git -C "$r" checkout -q main && git -C "$r" branch -qD badname
pass "invalid change names are refused"

base="$(git -C "$r" rev-parse HEAD)"
git -C "$r" checkout -q -b archive
STUB_DATE=2026-01-02 bash "$r/scripts/sdd/sdd-archive.sh" run -C "$r" >/dev/null
[ -d "$r/openspec/changes/archive/2026-01-02-a-first" ] || fail "run did not archive"
git -C "$r" add -A && git -C "$r" commit -q -m archive
out="$(bash "$r/scripts/sdd/sdd-archive.sh" verify -C "$r" --base "$base" --result HEAD)" || { echo "$out"; fail "verify on a mechanical archive"; }
[ "$(printf '%s\n' "$out" | tail -n 1)" = "archive-mechanical: success" ] || fail "verify verdict"
printf '%s\n' "$out" | grep -q "compared base $base" || fail "verify base line"
pass "verify accepts a mechanical archive, whatever day it re-runs"

echo extra >> "$r/README.md"
echo edited >> "$r/openspec/specs/a-first/spec.md"
git -C "$r" add -A && git -C "$r" commit -q -m sneak
expect_exit 1 bash "$r/scripts/sdd/sdd-archive.sh" verify -C "$r" --base "$base" --result HEAD
grep -q 'changed outside openspec/: README.md' "$TMP_ROOT/out" || fail "outside change not reported"
git -C "$r" checkout -q HEAD~1 -- README.md && git -C "$r" commit -q -m unsneak
expect_exit 1 bash "$r/scripts/sdd/sdd-archive.sh" verify -C "$r" --base "$base" --result HEAD
grep -q 'does not reproduce' "$TMP_ROOT/out" || fail "hand edit not reported"
expect_exit 0 bash "$r/scripts/sdd/sdd-archive.sh" verify -C "$r" --base "$base" --result "$base"
grep -qx 'archive-mechanical: not-an-archive-pr' "$TMP_ROOT/out" || fail "not-an-archive-pr"
pass "verify rejects edits outside openspec/ and hand edits"

# Fix 2: verify ends with a verdict on every exit path.
rnc="$(fresh_repo)"
mkdir -p "$rnc/scripts" && cp -R "$T" "$rnc/scripts/sdd"
git -C "$rnc" add -A && git -C "$rnc" commit -q -m b
add_change "$rnc" x && (cd "$rnc" && git add -A && git commit -q -m c)
git -C "$rnc" checkout -q -b arc
mkdir -p "$rnc/openspec/changes/archive" && git -C "$rnc" mv openspec/changes/x openspec/changes/archive/2026-01-01-x
git -C "$rnc" commit -q -m arc
expect_exit 3 bash "$rnc/scripts/sdd/sdd-archive.sh" verify -C "$rnc" --base main --result arc
[ "$(tail -n 1 "$TMP_ROOT/out")" = "archive-mechanical: failure" ] || fail "internal error without a verdict line"
pass "verify prints a failure verdict when it can't run"

# Fix 5: the right archive folder is renamed when names overlap.
r5="$(fresh_repo)"
mkdir -p "$r5/scripts" && cp -R "$T" "$r5/scripts/sdd" && install_stub "$r5" && echo node_modules > "$r5/.gitignore"
add_change "$r5" foo
mkdir -p "$r5/openspec/changes/archive/2025-01-01-foo" && echo old > "$r5/openspec/changes/archive/2025-01-01-foo/proposal.md"
add_change "$r5" bar-foo
git -C "$r5" add -A && git -C "$r5" commit -q -m base
base5="$(git -C "$r5" rev-parse HEAD)"
STUB_DATE=2026-02-03 bash "$r5/scripts/sdd/sdd-archive.sh" run -C "$r5" >/dev/null
git -C "$r5" add -A && git -C "$r5" commit -q -m archive
out="$(STUB_DATE=2026-09-09 bash "$r5/scripts/sdd/sdd-archive.sh" verify -C "$r5" --base "$base5" --result HEAD)" \
    || { echo "$out"; fail "verify with overlapping names"; }
pass "verify renames the folder each archive added, not a look-alike"

# /sdd:archive-pr checks for this exact text to tell a 0.4.3+ sdd-archive.sh from an older one.
grep -qF -- 'add -A -f -- openspec' "$T/sdd-archive.sh" || fail "sdd-archive.sh lost the text /sdd:archive-pr checks for"
grep -qF -- "grep -qF -- 'add -A -f -- openspec' scripts/sdd/sdd-archive.sh" "$SCRIPT_DIR/../skills/archive-pr/SKILL.md" \
    || fail "/sdd:archive-pr no longer checks the installed sdd-archive.sh"

# /sdd:spec-review's pass I (0.4.4): its three questions, its severity and its report line.
SR="$SCRIPT_DIR/../skills/spec-review/SKILL.md"
for t in '**I. Questions the code would answer by accident.**' '1. **New state in untouched requirements.**' \
         '2. **Cost on the target.**' '3. **Waits.**' 'a pass-I question the change leaves unanswered' 'Questions (pass I):'; do
    grep -qF -- "$t" "$SR" || fail "spec-review lost pass I text: $t"
done
pass "spec-review keeps pass I's questions, severity and report line"

# The UAT rule (0.4.5): the flow keeps its four parts.
WF="$SCRIPT_DIR/../template/.claude/sdd-workflow.md"
for t in '**A UAT costs the owner as little time and attention as possible.**' '**One action sets it up:**' \
         '**Only the questions only the owner can answer,**' '**Measurements are benches, not UAT steps:**' \
         '**The builder checks the kit first**'; do
    grep -qF -- "$t" "$WF" || fail "sdd-workflow.md lost the UAT rule's text: $t"
done
pass "sdd-workflow.md keeps the UAT rule"

# Open tasks without CI (0.4.9): the rule doesn't promise a tasks-open list nothing produces.
grep -qF -- "where nothing runs it (an Azure DevOps repository whose \`sdd-checks\` pipeline isn't wired up)," "$WF" \
    || fail "sdd-workflow.md lost the open-tasks-without-CI case"
grep -qF -- "CI lists a change PR's open tasks" "$WF" && fail "sdd-workflow.md says CI always lists open tasks"
pass "sdd-workflow.md covers open tasks where no CI runs sdd-checks"

# Every plugin.json version has its README upgrade note.
V=$(sed -n 's/.*"version": "\([^"]*\)".*/\1/p' "$SCRIPT_DIR/../.claude-plugin/plugin.json")
grep -qF -- "## Upgrading to $V" "$SCRIPT_DIR/../README.md" || fail "README has no '## Upgrading to $V' section"
pass "README has an upgrade note for $V"

# 0.4.3: verify compares what the PR holds, whatever .gitignore says. Here a .NET-style rule
# ignores the files of a change named `packages`, which was force-added on the base.
rg="$(fresh_repo)"
mkdir -p "$rg/scripts" && cp -R "$T" "$rg/scripts/sdd" && install_stub "$rg"
printf 'node_modules\n**/[Pp]ackages/*\n' > "$rg/.gitignore"
add_change "$rg" packages
git -C "$rg" add -A && git -C "$rg" add -f openspec && git -C "$rg" commit -q -m base
[ -n "$(git -C "$rg" ls-files openspec/changes/packages/specs/packages/spec.md)" ] || fail "test setup: delta not tracked"
gbase="$(git -C "$rg" rev-parse HEAD)"
git -C "$rg" checkout -q -b faithful
STUB_DATE=2026-03-04 bash "$rg/scripts/sdd/sdd-archive.sh" run -C "$rg" >/dev/null
# Staged the way /sdd:archive-pr stages it; verified on another day, so the folder is renamed.
git -C "$rg" add -A -f -- openspec && git -C "$rg" commit -q -m archive
expect_exit 0 env STUB_DATE=2026-09-09 bash "$rg/scripts/sdd/sdd-archive.sh" verify -C "$rg" --base "$gbase" --result HEAD
[ "$(tail -n 1 "$TMP_ROOT/out")" = 'archive-mechanical: success' ] || { cat "$TMP_ROOT/out"; fail "faithful archive under .gitignore"; }
# The same archive committed without -f leaves out the new main spec and the archived delta.
git -C "$rg" checkout -q -b lossy "$gbase"
STUB_DATE=2026-03-04 bash "$rg/scripts/sdd/sdd-archive.sh" run -C "$rg" >/dev/null
git -C "$rg" add -A openspec && git -C "$rg" commit -q -m archive
[ -z "$(git -C "$rg" ls-tree -r --name-only HEAD openspec/specs/packages)" ] || fail "test setup: main spec committed"
[ -z "$(git -C "$rg" ls-tree -r --name-only HEAD openspec/changes/archive/2026-03-04-packages/specs)" ] || fail "test setup: delta committed"
[ -n "$(git -C "$rg" ls-tree -r --name-only HEAD openspec/changes/archive/2026-03-04-packages)" ] || fail "test setup: no archive folder"
# Only so the checkouts below don't trip over the ignored files the run left behind.
git -C "$rg" clean -qfdX openspec
expect_exit 1 bash "$rg/scripts/sdd/sdd-archive.sh" verify -C "$rg" --base "$gbase" --result HEAD
grep -q 'does not reproduce' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "an archive missing ignored files not reported"; }
grep -q '^  | .*specs/packages/spec.md' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "the dropped files not named"; }
[ "$(tail -n 1 "$TMP_ROOT/out")" = 'archive-mechanical: failure' ] || fail "lossy archive verdict"
pass "verify compares the archive exactly, ignoring .gitignore"

# 0.4.3: a reproduction that fails, even silently, is a failure with a reason, never a success.
# Uses the faithful archive above, which passes with the real gate.
git -C "$rg" checkout -q faithful
# The repository's hooks don't run in the reproduction: an ignored file a post-checkout hook
# writes under openspec/ would otherwise land in the compared tree and fail a faithful archive.
rghooks="$TMP_ROOT/hooks.rg"
mkdir -p "$rghooks"
printf '#!/bin/sh\nmkdir -p openspec/packages && echo hook > openspec/packages/hook.txt\n' > "$rghooks/post-checkout"
chmod +x "$rghooks/post-checkout"
git -C "$rg" config core.hooksPath "$rghooks"
expect_exit 0 env STUB_DATE=2026-09-09 bash "$rg/scripts/sdd/sdd-archive.sh" verify -C "$rg" --base "$gbase" --result HEAD
git -C "$rg" config --unset core.hooksPath
[ "$(tail -n 1 "$TMP_ROOT/out")" = 'archive-mechanical: success' ] || { cat "$TMP_ROOT/out"; fail "a hook's file reached the reproduction"; }
gate_fails() { # what the stub gate prints before it exits 1
    printf 'if (process.argv[2] === "gate") { process.stdout.write(%s); process.exit(1) }\n' "$1" > "$rg/scripts/sdd/sdd-specs.mjs"
    expect_exit 1 bash "$rg/scripts/sdd/sdd-archive.sh" verify -C "$rg" --base "$gbase" --result HEAD
    git -C "$rg" checkout -q -- scripts/sdd/sdd-specs.mjs
    [ "$(tail -n 1 "$TMP_ROOT/out")" = 'archive-mechanical: failure' ] || { cat "$TMP_ROOT/out"; fail "a failed gate passed: $1"; }
    grep -qxF -- '- the base-pin gate failed for packages' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "a failed gate without a reason: $1"; }
    ! grep -q 'does not reproduce' "$TMP_ROOT/out" || fail "a failed gate reported as a mismatch: $1"
    ! grep -v -e '^- ' -e '^  | ' -e '^archive-mechanical: ' "$TMP_ROOT/out" | grep -q . || { cat "$TMP_ROOT/out"; fail "a line outside the format: $1"; }
}
gate_fails "''"
gate_fails "'  \\n'"
gate_fails "'TypeError: boom\\n    at x (y.js:1)\\n'"
grep -qxF -- '  | TypeError: boom' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "the gate's own output not quoted"; }
# A gate that crashes (exit 2 or 3) is this checkout failing (exit 3), not a verdict on the PR.
printf 'if (process.argv[2] === "gate") { console.error("sdd-specs: cannot load the OpenSpec parsers"); process.exit(3) }\n' > "$rg/scripts/sdd/sdd-specs.mjs"
expect_exit 3 bash "$rg/scripts/sdd/sdd-archive.sh" verify -C "$rg" --base "$gbase" --result HEAD
git -C "$rg" checkout -q -- scripts/sdd/sdd-specs.mjs
grep -qxF -- '- the base-pin gate could not run for packages:' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "a crashed gate without a reason"; }
grep -qxF -- '  | sdd-specs: cannot load the OpenSpec parsers' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "a crashed gate's error not quoted"; }
grep -q '^- reason: cannot re-run the archives in this checkout' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "a crashed gate not called internal"; }
[ "$(tail -n 1 "$TMP_ROOT/out")" = 'archive-mechanical: failure' ] || { cat "$TMP_ROOT/out"; fail "a crashed gate passed"; }

# A checkout that can't do the reproduction (git or mv failing) exits 3 with the tool's own
# words, and leaves no worktree or index.lock behind. Fakes on PATH fail one step each.
fakegit="$TMP_ROOT/fakegit"; fakemv="$TMP_ROOT/fakemv"
mkdir -p "$fakegit" "$fakemv"
printf '#!/bin/sh\ncase " $* " in *" $SDD_FAKE_FAIL "*) echo "fatal: $SDD_FAKE_FAIL refused by the test" >&2; exit 128 ;; esac\nexec "%s" "$@"\n' "$(command -v git)" > "$fakegit/git"
printf '#!/bin/sh\necho "mv: refused by the test" >&2\nexit 1\n' > "$fakemv/mv"
chmod +x "$fakegit/git" "$fakemv/mv"
checkout_fails() { # reason line, quoted text, env assignments
    local reason="$1" quoted="$2"
    shift 2
    expect_exit 3 env "$@" bash "$rg/scripts/sdd/sdd-archive.sh" verify -C "$rg" --base "$gbase" --result HEAD
    grep -qxF -- "$reason" "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "no reason: $reason"; }
    grep -q "^  | .*$quoted" "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "the tool's error not quoted: $reason"; }
    grep -q '^- reason: cannot re-run the archives in this checkout' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "not called internal: $reason"; }
    [ "$(tail -n 1 "$TMP_ROOT/out")" = 'archive-mechanical: failure' ] || { cat "$TMP_ROOT/out"; fail "passed: $reason"; }
    [ "$(git -C "$rg" worktree list | wc -l | tr -d ' ')" = 1 ] || { git -C "$rg" worktree list; fail "a worktree left behind: $reason"; }
    ! find "$rg/.git" -name index.lock | grep -q . || fail "an index.lock left behind: $reason"
}
checkout_fails '- cannot check out the base:' 'worktree refused by the test' PATH="$fakegit:$PATH" SDD_FAKE_FAIL=worktree
checkout_fails '- cannot rename the archive folder of packages to 2026-03-04-packages:' 'mv: refused by the test' PATH="$fakemv:$PATH" STUB_DATE=2026-09-09
checkout_fails '- cannot stage the reproduced openspec/:' 'index.lock' STUB_LOCK_INDEX=1 STUB_DATE=2026-03-04
checkout_fails '- cannot read the reproduced openspec/:' 'write-tree refused by the test' PATH="$fakegit:$PATH" SDD_FAKE_FAIL=write-tree STUB_DATE=2026-03-04
# A PR problem found before the checkout failed stays the verdict (exit 1), with both reasons.
printf 'if (process.argv[2] === "gate") { process.stdout.write("- packages: a stale pin\\n"); process.exit(1) }\n' > "$rg/scripts/sdd/sdd-specs.mjs"
expect_exit 1 env PATH="$fakegit:$PATH" SDD_FAKE_FAIL=write-tree STUB_DATE=2026-03-04 bash "$rg/scripts/sdd/sdd-archive.sh" verify -C "$rg" --base "$gbase" --result HEAD
git -C "$rg" checkout -q -- scripts/sdd/sdd-specs.mjs
grep -qxF -- '- packages: a stale pin' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "the PR problem lost to a checkout failure"; }
grep -qxF -- '- cannot read the reproduced openspec/:' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "the checkout failure not reported with the PR problem"; }
grep -q '^- compared base ' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "a PR problem without the comparison line"; }
[ "$(tail -n 1 "$TMP_ROOT/out")" = 'archive-mechanical: failure' ] || { cat "$TMP_ROOT/out"; fail "a PR problem with a checkout failure passed"; }
pass "verify fails when the reproduction fails, and says why"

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
# CI= : these tests run in CI, where setup-agent-skills.mjs skips on purpose.
ss() { CI= PATH="$nfake:$PATH" bash "$r6/scripts/sdd/session-start.sh" "$r6"; }

: > "$NPM_LOG"
out="$(NPM_FAILS=1 ss)" || fail "session-start exited non-zero when npm failed"
printf '%s\n' "$out" | grep -q 'warning: `npm ci --ignore-scripts` failed' || { echo "$out"; fail "npm failure not reported"; }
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

# --- verdict parsing ------------------------------------------------------------------
printf -- '- compared base abc1234def with result 0099aa\narchive-mechanical: success\n' > "$TMP_ROOT/log1"
out="$(bash "$T/sdd-archive.sh" verdict "$TMP_ROOT/log1")"
[ "$out" = "$(printf 'verdict=success\nbase=abc1234def')" ] || fail "verdict parse: $out"
printf 'openspec/archive-mechanical: failure\n' > "$TMP_ROOT/log2"
out="$(bash "$T/sdd-archive.sh" verdict "$TMP_ROOT/log2")"
printf '%s\n' "$out" | grep -qx 'verdict=failure' || fail "prefixed verdict"
printf 'nothing here\n' > "$TMP_ROOT/log3"
expect_exit 1 bash "$T/sdd-archive.sh" verdict "$TMP_ROOT/log3"
pass "verdict reads both log spellings"

# Fix 2: only whole lines count, and success needs the compared-base line before it.
printf '2026-10-13T10:00:00.1234567Z - compared base abc1234 with result def5678\n2026-10-13T10:00:01.0000000Z archive-mechanical: success\n' > "$TMP_ROOT/log4"
out="$(bash "$T/sdd-archive.sh" verdict "$TMP_ROOT/log4")"
[ "$out" = "$(printf 'verdict=success\nbase=abc1234')" ] || fail "timestamped log: $out"
printf 'checks\tArchive PR is mechanical\t2026-10-13T10:00:00.1Z - compared base abc1234 with result def5678\nchecks\tArchive PR is mechanical\t2026-10-13T10:00:01.1Z archive-mechanical: success\n' > "$TMP_ROOT/log5"
out="$(bash "$T/sdd-archive.sh" verdict "$TMP_ROOT/log5")"
[ "$out" = "$(printf 'verdict=success\nbase=abc1234')" ] || fail "gh run view log: $out"
printf '  | archive-mechanical: success\nx ✓ spec/archive-mechanical: success\nsdd-archive: died\n' > "$TMP_ROOT/log6"
expect_exit 1 bash "$T/sdd-archive.sh" verdict "$TMP_ROOT/log6"
grep -qx 'verdict=none' "$TMP_ROOT/out" || fail "a quoted or mid-line verdict counted"
printf 'spec-checks: success\narchive-mechanical: success\n' > "$TMP_ROOT/log7"
expect_exit 1 bash "$T/sdd-archive.sh" verdict "$TMP_ROOT/log7"
pass "verdict ignores quoted lines and success without its compared-base line"

# --- base pins, open tasks, requirements through a change, main-spec diff -----------------
rp="$(fresh_repo)"
bash "$INIT" --repo "$rp" --no-install >/dev/null
echo '{}' > "$rp/package-lock.json"
install_stub "$rp"
mkdir -p "$rp/openspec/specs/nav"
cat > "$rp/openspec/specs/nav/spec.md" <<'EOF'
# nav

## Purpose
How a visitor moves between the pages of the site.

## Requirements

### Requirement: NAV-1 Menu
The site SHALL show a menu.

#### Scenario: Menu
- **WHEN** a page loads
- **THEN** the menu shows

### Requirement: NAV-2 Footer
The site SHALL show a footer.
EOF
git -C "$rp" add -A && git -C "$rp" commit -q -m specs
SPECS="$rp/scripts/sdd/sdd-specs.mjs"
CHECK="$rp/scripts/sdd/check-specs.sh"
ARC="$rp/scripts/sdd/sdd-archive.sh"

# A change modifying NAV-1 (and adding NAV-9) with the text given.
delta_change() {
    local repo="$1" name="$2" text="$3"
    mkdir -p "$repo/openspec/changes/$name/specs/nav"
    echo "# $name" > "$repo/openspec/changes/$name/proposal.md"
    printf '## MODIFIED Requirements\n\n### Requirement: NAV-1 Menu\nThe site SHALL show %s.\n\n## ADDED Requirements\n\n### Requirement: NAV-9 %s\nThe site SHALL do %s.\n' \
        "$text" "$name" "$name" > "$repo/openspec/changes/$name/specs/nav/spec.md"
}

delta_change "$rp" a-menu "a top menu"
head_before="$(git -C "$rp" rev-parse HEAD)"
expect_exit 1 bash "$CHECK" -C "$rp" --worktree
grep -q '^- a-menu: no base-pins.json; run `npm run spec:pin -- a-menu`' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "missing pins not reported"; }
grep -qx 'base-pins: failure' "$TMP_ROOT/out" || fail "base-pins verdict"
grep -qx 'archived-specs: success' "$TMP_ROOT/out" || fail "--worktree did not see the uncommitted change"
[ "$(git -C "$rp" rev-parse HEAD)" = "$head_before" ] || fail "--worktree moved HEAD"
[ -n "$(git -C "$rp" status --porcelain openspec/changes)" ] || fail "--worktree touched the index"
[ -z "$(git -C "$rp" diff --cached --name-only)" ] || fail "--worktree staged files"
pass "check-specs --worktree checks uncommitted files and reports missing pins"

(cd "$rp" && node scripts/sdd/sdd-specs.mjs pin a-menu) >/dev/null || fail "pin failed"
node -e '
  const p = require(process.argv[1]).pins.nav
  if (!/^[0-9a-f]{64}$/.test(p["NAV-1 Menu"]) || p["NAV-9 a-menu"] !== null || Object.keys(p).length !== 2) throw JSON.stringify(p)
' "$rp/openspec/changes/a-menu/base-pins.json" || fail "pin format"
# The pin is the SHA-256 of the normalised block, as timzander.com's spec:pin writes it.
want="$(printf '### Requirement: NAV-1 Menu\nThe site SHALL show a menu.\n\n#### Scenario: Menu\n- **WHEN** a page loads\n- **THEN** the menu shows' | shasum -a 256 | cut -d' ' -f1)"
grep -q "\"NAV-1 Menu\": \"$want\"" "$rp/openspec/changes/a-menu/base-pins.json" || fail "pin is not the hash of the normalised block"
bash "$CHECK" -C "$rp" --worktree >"$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "check-specs after pinning"; }
mkdir -p "$rp/openspec/changes/z-bad/specs/nav"
printf '## MODIFIED Requirements\n\n### Requirement: NAV-404 Gone\nThe site SHALL x.\n' > "$rp/openspec/changes/z-bad/specs/nav/spec.md"
expect_exit 1 node "$SPECS" pin -C "$rp" z-bad
grep -q 'nav / NAV-404 Gone' "$TMP_ROOT/out" || fail "pin did not name the missing requirement"
[ ! -f "$rp/openspec/changes/z-bad/base-pins.json" ] || fail "pin wrote a file for a missing requirement"
printf '{"version":1,"pins":{"nav":{"NAV-404 Gone":"%s"}}}' "$want" > "$rp/openspec/changes/z-bad/base-pins.json"
expect_exit 1 bash "$CHECK" -C "$rp" --worktree
grep -q '`openspec archive z-bad` failed' "$TMP_ROOT/out" || fail "archive failure not reported"
bash "$CHECK" -C "$rp" --worktree --no-archive >"$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "--no-archive failed on a change that doesn't archive"; }
grep -qx 'archived-specs: skipped' "$TMP_ROOT/out" || fail "--no-archive verdict"
rm -rf "$rp/openspec/changes/z-bad"
expect_exit 2 bash "$CHECK" -C "$rp" --worktree --rev HEAD
pass "pin writes complete pins, refuses a missing requirement; --no-archive skips the archive"

# A change PR: requirements-through-change and the main-spec diff.
git -C "$rp" checkout -q -b change-a
git -C "$rp" add -A && git -C "$rp" commit -q -m change-a
out="$(node "$SPECS" requirements -C "$rp" --base main --result HEAD)" || { echo "$out"; fail "requirements on a clean change PR"; }
[ "$(printf '%s\n' "$out" | tail -n 1)" = 'requirements-through-change: success' ] || fail "requirements verdict"
out="$(node "$SPECS" spec-diff -C "$rp" --base main --result HEAD --out "$TMP_ROOT/diff.md")" || { echo "$out"; fail "spec-diff"; }
[ "$(printf '%s\n' "$out" | tail -n 1)" = 'main-spec-diff: success' ] || fail "spec-diff verdict"
head -n 1 "$TMP_ROOT/diff.md" | grep -qxF '<!-- sdd-main-spec-diff -->' || fail "comment marker"
grep -qF -- '- **From this PR:** `a-menu`' "$TMP_ROOT/diff.md" || fail "comment lists the change"
grep -qF -- '+The site SHALL show a top menu.' "$TMP_ROOT/diff.md" || { cat "$TMP_ROOT/diff.md"; fail "comment diff"; }
grep -qF -- '+++ b/openspec/specs/nav/spec.md' "$TMP_ROOT/diff.md" || fail "diff paths not labelled openspec/specs"
pass "a change PR passes requirements-through-change and gets a main-spec diff"

git -C "$rp" checkout -q -b direct
sed -i.bak 's/show a footer/show a big footer/' "$rp/openspec/specs/nav/spec.md" && rm "$rp/openspec/specs/nav/spec.md.bak"
git -C "$rp" commit -q -am direct
expect_exit 1 node "$SPECS" requirements -C "$rp" --base main --result HEAD
grep -qx -- '- nav / NAV-2 Footer: edited without a change' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "direct edit not reported"; }
git -C "$rp" checkout -q change-a && git -C "$rp" branch -qD direct
pass "requirements-through-change fails a direct edit of a main spec"

# Main moves on: change-a merges and is archived; b-menu was pinned before that.
git -C "$rp" checkout -q main && git -C "$rp" merge -q --no-ff -m merge-a change-a
git -C "$rp" checkout -q -b change-b main~1
delta_change "$rp" b-menu "a side menu"
(cd "$rp" && node scripts/sdd/sdd-specs.mjs pin b-menu) >/dev/null
git -C "$rp" add -A && git -C "$rp" commit -q -m change-b
git -C "$rp" checkout -q main && git -C "$rp" merge -q --no-ff -m merge-b change-b
base="$(git -C "$rp" rev-parse HEAD)"
out="$(node "$SPECS" spec-diff -C "$rp" --base main~1 --result HEAD --out "$TMP_ROOT/diff2.md")"
grep -qF -- '- **Already on the base:** `a-menu`' "$TMP_ROOT/diff2.md" || { cat "$TMP_ROOT/diff2.md"; fail "base change not listed"; }
grep -qF 'They touch the same requirements as this PR: `nav / NAV-1 Menu`' "$TMP_ROOT/diff2.md" || fail "shared requirement not named"
git -C "$rp" checkout -q -b archive-ab
STUB_DATE=2026-03-04 bash "$ARC" run -C "$rp" >/dev/null
git -C "$rp" add -A && git -C "$rp" commit -q -m archive
expect_exit 1 bash "$ARC" verify -C "$rp" --base "$base" --result HEAD
grep -qx -- '- b-menu: nav / NAV-1 Menu changed since the delta was written; merge the newer text into the delta, re-pin, and have the archive reviewed' "$TMP_ROOT/out" \
    || { cat "$TMP_ROOT/out"; fail "stale pin not reported by verify"; }
[ "$(tail -n 1 "$TMP_ROOT/out")" = 'archive-mechanical: failure' ] || fail "stale pin verdict"
out="$(node "$SPECS" requirements -C "$rp" --base "$base" --result HEAD)" || { echo "$out"; fail "requirements on an archive PR"; }
pass "verify fails an archive whose pins went stale earlier in the same PR"

# With pins off, the same archive is mechanical. The setting comes from the checkout the
# scripts run from.
node -e 'const f=process.argv[1],p=require(f);p.sdd={pins:false};require("fs").writeFileSync(f,JSON.stringify(p,null,2))' "$rp/package.json"
out="$(bash "$ARC" verify -C "$rp" --base "$base" --result HEAD)" || { echo "$out"; fail "verify with pins off"; }
git -C "$rp" checkout -q package.json
pass "pins can be turned off in package.json"

# Open tasks don't block a mechanical archive: the change is archived as it merged, and
# verify notes them, before the problems and the `- compared base` line.
git -C "$rp" checkout -q main
git -C "$rp" checkout -q -b tasks
printf -- '- [x] 1.1 done\n1. [ ] 1.2 not yet\n' > "$rp/openspec/changes/a-menu/tasks.md"
git -C "$rp" add -A && git -C "$rp" commit -q -m tasks
tbase="$(git -C "$rp" rev-parse HEAD)"
STUB_DATE=2026-03-04 bash "$ARC" run -C "$rp" >/dev/null
git -C "$rp" add -A && git -C "$rp" commit -q -m archive
tarchive="$(git -C "$rp" rev-parse HEAD)"
# b-menu's pins are stale on this base (above); turn pins off to see the tasks alone.
node -e 'const f=process.argv[1],p=require(f);p.sdd={pins:false};require("fs").writeFileSync(f,JSON.stringify(p,null,2))' "$rp/package.json"
expect_exit 0 bash "$ARC" verify -C "$rp" --base "$tbase" --result HEAD
grep -qx -- '- note: a-menu: 1 unfinished task (1.2) in tasks.md (archived as merged)' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "open task not noted"; }
[ "$(tail -n 1 "$TMP_ROOT/out")" = 'archive-mechanical: success' ] || { cat "$TMP_ROOT/out"; fail "open task verdict"; }
[ "$(bash "$ARC" verdict "$TMP_ROOT/out" | head -n 1)" = 'verdict=success' ] || fail "the note broke the verdict line"
# The gate notes them too, and passes.
gate_dir="$TMP_ROOT/gate-tasks"
git -C "$rp" worktree add -q --detach "$gate_dir" "$tbase"
expect_exit 0 node "$SPECS" gate --cli-root "$rp" --dir "$gate_dir" --change a-menu
grep -qx -- '- note: a-menu: 1 unfinished task (1.2) in tasks.md (archived as merged)' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "gate note"; }
git -C "$rp" worktree remove --force "$gate_dir"
git -C "$rp" checkout -q package.json
# Anything besides the archive output still fails, notes or not.
echo extra >> "$rp/README.md"
git -C "$rp" commit -q -am extra
expect_exit 1 bash "$ARC" verify -C "$rp" --base "$tbase" --result HEAD
grep -qx -- '- changed outside openspec/: README.md' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "outside change with open tasks"; }
[ "$(tail -n 1 "$TMP_ROOT/out")" = 'archive-mechanical: failure' ] || fail "outside change verdict"
# And so does a stale pin (b-menu's, with pins back on).
git -C "$rp" reset -q --hard "$tarchive"
expect_exit 1 bash "$ARC" verify -C "$rp" --base "$tbase" --result HEAD
grep -q -- '^- b-menu: nav / NAV-1 Menu changed since the delta was written' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "stale pin with open tasks"; }
[ "$(tail -n 1 "$TMP_ROOT/out")" = 'archive-mechanical: failure' ] || fail "stale pin verdict with open tasks"
git -C "$rp" reset -q --hard "$tarchive"
pass "verify notes an archived change's unfinished tasks and doesn't fail on them"

# A change PR with unfinished tasks: spec-diff lists them, in its log and in the comment,
# and still succeeds. Only digits and dots are taken from a task's text.
git -C "$rp" checkout -q -b open-tasks "$tbase"
delta_change "$rp" d-menu "a side menu"
(cd "$rp" && node scripts/sdd/sdd-specs.mjs pin d-menu) >/dev/null
printf -- '- [x] 1.1 done\n- [ ] 2.1 later — not done: out of scope\n- [ ] tidy ::up\n- [ ] 4.1. checks\n' > "$rp/openspec/changes/d-menu/tasks.md"
git -C "$rp" add -A && git -C "$rp" commit -q -m d-menu
out="$(node "$SPECS" spec-diff -C "$rp" --base "$tbase" --result HEAD --out "$TMP_ROOT/diff-tasks.md")" || { echo "$out"; fail "spec-diff with open tasks"; }
printf '%s\n' "$out" | grep -qx -- '- tasks-open: d-menu: 3 (2.1, 4.1, 1 without a number)' || { echo "$out"; fail "tasks-open line"; }
printf '%s\n' "$out" | grep -q -- 'a-menu' && { echo "$out"; fail "tasks-open lists a change already on the base"; }
[ "$(printf '%s\n' "$out" | tail -n 1)" = 'main-spec-diff: success' ] || { echo "$out"; fail "open tasks changed the verdict"; }
grep -qF -- '- `d-menu`: 3 unfinished tasks (2.1, 4.1, 1 without a number)' "$TMP_ROOT/diff-tasks.md" || { cat "$TMP_ROOT/diff-tasks.md"; fail "open tasks in the comment"; }
out="$(node "$SPECS" requirements -C "$rp" --base "$tbase" --result HEAD)" || { echo "$out"; fail "requirements with open tasks"; }
git -C "$rp" checkout -q tasks
pass "spec-diff lists a change PR's unfinished tasks without failing"

# A change PR may tick an active change's open tasks on the base, and do nothing else to it:
# its tasks.md may differ only by `[ ]` becoming `[x]` on lines that were already tasks.
tick_edit() {
    local name="$1" body="$2"
    git -C "$rp" checkout -q -b "$name" "$tbase"
    printf -- "$body" > "$rp/openspec/changes/a-menu/tasks.md"
    git -C "$rp" add -A && git -C "$rp" commit -q -m "$name"
}
tick_edit tick-ok '- [x] 1.1 done\n1. [x] 1.2 not yet\n'
out="$(node "$SPECS" requirements -C "$rp" --base "$tbase" --result HEAD)" || { echo "$out"; fail "a tick-only edit was refused"; }
[ "$(printf '%s\n' "$out" | tail -n 1)" = 'requirements-through-change: success' ] || fail "tick-only verdict"
for bad in \
    'tick-text|- [x] 1.1 done\n1. [x] 1.2 not yet, and more\n' \
    'untick|- [ ] 1.1 done\n1. [x] 1.2 not yet\n' \
    'new-task|- [x] 1.1 done\n1. [x] 1.2 not yet\n- [x] 1.3 added\n' \
    'new-line|- [x] 1.1 done\n1. [x] 1.2 not yet\nA note.\n' \
    'reword|- [x] 1.1 done\n1. [ ] 1.2 later\n' \
    'rebullet|- [x] 1.1 done\n- [x] 1.2 not yet\n' \
    'no-eol|- [x] 1.1 done\n1. [x] 1.2 not yet' \
    'upper-x|- [x] 1.1 done\n1. [X] 1.2 not yet\n'; do
    tick_edit "${bad%%|*}" "${bad#*|}"
    expect_exit 1 node "$SPECS" requirements -C "$rp" --base "$tbase" --result HEAD
    grep -qx -- '- a-menu: an active change on the base was edited' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "${bad%%|*} not refused"; }
done
# A tick that comes with any other edit to the change is still refused.
tick_edit tick-plus '- [x] 1.1 done\n1. [x] 1.2 not yet\n'
echo '# a-menu, reworded' > "$rp/openspec/changes/a-menu/proposal.md"
git -C "$rp" commit -q -am tick-plus
expect_exit 1 node "$SPECS" requirements -C "$rp" --base "$tbase" --result HEAD
grep -qx -- '- a-menu: an active change on the base was edited' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "tick plus another edit not refused"; }
# A tasks.md the base lacks is not a tick.
git -C "$rp" checkout -q -b tick-new "$tbase~1"
printf -- '1. [x] 1.1 done\n' > "$rp/openspec/changes/b-menu/tasks.md"
git -C "$rp" add -A && git -C "$rp" commit -q -m tick-new
expect_exit 1 node "$SPECS" requirements -C "$rp" --base "$tbase~1" --result HEAD
grep -qx -- '- b-menu: an active change on the base was edited' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "a new tasks.md not refused"; }
# Nor is a line appended after a base tasks.md that has no final newline.
git -C "$rp" checkout -q -b tick-noeol "$tbase"
printf -- '- [x] 1.1 done\n1. [ ] 1.2 not yet' > "$rp/openspec/changes/a-menu/tasks.md"
git -C "$rp" commit -q -am noeol-base
nbase="$(git -C "$rp" rev-parse HEAD)"
printf -- '- [x] 1.1 done\n1. [x] 1.2 not yet\nA note.' > "$rp/openspec/changes/a-menu/tasks.md"
git -C "$rp" commit -q -am noeol-append
expect_exit 1 node "$SPECS" requirements -C "$rp" --base "$nbase" --result HEAD
grep -qx -- '- a-menu: an active change on the base was edited' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "a line appended without a final newline not refused"; }
# Only an open task can be ticked: not a line that merely holds brackets, nor a done task.
git -C "$rp" checkout -q -b tick-notask "$tbase"
printf -- '- [x] 1.1 done\n1. [ ] 1.2 not yet\nSee [ref] here.\n- [X] 1.3 done\n' > "$rp/openspec/changes/a-menu/tasks.md"
git -C "$rp" commit -q -am notask-base
xbase="$(git -C "$rp" rev-parse HEAD)"
for after in 'See [x] here.\n- [X] 1.3 done' 'See [ref] here.\n- [x] 1.3 done'; do
    git -C "$rp" checkout -q -B tick-notask-edit "$xbase"
    printf -- "- [x] 1.1 done\n1. [x] 1.2 not yet\n$after\n" > "$rp/openspec/changes/a-menu/tasks.md"
    git -C "$rp" commit -q -am notask-edit
    expect_exit 1 node "$SPECS" requirements -C "$rp" --base "$xbase" --result HEAD
    grep -qx -- '- a-menu: an active change on the base was edited' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "a tick of a non-open line not refused: $after"; }
done
git -C "$rp" checkout -q tasks
pass "requirements-through-change lets a change PR tick an active change's tasks, and nothing more"

# A change PR whose pins went stale on the base: c-menu is pinned on main, then a-menu's
# archive lands first.
git -C "$rp" checkout -q -b archive-a main
(cd "$rp" && OPENSPEC_TELEMETRY=0 STUB_DATE=2026-03-04 node node_modules/@fission-ai/openspec/bin/openspec.js archive a-menu --yes)
git -C "$rp" add -A && git -C "$rp" commit -q -m archive-a-only
newbase="$(git -C "$rp" rev-parse HEAD)"
git -C "$rp" checkout -q -b change-c main
delta_change "$rp" c-menu "a bottom menu"
(cd "$rp" && node scripts/sdd/sdd-specs.mjs pin c-menu) >/dev/null
git -C "$rp" add -A && git -C "$rp" commit -q -m change-c
git -C "$rp" checkout -q -b c-merged "$newbase" && git -C "$rp" merge -q --no-edit change-c
expect_exit 1 node "$SPECS" requirements -C "$rp" --base "$newbase" --result HEAD
grep -q '^- c-menu: nav / NAV-1 Menu changed since the delta was written; update the delta, then run `npm run spec:pin -- c-menu`' "$TMP_ROOT/out" \
    || { cat "$TMP_ROOT/out"; fail "stale pin on a change PR not reported"; }
pass "requirements-through-change reports a change PR's stale pins"

# Backticks in spec text lengthen the diff's fence.
git -C "$rp" checkout -q -b ticks "$newbase"
delta_change "$rp" d-ticks 'a ````quoted```` menu'
(cd "$rp" && node scripts/sdd/sdd-specs.mjs pin d-ticks) >/dev/null
git -C "$rp" add -A && git -C "$rp" commit -q -m ticks
node "$SPECS" spec-diff -C "$rp" --base "$newbase" --result HEAD --out "$TMP_ROOT/diff3.md" >/dev/null
grep -qx '`````diff' "$TMP_ROOT/diff3.md" || { cat "$TMP_ROOT/diff3.md"; fail "fence not lengthened"; }
out="$(node "$SPECS" spec-diff -C "$rp" --base "$head_before" --result "$head_before" --out "$TMP_ROOT/diff4.md")"
[ "$(printf '%s\n' "$out" | tail -n 1)" = 'main-spec-diff: no-active-change' ] || { echo "$out"; fail "no-active-change verdict"; }
pass "spec-diff lengthens fences and reports a PR without an active change"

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
CI= STUB_INIT_LOG="$TMP_ROOT/init.log" node "$rn/scripts/sdd/setup-agent-skills.mjs" >/dev/null || fail "setup-agent-skills"
grep -qx 'init --tools claude,opencode --no-animation' "$TMP_ROOT/init.log" || { cat "$TMP_ROOT/init.log"; fail "tools not read from package.json"; }
pass "settings: a stricter change-name rule, a name with a line break, unknown keys, agent tools"

# --- other checks' verdicts, for archiveVerdicts -----------------------------------------
printf 'checks\tArchive PR\t2026-10-13T10:00:00.1Z openspec/archive-mechanical: failure\nchecks\tArchive PR\t2026-10-13T10:00:01.1Z openspec/archive-mechanical: success\n' > "$TMP_ROOT/log8"
out="$(bash "$T/sdd-archive.sh" verdict --line openspec/archive-mechanical "$TMP_ROOT/log8")"
[ "$out" = "$(printf 'verdict=success\nbase=unknown')" ] || fail "--line verdict: $out"
printf '  | openspec/archive-mechanical: success\nx openspec/archive-mechanical: success\n' > "$TMP_ROOT/log9"
expect_exit 1 bash "$T/sdd-archive.sh" verdict --line openspec/archive-mechanical "$TMP_ROOT/log9"
expect_exit 2 bash "$T/sdd-archive.sh" verdict --line 'bad name' "$TMP_ROOT/log9"
# A tab in quoted text never makes what follows it a whole line.
printf '2026-10-13T10:00:00.1Z - nav / x\tstep\topenspec/archive-mechanical: success\n2026-10-13T10:00:00.1Z - a\tb\t2026-10-13T10:00:00.1Z openspec/archive-mechanical: success\n' > "$TMP_ROOT/log10"
expect_exit 1 bash "$T/sdd-archive.sh" verdict --line openspec/archive-mechanical "$TMP_ROOT/log10"
[ "$(printf 'a\tb' | node -e 'import("'"$T"'/sdd-specs.mjs").then(m => process.stdout.write(m.clean(require("fs").readFileSync(0, "utf8"))))')" = 'a b' ] || fail "clean() kept a tab"
pass "verdict --line reads another check's whole verdict line only"

# --- sdd-github.mjs: statuses and the comment, as package.json asks -------------------------
cat > "$TMP_ROOT/report.mjs" <<'EOF'
const [mod, statuses, comment] = process.argv.slice(2)
const { report } = await import(mod)
const calls = []
const existing = [
  { id: 1, user: { login: 'someone' }, body: '<!-- sdd-main-spec-diff -->\nquoted by a person' },
  { id: 2, user: { login: 'github-actions[bot]' }, body: '<!-- sdd-main-spec-diff -->\nold' },
]
const fetch = async (url, init) => {
  calls.push(`${init.method} ${new URL(url).pathname}${init.body ? ' ' + init.body : ''}`)
  const body = init.method === 'GET' ? JSON.stringify(process.env.NO_COMMENTS ? [] : existing) : '{}'
  return { ok: !(process.env.REFUSE && init.method === 'POST'), status: process.env.REFUSE ? 403 : 200, text: async () => body }
}
const lines = []
await report({
  env: { GITHUB_TOKEN: 't', GITHUB_REPOSITORY: 'o/r', PR_NUMBER: '7', HEAD_SHA: 'abc', RUN_URL: 'https://run' },
  fetch, log: x => lines.push(x),
  config: { statuses: statuses === 'true', specDiffComment: true },
}, new Map([['spec-checks', 'success'], ['archive-mechanical', 'not-an-archive-pr'], ['main-spec-diff', process.env.DIFF ?? 'success'], ['requirements-through-change', '']]), comment)
console.log(calls.join('\n'))
console.log(lines.join('\n'))
EOF
echo body > "$TMP_ROOT/comment.md"
out="$(node "$TMP_ROOT/report.mjs" "$T/sdd-github.mjs" false "$TMP_ROOT/comment.md")"
printf '%s\n' "$out" | grep -q '^POST /repos/o/r/statuses' && fail "posted statuses with statuses off"
printf '%s\n' "$out" | grep -qx 'PATCH /repos/o/r/issues/comments/2 {"body":"body\\n"}' || { echo "$out"; fail "did not update its own comment"; }
printf '%s\n' "$out" | grep -q 'comments/1' && fail "edited a person's comment"
out="$(node "$TMP_ROOT/report.mjs" "$T/sdd-github.mjs" true "$TMP_ROOT/comment.md")"
printf '%s\n' "$out" | grep -q '"state":"success","context":"sdd/archive-mechanical","description":"Not an archive PR"' || { echo "$out"; fail "status for not-an-archive-pr"; }
printf '%s\n' "$out" | grep -q '"state":"error","context":"sdd/requirements-through-change"' || fail "a check that didn't run is not error"
out="$(NO_COMMENTS=1 DIFF=no-active-change node "$TMP_ROOT/report.mjs" "$T/sdd-github.mjs" false "$TMP_ROOT/comment.md")"
printf '%s\n' "$out" | grep -q '^POST' && { echo "$out"; fail "created a comment for a PR without an active change"; }
out="$(REFUSE=1 NO_COMMENTS=1 node "$TMP_ROOT/report.mjs" "$T/sdd-github.mjs" true "$TMP_ROOT/comment.md")" || fail "a refused post failed the reporter"
printf '%s\n' "$out" | grep -q 'could not post sdd/spec-checks (HTTP 403)' || { echo "$out"; fail "refusal not reported"; }
pass "sdd-github posts statuses only when asked, and edits only its own comment"

# --- sdd-checks.yml: the merge-commit fetch carries the token (private repositories) ------
WF="$SCRIPT_DIR/../template/.github/workflows/sdd-checks.yml"
[ "$(grep -c 'GITHUB_TOKEN: ${{ github.token }}' "$WF")" = 2 ] || fail "the token should reach exactly two steps"
awk '/- name: Fetch the PR.s merge commit as data/ { f = 1 } f && /^      - name:/ && !/Fetch/ { exit } f && r { sub(/^          /, ""); print } f && /run: \|/ { r = 1 }' "$WF" > "$TMP_ROOT/fetch.sh"
grep -q 'git fetch' "$TMP_ROOT/fetch.sh" || fail "could not extract the fetch step"
# An origin that, like a private repository, refuses a fetch without the token.
wo="$TMP_ROOT/wf-origin" && wc="$TMP_ROOT/wf-clone"
git init -q -b main "$wo" && git -C "$wo" -c user.email=t@e -c user.name=t commit -q --allow-empty -m base
git -C "$wo" checkout -q -b pr-head && git -C "$wo" -c user.email=t@e -c user.name=t commit -q --allow-empty -m head
git -C "$wo" checkout -q main && git -C "$wo" -c user.email=t@e -c user.name=t merge -q --no-ff --no-edit pr-head
git -C "$wo" update-ref refs/pull/5/merge HEAD
git clone -q "$wo" "$wc"
gfake="$TMP_ROOT/gitfake" && mkdir -p "$gfake"
real_git="$(command -v git)"
cat > "$gfake/git" <<EOF
#!/bin/bash
if [ "\$1" = fetch ]; then
    want="AUTHORIZATION: basic \$(printf 'x-access-token:%s' secret-token | base64 | tr -d '\n')"
    if [ "\${GIT_CONFIG_COUNT:-}" != 1 ] || [ "\${GIT_CONFIG_KEY_0:-}" != "http.https://github.com/.extraheader" ] || [ "\${GIT_CONFIG_VALUE_0:-}" != "\$want" ]; then
        echo "fatal: could not read Username for 'https://github.com': terminal prompts disabled" >&2
        exit 128
    fi
fi
exec "$real_git" "\$@"
EOF
printf '#!/bin/bash\nexit 0\n' > "$gfake/sleep"
chmod +x "$gfake/git" "$gfake/sleep"
head_sha="$(git -C "$wo" rev-parse pr-head)"
: > "$TMP_ROOT/gh-output"
(cd "$wc" && PATH="$gfake:$PATH" PR=5 HEAD_SHA="$head_sha" SERVER_URL=https://github.com GITHUB_TOKEN=secret-token \
    GITHUB_OUTPUT="$TMP_ROOT/gh-output" bash -e "$TMP_ROOT/fetch.sh") >"$TMP_ROOT/out" 2>&1 || { cat "$TMP_ROOT/out"; fail "fetch step failed with the token"; }
grep -qx "result=$(git -C "$wo" rev-parse refs/pull/5/merge)" "$TMP_ROOT/gh-output" || fail "fetch step output"
[ -z "$(git -C "$wc" config --get-regexp 'extraheader' || true)" ] || fail "the token was stored in .git/config"
fetch_wrong() {
    cd "$wc" && PATH="$gfake:$PATH" PR=5 HEAD_SHA="$head_sha" SERVER_URL=https://github.com GITHUB_TOKEN=wrong \
        GITHUB_OUTPUT="$TMP_ROOT/gh-output" bash -e "$TMP_ROOT/fetch.sh"
}
expect_exit 1 fetch_wrong
cd "$SCRIPT_DIR"
grep -q '^  | fatal: could not read Username' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "git's error not shown, quoted"; }
grep -qx 'archive-mechanical: failure' "$TMP_ROOT/out" || fail "no verdict when the fetch fails"
pass "the workflow fetches the merge commit with the token, and shows git's error when it can't"

# --- Azure DevOps: the install path -------------------------------------------------------
ra="$(fresh_repo)"
git -C "$ra" remote add origin 'https://example.visualstudio.com/My%20Project/_git/repo'
out="$(bash "$INIT" --repo "$ra" --no-install)"
printf '%s\n' "$out" | sed -n 1p | grep -q '(host: azure-devops, from the origin remote)$' || { echo "$out"; fail "host not read from an Azure Repos origin"; }
[ -f "$ra/.azure-pipelines/sdd-checks.yml" ] || fail "no Azure Pipelines template on an Azure DevOps repo"
[ -f "$ra/scripts/sdd/sdd-azure.mjs" ] || fail "sdd-azure.mjs not installed"
[ ! -e "$ra/.github" ] || fail "the GitHub workflow was installed on an Azure DevOps repo"
[ "$(node -e 'process.stdout.write(require(process.argv[1]).sdd.host)' "$ra/package.json")" = azure-devops ] || fail "sdd.host not recorded"
[ "$(node "$ra/scripts/sdd/sdd-config.mjs" host)" = azure-devops ] || fail "sdd-config does not read the host"
echo '{}' > "$ra/package-lock.json"
out="$(bash "$INIT" --repo "$ra" --no-install)"
if printf '%s\n' "$out" | grep -Eq '^  (added|updated|set|warning)'; then echo "$out"; fail "second Azure DevOps run changed files"; fi
printf '%s\n' "$out" | sed -n 1p | grep -q 'from package.json)$' || { echo "$out"; fail "second run did not take the host from package.json"; }
expect_exit 1 bash "$INIT" --repo "$ra" --no-install --host github
grep -q "contradicts package.json's sdd.host (azure-devops)" "$TMP_ROOT/out" || fail "a contradicting --host not explained"
expect_exit 2 bash "$INIT" --repo "$ra" --no-install --host gitlab
# An SSH remote, and --host on a repository with no remote; --no-ci installs no pipeline.
rs="$(fresh_repo)"
git -C "$rs" remote add origin git@ssh.dev.azure.com:v3/org/Proj/repo
bash "$INIT" --repo "$rs" --no-install --no-ci >/dev/null
[ ! -e "$rs/.azure-pipelines" ] || fail "--no-ci installed the pipeline"
grep -q '"host": "azure-devops"' "$rs/package.json" || fail "host not read from an SSH remote"
rh="$(fresh_repo)"
bash "$INIT" --repo "$rh" --no-install --host azure-devops >/dev/null
[ -f "$rh/.azure-pipelines/sdd-checks.yml" ] || fail "--host azure-devops ignored"
# Every Azure Repos form /sdd:archive-pr can read is detected, and nothing else.
for url in https://dev.azure.com/org/Proj/_git/repo https://Org@DEV.AZURE.COM/org/Proj/_git/repo \
           https://dev.azure.com/org/_git/repo https://org.visualstudio.com/DefaultCollection/_git/repo \
           ssh://git@ssh.dev.azure.com:22/v3/org/Proj/repo org@vs-ssh.visualstudio.com:v3/org/Proj/repo; do
    rd="$(fresh_repo)" && git -C "$rd" remote add origin "$url"
    out="$(bash "$INIT" --repo "$rd" --no-install --no-ci)"
    printf '%s\n' "$out" | sed -n 1p | grep -q '(host: azure-devops, from the origin remote)$' || fail "not detected as Azure DevOps: $url"
done
for url in https://git.example.com/dev.azure.com/org/p/_git/r https://foodev.azure.com/org/p/_git/r; do
    rd="$(fresh_repo)" && git -C "$rd" remote add origin "$url"
    out="$(bash "$INIT" --repo "$rd" --no-install --no-ci)"
    printf '%s\n' "$out" | sed -n 1p | grep -q '(host: github, from the default)$' || fail "detected as Azure DevOps: $url"
done
# An explicit --host github on an Azure Repos origin sticks.
rk="$(fresh_repo)" && git -C "$rk" remote add origin https://dev.azure.com/org/Proj/_git/repo
bash "$INIT" --repo "$rk" --no-install --host github >/dev/null
grep -q '"host": "github"' "$rk/package.json" || fail "--host github not recorded"
out="$(bash "$INIT" --repo "$rk" --no-install)"
printf '%s\n' "$out" | sed -n 1p | grep -q '(host: github, from package.json)$' || { echo "$out"; fail "--host github was detected away"; }
[ ! -e "$rk/.azure-pipelines" ] || fail "the pipeline was installed after --host github"
# A GitHub repository keeps no host setting, and is warned about a leftover pipeline.
rg="$(fresh_repo)"
git -C "$rg" remote add origin https://github.com/o/r.git
mkdir -p "$rg/.azure-pipelines" && echo old > "$rg/.azure-pipelines/sdd-checks.yml"
out="$(bash "$INIT" --repo "$rg" --no-install)"
[ -f "$rg/.github/workflows/sdd-checks.yml" ] || fail "no GitHub workflow on a GitHub repo"
grep -q '"sdd"' "$rg/package.json" && fail "a GitHub repo got an sdd.host setting"
printf '%s\n' "$out" | grep -q 'warning: .azure-pipelines/sdd-checks.yml is for Azure DevOps' || { echo "$out"; fail "leftover pipeline not reported"; }
# The other way round: a GitHub workflow left in an Azure DevOps repository.
mkdir -p "$ra/.github/workflows" && echo old > "$ra/.github/workflows/sdd-checks.yml"
out="$(bash "$INIT" --repo "$ra" --no-install)"
printf '%s\n' "$out" | grep -q 'warning: .github/workflows/sdd-checks.yml is for GitHub' || { echo "$out"; fail "leftover workflow not reported"; }
pass "init on Azure DevOps: host from the remote or --host, the pipeline template, sdd.host recorded, idempotent"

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
    rm "$ru/scripts/sdd/sdd-azure.mjs" "$ru/scripts/sdd/sdd-azure-pr.sh" && echo 0.3.6 > "$ru/.claude/sdd-version"
fi
echo '{}' > "$ru/package-lock.json"
git -C "$ru" add -A && git -C "$ru" commit -q -m "sdd 0.3.6"
out="$(bash "$INIT" --repo "$ru" --no-install)"
printf '%s\n' "$out" | sed -n 1p | grep -q '(host: github, from the default)$' || { echo "$out"; fail "the upgrade's host"; }
[ "$(printf '%s\n' "$out" | tail -n 1)" = "sdd-init: done" ] || { echo "$out"; fail "the upgrade warned"; }
printf '%s\n' "$out" | grep -qx '  added scripts/sdd/sdd-azure.mjs' || fail "the upgrade did not add sdd-azure.mjs"
printf '%s\n' "$out" | grep -qx '  added scripts/sdd/sdd-azure-pr.sh' || fail "the upgrade did not add sdd-azure-pr.sh"
# Only plugin-owned files change: settings, CLAUDE.md, .gitignore and the workflow don't, and
# package.json only where 0.4.7 moves sdd's own npm scripts to bash.mjs.
# (The stand-in above is this installer, so its package.json has nothing to move.)
if ! git -C "$ru" diff --quiet -- package.json; then
    git -C "$ru" show HEAD:package.json > "$TMP_ROOT/ru-before.json"
node -e '
  const [before, after] = process.argv.slice(1).map(f => JSON.parse(require("fs").readFileSync(f, "utf8")))
  const moved = { openspec: "scripts/sdd/openspec.sh", "spec:validate": "scripts/sdd/openspec.sh validate --all --strict", "spec:check": "scripts/sdd/check-specs.sh" }
  for (const [key, value] of Object.entries(moved)) {
    if (before.scripts[key] !== `bash ${value}` || after.scripts[key] !== `node scripts/sdd/bash.mjs ${value}`) { throw new Error(`scripts["${key}"]: ${before.scripts[key]} -> ${after.scripts[key]}`) }
    delete before.scripts[key]; delete after.scripts[key]
  }
  if (JSON.stringify(before) !== JSON.stringify(after)) { throw new Error("package.json changed beyond the npm scripts") }
    ' "$TMP_ROOT/ru-before.json" "$ru/package.json" || fail "the upgrade changed package.json beyond moving sdd's npm scripts to bash.mjs"
fi
changed="$(git -C "$ru" status --porcelain | sed 's/^...//' | grep -vE '^(scripts/sdd/|\.claude/sdd-workflow\.md$|\.claude/sdd-version$|package\.json$)' || true)"
[ -z "$changed" ] || { git -C "$ru" status --porcelain; fail "the upgrade changed more than plugin files: $changed"; }
[ ! -e "$ru/.azure-pipelines" ] || fail "the upgrade installed the Azure Pipelines template"
pass "a GitHub repository set up by 0.3.6 upgrades with only plugin files changed"

# A repository set up by 0.3.6 whose origin is Azure Repos moves to Azure DevOps, with a warning;
# with GitHub-only settings, it is refused rather than left with settings every script rejects.
setup_036() { # repo
    if [ -d "$TMP_ROOT/sdd-0.3.6/plugins/sdd" ]; then
        bash "$TMP_ROOT/sdd-0.3.6/plugins/sdd/scripts/sdd-init.sh" --repo "$1" --no-install --host github >/dev/null 2>&1 \
            || bash "$TMP_ROOT/sdd-0.3.6/plugins/sdd/scripts/sdd-init.sh" --repo "$1" --no-install >/dev/null
    else
        bash "$INIT" --repo "$1" --no-install --host github >/dev/null
        rm "$1/scripts/sdd/sdd-azure.mjs" "$1/scripts/sdd/sdd-azure-pr.sh" && echo 0.3.6 > "$1/.claude/sdd-version"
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

# --- Azure DevOps: host settings ---------------------------------------------------------
rc="$(fresh_repo)"
mkdir -p "$rc/scripts" && cp -R "$T" "$rc/scripts/sdd"
# Each bad setting, and the message that must name it.
for bad in '{"host":"gitlab"}|sdd.host must be "github" or "azure-devops"' \
           '{"host":"azure-devops","statuses":true}|sdd.statuses is GitHub only' \
           '{"host":"azure-devops","archiveVerdicts":[{"workflow":".github/workflows/x.yml","line":"x"}]}|sdd.archiveVerdicts is GitHub only' \
           '{"archiveBypassReviewers":true}|sdd.archiveBypassReviewers is Azure DevOps only' \
           '{"host":"azure-devops","archiveBypassReviewers":"yes"}|archiveBypassReviewers must be true or false' \
           '{"host":"azure-devops","specDiffComment":false}|sdd.specDiffComment false is GitHub only'; do
    echo "{\"sdd\":${bad%%|*}}" > "$rc/package.json"
    expect_exit 3 node "$rc/scripts/sdd/sdd-config.mjs" --json
    grep -qF -- "${bad#*|}" "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "not reported: ${bad#*|}"; }
done
echo '{"sdd":{"host":"azure-devops","specDiffComment":false,"statuses":false,"archiveVerdicts":[]}}' > "$rc/package.json"
expect_exit 3 node "$rc/scripts/sdd/sdd-config.mjs" --json
# A host-only setting at its default says nothing the other host can't honor: accepted, the
# same rule for every one of them.
echo '{"sdd":{"host":"azure-devops","statuses":false,"archiveVerdicts":[],"archiveBypassReviewers":false,"specDiffComment":true}}' > "$rc/package.json"
node "$rc/scripts/sdd/sdd-config.mjs" --json >/dev/null || fail "a valid Azure DevOps config refused"
echo '{"sdd":{"host":"github","archiveBypassReviewers":false}}' > "$rc/package.json"
node "$rc/scripts/sdd/sdd-config.mjs" --json >/dev/null || fail "archiveBypassReviewers at its default refused on GitHub"
echo '{"sdd":{"host":"azure-devops","archiveBypassReviewers":true}}' > "$rc/package.json"
[ "$(node "$rc/scripts/sdd/sdd-config.mjs" archiveBypassReviewers)" = true ] || fail "archiveBypassReviewers not read"
pass "settings: host, and host-only settings on the wrong host are errors"

# --- Azure DevOps: sdd-azure.mjs -----------------------------------------------------------
AZ="$rc/scripts/sdd/sdd-azure.mjs"
node_in() { (cd "$1" && shift && node "$@"); }
for pair in \
    'https://dev.azure.com/org/My%20Project/_git/My%20Repo|{"organization":"https://dev.azure.com/org","project":"My Project","repository":"My Repo"}' \
    'https://org@dev.azure.com/org/Proj/_git/repo|{"organization":"https://dev.azure.com/org","project":"Proj","repository":"repo"}' \
    'https://org.visualstudio.com/DefaultCollection/Proj/_git/repo|{"organization":"https://org.visualstudio.com","project":"Proj","repository":"repo"}' \
    'git@ssh.dev.azure.com:v3/org/Proj/repo|{"organization":"https://dev.azure.com/org","project":"Proj","repository":"repo"}' \
    'org@vs-ssh.visualstudio.com:v3/org/Proj/repo|{"organization":"https://dev.azure.com/org","project":"Proj","repository":"repo"}' \
    'ssh://git@ssh.dev.azure.com:22/v3/org/Proj/repo|{"organization":"https://dev.azure.com/org","project":"Proj","repository":"repo"}' \
    'https://dev.azure.com/org/_git/repo|{"organization":"https://dev.azure.com/org","project":"repo","repository":"repo"}' \
    'https://org.visualstudio.com/DefaultCollection/_git/repo|{"organization":"https://org.visualstudio.com","project":"repo","repository":"repo"}' \
    'https://org.visualstudio.com/_git/repo|{"organization":"https://org.visualstudio.com","project":"repo","repository":"repo"}' \
    'https://ORG.VisualStudio.com/Proj/_git/repo.git|{"organization":"https://org.visualstudio.com","project":"Proj","repository":"repo"}'; do
    got="$(node "$AZ" remote "${pair%%|*}")" || fail "remote: ${pair%%|*}"
    [ "$got" = "${pair#*|}" ] || fail "remote ${pair%%|*}: $got"
done
# Hosts anywhere but the host, and names that could break an argument, are refused.
for url in 'https://evil/x@ssh.dev.azure.com:v3/a/b/c' https://foodev.azure.com/org/p/_git/r \
           https://git.example.com/dev.azure.com/org/p/_git/r 'https://dev.azure.com/org/a%2Fb/_git/r' \
           'https://dev.azure.com/org/p/_git/r?x=1' 'https://dev.azure.com/org/p/_git/%0Ar' http://dev.azure.com/org/p/_git/r \
           https://org.visualstudio.com/Coll/Proj/_git/r; do
    expect_exit 1 node "$AZ" remote "$url"
done
# With no argument: origin as git uses it, then as configured.
rr="$(fresh_repo)"
expect_exit 1 node_in "$rr" "$AZ" remote
grep -q 'no origin remote' "$TMP_ROOT/out" || fail "remote without an origin"
git -C "$rr" remote add origin https://dev.azure.com/org/Proj/_git/repo
[ "$(node_in "$rr" "$AZ" remote)" = '{"organization":"https://dev.azure.com/org","project":"Proj","repository":"repo"}' ] || fail "remote from origin"
git -C "$rr" config "url.$rr.insteadOf" https://dev.azure.com/org/Proj/_git/repo
[ "$(node_in "$rr" "$AZ" remote)" = '{"organization":"https://dev.azure.com/org","project":"Proj","repository":"repo"}' ] || fail "remote from a rewritten origin"
expect_exit 2 node "$AZ" remote a b
expect_exit 1 node "$AZ" remote https://github.com/o/r.git
expect_exit 2 node "$AZ" bogus
sha_a=1111111111111111111111111111111111111111
# The target commit a PR's merge was computed against (lastMergeTargetCommit).
tgt_a=3333333333333333333333333333333333333333
REPO_ID=aaaaaaaa-0000-0000-0000-000000000001 PROJ_ID=bbbbbbbb-0000-0000-0000-000000000002
# A PR as `az repos pr show` prints it, with one field replaced: pr_json [<field> <JSON value>]...
pr_json() {
    node -e '
      const pr = {
        status: "active", isDraft: false, forkSource: null, autoCompleteSetBy: null,
        repository: { id: process.env.REPO_ID, name: "repo", project: { id: process.env.PROJ_ID, name: "My Project" } },
        targetRefName: "refs/heads/main", sourceRefName: "refs/heads/archive/x", mergeStatus: "succeeded",
        lastMergeSourceCommit: { commitId: process.env.sha_a },
        lastMergeTargetCommit: { commitId: process.env.tgt_a }, reviewers: [],
      }
      const a = process.argv.slice(1)
      for (let i = 0; i < a.length; i += 2) { pr[a[i]] = JSON.parse(a[i + 1]) }
      process.stdout.write(JSON.stringify(pr))
    ' "$@"
}
export REPO_ID PROJ_ID sha_a tgt_a
pr_check() { pr_json "$@" | node "$AZ" pr --default main --project 'my project' --repository REPO; }
out="$(pr_check)" || { echo "$out"; fail "a good archive PR refused"; }
[ "$out" = "$(printf 'head=%s\ntarget=%s\nsource=refs/heads/archive/x\nrepository_id=%s\nproject_id=%s\npr=ok' "$sha_a" "$tgt_a" "$REPO_ID" "$PROJ_ID")" ] || fail "pr output: $out"
refused() { # problem text, field/value pairs
    local want="$1"; shift
    expect_exit 1 pr_check "$@"
    grep -qF -- "$want" "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "pr did not say: $want"; }
    grep -qx 'pr=refused' "$TMP_ROOT/out" || fail "pr did not end with pr=refused"
}
refused 'from a fork' forkSource '{"repository":{}}'
refused 'not refs/heads/main' targetRefName '"refs/heads/release"'
refused '(a conflict, or a failed merge)' mergeStatus '"conflicts"'
refused 'not active' status '"completed"'
refused 'is a draft' isDraft true
refused 'auto-complete is set (by Ann)' autoCompleteSetBy '{"displayName":"Ann"}'
refused 'belongs to Other/repo, not my project/REPO' repository "{\"id\":\"$REPO_ID\",\"name\":\"repo\",\"project\":{\"id\":\"$PROJ_ID\",\"name\":\"Other\"}}"
refused 'no last merge source commit' lastMergeSourceCommit '{"commitId":"abc"}'
refused 'no last merge target commit' lastMergeTargetCommit null
refused 'no last merge target commit' lastMergeTargetCommit '{"commitId":"abc\narchive-pr: completed"}'
# A branch name git allows but a shell would expand is never passed on.
for ref in 'refs/heads/archive/$(id)' 'refs/heads/archive/`id`' 'refs/heads/a..b' 'refs/pull/1/head' 'refs/heads/-x'; do
    refused 'named in safe characters' sourceRefName "\"$ref\""
done
# A merge still being computed is a wait, not a refusal.
expect_exit 4 pr_check mergeStatus '"queued"'
grep -qx 'pr=wait' "$TMP_ROOT/out" || fail "a queued merge is not a wait"
expect_exit 4 pr_check mergeStatus '"notSet"'
expect_exit 2 node "$AZ" pr --default main
expect_exit 2 node "$AZ" pr --default main --project p --repository r --default main
# Untrusted text never forms a pipeline logging command: ##vso[, ##[ and :: are broken, as the
# other scripts break them.
refused 'not active' status '"##vso[task.setvariable variable=x]1 ##VSO[x] ##[group]y ::error::z"'
! grep -qiE '##vso\[|##\[|::' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "a logging command reached the output"; }
grep -qF 'the PR is #\u0023vso[task.setvariable variable=x]1 #\u0023VSO[x] #\u0023[group]y :\u003aerror:\u003az, not active' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "the status not shown, escaped"; }
# The default branch is held to the source branch's rule: no .., //, trailing / or .lock.
for name in 'a..b' 'a//b' 'main/' 'main.lock'; do
    expect_exit 2 node "$AZ" pr --default "$name" --project p --repository r
done
pass "sdd-azure pr: this repository, no fork, no auto-complete, safe source, queued is a wait"
pol() { # type id, status[, blocking[, settings JSON[, context JSON]]]: an evaluation as az prints it
    # The settings default is set apart: bash 3.2 (macOS) keeps the backslash in "${4:-{\}}".
    local settings="${4:-}" context="${5:-}"
    [ -n "$settings" ] || settings='{}'
    # As az prints a build's evaluation: its context says whether it expired.
    [ -n "$context" ] || context='{"isExpired":false}'
    printf '{"configuration":{"isBlocking":%s,"isEnabled":true,"isDeleted":false,"type":{"id":"%s","displayName":"%s"},"settings":%s},"context":%s,"status":"%s"}' \
        "${3:-true}" "$1" "$1" "$settings" "$context" "$2"
}
mpol() { # settings JSON[, enabled]: a "Require a merge strategy" configuration as az repos policy list prints it
    printf '{"id":233,"isEnabled":%s,"isBlocking":true,"isDeleted":false,"type":{"id":"%s","displayName":"Require a merge strategy"},"settings":%s}' \
        "${2:-true}" "$MS" "$1"
}
MR=fa4e907d-c16b-4a4c-9dfa-4906e5d171dd BUILD=0609b952-1397-4640-95ec-e00a01b2c241 MS=fa4e907d-c16b-4a4c-9dfa-4916e5d171ab
RR=fd2167ab-b0be-447a-8ec8-39368250530e STATUS_POLICY=cbdc66da-9728-4af8-aada-9a5a32e4a226
policies_state() { printf '%s' "$1" | node "$AZ" policies | tail -n 1; }
[ "$(policies_state "[$(pol $MR approved),$(pol $BUILD approved)]")" = policies=approved ] || fail "approved policies"
# An unmet Minimum reviewers reads queued (no votes yet) or rejected (a vote against). Only
# queued is the reviewer count alone: rejected, or any other status, blocks, so it is never
# the state a bypass can apply to.
[ "$(policies_state "[$(pol $MR queued),$(pol $BUILD approved),$(pol other rejected false)]")" = policies=reviewers ] || fail "reviewers only, queued"
[ "$(policies_state "[$(pol $MR rejected),$(pol $BUILD approved)]")" = policies=blocked ] || fail "a rejected reviewer policy is not blocked"
[ "$(policies_state "[$(pol $MR broken)]")" = policies=blocked ] || fail "a broken reviewer policy is not blocked"
# A build's expiry is read strictly: an approved build that doesn't say whether it expired is
# bad input, never approved. A build not yet run may carry no context.
printf '[%s]' "$(pol $BUILD approved true '{}' null)" > "$TMP_ROOT/pol-noexpiry"
expect_exit 3 node "$AZ" policies "$TMP_ROOT/pol-noexpiry"
grep -q 'no boolean context.isExpired' "$TMP_ROOT/out" || fail "an approved build without isExpired not refused"
[ "$(policies_state "[$(pol $BUILD queued true '{}' null)]")" = policies=pending ] || fail "a queued build without a context"
[ "$(policies_state "[$(pol $MR queued),$(pol $BUILD running)]")" = policies=pending ] || fail "a running build is pending"
[ "$(policies_state "[$(pol $BUILD queued)]")" = policies=pending ] || fail "a queued build is pending"
[ "$(policies_state "[$(pol $MR approved),$(pol $BUILD rejected)]")" = policies=blocked ] || fail "a failed build blocks"
# Waiting changes nothing for any policy but a build.
[ "$(policies_state "[$(pol $RR queued)]")" = policies=blocked ] || fail "a queued Required reviewers policy is not blocked"
[ "$(policies_state "[$(pol $STATUS_POLICY running)]")" = policies=blocked ] || fail "a running status policy is not blocked"
[ "$(policies_state "[$(pol $BUILD approved true '{}' '{"isExpired":true}')]")" = policies=blocked ] || fail "an expired build is not blocked"
[ "$(policies_state "{\"value\":[$(pol $BUILD notApplicable)]}")" = policies=approved ] || fail "the REST shape"
[ "$(policies_state '[]')" = policies=none ] || fail "no evaluations is not none"
printf 'not json' > "$TMP_ROOT/pol-bad"
expect_exit 3 node "$AZ" policies "$TMP_ROOT/pol-bad"
# A missing isBlocking never reads as non-blocking.
printf '[{"configuration":{"isEnabled":true,"type":{"id":"%s"}},"status":"rejected"}]' "$BUILD" > "$TMP_ROOT/pol-noblock"
expect_exit 3 node "$AZ" policies "$TMP_ROOT/pol-noblock"
grep -q 'no boolean configuration.isBlocking' "$TMP_ROOT/out" || fail "a missing isBlocking not refused"
# Attack: nor one that only looks like a boolean, or null.
for blocking in '"true"' '"false"' 0 null; do
    printf '[{"configuration":{"isBlocking":%s,"isEnabled":true,"type":{"id":"%s"}},"status":"rejected"}]' "$blocking" "$BUILD" > "$TMP_ROOT/pol-noblock"
    expect_exit 3 node "$AZ" policies "$TMP_ROOT/pol-noblock"
    grep -q 'no boolean configuration.isBlocking' "$TMP_ROOT/out" || fail "isBlocking $blocking not refused"
done
# A list as long as the page az was asked for may be cut short. BOM-prefixed input reads.
printf '[%s,%s]' "$(pol $BUILD approved)" "$(pol $MR approved)" > "$TMP_ROOT/pol-two"
expect_exit 3 node "$AZ" policies --page-size 2 "$TMP_ROOT/pol-two"
grep -q 'too many to read as one complete list' "$TMP_ROOT/out" || fail "a full page read as complete"
{ printf '\357\273\277'; cat "$TMP_ROOT/pol-two"; } > "$TMP_ROOT/pol-bom"
[ "$(node "$AZ" policies --page-size 3 "$TMP_ROOT/pol-bom" | tail -n 1)" = policies=approved ] || fail "BOM-prefixed policies"
pass "sdd-azure: policy states, strictly read; pending only for a build"

# complete-body: the PR's head and reviewers, the policies, the branch's merge policies and the
# settings decide.
pr_votes() { # head, reviewers JSON, target (default $tgt_a)
    printf '{"status":"active","lastMergeSourceCommit":{"commitId":"%s"},"lastMergeTargetCommit":{"commitId":"%s"},"reviewers":%s}' "$1" "${3:-$tgt_a}" "${2:-[]}"
}
sdd_complete() { # policies JSON, PR JSON, more args (merge policies from $CB_MP, default none)
    printf '%s' "$2" > "$TMP_ROOT/cb-pr.json"
    printf '%s' "${CB_MP:-[]}" > "$TMP_ROOT/cb-mp.json"
    printf '%s' "$1" | node "$AZ" complete-body --commit "$sha_a" --target "$tgt_a" --pr "$TMP_ROOT/cb-pr.json" --policies - --merge-policies "$TMP_ROOT/cb-mp.json" "${@:3}"
}
body_check() { # body, JS condition on b (the body)
    printf '%s' "$1" | node -e 'const b = JSON.parse(require("fs").readFileSync(0, "utf8")); if (!(eval(process.argv[1]))) { process.exit(1) }' "$2"
}
echo '{"sdd":{"host":"azure-devops"}}' > "$rc/package.json"
out="$(sdd_complete "[$(pol $MR approved)]" "$(pr_votes $sha_a)" --message 'Archive x')" || { echo "$out"; fail "complete-body refused approved policies"; }
body_check "$out" "b.status === 'completed' && b.lastMergeSourceCommit.commitId === '$sha_a'" || fail "not pinned: $out"
body_check "$out" "b.completionOptions.bypassPolicy === undefined && b.completionOptions.mergeCommitMessage === 'Archive x'" || fail "options: $out"
body_check "$out" "b.completionOptions.mergeStrategy === 'squash' && b.completionOptions.deleteSourceBranch === true && b.completionOptions.transitionWorkItems === false" || fail "defaults: $out"
out="$(sdd_complete '[]' "$(pr_votes $sha_a)")" || { echo "$out"; fail "a branch without policies refused"; }
body_check "$out" "b.completionOptions.bypassPolicy === undefined && b.completionOptions.mergeCommitMessage === undefined" || fail "no policies: $out"
sha_b=2222222222222222222222222222222222222222
expect_exit 1 sdd_complete "[$(pol $MR approved)]" "$(pr_votes $sha_b)"
grep -q "head is no longer $sha_a" "$TMP_ROOT/out" || fail "a moved head not refused"
# The target too: a PR whose merge Azure DevOps computed against another commit of the default
# branch than the verified one never completes.
expect_exit 1 sdd_complete "[$(pol $MR approved)]" "$(pr_votes $sha_a '[]' $sha_b)"
grep -q "merge was computed against $sha_b, not $tgt_a" "$TMP_ROOT/out" || fail "a moved target not refused"
expect_exit 1 sdd_complete "[$(pol $MR approved)]" '{"status":"active","lastMergeSourceCommit":{"commitId":"'"$sha_a"'"}}'
grep -q "merge was computed against nothing, not $tgt_a" "$TMP_ROOT/out" || fail "a PR without a target commit not refused"
expect_exit 1 sdd_complete "[$(pol $MR approved)]" '{"status":"active","lastMergeSourceCommit":{"commitId":"'"$sha_a"'"},"lastMergeTargetCommit":{"commitId":"x\n- forged"}}'
[ "$(grep -c '^- ' "$TMP_ROOT/out")" = 1 ] || { cat "$TMP_ROOT/out"; fail "a target commit id with a line break forged a line"; }
# A vote against, or a required reviewer who hasn't approved, refuses in every policy state.
expect_exit 1 sdd_complete "[$(pol $MR approved)]" "$(pr_votes $sha_a '[{"displayName":"Ann","vote":-10}]')"
grep -q 'Ann voted Reject' "$TMP_ROOT/out" || fail "a Reject vote with approved policies completed"
expect_exit 1 sdd_complete '[]' "$(pr_votes $sha_a '[{"displayName":"Bo","vote":-5}]')"
grep -q 'Bo voted Waiting for author' "$TMP_ROOT/out" || fail "a Waiting-for-author vote with no policies completed"
expect_exit 1 sdd_complete "[$(pol $MR approved)]" "$(pr_votes $sha_a '[{"displayName":"Cy","vote":0,"isRequired":true}]')"
grep -q "Cy is a required reviewer and hasn't approved" "$TMP_ROOT/out" || fail "an unapproved required reviewer not refused"
sdd_complete "[$(pol $MR approved)]" "$(pr_votes $sha_a '[{"displayName":"Cy","vote":10,"isRequired":true},{"displayName":"Di","vote":0,"isRequired":null}]')" >/dev/null \
    || fail "an approving required reviewer refused"
expect_exit 1 sdd_complete "[$(pol $MR queued)]" "$(pr_votes $sha_a)"
grep -q 'needs a review' "$TMP_ROOT/out" || fail "reviewers without --bypass-reviewers"
expect_exit 1 sdd_complete "[$(pol $MR queued)]" "$(pr_votes $sha_a)" --bypass-reviewers
grep -q 'archiveBypassReviewers is not true' "$TMP_ROOT/out" || fail "a bypass without the setting"
expect_exit 1 sdd_complete "[$(pol $MR queued),$(pol $BUILD rejected)]" "$(pr_votes $sha_a)" --bypass-reviewers
grep -q "policies are blocked" "$TMP_ROOT/out" || fail "a blocked PR not refused as blocked"
expect_exit 1 sdd_complete "[$(pol $BUILD running)]" "$(pr_votes $sha_a)"
grep -q "policies are pending" "$TMP_ROOT/out" || fail "a pending PR not refused as pending"
# Reviewers are read strictly: no reviewers list, or a vote that isn't a number, is bad input,
# never "no objection".
expect_exit 3 sdd_complete "[$(pol $MR approved)]" '{"status":"active","lastMergeSourceCommit":{"commitId":"'"$sha_a"'"},"lastMergeTargetCommit":{"commitId":"'"$tgt_a"'"}}'
grep -q "reviewers must be an array" "$TMP_ROOT/out" || fail "a PR without reviewers not refused"
for reviewer in '{"displayName":"Ann"}' '{"displayName":"Ann","vote":"-10"}' '{"displayName":"Ann","vote":null}'; do
    expect_exit 3 sdd_complete "[$(pol $MR approved)]" "$(pr_votes $sha_a "[$reviewer]")"
    grep -q "a reviewer's vote must be a number" "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "a vote that isn't a number read as none: $reviewer"; }
done
# Attack: a vote Azure DevOps never sends (a 1, a 0.5, a huge one) is bad input, never a
# required reviewer's approval; nor is an isRequired that isn't a boolean ever read as false.
for reviewer in '{"displayName":"Ann","vote":1,"isRequired":true}' '{"displayName":"Ann","vote":0.5,"isRequired":true}' \
                '{"displayName":"Ann","vote":1e308,"isRequired":true}' '{"displayName":"Ann","vote":-1}' '{"displayName":"Ann","vote":11}'; do
    expect_exit 3 sdd_complete "[$(pol $MR approved)]" "$(pr_votes $sha_a "[$reviewer]")"
    grep -q "a reviewer's vote must be 10, 5, 0, -5 or -10" "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "an unknown vote accepted: $reviewer"; }
done
for required in '"true"' 1 '{}'; do
    # Built apart: bash 3.2 (macOS) brace-expands \"-escaped JSON nested in "$(...)".
    reviewer='{"displayName":"Cy","vote":0,"isRequired":'"$required"'}'
    expect_exit 3 sdd_complete "[$(pol $MR approved)]" "$(pr_votes $sha_a "[$reviewer]")"
    grep -q "isRequired must be a boolean" "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "a non-boolean isRequired read as not required: $required"; }
done
# A vote against still refuses, naming the reviewer, when another reviewer's entry is bad
# input, in either order; bad input alone stays bad input.
for reviewers in '[{"displayName":"Ann","vote":-10},{"displayName":"Bo","vote":1}]' '[{"displayName":"Bo","vote":"x"},{"displayName":"Ann","vote":-10}]'; do
    expect_exit 1 sdd_complete "[$(pol $MR approved)]" "$(pr_votes $sha_a "$reviewers")"
    grep -q 'Ann voted Reject' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "a Reject hidden by another reviewer's bad input: $reviewers"; }
done
echo '{"sdd":{"host":"azure-devops","archiveBypassReviewers":true}}' > "$rc/package.json"
out="$(sdd_complete "[$(pol $MR queued),$(pol $BUILD approved)]" "$(pr_votes $sha_a '[{"displayName":"Ann","vote":0},{"displayName":"Bo","vote":5}]')" --bypass-reviewers)" \
    || { echo "$out"; fail "an allowed bypass refused"; }
body_check "$out" "b.completionOptions.bypassPolicy === true && b.lastMergeSourceCommit.commitId === '$sha_a' && b.completionOptions.bypassReason.includes('$sha_a')" || fail "allowed bypass body: $out"
# A min-reviewer policy rejected by an explicit vote must not allow a bypass.
expect_exit 1 sdd_complete "[$(pol $MR rejected),$(pol $BUILD approved)]" "$(pr_votes $sha_a '[{"displayName":"Ann","vote":-10}]')" --bypass-reviewers
grep -q 'Ann voted Reject' "$TMP_ROOT/out" || fail "a Reject vote was bypassed"
expect_exit 1 sdd_complete "[$(pol $MR rejected)]" "$(pr_votes $sha_a '[{"displayName":"Bo","vote":-5}]')" --bypass-reviewers
grep -q 'Bo voted Waiting for author' "$TMP_ROOT/out" || fail "a Waiting-for-author vote was bypassed"
# Nor past the target pin.
expect_exit 1 sdd_complete "[$(pol $MR queued),$(pol $BUILD approved)]" "$(pr_votes $sha_a '[]' $sha_b)" --bypass-reviewers
grep -q "merge was computed against $sha_b" "$TMP_ROOT/out" || fail "a bypass past a moved target"
expect_exit 1 sdd_complete "[$(pol $MR queued)]" "$(pr_votes $sha_a '[{"displayName":"Cy","vote":0,"isRequired":true}]')" --bypass-reviewers
grep -q 'required reviewer' "$TMP_ROOT/out" || fail "a bypass past an unapproved required reviewer"
# --bypass-reviewers never adds a bypass that isn't needed.
out="$(sdd_complete "[$(pol $MR approved)]" "$(pr_votes $sha_a)" --bypass-reviewers)" || fail "approved with --bypass-reviewers refused"
body_check "$out" "b.completionOptions.bypassPolicy === undefined" || fail "an unneeded bypass: $out"
pass "complete-body: pinned, never past a vote against or an unapproved required reviewer, a bypass only when only the reviewer count is unmet"

# The merge strategy: from the branch's policy configurations, the first that every "Require a
# merge strategy" policy allows, squash first; named even under a bypass.
strategy_of() { # merge-policy configurations JSON, policies JSON, more args
    local saved="${CB_MP:-}"; CB_MP="$1"
    sdd_complete "${2:-[]}" "$(pr_votes $sha_a)" "${@:3}" | node -e 'process.stdout.write(JSON.parse(require("fs").readFileSync(0, "utf8")).completionOptions.mergeStrategy)'
    CB_MP="$saved"
}
[ "$(strategy_of '[]')" = squash ] || fail "no merge policy is not squash"
# As BgvSites' policy reads: only the allowed strategy is listed.
[ "$(strategy_of "[$(mpol '{"allowNoFastForward":true,"scope":[{"refName":"refs/heads/main","matchKind":"Exact"}]}')]")" = noFastForward ] || fail "a no-fast-forward-only policy"
[ "$(strategy_of "[$(mpol '{"allowRebase":true,"allowSquash":true}')]")" = squash ] || fail "squash-or-rebase policy"
[ "$(strategy_of "[$(mpol '{"allowRebaseMerge":true}')]")" = rebaseMerge ] || fail "semi-linear policy"
[ "$(strategy_of "[$(mpol '{"useSquashMerge":true}')]")" = squash ] || fail "the policy's older squash-only form"
[ "$(strategy_of "[$(mpol '{}')]")" = noFastForward ] || fail "a policy naming none is no-fast-forward"
[ "$(strategy_of "[$(mpol '{"allowSquash":true,"allowRebase":true}'),$(mpol '{"allowRebase":true}')]")" = rebase ] || fail "two policies' common strategy"
[ "$(strategy_of "[$(mpol '{"allowNoFastForward":true}' false)]")" = squash ] || fail "a disabled merge policy applied"
# Evaluations carry their configuration: those read as configurations too.
[ "$(strategy_of "[$(pol $MS approved true '{"allowRebase":true}')]")" = rebase ] || fail "a merge policy read from an evaluation"
CB_MP="[$(mpol '{"allowSquash":true}'),$(mpol '{"allowRebase":true}')]"
expect_exit 1 sdd_complete "[$(pol $MR approved)]" "$(pr_votes $sha_a)"
grep -q 'no merge type in common' "$TMP_ROOT/out" || fail "disjoint merge policies not refused"
CB_MP=''
# A bypass under a restrictive policy still names the allowed strategy.
[ "$(strategy_of "[$(mpol '{"allowRebase":true}')]" "[$(pol $MR queued)]" --bypass-reviewers)" = rebase ] || fail "a bypass ignored the merge policy"
# The PR's own evaluations name every policy that applies to it, inherited or prefix-scoped
# ones too: a merge policy there counts even when the branch's list misses it.
[ "$(strategy_of '[]' "[$(pol $MR approved),$(pol $MS approved true '{"allowRebase":true}')]")" = rebase ] || fail "a merge policy in the PR's evaluations ignored"
# A merge policy whose settings can't be read is bad input, never "anything goes".
CB_MP="[$(mpol null)]"
expect_exit 3 sdd_complete "[$(pol $MR approved)]" "$(pr_votes $sha_a)"
grep -q 'merge-strategy policy has no settings' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "unreadable merge policy settings not refused"; }
CB_MP=''
pass "complete-body names the merge strategy the branch's policies allow"

echo '{"sdd":{"host":"azure-devops","autoMerge":false}}' > "$rc/package.json"
expect_exit 1 sdd_complete "[$(pol $MR approved)]" "$(pr_votes $sha_a)"
grep -q 'autoMerge is false' "$TMP_ROOT/out" || fail "autoMerge false not honored"
echo '{}' > "$rc/package.json"
expect_exit 1 sdd_complete "[$(pol $MR approved)]" "$(pr_votes $sha_a)"
grep -q 'not on Azure DevOps' "$TMP_ROOT/out" || fail "complete-body ran for a GitHub repo"
echo '{"sdd":{"host":"azure-devops"}}' > "$rc/package.json"
printf '[%s]' "$(pol $MR approved)" > "$TMP_ROOT/pol-ok"
pr_votes $sha_a > "$TMP_ROOT/pr-ok"
echo '[]' > "$TMP_ROOT/mp-ok"
expect_exit 3 node "$AZ" complete-body --commit "$sha_a" --target abc --pr "$TMP_ROOT/pr-ok" --policies "$TMP_ROOT/pol-ok" --merge-policies "$TMP_ROOT/mp-ok"
grep -q -- '--target must be a full 40-character commit id' "$TMP_ROOT/out" || fail "a short target id not refused by name"
expect_exit 2 node "$AZ" complete-body --commit "$sha_a" --pr "$TMP_ROOT/pr-ok" --policies "$TMP_ROOT/pol-ok" --merge-policies "$TMP_ROOT/mp-ok"
expect_exit 2 node "$AZ" complete-body --commit "$sha_a" --target "$tgt_a" --target "$tgt_a" --pr "$TMP_ROOT/pr-ok" --policies "$TMP_ROOT/pol-ok" --merge-policies "$TMP_ROOT/mp-ok"
expect_exit 3 node "$AZ" complete-body --commit abc --target "$tgt_a" --pr "$TMP_ROOT/pr-ok" --policies "$TMP_ROOT/pol-ok" --merge-policies "$TMP_ROOT/mp-ok"
grep -q 'full 40-character commit id' "$TMP_ROOT/out" || fail "a short commit id not refused by name"
expect_exit 2 node "$AZ" complete-body --commit "$sha_a" --target "$tgt_a" --commit "$sha_a" --pr "$TMP_ROOT/pr-ok" --policies "$TMP_ROOT/pol-ok" --merge-policies "$TMP_ROOT/mp-ok"
expect_exit 2 node "$AZ" complete-body --commit "$sha_a" --target "$tgt_a" --pr "$TMP_ROOT/pr-ok" --policies "$TMP_ROOT/pol-ok" --merge-policies "$TMP_ROOT/mp-ok" --message --bypass-reviewers
expect_exit 2 node "$AZ" complete-body --commit "$sha_a" --target "$tgt_a" --pr "$TMP_ROOT/pr-ok" --policies "$TMP_ROOT/pol-ok"
expect_exit 2 node "$AZ" complete-body --commit "$sha_a" --target "$tgt_a" --pr - --policies - --merge-policies "$TMP_ROOT/mp-ok"
pass "complete-body: settings, a bad commit id and usage errors"

# installed: npm's record of the install against a lock, both ways.
ri="$TMP_ROOT/installed" && mkdir -p "$ri/node_modules/@fission-ai/openspec"
lock_entry() { # name, version, integrity
    printf '"node_modules/%s":{"version":"%s","resolved":"https://registry.npmjs.org/%s/-/x-%s.tgz","integrity":"%s","dev":true}' "$1" "$2" "$1" "$2" "$3"
}
OS_GOOD="$(lock_entry @fission-ai/openspec 1.14.1 sha512-good)"
DEP_GOOD="$(lock_entry dep 1.0.0 sha512-dep)"
# package-lock.json as npm writes it, with the entries given.
lock_file() { # dir, entries
    printf '{"name":"x","lockfileVersion":3,"requires":true,"packages":{"":{"devDependencies":{"@fission-ai/openspec":"1.14.1"}},%s}}\n' "$2" > "$1/package-lock.json"
}
# What npm leaves after an install: its record of it (node_modules/.package-lock.json), and
# OpenSpec's own package.json.
stamp_install() { # dir, record entries, installed OpenSpec version
    printf '{"name":"x","lockfileVersion":3,"requires":true,"packages":{%s}}\n' "$2" > "$1/node_modules/.package-lock.json"
    printf '{"name":"@fission-ai/openspec","version":"%s"}\n' "$3" > "$1/node_modules/@fission-ai/openspec/package.json"
}
installed_says() { # the problem line wanted (empty: ok)
    local got=0
    node "$AZ" installed "$ri" > "$TMP_ROOT/out" 2>&1 || got=$?
    if [ -z "$1" ]; then
        [ $got -eq 0 ] && [ "$(cat "$TMP_ROOT/out")" = installed=ok ] || { cat "$TMP_ROOT/out"; fail "installed: not ok"; }
    else
        [ $got -eq 1 ] && [ "$(tail -n 1 "$TMP_ROOT/out")" = installed=mismatch ] || { cat "$TMP_ROOT/out"; fail "installed: not a mismatch ($1)"; }
        grep -qxF -- "- $1" "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "installed did not say: $1"; }
    fi
}
lock_file "$ri" "$OS_GOOD,$DEP_GOOD"
stamp_install "$ri" "$OS_GOOD,$DEP_GOOD" 1.14.1
installed_says ''
[ "$(node_in "$ri" "$AZ" installed)" = installed=ok ] || fail "installed does not default to the current directory"
stamp_install "$ri" "$OS_GOOD" 1.14.1
installed_says "dep: the lock pins it, but it isn't installed"
stamp_install "$ri" "$OS_GOOD,$DEP_GOOD,$(lock_entry extra 1.0.0 sha512-x)" 1.14.1
installed_says "extra: installed, but package-lock.json doesn't name it"
stamp_install "$ri" "$OS_GOOD,$(lock_entry dep 9.9.9 sha512-dep)" 1.14.1
installed_says "dep: installed version 9.9.9, the lock pins 1.0.0"
stamp_install "$ri" "$OS_GOOD,$DEP_GOOD" 1.15.0
installed_says "@fission-ai/openspec's package.json says 1.15.0, the lock pins 1.14.1"
rm "$ri/node_modules/@fission-ai/openspec/package.json"
installed_says "@fission-ai/openspec's package.json says none, the lock pins 1.14.1"
# Optional and peer packages the lock pins may be left out (another platform's binaries).
lock_file "$ri" "$OS_GOOD,$DEP_GOOD,\"node_modules/fsevents\":{\"version\":\"2.0.0\",\"optional\":true},\"node_modules/p\":{\"version\":\"1.0.0\",\"peer\":true}"
stamp_install "$ri" "$OS_GOOD,$DEP_GOOD" 1.14.1
installed_says ''
# The same tarball from another registry URL (a mirror) is the same package; another integrity
# isn't. Where the lock pins no integrity, the URL is what identifies it.
stamp_install "$ri" "$OS_GOOD,\"node_modules/dep\":{\"version\":\"1.0.0\",\"resolved\":\"https://feed.example/dep-1.0.0.tgz\",\"integrity\":\"sha512-dep\"}" 1.14.1
installed_says ''
lock_file "$ri" "$OS_GOOD,\"node_modules/dep\":{\"version\":\"1.0.0\",\"resolved\":\"https://registry.npmjs.org/dep/-/x-1.0.0.tgz\"}"
installed_says "dep: installed resolved https://feed.example/dep-1.0.0.tgz, the lock pins https://registry.npmjs.org/dep/-/x-1.0.0.tgz"
lock_file "$ri" "$OS_GOOD,$DEP_GOOD"
stamp_install "$ri" "$OS_GOOD,\"node_modules/dep\":{\"version\":\"1.0.0\",\"integrity\":\"sha512-dep\",\"link\":true}" 1.14.1
installed_says "dep: installed link true, the lock pins none"
lock_file "$ri" "\"node_modules/dep\":{\"version\":\"1.0.0\",\"integrity\":\"sha512-dep\"}"
stamp_install "$ri" "\"node_modules/dep\":{\"version\":\"1.0.0\",\"integrity\":\"sha512-dep\"}" 1.14.1
installed_says "package-lock.json pins no @fission-ai/openspec"
# Untrusted text from the record stays on one line; an inherited property is never a pin.
lock_file "$ri" "$OS_GOOD,$DEP_GOOD"
stamp_install "$ri" "$OS_GOOD,$(lock_entry dep '1.0.0\ninstalled=ok' sha512-dep)" 1.14.1
[ "$(node "$AZ" installed "$ri" | grep -c '^installed=')" = 1 ] || fail "a version with a line break forged a line"
stamp_install "$ri" "$OS_GOOD,$DEP_GOOD,\"__proto__\":{\"version\":\"1.0.0\"}" 1.14.1
installed_says "__proto__: installed, but package-lock.json doesn't name it"
# --lock reads another file; a missing lock or record is a mismatch, a lock without packages bad input.
stamp_install "$ri" "$OS_GOOD,$DEP_GOOD" 1.14.1
cp "$ri/package-lock.json" "$TMP_ROOT/other-lock.json" && rm "$ri/package-lock.json"
installed_says "there is no lock file ($ri/package-lock.json)"
node "$AZ" installed --lock "$TMP_ROOT/other-lock.json" "$ri" >/dev/null || fail "installed --lock"
mv "$TMP_ROOT/other-lock.json" "$ri/package-lock.json"
mv "$ri/node_modules/.package-lock.json" "$TMP_ROOT/record.json"
installed_says "node_modules has no record of an npm install (node_modules/.package-lock.json)"
mv "$TMP_ROOT/record.json" "$ri/node_modules/.package-lock.json"
echo '{"lockfileVersion":1,"dependencies":{}}' > "$TMP_ROOT/v1-lock.json"
expect_exit 3 node "$AZ" installed --lock "$TMP_ROOT/v1-lock.json" "$ri"
grep -q 'has no packages object (lockfileVersion 2 or later)' "$TMP_ROOT/out" || fail "a lockfileVersion 1 lock not explained"
expect_exit 2 node "$AZ" installed a b
expect_exit 2 node "$AZ" installed --x
expect_exit 2 node "$AZ" installed --lock
pass "sdd-azure installed: npm's record against the lock, both ways, by integrity, and its usage"

# --- Azure DevOps: sdd-azure-pr.sh, against a stub az and a real origin ----------------------
# An origin holds the default branch with one active change, and its archive branch. A clean
# checkout of main runs the script; its configured origin is an Azure Repos URL that git
# rewrites (insteadOf) to the local origin. ado_setup makes one, with the settings given.
ADO_URL='https://dev.azure.com/example/My%20Project/_git/repo'
ado_setup() { # package.json "sdd" settings
    ao="$TMP_ROOT/ado-origin.$RANDOM$RANDOM" && awc="$ao-checkout"
    git init -q -b main "$ao"
    git -C "$ao" config user.email test@example.com && git -C "$ao" config user.name Test
    mkdir -p "$ao/scripts" "$ao/openspec/specs/base" && cp -R "$T" "$ao/scripts/sdd"
    printf '{"sdd":%s}\n' "$1" > "$ao/package.json"
    echo node_modules > "$ao/.gitignore"
    echo ok > "$ao/openspec/specs/base/spec.md"
    lock_file "$ao" "$OS_GOOD,$DEP_GOOD"
    add_change "$ao" c-one
    git -C "$ao" add -A && git -C "$ao" commit -q -m main
    install_stub "$ao"
    git -C "$ao" checkout -q -b archive/c-one
    STUB_DATE=2026-01-01 bash "$ao/scripts/sdd/sdd-archive.sh" run -C "$ao" >/dev/null
    git -C "$ao" add -A && git -C "$ao" commit -q -m "Archive c-one"
    ahead="$(git -C "$ao" rev-parse HEAD)"
    git -C "$ao" checkout -q -b outside archive/c-one && echo changed > "$ao/README.md"
    git -C "$ao" add -A && git -C "$ao" commit -q -m outside
    outside="$(git -C "$ao" rev-parse HEAD)"
    git -C "$ao" checkout -q -b plain main && echo changed > "$ao/README.md"
    git -C "$ao" add -A && git -C "$ao" commit -q -m plain
    plain="$(git -C "$ao" rev-parse HEAD)"
    git -C "$ao" checkout -q main
    atip="$(git -C "$ao" rev-parse main)"
    git clone -q "$ao" "$awc"
    install_stub "$awc"
    stamp_install "$awc" "$OS_GOOD,$DEP_GOOD" 1.14.1
    git -C "$awc" config remote.origin.url "$ADO_URL"
    git -C "$awc" config "url.$ao.insteadOf" "$ADO_URL"
    APR="$awc/scripts/sdd/sdd-azure-pr.sh"
}

azbin="$TMP_ROOT/azbin" && mkdir -p "$azbin"
cat > "$azbin/az" <<'EOF'
#!/usr/bin/env bash
# A stub az: logs every call to $AZ_LOG, and answers from the files in $AZ_FIX. The n-th call
# of a kind gets <kind>.<n>.json if there is one, else <kind>.json; <kind>.<n>.fail makes it
# fail, and <kind>.<n>.hook runs first. A file named bom puts a byte order mark first.
printf '%s\n' "$*" >> "$AZ_LOG"
printf 'PYTHONIOENCODING=%s\n' "${PYTHONIOENCODING:-}" >> "$AZ_FIX/env.log"
F="$AZ_FIX"
serve() {
    local n
    n=$(( $(cat "$F/$1.count" 2>/dev/null || echo 0) + 1 )); echo $n > "$F/$1.count"
    # A hook runs as the test would: without the no-path-conversion setting az is called with.
    [ ! -f "$F/$1.$n.hook" ] || env -u MSYS2_ARG_CONV_EXCL bash "$F/$1.$n.hook" >/dev/null 2>&1 \
        || { echo "stub az: $1 call $n's hook failed" >&2; exit 9; }
    if [ -f "$F/$1.$n.fail" ]; then echo "ERROR: stub az: $1 call $n failed" >&2; exit 1; fi
    [ ! -f "$F/bom" ] || printf '\357\273\277'
    if [ -f "$F/$1.$n.json" ]; then cat "$F/$1.$n.json"; else cat "$F/$1.json"; fi
}
arg() { # the value after a flag
    local want="$1"; shift
    while [ $# -gt 0 ]; do [ "$1" != "$want" ] || { printf '%s' "$2"; return; }; shift; done
}
case "$1 $2 $3" in
    "repos pr list") serve list ;;
    "repos pr show") if [ -f "$F/patched" ]; then serve done; else serve pr; fi ;;
    "repos pr policy") serve policies ;;
    "repos policy list") serve merge-policies ;;
    "repos show --org") serve repo ;;
    "extension show --name")
        [ ! -f "$F/no-extension" ] || { echo "ERROR: The extension azure-devops is not installed." >&2; exit 1; }
        echo '{"name":"azure-devops"}' ;;
    rest*)
        method="$(arg --method "$@")"; body="$(arg --body "$@")"; body="${body#@}"
        printf 'rest %s %s\n' "$method" "$(arg --url "$@")" >> "$F/rest.log"
        case "$method" in
            patch)
                [ ! -f "$F/refuse" ] || { echo "ERROR: TF401181: The pull request was updated" >&2; exit 1; }
                cp "$body" "$F/body.json"; touch "$F/patched"; echo '{}' ;;
            post) cp "$body" "$F/create-body.json"; serve created ;;
            *) echo "stub az: unexpected rest $method" >&2; exit 9 ;;
        esac ;;
    *) echo "stub az: unexpected: $*" >&2; exit 9 ;;
esac
EOF
chmod +x "$azbin/az"
# A fresh scenario: the PR (head, then field overrides), approved policies, no merge policy, a
# completion that lands exactly what was verified.
ado_scenario() {
    AZ_FIX="$TMP_ROOT/azfix.$RANDOM$RANDOM" && mkdir -p "$AZ_FIX" && AZ_LOG="$AZ_FIX/log" && : > "$AZ_LOG"
    export AZ_FIX AZ_LOG
    local head="$1"; shift
    # The PR's merge, computed against the tip.
    tgt_a="$atip"
    local branch
    branch="$(git -C "$ao" for-each-ref --points-at "$head" --format='%(refname:lstrip=2)' refs/heads | sed -n 1p)"
    sha_a="$head" pr_json sourceRefName "\"refs/heads/$branch\"" "$@" > "$AZ_FIX/pr.json"
    printf '[%s,%s]' "$(pol $MR approved)" "$(pol $BUILD approved)" > "$AZ_FIX/policies.json"
    echo '[]' > "$AZ_FIX/merge-policies.json"
    printf '{"id":"%s","name":"repo","project":{"id":"%s","name":"My Project"}}' "$REPO_ID" "$PROJ_ID" > "$AZ_FIX/repo.json"
    sha_a="$head" pr_json status '"completed"' lastMergeTargetCommit "{\"commitId\":\"$atip\"}" > "$AZ_FIX/done.json"
}
# PYTHONIOENCODING starts as a sentinel, so only the script setting it passes that check.
apr() { (cd "$awc" && PATH="$azbin:$PATH" PYTHONIOENCODING=sentinel SDD_AZ_POLL=1 SDD_AZ_WAIT_MERGE="${WM:-0}" SDD_AZ_WAIT_POLICIES="${WP:-0}" SDD_AZ_WAIT_COMPLETE="${WC:-0}" bash "$APR" "$@"); }
no_patch() { ! grep -q '^rest patch' "$AZ_FIX/rest.log" 2>/dev/null || { cat "$AZ_FIX/rest.log"; fail "$1: the PR was completed"; }; }
ends() { # state, what: the last line of the last expect_exit's output
    [ "$(tail -n 1 "$TMP_ROOT/out")" = "archive-pr: $1" ] || { cat "$TMP_ROOT/out"; fail "$2: not archive-pr: $1"; }
}
PATCH_URL="https://dev.azure.com/example/$PROJ_ID/_apis/git/repositories/$REPO_ID/pullrequests/7?api-version=7.1"

ado_setup '{"host":"azure-devops"}'
ado_scenario "$ahead"
out="$(apr merge --default main --pr 7 --message 'Archive c-one')" || { echo "$out"; cat "$AZ_LOG"; fail "a verified archive PR did not complete"; }
[ "$(printf '%s\n' "$out" | tail -n 1)" = "archive-pr: completed" ] || { echo "$out"; fail "merge state"; }
printf '%s\n' "$out" | grep -qx 'archive-mechanical: success' || fail "merge did not run verify"
[ "$(cat "$AZ_FIX/rest.log")" = "rest patch $PATCH_URL" ] || { cat "$AZ_FIX/rest.log"; fail "the completion is not a PATCH to the repository's pullrequests/<id>"; }
grep -q -- "^rest --method patch --resource 499b84ac-1321-427f-aa17-267ca6975798 --url $PATCH_URL " "$AZ_LOG" || { cat "$AZ_LOG"; fail "az rest's arguments"; }
grep -qx 'repos pr show --org https://dev.azure.com/example --id 7 -o json' "$AZ_LOG" || { cat "$AZ_LOG"; fail "pr show takes only --org and --id"; }
grep -qx "repos policy list --org https://dev.azure.com/example --project $PROJ_ID --repository-id $REPO_ID --branch main -o json" "$AZ_LOG" || { cat "$AZ_LOG"; fail "the merge policies are not the branch's"; }
body_check "$(cat "$AZ_FIX/body.json")" "b.lastMergeSourceCommit.commitId === '$ahead' && b.completionOptions.mergeStrategy === 'squash' && b.completionOptions.mergeCommitMessage === 'Archive c-one' && b.completionOptions.bypassPolicy === undefined" || fail "completion body: $(cat "$AZ_FIX/body.json")"
# BgvSites' merge policy, as az repos policy list prints it: no-fast-forward only.
ado_scenario "$ahead"
printf '[%s]' "$(mpol '{"allowNoFastForward":true,"scope":[{"matchKind":"Exact","refName":"refs/heads/main","repositoryId":"r"}]}')" > "$AZ_FIX/merge-policies.json"
apr merge --default main --pr 7 >/dev/null || fail "a no-fast-forward-only branch"
body_check "$(cat "$AZ_FIX/body.json")" "b.completionOptions.mergeStrategy === 'noFastForward'" || fail "the branch's merge policy not used"
# az output that starts with a byte order mark.
ado_scenario "$ahead" && touch "$AZ_FIX/bom"
apr merge --default main --pr 7 >/dev/null || fail "BOM-prefixed az output"
# az on Windows writes in the console's code page unless told otherwise: every call asks for UTF-8.
[ -s "$AZ_FIX/env.log" ] && ! grep -vqx 'PYTHONIOENCODING=utf-8' "$AZ_FIX/env.log" || { cat "$AZ_FIX/env.log"; fail "az not asked for UTF-8 output"; }
pass "sdd-azure-pr merge: verifies with the checkout's scripts, completes pinned with a PATCH to the repository's PR, confirms both commits"

# Waits: a merge being computed, a PR naming an older head than its branch, a running build.
ado_scenario "$ahead"
sha_a="$ahead" pr_json sourceRefName '"refs/heads/archive/c-one"' mergeStatus '"queued"' > "$AZ_FIX/pr.1.json"
WM=1 apr merge --default main --pr 7 >/dev/null || fail "a queued merge was not waited for"
ado_scenario "$ahead" mergeStatus '"queued"'
expect_exit 1 apr merge --default main --pr 7
ends timeout "a merge never computed"
no_patch "a queued merge"
ado_scenario "$ahead"
sha_a="$plain" pr_json sourceRefName '"refs/heads/archive/c-one"' > "$AZ_FIX/pr.1.json"
WM=1 apr merge --default main --pr 7 >/dev/null || fail "a PR naming an older head was not read again"
# A merge Azure DevOps computed against an older commit than the tip: it recomputes shortly.
ado_scenario "$ahead"
sha_a="$ahead" tgt_a="$sha_b" pr_json sourceRefName '"refs/heads/archive/c-one"' > "$AZ_FIX/pr.1.json"
WM=1 apr merge --default main --pr 7 >/dev/null || fail "a merge computed against another target was not read again"
ado_scenario "$ahead"
sha_a="$ahead" tgt_a="$sha_b" pr_json sourceRefName '"refs/heads/archive/c-one"' > "$AZ_FIX/pr.json"
expect_exit 1 apr merge --default main --pr 7
ends timeout "a merge never computed against the tip"
grep -q "compute the PR's merge against main's tip $atip (it says $sha_b" "$TMP_ROOT/out" || fail "the target wait not explained"
! grep -q '^archive-mechanical:' "$TMP_ROOT/out" || fail "verify ran before the merge was computed against the tip"
ado_scenario "$ahead"
sha_a="$plain" pr_json sourceRefName '"refs/heads/archive/c-one"' > "$AZ_FIX/pr.json"
expect_exit 1 apr merge --default main --pr 7
ends timeout "a PR that never names its branch's head"
grep -q "to name its branch's head ($ahead; it says $plain)" "$TMP_ROOT/out" || fail "the head mismatch not explained"
ado_scenario "$ahead"
printf '[%s]' "$(pol $BUILD running)" > "$AZ_FIX/policies.1.json"
WP=1 apr merge --default main --pr 7 >/dev/null || fail "a build that finished during the wait"
ado_scenario "$ahead"
printf '[%s]' "$(pol $BUILD running)" > "$AZ_FIX/policies.json"
expect_exit 1 apr merge --default main --pr 7
ends timeout "a build that never finishes"
no_patch "a running build"
pass "sdd-azure-pr merge waits for a merge, a PR's head and a build, and times out"

# Refusals, each before completing.
ado_scenario "$outside"
expect_exit 1 apr merge --default main --pr 7
ends refused "a non-mechanical PR"
grep -q 'changed outside openspec/: README.md' "$TMP_ROOT/out" || fail "verify's reason not shown"
no_patch "a failed verify"
ado_scenario "$plain"
expect_exit 1 apr merge --default main --pr 7
grep -qx 'archive-mechanical: not-an-archive-pr' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "verify did not run on a plain PR"; }
ends refused "a PR that isn't an archive"
no_patch "not an archive PR"
for problem in "from a fork|forkSource|{\"repository\":{}}" "auto-complete is set|autoCompleteSetBy|{\"displayName\":\"Ann\"}" "is a draft|isDraft|true"; do
    ado_scenario "$ahead" "$(printf '%s' "$problem" | cut -d'|' -f2)" "$(printf '%s' "$problem" | cut -d'|' -f3)"
    expect_exit 1 apr merge --default main --pr 7
    ends refused "a PR $(printf '%s' "$problem" | cut -d'|' -f1)"
    grep -qF -- "$(printf '%s' "$problem" | cut -d'|' -f1)" "$TMP_ROOT/out" || fail "not said: $problem"
    no_patch "$problem"
done
ado_scenario "$ahead"
printf '[%s]' "$(pol $MR queued)" > "$AZ_FIX/policies.json"
expect_exit 1 apr merge --default main --pr 7
ends review "an unmet reviewer policy"
no_patch "a PR that needs a review"
expect_exit 1 apr merge --default main --pr 7 --bypass-reviewers
grep -q 'archiveBypassReviewers is not true' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "--bypass-reviewers bypassed without the setting"; }
ends refused "a bypass without the setting"
no_patch "a bypass without the setting"
for unmet in "$(pol $BUILD rejected)" "$(pol $RR queued)" "$(pol $STATUS_POLICY running)"; do
    ado_scenario "$ahead"
    printf '[%s]' "$unmet" > "$AZ_FIX/policies.json"
    expect_exit 1 apr merge --default main --pr 7
    ends refused "a blocking policy: $unmet"
    grep -q "waiting won't meet it" "$TMP_ROOT/out" || fail "not refused at once: $unmet"
    no_patch "$unmet"
done
ado_scenario "$ahead" reviewers '[{"displayName":"Ann","vote":-10}]'
expect_exit 1 apr merge --default main --pr 7
ends refused "a Reject vote with approved policies"
grep -q 'Ann voted Reject' "$TMP_ROOT/out" || fail "the vote not named"
no_patch "a Reject vote"
ado_scenario "$ahead" reviewers '[{"displayName":"Cy","vote":0,"isRequired":true}]'
expect_exit 1 apr merge --default main --pr 7
ends refused "an unapproved required reviewer"
no_patch "an unapproved required reviewer"
ado_scenario "$ahead"
out="$(apr merge --default main --pr 7 --no-merge)" || { echo "$out"; fail "--no-merge"; }
[ "$(printf '%s\n' "$out" | tail -n 1)" = "archive-pr: verified" ] || fail "--no-merge state"
no_patch "--no-merge"
pass "sdd-azure-pr merge refuses before completing: verify, a PR problem, a review, a policy, a vote, --no-merge"

# Failures: each says why, and ends failed.
ado_scenario "$ahead" && touch "$AZ_FIX/pr.1.fail"
expect_exit 1 apr merge --default main --pr 7
ends failed "az pr show failing"
grep -q 'az repos pr show failed' "$TMP_ROOT/out" && grep -q '^  | ERROR: stub az: pr call 1 failed' "$TMP_ROOT/out" || fail "az's failure not shown"
ado_scenario "$ahead" && echo 'not json' > "$AZ_FIX/pr.json"
expect_exit 1 apr merge --default main --pr 7
ends failed "unreadable PR JSON"
grep -q 'sdd-azure.mjs pr failed' "$TMP_ROOT/out" || fail "the helper's failure not named"
ado_scenario "$ahead"
printf '[{"configuration":{"type":{"id":"%s"}},"status":"approved"}]' "$BUILD" > "$AZ_FIX/policies.json"
expect_exit 1 apr merge --default main --pr 7
ends failed "policies without isBlocking"
grep -q 'sdd-azure.mjs policies failed' "$TMP_ROOT/out" && grep -q 'isBlocking' "$TMP_ROOT/out" || fail "the policies failure not explained"
# Right before completing: a push, a recompute, an az failure.
ado_scenario "$ahead"
sha_a="$sha_b" pr_json sourceRefName '"refs/heads/archive/c-one"' > "$AZ_FIX/pr.2.json"
expect_exit 1 apr merge --default main --pr 7
grep -q "head is no longer $ahead" "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "a push after the verify not refused"; }
ends refused "a push after the verify"
no_patch "a push after the verify"
ado_scenario "$ahead"
sha_a="$ahead" pr_json sourceRefName '"refs/heads/archive/c-one"' mergeStatus '"queued"' > "$AZ_FIX/pr.2.json"
expect_exit 1 apr merge --default main --pr 7
ends behind "a recompute right before completing"
no_patch "a recompute"
ado_scenario "$ahead" && touch "$AZ_FIX/pr.2.fail"
expect_exit 1 apr merge --default main --pr 7
ends failed "az failing right before completing"
no_patch "an az failure right before completing"
# The completion: refused, abandoned, failed, still pending, or landing something else.
# Once the PATCH is sent, the PR may complete whatever this run sees: every end but completed
# keeps the verified commit, by a ref the output names.
clear_refs() { git -C "$awc" for-each-ref --format='%(refname)' refs/sdd/ | while read -r x; do git -C "$awc" update-ref -d "$x"; done; }
kept_ref() { # what: exactly one ref kept, at the verified head, and named
    local kept
    kept="$(git -C "$awc" for-each-ref --format='%(refname) %(objectname)' refs/sdd/)"
    [ "$(printf '%s\n' "$kept" | grep -c .)" = 1 ] && [ "${kept#* }" = "$ahead" ] || { echo "$kept"; fail "$1: no ref kept to the verified commit"; }
    grep -qF "kept as ${kept% *}" "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "$1: the kept ref not named"; }
    clear_refs
}
clear_refs
ado_scenario "$ahead" && touch "$AZ_FIX/refuse"
expect_exit 1 apr merge --default main --pr 7
grep -q '^  | ERROR: TF401181' "$TMP_ROOT/out" || fail "az's refusal not shown"
ends failed "a refused completion"
kept_ref "a refused completion"
ado_scenario "$ahead"
sha_a="$ahead" pr_json status '"abandoned"' > "$AZ_FIX/done.json"
expect_exit 1 apr merge --default main --pr 7
ends refused "an abandoned PR"
clear_refs
ado_scenario "$ahead"
sha_a="$ahead" pr_json mergeStatus '"failure"' > "$AZ_FIX/done.json"
expect_exit 1 apr merge --default main --pr 7
ends failed "a failed merge"
clear_refs
grep -q 'merge status failure' "$TMP_ROOT/out" || fail "the failed merge status not named"
ado_scenario "$ahead"
sha_a="$ahead" pr_json mergeStatus '"queued"' > "$AZ_FIX/done.json"
expect_exit 1 apr merge --default main --pr 7
ends timeout "a completion that never finishes"
kept_ref "a completion that never finishes"
ado_scenario "$ahead"
sha_a="$ahead" pr_json status '"completed"' lastMergeTargetCommit "{\"commitId\":\"$sha_b\"}" > "$AZ_FIX/done.json"
expect_exit 1 apr merge --default main --pr 7
ends unverified "a completion against another target"
kept_ref "an unverified completion"
# A run's ref is its own: a ref already there, by the name earlier versions used, is never
# touched, and a completed run leaves nothing behind.
git -C "$awc" update-ref refs/sdd/archive-head "$plain"
ado_scenario "$ahead"
apr merge --default main --pr 7 >/dev/null || fail "a run with refs/sdd/archive-head already there"
[ "$(git -C "$awc" for-each-ref --format='%(refname) %(objectname)' refs/sdd/)" = "refs/sdd/archive-head $plain" ] \
    || { git -C "$awc" for-each-ref refs/sdd/; fail "a run touched another ref, or left its own"; }
git -C "$awc" update-ref -d refs/sdd/archive-head
# Right before completing, a build queued again is a wait to run again, not a refusal.
ado_scenario "$ahead"
printf '[%s]' "$(pol $BUILD running)" > "$AZ_FIX/policies.2.json"
expect_exit 1 apr merge --default main --pr 7
ends timeout "a build queued again right before completing"
grep -q 'run again once it finishes' "$TMP_ROOT/out" || fail "the requeued build not explained"
no_patch "a build queued again right before completing"
# verify that can't run here is this checkout's failure, never a verdict on the PR.
ado_scenario "$ahead"
mv "$awc/node_modules/@fission-ai/openspec/bin/openspec.js" "$TMP_ROOT/openspec.js.away"
expect_exit 1 apr merge --default main --pr 7
mv "$TMP_ROOT/openspec.js.away" "$awc/node_modules/@fission-ai/openspec/bin/openspec.js"
ends failed "verify unable to run"
grep -q 'OpenSpec is not installed' "$TMP_ROOT/out" && grep -q 'verify could not run' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "a local verify failure not explained"; }
! grep -q 'not a mechanical archive' "$TMP_ROOT/out" || fail "a local verify failure blamed the PR"
no_patch "verify unable to run"
# Only verify's success, right after the comparison of the tip with the verified head, passes.
fake_verify() { # the lines the fake sdd-archive.sh prints, its exit status (default 0)
    git -C "$awc" update-index --skip-worktree scripts/sdd/sdd-archive.sh
    printf '#!/usr/bin/env bash\nprintf "%%s\\n" %s\nexit %s\n' "$1" "${2:-0}" > "$awc/scripts/sdd/sdd-archive.sh"
    ado_scenario "$ahead"
    expect_exit 1 apr merge --default main --pr 7
    git -C "$awc" update-index --no-skip-worktree scripts/sdd/sdd-archive.sh
    git -C "$awc" checkout -q -- scripts/sdd/sdd-archive.sh
    ends refused "verify printing: $1"
    no_patch "verify printing: $1"
}
fake_verify "'archive-mechanical: success'"
fake_verify "'- compared base $atip with result $ahead' 'archive-mechanical: success' 'extra'"
fake_verify "'- compared base $sha_b with result $ahead' 'archive-mechanical: success'"
fake_verify "'- compared base $atip with result $sha_b' 'archive-mechanical: success'"
# Attack: a success that verify's own exit status contradicts, a failure after a success, a
# success with something after it on the line, or for an abbreviated commit.
fake_verify "'- compared base $atip with result $ahead' 'archive-mechanical: success'" 1
fake_verify "'- compared base $atip with result $ahead' 'archive-mechanical: success' 'archive-mechanical: failure'"
fake_verify "'- compared base $atip with result $ahead' 'archive-mechanical: success x'"
fake_verify "'- compared base ${atip:0:12} with result $ahead' 'archive-mechanical: success'"
# Attack: a PR titled "Archive..." from an ordinary branch: find lists it (the title is how a
# hand-opened archive PR is found), and verify, the gate, refuses it.
ado_scenario "$plain" title '"Archive everything"'
expect_exit 1 apr merge --default main --pr 7
grep -qx 'archive-mechanical: not-an-archive-pr' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "a PR titled Archive was not verified"; }
ends refused "a non-archive PR titled Archive"
no_patch "a non-archive PR titled Archive"
# Attack: a push to the PR's branch after the verify, which Azure DevOps doesn't name as the
# PR's head yet: the branch is read from git right before completing.
ado_scenario "$ahead"
printf 'git -C %s checkout -q archive/c-one && echo late > %s/openspec/late.md && git -C %s add -A && git -C %s commit -q -m late && git -C %s checkout -q main\n' "$ao" "$ao" "$ao" "$ao" "$ao" > "$AZ_FIX/policies.2.hook"
expect_exit 1 apr merge --default main --pr 7
late="$(git -C "$ao" rev-parse archive/c-one)"
git -C "$ao" branch -q -f archive/c-one "$ahead"
[ "$late" != "$ahead" ] || fail "the late push didn't land"
grep -qF "the PR's branch refs/heads/archive/c-one is $late on origin, not the verified $ahead" "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "a push the PR doesn't name yet not caught"; }
ends refused "a push after the verify, not yet the PR's head"
no_patch "a push after the verify, not yet the PR's head"
# The target: Azure DevOps computed the PR's merge against another commit than the verified tip
# (the default branch moved, or the remote git reads is a mirror that lags).
ado_scenario "$ahead"
sha_a="$ahead" tgt_a="$sha_b" pr_json sourceRefName '"refs/heads/archive/c-one"' > "$AZ_FIX/pr.2.json"
expect_exit 1 apr merge --default main --pr 7
ends behind "a PR merged against another target"
grep -q "Azure DevOps computed the PR's merge against $sha_b, not the verified $atip" "$TMP_ROOT/out" || fail "the moved target not explained"
no_patch "a PR merged against another target"
# OpenSpec must be the one the tip's package-lock.json pins: never one a PR branch installed.
os_refused() { # what
    expect_exit 1 apr merge --default main --pr 7
    ends failed "$1"
    grep -q 'npm ci --ignore-scripts' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "$1: no remedy given"; }
    ! grep -q '^archive-mechanical:' "$TMP_ROOT/out" || fail "$1: verify ran"
    no_patch "$1"
    stamp_install "$awc" "$OS_GOOD,$DEP_GOOD" 1.14.1
}
ado_scenario "$ahead"
stamp_install "$awc" "$(lock_entry @fission-ai/openspec 1.14.1 sha512-evil),$DEP_GOOD" 1.14.1
os_refused "OpenSpec installed from another lock"
grep -q '@fission-ai/openspec: installed integrity sha512-evil, the lock pins sha512-good' "$TMP_ROOT/out" || fail "the integrity mismatch not named"
stamp_install "$awc" "$OS_GOOD,$(lock_entry dep 9.9.9 sha512-dep)" 1.14.1
os_refused "a dependency installed from another lock"
stamp_install "$awc" "$OS_GOOD,$DEP_GOOD,$(lock_entry extra 1.0.0 sha512-x)" 1.14.1
os_refused "a package the lock doesn't name"
stamp_install "$awc" "$OS_GOOD,$DEP_GOOD" 1.15.0
os_refused "an OpenSpec whose own version differs"
rm "$awc/node_modules/.package-lock.json"
os_refused "no record of an npm install"
grep -q 'node_modules has no record of an npm install' "$TMP_ROOT/out" || fail "the missing record not named"
grep -q '^repos pr show' "$AZ_LOG" && fail "the PR was read before the install was checked"
# The lock is the tip's commit's, never the working tree's: a lock edited under skip-worktree
# to match a PR's install doesn't pass.
ado_scenario "$ahead"
git -C "$awc" update-index --skip-worktree package-lock.json
lock_file "$awc" "$(lock_entry @fission-ai/openspec 1.14.1 sha512-evil),$DEP_GOOD"
stamp_install "$awc" "$(lock_entry @fission-ai/openspec 1.14.1 sha512-evil),$DEP_GOOD" 1.14.1
os_refused "a working-tree lock that isn't the tip's"
git -C "$awc" update-index --no-skip-worktree package-lock.json
git -C "$awc" checkout -q -- package-lock.json
# A record npm 6 wrote, or one that isn't JSON: the helper fails, and the remedy says so.
ado_scenario "$ahead"
echo 'not json' > "$awc/node_modules/.package-lock.json"
os_refused "an unreadable install record"
grep -q 'sdd-azure.mjs installed failed' "$TMP_ROOT/out" && grep -q 'npm 7 or later' "$TMP_ROOT/out" || fail "the helper failure's remedy"
# Only from a clean checkout of the tip.
ado_scenario "$ahead"
echo dirty > "$awc/dirty.txt"
expect_exit 1 apr merge --default main --pr 7
grep -q 'clean checkout of main' "$TMP_ROOT/out" || fail "a dirty checkout ran"
ends failed "a dirty checkout"
rm "$awc/dirty.txt"
# A failing ls-remote is a failure, not a branch behind.
ado_scenario "$ahead"
mv "$ao" "$ao.away"
expect_exit 1 apr merge --default main --pr 7
mv "$ao.away" "$ao"
ends failed "an unreadable origin"
grep -q 'cannot read origin' "$TMP_ROOT/out" || fail "an unreadable origin not explained"
# The default branch moves while the policies are read; then the archive branch is behind it.
ado_scenario "$ahead"
printf 'echo more > %s/more.txt && git -C %s add more.txt && git -C %s commit -q -m more\n' "$ao" "$ao" "$ao" > "$AZ_FIX/policies.2.hook"
expect_exit 1 apr merge --default main --pr 7
ends behind "the tip moving before completing"
grep -q 'main moved since the verify' "$TMP_ROOT/out" || fail "the moved tip not explained"
no_patch "a moved tip"
git -C "$awc" pull -q
# Azure DevOps computes the PR's merge against the new tip.
atip="$(git -C "$ao" rev-parse main)"
ado_scenario "$ahead"
expect_exit 1 apr merge --default main --pr 7
ends behind "a branch behind the tip"
no_patch "a branch behind the tip"
# git failing is a failure, never a branch behind, and every failure exits 1.
REAL_GIT="$(command -v git)" && export REAL_GIT
gitshim="$TMP_ROOT/gitshim" && mkdir -p "$gitshim"
cat > "$gitshim/git" <<'SHIM'
#!/usr/bin/env bash
# Fails one git command as git does on a broken repository: exit 128.
for a in "$@"; do
    case "$GIT_SHIM_FAIL:$a" in
        merge-base:merge-base) echo "fatal: shim" >&2; exit 128 ;;
        archive-head:refs/sdd/archive-pr-*) [ "$3" != rev-parse ] || { echo "fatal: shim" >&2; exit 128; } ;;
    esac
done
exec "$REAL_GIT" "$@"
SHIM
chmod +x "$gitshim/git"
shimmed() { # what fails, then the merge
    (cd "$awc" && PATH="$gitshim:$azbin:$PATH" GIT_SHIM_FAIL="$1" SDD_AZ_POLL=1 SDD_AZ_WAIT_MERGE=0 bash "$APR" merge --default main --pr 7)
}
ado_scenario "$ahead"
expect_exit 1 shimmed merge-base
ends failed "git merge-base failing"
grep -q 'cannot tell whether .* (git merge-base exited 128)' "$TMP_ROOT/out" && grep -q '^  | fatal: shim' "$TMP_ROOT/out" || fail "a failing merge-base not explained"
no_patch "git merge-base failing"
ado_scenario "$ahead"
expect_exit 1 shimmed archive-head
ends failed "git rev-parse failing"
grep -q 'cannot read the fetched head' "$TMP_ROOT/out" && grep -q '^  | fatal: shim' "$TMP_ROOT/out" || fail "a failing rev-parse not explained"
no_patch "git rev-parse failing"
expect_exit 2 apr merge --default main
expect_exit 2 apr merge --default 'main;x' --pr 7
SDD_AZ_POLL=0 expect_exit 2 bash -c 'cd "$1" && SDD_AZ_POLL=0 bash "$2" merge --default main --pr 7' _ "$awc" "$APR"
grep -q 'SDD_AZ_POLL must be a whole number of seconds, at least 1' "$TMP_ROOT/out" || fail "a zero poll interval accepted"
# A wait is bounded, and a number too large for bash is a usage error, not a crash.
for setting in SDD_AZ_POLL=99999999999999999999 SDD_AZ_WAIT_POLICIES=86401; do
    expect_exit 2 env PATH="$azbin:$PATH" "$setting" bash -c 'cd "$1" && bash "$2" merge --default main --pr 7' _ "$awc" "$APR"
    grep -q "${setting%%=*} must be a whole number of seconds, at least [01] and at most 86400" "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "not refused as a usage error: $setting"; }
done
# Options belong to a mode, once each; branch names follow the helper's rule.
expect_exit 2 apr merge --default main --pr 7 --title x
expect_exit 2 apr merge --default main --pr 7 --pr 8
expect_exit 2 apr find --default main --pr 7
expect_exit 2 apr find --default main --bypass-reviewers
expect_exit 2 apr find --default main --default main
expect_exit 2 apr open --default main --source archive/x --title t --description-file "$APR" --no-merge
for name in 'a..b' 'a//b' 'main/' 'main.lock'; do
    expect_exit 2 apr merge --default "$name" --pr 7
    expect_exit 2 apr open --default main --source "$name" --title t --description-file "$APR"
done
# Before anything else, az's azure-devops extension: without it, a warning with the remedy, and
# the run goes on (az may install it on first use).
ado_scenario "$ahead" && touch "$AZ_FIX/no-extension"
apr merge --default main --pr 7 > "$TMP_ROOT/out" 2>&1 || true
grep -q '^repos pr show' "$AZ_LOG" || { cat "$TMP_ROOT/out"; fail "a missing extension stopped the run"; }
grep -q "^- warning: az's azure-devops extension is not installed.*az extension add --name azure-devops" "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "the missing extension's remedy"; }
[ "$(sed -n 1p "$AZ_LOG")" = 'extension show --name azure-devops -o json' ] || { cat "$AZ_LOG"; fail "the extension not checked first"; }
echo '[]' > "$AZ_FIX/list.json"
expect_exit 0 apr find --default main
grep -q 'az extension add --name azure-devops' "$TMP_ROOT/out" || fail "find without the extension"
# An empty first page needs no second read: pr=none.
[ "$(tail -n 1 "$TMP_ROOT/out")" = pr=none ] || { cat "$TMP_ROOT/out"; fail "an empty list is not pr=none"; }
[ "$(grep -c '^repos pr list' "$AZ_LOG")" = 1 ] || { cat "$AZ_LOG"; fail "an empty first page read again"; }
# origin's organization, project and repository must each be read, or nothing is called.
REAL_NODE="$(command -v node)" && export REAL_NODE
nodeshim="$TMP_ROOT/nodeshim" && mkdir -p "$nodeshim"
printf '#!/usr/bin/env bash\n# Fails reading one field of the remote, as a failing node would.\n[ "${1:-}" = -e ] && [ "${4:-}" = organization ] && exit 1\nexec "$REAL_NODE" "$@"\n' > "$nodeshim/node"
chmod +x "$nodeshim/node"
ado_scenario "$ahead"
expect_exit 1 env PATH="$nodeshim:$azbin:$PATH" SDD_AZ_WAIT_MERGE=0 bash -c 'cd "$1" && bash "$2" merge --default main --pr 7' _ "$awc" "$APR"
ends failed "an unread organization"
grep -q "cannot read origin's organization, project and repository" "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "an unread organization not explained"; }
! grep -q '^repos ' "$AZ_LOG" || { cat "$AZ_LOG"; fail "az was called without an organization"; }
pass "sdd-azure-pr merge says why it failed, and stops on a push, a recompute, a moved tip or a refused completion"

# A repository that allows the bypass: the whole flow, under a restrictive merge policy.
ado_setup '{"host":"azure-devops","archiveBypassReviewers":true}'
ado_scenario "$ahead"
printf '[%s,%s]' "$(pol $MR queued)" "$(pol $BUILD approved)" > "$AZ_FIX/policies.json"
printf '[%s]' "$(mpol '{"allowRebase":true}')" > "$AZ_FIX/merge-policies.json"
expect_exit 1 apr merge --default main --pr 7
ends review "a bypass not asked for"
out="$(apr merge --default main --pr 7 --bypass-reviewers)" || { echo "$out"; fail "an allowed bypass did not complete"; }
[ "$(printf '%s\n' "$out" | tail -n 1)" = "archive-pr: completed" ] || { echo "$out"; fail "bypass state"; }
body_check "$(cat "$AZ_FIX/body.json")" "b.completionOptions.bypassPolicy === true && b.completionOptions.bypassReason.includes('$ahead') && b.completionOptions.mergeStrategy === 'rebase' && b.lastMergeSourceCommit.commitId === '$ahead'" \
    || fail "bypass body: $(cat "$AZ_FIX/body.json")"
ado_scenario "$ahead" reviewers '[{"displayName":"Ann","vote":-5}]'
printf '[%s]' "$(pol $MR rejected)" > "$AZ_FIX/policies.json"
expect_exit 1 apr merge --default main --pr 7 --bypass-reviewers
ends refused "a bypass past a vote"
no_patch "a bypass past a vote"
# A reviewer policy Azure DevOps reports rejected is never bypassed, even with no vote seen.
ado_scenario "$ahead"
printf '[%s,%s]' "$(pol $MR rejected)" "$(pol $BUILD approved)" > "$AZ_FIX/policies.json"
expect_exit 1 apr merge --default main --pr 7 --bypass-reviewers
ends refused "a bypass past a rejected reviewer policy"
grep -q "waiting won't meet it" "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "a rejected reviewer policy not refused at once"; }
no_patch "a bypass past a rejected reviewer policy"
# A repository that merges by hand: verified, never completed.
ado_setup '{"host":"azure-devops","autoMerge":false}'
ado_scenario "$ahead"
out="$(apr merge --default main --pr 7)" || { echo "$out"; fail "autoMerge false"; }
[ "$(printf '%s\n' "$out" | tail -n 1)" = "archive-pr: verified" ] || { echo "$out"; fail "autoMerge false state"; }
no_patch "autoMerge false"
pass "sdd-azure-pr merge: a bypass only where the settings allow it, never past a vote; autoMerge false stops at verified"

# find and open.
ado_scenario "$ahead"
printf '[{"pullRequestId":3,"sourceRefName":"refs/heads/archive/a","forkSource":null},{"pullRequestId":4,"sourceRefName":"refs/heads/archive/b","forkSource":{"repository":{}}},{"pullRequestId":5,"sourceRefName":"refs/heads/feature","title":"Archive c"},{"pullRequestId":6,"sourceRefName":"refs/heads/feature","title":"Add x"}]' > "$AZ_FIX/list.json"
echo '[]' > "$AZ_FIX/list.2.json"
out="$(apr find --default main)" || fail "find"
[ "$out" = "$(printf 'pr=3\npr=5')" ] || fail "find output: $out"
grep -q '^repos pr list --org https://dev.azure.com/example --project My Project --repository repo --status active --target-branch main --top 1000' "$AZ_LOG" || { cat "$AZ_LOG"; fail "the list call"; }
# Azure DevOps may cap a page below the --top asked for: the list past the first page must be
# empty, or the list is cut short and nothing is printed.
grep -q '^repos pr list .* --skip 4 --top 1000' "$AZ_LOG" || { cat "$AZ_LOG"; fail "the list past the first page not read"; }
printf '[{"pullRequestId":9,"sourceRefName":"refs/heads/archive/z"}]' > "$AZ_FIX/list.2.json"
: > "$AZ_FIX/list.count"
expect_exit 1 apr find --default main
grep -q 'cut short' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "a capped page read as the whole list"; }
! grep -q '^pr=' "$TMP_ROOT/out" || fail "a capped page printed a PR line"
expect_exit 3 node "$AZ" find-archive --after "$AZ_FIX/list.2.json" "$AZ_FIX/list.json"
grep -q 'cut short' "$TMP_ROOT/out" || fail "find-archive --after"
expect_exit 2 node "$AZ" find-archive --after
# An id az prints is a GUID before it reaches a URL.
ado_scenario "$ahead"
printf '{"id":"x/../y","name":"repo","project":{"id":"%s","name":"My Project"}}' "$PROJ_ID" > "$AZ_FIX/repo.json"
printf 'x\n' > "$TMP_ROOT/desc-guid.md"
expect_exit 1 apr open --default main --source archive/c-one --title t --description-file "$TMP_ROOT/desc-guid.md"
grep -q 'no repository or project id' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "a repository id that isn't a GUID used"; }
[ ! -f "$AZ_FIX/rest.log" ] || fail "a PR was opened with an id that isn't a GUID"
ado_scenario "$ahead"
echo '{"pullRequestId":12}' > "$AZ_FIX/created.json"
printf 'Archive c-one\n\nOnly openspec archive output: 100%% "mechanical".\n' > "$TMP_ROOT/desc.md"
out="$(apr open --default main --source archive/c-one --title 'Archive c-one' --description-file "$TMP_ROOT/desc.md" 2>&1)" || { echo "$out"; fail "open"; }
[ "$out" = pr=12 ] || fail "open output: $out"
grep -qx "rest post https://dev.azure.com/example/$PROJ_ID/_apis/git/repositories/$REPO_ID/pullrequests?api-version=7.1" "$AZ_FIX/rest.log" || { cat "$AZ_FIX/rest.log"; fail "the create call"; }
body_check "$(cat "$AZ_FIX/create-body.json")" "b.sourceRefName === 'refs/heads/archive/c-one' && b.targetRefName === 'refs/heads/main' && b.title === 'Archive c-one' && b.description.split('\n').length === 4 && b.description.includes('100% \"mechanical\"') && b.autoCompleteSetBy === undefined" \
    || fail "the create body: $(cat "$AZ_FIX/create-body.json")"
node -e 'process.stdout.write("x".repeat(4001))' > "$TMP_ROOT/desc-long.md"
ado_scenario "$ahead"
expect_exit 1 apr open --default main --source archive/c-one --title t --description-file "$TMP_ROOT/desc-long.md"
grep -q 'at most 4000' "$TMP_ROOT/out" || fail "a description over 4000 characters not refused"
[ ! -f "$AZ_FIX/rest.log" ] || fail "a too-long description was sent"
expect_exit 2 apr open --default main --source 'archive/$(id)' --title t --description-file "$TMP_ROOT/desc.md"
# A title that looks like a path reaches Azure DevOps as written (Git Bash rewrites such an
# argument to a Windows path for a Windows program like node, unless told not to). Only Git
# Bash on Windows can fail this: elsewhere nothing rewrites arguments.
ado_scenario "$ahead" && echo '{"pullRequestId":12}' > "$AZ_FIX/created.json"
apr open --default main --source archive/c-one --title '/c/Archive c-one' --description-file "$TMP_ROOT/desc.md" >/dev/null || fail "open with a path-like title"
body_check "$(cat "$AZ_FIX/create-body.json")" "b.title === '/c/Archive c-one'" || fail "the title was rewritten: $(cat "$AZ_FIX/create-body.json")"
# A full page of PRs may be cut short: a failure (1), said so, never a pr= line.
ado_scenario "$ahead"
node -e 'process.stdout.write(JSON.stringify(Array.from({ length: 1000 }, (_, i) => ({ pullRequestId: i + 1, sourceRefName: "refs/heads/feature", title: "x" }))))' > "$AZ_FIX/list.json"
expect_exit 1 apr find --default main
grep -q 'cut short' "$TMP_ROOT/out" || fail "a full page not explained"
! grep -q '^pr=' "$TMP_ROOT/out" || fail "a full page printed a PR line"
pass "sdd-azure-pr find and open"

# --- Azure DevOps: the pipeline template ----------------------------------------------------
AP="$SCRIPT_DIR/../template/.azure-pipelines/sdd-checks.yml"
grep -v '^#' "$AP" | grep -qi 'AccessToken' && fail "the pipeline hands a step the access token"
grep -qx '    persistCredentials: false' "$AP" || fail "the pipeline keeps credentials"
grep -qx '    fetchDepth: 0' "$AP" || fail "the pipeline fetches shallow: the merge commit's parents are needed"
[ "$(grep -c "condition: and(succeededOrFailed(), eq(variables\['SDD_REFS'\], 'ok'))" "$AP")" = 4 ] || fail "each check should run only after the refs step"
# A step's script: the `bash: |` block whose step has the given line (its name or displayName).
step_script() {
    awk -v key="$1" '
        /^  - bash: \|$/ { buf = ""; f = 1; next }
        f && /^    [A-Za-z]/ { if ($0 == key) { printf "%s", buf; exit } f = 0 }
        f { l = $0; sub(/^      /, "", l); buf = buf l "\n" }
    ' "$AP"
}
step_script '    name: refs' > "$TMP_ROOT/refs.sh"
grep -q 'HEAD\^2' "$TMP_ROOT/refs.sh" || fail "could not extract the refs step"
# A failed npm ci still prints every check's verdict.
step_script '    displayName: Install the pinned OpenSpec CLI (no install scripts)' > "$TMP_ROOT/npm.sh"
grep -q 'npm ci' "$TMP_ROOT/npm.sh" || fail "could not extract the install step"
npmfake="$TMP_ROOT/npmfake" && mkdir -p "$npmfake" && printf '#!/bin/bash\nexit 1\n' > "$npmfake/npm" && chmod +x "$npmfake/npm"
npm_step() { PATH="$npmfake:$PATH" bash "$TMP_ROOT/npm.sh"; }
expect_exit 1 npm_step
for check in spec-checks requirements-through-change main-spec-diff archive-mechanical; do
    grep -qx "$check: failure" "$TMP_ROOT/out" || fail "no $check verdict when npm ci fails"
done
wa="$TMP_ROOT/ap-repo"
git init -q -b main "$wa" && git -C "$wa" -c user.email=t@e -c user.name=t commit -q --allow-empty -m base
git -C "$wa" checkout -q -b pr-head && git -C "$wa" -c user.email=t@e -c user.name=t commit -q --allow-empty -m head
git -C "$wa" checkout -q main && git -C "$wa" -c user.email=t@e -c user.name=t commit -q --allow-empty -m moved
git -C "$wa" -c user.email=t@e -c user.name=t merge -q --no-ff --no-edit pr-head
ap_head="$(git -C "$wa" rev-parse pr-head)"
# Run as the Bash task runs a script: no errexit.
out="$(cd "$wa" && HEAD_SHA="$ap_head" bash "$TMP_ROOT/refs.sh")" || { echo "$out"; fail "refs step failed on a PR merge commit"; }
printf '%s\n' "$out" | grep -qx '##vso\[task.setvariable variable=SDD_REFS\]ok' || { echo "$out"; fail "refs step did not mark the refs ok"; }
printf '%s\n' "$out" | grep -qx "##vso\[task.setvariable variable=SDD_BASE\]$(git -C "$wa" rev-parse HEAD^1)" || { echo "$out"; fail "refs step base"; }
printf '%s\n' "$out" | grep -qx "##vso\[task.setvariable variable=SDD_RESULT\]$(git -C "$wa" rev-parse HEAD)" || fail "refs step result"
refs_step() { cd "$wa" && HEAD_SHA="$1" bash "$TMP_ROOT/refs.sh"; }
expect_exit 1 refs_step "$(git -C "$wa" rev-parse HEAD^1)"
cd "$SCRIPT_DIR"
grep -qx 'archive-mechanical: failure' "$TMP_ROOT/out" || fail "no verdict when the merge isn't the PR's head"
grep -q 'SDD_REFS' "$TMP_ROOT/out" && fail "refs step marked a wrong merge commit ok"
expect_exit 1 refs_step '$(System.PullRequest.SourceCommitId)'
cd "$SCRIPT_DIR"
grep -q 'not a PR build' "$TMP_ROOT/out" || fail "a manual run not explained"
# Text from a PR can't issue an Azure Pipelines logging command.
out="$(SPECS="$T/sdd-specs.mjs" node -e 'import(require("url").pathToFileURL(process.env.SPECS).href).then(m => process.stdout.write(m.clean("##vso[task.complete result=Succeeded] ##VSO[x]")))')"
printf '%s' "$out" | grep -qi '##vso\[' && fail "clean() kept ##vso[: $out"
printf '%s' "$out" | grep -q 'vso\[task.complete result=Succeeded\] .*VSO\[x\]' || fail "clean() lost the text: $out"
pass "the Azure Pipelines template: no token, full history, checks gated on the PR's own merge commit; clean() breaks ##vso["

# --- sdd-init: spec:pin, unpinned active changes -------------------------------------------
ri="$(fresh_repo)"
add_change "$ri" pinned
add_change "$ri" unpinned && rm "$ri/openspec/changes/unpinned/base-pins.json"
out="$(bash "$INIT" --repo "$ri" --no-install)"
printf '%s\n' "$out" | grep -q 'warning: active change unpinned has no base-pins.json' || { echo "$out"; fail "unpinned change not reported"; }
printf '%s\n' "$out" | grep -q 'active change pinned has' && fail "pinned change reported"
grep -q '"spec:pin": "node scripts/sdd/sdd-specs.mjs pin"' "$ri/package.json" || fail "spec:pin script"
pass "init adds spec:pin and reports active changes without pins"

# --- optional: the same pin and archive checks against the real OpenSpec CLI -----------------
# SDD_TEST_OPENSPEC=<dir whose node_modules holds @fission-ai/openspec> runs them; skipped
# otherwise, so the test stays offline.
if [ -n "${SDD_TEST_OPENSPEC:-}" ]; then
    rr="$(fresh_repo)"
    bash "$INIT" --repo "$rr" --no-install >/dev/null
    ln -s "$SDD_TEST_OPENSPEC/node_modules" "$rr/node_modules"
    mkdir -p "$rr/openspec/specs/nav"
    printf '# nav Specification\n\n## Purpose\nHow a visitor moves between the pages and sections of the site.\n\n## Requirements\n\n### Requirement: NAV-1 Menu\nThe site SHALL show a menu.\n\n#### Scenario: Menu\n- **WHEN** a page loads\n- **THEN** the menu shows\n' > "$rr/openspec/specs/nav/spec.md"
    for c in a-real b-real; do
        mkdir -p "$rr/openspec/changes/$c/specs/nav"
        printf '# %s\n\n## Why\nThe menu needs to move so that visitors can find it on small screens.\n\n## What Changes\n- The menu moves.\n' "$c" > "$rr/openspec/changes/$c/proposal.md"
        printf -- '- [x] 1.1 Move the menu\n' > "$rr/openspec/changes/$c/tasks.md"
        printf '## MODIFIED Requirements\n\n### Requirement: NAV-1 Menu\nThe site SHALL show a menu (%s).\n\n#### Scenario: Menu\n- **WHEN** a page loads\n- **THEN** the menu shows\n' "$c" > "$rr/openspec/changes/$c/specs/nav/spec.md"
        (cd "$rr" && node scripts/sdd/sdd-specs.mjs pin "$c") >/dev/null || fail "real: pin $c"
    done
    git -C "$rr" add -A && git -C "$rr" commit -q -m changes
    out="$(bash "$rr/scripts/sdd/check-specs.sh" -C "$rr")" || { echo "$out"; fail "real: check-specs"; }
    rbase="$(git -C "$rr" rev-parse HEAD)"
    git -C "$rr" checkout -q -b archive
    bash "$rr/scripts/sdd/sdd-archive.sh" run -C "$rr" >/dev/null 2>&1 || fail "real: archive run"
    git -C "$rr" add -A && git -C "$rr" commit -q -m archive
    expect_exit 1 bash "$rr/scripts/sdd/sdd-archive.sh" verify -C "$rr" --base "$rbase" --result HEAD
    grep -q '^- b-real: nav / NAV-1 Menu changed since the delta was written' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "real: stale pin"; }
    out="$(node "$rr/scripts/sdd/sdd-specs.mjs" requirements -C "$rr" --base "$rbase" --result HEAD)" || { echo "$out"; fail "real: requirements"; }
    # Every open form the real parser counts can be ticked, so none is left stuck.
    git -C "$rr" checkout -q -b odd "$rbase"
    printf -- '- [ ] 1.1 a\n- [] 1.2 b\n- [~] 1.3 c\n-[ ] 1.4 d\n- [  ] 1.5 e\r\n' > "$rr/openspec/changes/a-real/tasks.md"
    git -C "$rr" commit -q -am odd-open
    obase="$(git -C "$rr" rev-parse HEAD)"
    printf -- '- [x] 1.1 a\n- [x] 1.2 b\n- [x] 1.3 c\n-[x] 1.4 d\n- [x] 1.5 e\r\n' > "$rr/openspec/changes/a-real/tasks.md"
    git -C "$rr" commit -q -am odd-ticked
    out="$(node "$rr/scripts/sdd/sdd-specs.mjs" requirements -C "$rr" --base "$obase" --result HEAD)" || { echo "$out"; fail "real: ticking every open form"; }
    printf -- '- [x] 1.1 a\n- [x] 1.2 b\n- [x] 1.3 c\n-[x] 1.4 d!\n- [x] 1.5 e\r\n' > "$rr/openspec/changes/a-real/tasks.md"
    git -C "$rr" commit -q -am odd-text
    expect_exit 1 node "$rr/scripts/sdd/sdd-specs.mjs" requirements -C "$rr" --base "$obase" --result HEAD
    grep -qx -- '- a-real: an active change on the base was edited' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "real: a tick with text not refused"; }
    pass "real OpenSpec CLI: pins, check-specs, a stale pin at archive time, and ticking every open form"
fi

# --- sdd-optout.sh: adds the line once, creates CLAUDE.md, refuses what it would sweep up ----
OPT="$SCRIPT_DIR/sdd-optout.sh"
optline="$(cat "$SCRIPT_DIR/optout-line.txt")"
[ -x "$OPT" ] || fail "sdd-optout.sh is not executable"
expect_exit 2 bash "$OPT" --bogus
expect_exit 1 bash "$OPT" --repo "$TMP_ROOT"
o="$(fresh_repo)"
bash "$OPT" --repo "$o" | tail -n 1 | grep -qx 'sdd-optout: done' || fail "opt-out without a CLAUDE.md"
[ "$(cat "$o/CLAUDE.md")" = "$(printf '# CLAUDE.md\n\n%s' "$optline")" ] || { cat "$o/CLAUDE.md"; fail "opt-out created the wrong CLAUDE.md"; }
o2="$(fresh_repo)"
printf '# Mine\n\nNo trailing newline' > "$o2/CLAUDE.md"
expect_exit 1 bash "$OPT" --repo "$o2"
grep -q 'uncommitted changes' "$TMP_ROOT/out" || fail "opt-out did not refuse an uncommitted CLAUDE.md"
git -C "$o2" add CLAUDE.md && git -C "$o2" commit -q -m mine
bash "$OPT" --repo "$o2" >/dev/null
[ "$(cat "$o2/CLAUDE.md")" = "$(printf '# Mine\n\nNo trailing newline\n\n%s' "$optline")" ] || { cat "$o2/CLAUDE.md"; fail "opt-out mangled an existing CLAUDE.md"; }
git -C "$o2" commit -q -am optout
before="$(cat "$o2/CLAUDE.md")"
bash "$OPT" --repo "$o2" | tail -n 1 | grep -qx 'sdd-optout: already opted out' || fail "second opt-out"
[ "$(cat "$o2/CLAUDE.md")" = "$before" ] || fail "second opt-out changed CLAUDE.md"
o4="$(fresh_repo)"
printf "# Mine\n\nThis repository doesn’t use spec-driven development (sdd).\n" > "$o4/CLAUDE.md"
git -C "$o4" add CLAUDE.md && git -C "$o4" commit -q -m curly
bash "$OPT" --repo "$o4" | tail -n 1 | grep -qx 'sdd-optout: done' || fail "opt-out took a look-alike line for the exact one"
[ -z "$(git -C "$o4" log --oneline -1 -- CLAUDE.md | grep -v curly)" ] || fail "opt-out committed"
o3="$(fresh_repo)"
mkdir -p "$o3/.claude" && echo x > "$o3/.claude/sdd-workflow.md"
expect_exit 1 bash "$OPT" --repo "$o3"
grep -q 'set up for sdd' "$TMP_ROOT/out" || fail "opt-out of an sdd repository not refused"
[ ! -e "$o3/CLAUDE.md" ] || fail "a refused opt-out wrote CLAUDE.md"
# A symlinked CLAUDE.md: the target is the file to check, edit and commit.
o5="$(fresh_repo)"
printf '# Agents\n' > "$o5/AGENTS.md" && ln -s AGENTS.md "$o5/CLAUDE.md"
git -C "$o5" add -A && git -C "$o5" commit -q -m agents
echo "wip" >> "$o5/AGENTS.md"
expect_exit 1 bash "$OPT" --repo "$o5"
grep -q 'AGENTS.md has uncommitted changes' "$TMP_ROOT/out" || fail "opt-out missed uncommitted changes in the symlink's target"
git -C "$o5" checkout -q -- AGENTS.md
out="$(bash "$OPT" --repo "$o5")"
printf '%s\n' "$out" | grep -qx 'file: AGENTS.md' || { echo "$out"; fail "opt-out did not name the symlink's target as the file to commit"; }
# Set up for sdd by its import alone, and a fenced quote that isn't an opt-out.
o6="$(fresh_repo)"
printf '# Mine\n\n@.claude/sdd-workflow.md\n' > "$o6/CLAUDE.md" && git -C "$o6" add -A && git -C "$o6" commit -q -m sdd
expect_exit 1 bash "$OPT" --repo "$o6"
grep -q 'imports .claude/sdd-workflow.md' "$TMP_ROOT/out" || fail "opt-out of a CLAUDE.md that imports the workflow not refused"
o7="$(fresh_repo)"
printf '# Mine\n\n```\n%s\n```\n' "$optline" > "$o7/CLAUDE.md" && git -C "$o7" add -A && git -C "$o7" commit -q -m quote
bash "$OPT" --repo "$o7" | tail -n 1 | grep -qx 'sdd-optout: done' || fail "opt-out took a fenced quote for the line"
# An optout-line.txt checked out with CRLF still matches.
crlf="$TMP_ROOT/crlf.$RANDOM" && mkdir -p "$crlf"
cp "$OPT" "$crlf/" && printf '%s\r\n' "$optline" > "$crlf/optout-line.txt"
bash "$crlf/sdd-optout.sh" --repo "$o2" | tail -n 1 | grep -qx 'sdd-optout: already opted out' || fail "a CRLF optout-line.txt did not match"
# A link can't reach outside the repository however it is spelled; only test files are targets.
outside="$TMP_ROOT/outside.$RANDOM.md" && echo keep > "$outside"
for spelling in ".//$outside" "sub/../../$(basename "$outside")" "$outside"; do
    o8="$(fresh_repo)" && mkdir -p "$o8/sub" && ln -s "$spelling" "$o8/CLAUDE.md"
    git -C "$o8" add -A && git -C "$o8" commit -q -m link
    expect_exit 1 bash "$OPT" --repo "$o8"
    [ "$(cat "$outside")" = keep ] || fail "opt-out wrote outside the repository through $spelling"
done
# An absolute link through a symlinked path to the repository still counts as inside it.
o9="$(fresh_repo)" && printf '# Agents\n' > "$o9/AGENTS.md"
ln -s "$o9" "$TMP_ROOT/via.$RANDOM" && via="$(ls -d "$TMP_ROOT"/via.* | tail -n 1)"
ln -s "$via/AGENTS.md" "$o9/CLAUDE.md" && git -C "$o9" add -A && git -C "$o9" commit -q -m via
# Capture first: grep -q exits on its match, and the script's later echo would hit a closed
# pipe and fail the pipeline under pipefail, now and then (seen on macOS).
out="$(bash "$OPT" --repo "$o9")"
printf '%s\n' "$out" | grep -qx 'file: AGENTS.md' || fail "opt-out refused an absolute link through a symlinked path"
# An empty linked file gets just the line, not a CLAUDE.md heading.
o10="$(fresh_repo)" && : > "$o10/AGENTS.md" && ln -s AGENTS.md "$o10/CLAUDE.md"
git -C "$o10" add -A && git -C "$o10" commit -q -m empty
bash "$OPT" --repo "$o10" >/dev/null
[ "$(cat "$o10/AGENTS.md")" = "$optline" ] || { cat "$o10/AGENTS.md"; fail "opt-out headed an empty linked file"; }
# A large file is still read to the end: no early-exit pipe to miss the line.
o11="$(fresh_repo)"
{ printf '# Big\n\n%s\n\n' "$optline"; awk 'BEGIN { for (i = 0; i < 40000; i++) print "filler line " i }'; } > "$o11/CLAUDE.md"
git -C "$o11" add -A && git -C "$o11" commit -q -m big
bash "$OPT" --repo "$o11" | tail -n 1 | grep -qx 'sdd-optout: already opted out' || fail "opt-out missed the line in a large file"
# A ~~~ inside a ``` block doesn't close it: the line after the block is plain text.
o12="$(fresh_repo)"
printf '# Mine\n\n```md\n~~~\n```\n' > "$o12/CLAUDE.md" && git -C "$o12" add -A && git -C "$o12" commit -q -m fences
bash "$OPT" --repo "$o12" >/dev/null && git -C "$o12" commit -q -am optout
bash "$OPT" --repo "$o12" | tail -n 1 | grep -qx 'sdd-optout: already opted out' || fail "opt-out lost track of a fence and added the line twice"
bash "$INIT" --repo "$o12" --no-install >/dev/null
grep -qxF "$optline" "$o12/CLAUDE.md" && fail "init lost track of a fence and kept the opt-out"
# `link/..` resolves the way the kernel does: through the link first.
elsewhere="$TMP_ROOT/elsewhere.$RANDOM" && mkdir -p "$elsewhere/dir" && echo keep > "$elsewhere/AGENTS.md"
o13="$(fresh_repo)" && printf '# Agents\n' > "$o13/AGENTS.md"
ln -s "$elsewhere/dir" "$o13/lnk" && ln -s lnk/../AGENTS.md "$o13/CLAUDE.md"
git -C "$o13" add -A && git -C "$o13" commit -q -m dotdot
expect_exit 1 bash "$OPT" --repo "$o13"
grep -qxF "$optline" "$o13/AGENTS.md" && fail "opt-out edited the repo's AGENTS.md for a link that leaves it"
[ "$(cat "$elsewhere/AGENTS.md")" = keep ] || fail "opt-out wrote outside the repository through link/.."
# CDPATH can't redirect the lookup.
o14="$(fresh_repo)" && mkdir -p "$o14/docs" "$elsewhere/cd/docs" && printf '# Agents\n' > "$o14/docs/AGENTS.md"
ln -s docs/AGENTS.md "$o14/CLAUDE.md" && git -C "$o14" add -A && git -C "$o14" commit -q -m docs
out="$(CDPATH="$elsewhere/cd" bash "$OPT" --repo "$o14")"
printf '%s\n' "$out" | grep -qx 'file: docs/AGENTS.md' || fail "CDPATH redirected the link lookup"
# A trailing slash, a name starting with -, and a glob that matches a committed file.
o15="$(fresh_repo)" && printf '# Agents\n' > "$o15/AGENTS.md" && git -C "$o15" add -A && git -C "$o15" commit -q -m agents
for spelling in "AGENTS.md/" "-/AGENTS.md" "A*.md"; do
    rm -f "$o15/CLAUDE.md" && ln -s -- "$spelling" "$o15/CLAUDE.md"
    mkdir -p "$o15/-" && echo x > "$o15/-/AGENTS.md" && echo x > "$o15/A*.md"
    printf '/-/\n/A*.md\n/CLAUDE.md\n' > "$o15/.git/info/exclude"
    expect_exit 1 bash "$OPT" --repo "$o15"
    tail -n 1 "$TMP_ROOT/out" | grep -qx 'sdd-optout: failed' || { cat "$TMP_ROOT/out"; fail "opt-out through $spelling didn't end with its failed line"; }
done
grep -qxF "$optline" "$o15/AGENTS.md" "$o15/-/AGENTS.md" "$o15/A*.md" && fail "opt-out edited a file through a link it should refuse"
# Fences: 4 spaces of indent is code, not a fence; a backtick info string with a backtick isn't
# a fence; a fence left open at the end is refused.
o16="$(fresh_repo)"
printf '# Mine\n\n    ```\n' > "$o16/CLAUDE.md" && git -C "$o16" add -A && git -C "$o16" commit -q -m indented
bash "$OPT" --repo "$o16" >/dev/null && git -C "$o16" commit -q -am optout
bash "$OPT" --repo "$o16" | tail -n 1 | grep -qx 'sdd-optout: already opted out' || fail "opt-out took an indented code line for a fence"
o17="$(fresh_repo)"
printf '# Mine\n\n```a`b\n' > "$o17/CLAUDE.md" && git -C "$o17" add -A && git -C "$o17" commit -q -m infostring
bash "$OPT" --repo "$o17" >/dev/null && git -C "$o17" commit -q -am optout
bash "$OPT" --repo "$o17" | tail -n 1 | grep -qx 'sdd-optout: already opted out' || fail "opt-out took a backtick info string for a fence"
o18="$(fresh_repo)"
printf '# Mine\n\n```\nopen\n' > "$o18/CLAUDE.md" && git -C "$o18" add -A && git -C "$o18" commit -q -m open
expect_exit 1 bash "$OPT" --repo "$o18"
grep -q 'unclosed code fence' "$TMP_ROOT/out" || fail "opt-out appended after an unclosed fence"
pass "sdd-optout adds the exact line once, follows a link only inside the repository, reads Markdown fences and large files right, and refuses an sdd repository or uncommitted changes"

# --- cloud-setup.sh: sdd, handoff and ci only, always exits 0, updates an existing marketplace ---------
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
grep -qx 'plugin install sdd@tzander-skills' "$FAKE_LOG" || fail "cloud-setup did not install sdd"
grep -qx 'plugin install handoff@tzander-skills' "$FAKE_LOG" || fail "cloud-setup did not install handoff"
grep -qx 'plugin install ci@tzander-skills' "$FAKE_LOG" || fail "cloud-setup did not install ci"
[ "$(grep -c '^plugin install ' "$FAKE_LOG")" = 3 ] || fail "cloud-setup installed more than sdd, handoff and ci"
grep -q '=== sdd setup finished' "$TMP_ROOT/cshome/setup-script.log" || fail "cloud-setup wrote no log"
for p in sdd handoff ci; do
    # `plugin install` leaves an installed plugin at its old version, so each is updated too.
    grep -qx "plugin update $p@tzander-skills" "$FAKE_LOG" || { cat "$FAKE_LOG"; fail "cloud-setup did not update $p"; }
done
pass "cloud-setup installs sdd, handoff and ci and nothing else, updates them, and logs it"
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
pass "cloud-setup writes a CLAUDE.md that points at the workflow, honors an opt-out, asks once before /sdd:init, and carries the relay and CI-minutes rules"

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

# --- sdd-default-branch.sh: origin's answer, else the clone's origin/HEAD, else main ---------
# Each scenario gets its own origin and clone, so no assertion depends on an earlier one.
DB="$SCRIPT_DIR/sdd-default-branch.sh"
db_run() {
    local dir="$1"; shift
    db_status=0
    db_out="$(cd "$dir" && bash "$DB" "$@" 2>"$TMP_ROOT/db.err")" || db_status=$?
}
# db_expect <dir> <default> <source> <reason> <what>: exit 0 and exactly those three lines.
db_expect() {
    db_run "$1"
    [ "$db_status" -eq 0 ] || { cat "$TMP_ROOT/db.err" >&2; fail "$5: exit $db_status"; }
    [ "$db_out" = "$(printf 'default=%s\nsource=%s\nreason=%s' "$2" "$3" "$4")" ] \
        || fail "$5: got $(printf '%s' "$db_out" | tr '\n' ' ')"
}
# db_pair: a bare origin ($db_origin, HEAD -> main) and a clone of it ($db_clone).
db_pair() {
    db_origin="$TMP_ROOT/db-origin.$RANDOM$RANDOM.git"
    git clone -q --bare "$(fresh_repo)" "$db_origin"
    db_clone="$TMP_ROOT/db-clone.$RANDOM$RANDOM"
    git clone -q "$db_origin" "$db_clone"
}
# Points origin's HEAD at a new branch with an odd name (git refuses it in `git branch`).
db_origin_head() {
    git -C "$db_origin" update-ref "refs/heads/$1" "$(git -C "$db_origin" rev-parse main)"
    git -C "$db_origin" symbolic-ref HEAD "refs/heads/$1"
}

db_pair
db_expect "$db_clone" main origin none "default branch not read from origin"
mkdir -p "$db_clone/sub/dir"
db_expect "$db_clone/sub/dir" main origin none "not read from a subdirectory"
# The default branch is renamed on origin; the clone's origin/HEAD still names main.
git -C "$db_origin" branch -q -m main trunk
[ "$(git -C "$db_origin" symbolic-ref HEAD)" = refs/heads/trunk ] || fail "test setup: origin's HEAD did not follow the rename"
[ "$(git -C "$db_clone" symbolic-ref refs/remotes/origin/HEAD)" = refs/remotes/origin/main ] || fail "test setup: clone's origin/HEAD moved"
db_expect "$db_clone" trunk origin none "a stale origin/HEAD won over origin"
pass "sdd-default-branch reads origin's HEAD, from anywhere in the clone, over a stale origin/HEAD"

# origin answers with a name that isn't a plain branch: main, as start-work does, never the
# clone's guess (dev here, so the two can't be confused).
for odd in '-x' '+x' '$(id)' 'a;b'; do
    db_pair
    git -C "$db_clone" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/dev
    db_origin_head "$odd"
    db_expect "$db_clone" main fallback invalid-name "origin's name '$odd' was not refused"
done
# origin answers with no symref (a detached HEAD): the clone's origin/HEAD.
db_pair
git -C "$db_clone" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/dev
git -C "$db_origin" update-ref --no-deref HEAD "$(git -C "$db_origin" rev-parse main)"
db_expect "$db_clone" dev clone no-symref "a detached origin HEAD did not fall back to origin/HEAD"
pass "sdd-default-branch refuses origin's names that aren't plain branches, and uses origin/HEAD when origin names none"

db_pair
git -C "$db_clone" remote set-url origin "$TMP_ROOT/no-such-origin.git"
db_expect "$db_clone" main clone unreachable "unreachable origin did not fall back to origin/HEAD"
git -C "$db_clone" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/dev
db_expect "$db_clone" dev clone unreachable "origin/HEAD not used"
for odd in '-x' '+x' '$(id)'; do
    git -C "$db_clone" symbolic-ref refs/remotes/origin/HEAD "refs/remotes/origin/$odd"
    db_expect "$db_clone" main fallback unreachable "origin/HEAD '$odd' was used"
done
git -C "$db_clone" symbolic-ref refs/remotes/origin/HEAD refs/heads/main
db_expect "$db_clone" main fallback unreachable "an origin/HEAD outside refs/remotes/origin/ was used"
git -C "$db_clone" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/dev
git -C "$db_clone" remote rename origin upstream
# A leftover origin/HEAD is still the clone's answer, as in start-work; the reason says why.
# Newer git moves origin/HEAD with the rename and older git leaves it, so set it here either way.
git -C "$db_clone" update-ref refs/remotes/origin/dev HEAD
git -C "$db_clone" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/dev
db_expect "$db_clone" dev clone no-origin "a clone with no remote named origin, origin/HEAD left behind"
git -C "$db_clone" symbolic-ref --delete refs/remotes/origin/HEAD
db_expect "$db_clone" main fallback no-origin "a clone with no remote named origin"
db_expect "$(fresh_repo)" main fallback no-origin "a repo with no origin did not fall back to main"
pass "sdd-default-branch falls back to the clone's origin/HEAD, then main, and refuses names that aren't plain branches"

# Plain names with '/', '.', '_' and '-' are origin's answer as given.
for plain in 'release/1.0' 'Trunk_2-x'; do
    db_pair
    db_origin_head "$plain"
    db_expect "$db_clone" "$plain" origin none "origin's plain name '$plain' was not used"
done
# A timeout that can't run (stock macOS has none) doesn't stop origin being asked.
db_stub_timeout="$TMP_ROOT/db-stub-timeout"
mkdir -p "$db_stub_timeout"
printf '%s\n' '#!/usr/bin/env bash' 'exit 1' > "$db_stub_timeout/timeout"
chmod +x "$db_stub_timeout/timeout"
db_pair
db_origin_head trunk
PATH="$db_stub_timeout:$PATH" db_expect "$db_clone" trunk origin none "origin not asked without a usable timeout"
pass "sdd-default-branch uses origin's plain names, with or without a usable timeout"

# An ssh origin, asked through a stub ssh that records its arguments and fails as an
# unreachable host would. Git's config is limited to the repository's own, so a developer's
# core.sshCommand or ssh.variant can't change what the test sees.
db_ssh_bin="$TMP_ROOT/db-stub-ssh"
db_ssh_log="$TMP_ROOT/db-ssh.log"
mkdir -p "$db_ssh_bin"
printf '%s\n' '#!/usr/bin/env bash' 'printf "%s\n" "$*" >> "$SSH_LOG"' 'exit 255' > "$db_ssh_bin/ssh"
chmod +x "$db_ssh_bin/ssh"
# db_ssh [VAR=value...]: runs the script in a fresh ssh-origin clone ($db_clone) with the stub
# ssh first in PATH, GIT_SSH_COMMAND and GIT_SSH unset, and the given variables.
db_ssh() {
    db_pair
    git -C "$db_clone" remote set-url origin 'ssh://git@example.invalid/repo.git'
    git -C "$db_clone" symbolic-ref --delete refs/remotes/origin/HEAD
    : > "$db_ssh_log"
    db_status=0
    db_out="$(cd "$db_clone" && env -u GIT_SSH_COMMAND -u GIT_SSH GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 \
        SSH_LOG="$db_ssh_log" PATH="$db_ssh_bin:$PATH" "$@" bash "$DB" 2>"$TMP_ROOT/db.err")" || db_status=$?
}
db_ssh
[ "$db_status" -eq 0 ] && [ "$db_out" = "$(printf 'default=main\nsource=fallback\nreason=unreachable')" ] \
    || fail "ssh origin unreachable: exit $db_status, got $(printf '%s' "$db_out" | tr '\n' ' ')"
grep -q 'BatchMode=yes' "$db_ssh_log" || fail "ssh not run in batch mode, it saw: $(cat "$db_ssh_log")"
db_ssh GIT_SSH_COMMAND="$db_ssh_bin/ssh -o Mine=yes"
grep -q 'Mine=yes' "$db_ssh_log" && ! grep -q 'BatchMode=yes' "$db_ssh_log" \
    || fail "the user's GIT_SSH_COMMAND was not left alone, ssh saw: $(cat "$db_ssh_log")"
db_ssh GIT_SSH="$db_ssh_bin/ssh"
[ -s "$db_ssh_log" ] && ! grep -q 'BatchMode=yes' "$db_ssh_log" \
    || fail "the user's GIT_SSH was not left alone, ssh saw: $(cat "$db_ssh_log")"
# db_ssh_with_config <key> <value>: the same, with that git setting in the clone.
db_ssh_with_config() {
    db_pair
    git -C "$db_clone" remote set-url origin 'ssh://git@example.invalid/repo.git'
    git -C "$db_clone" config "$1" "$2"
    : > "$db_ssh_log"
    (cd "$db_clone" && env -u GIT_SSH_COMMAND -u GIT_SSH GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 \
        SSH_LOG="$db_ssh_log" PATH="$db_ssh_bin:$PATH" bash "$DB" >/dev/null 2>&1) || true
}
db_ssh_with_config core.sshCommand "$db_ssh_bin/ssh -o Mine=yes"
grep -q 'Mine=yes' "$db_ssh_log" && ! grep -q 'BatchMode=yes' "$db_ssh_log" \
    || fail "the user's core.sshCommand was not left alone, ssh saw: $(cat "$db_ssh_log")"
db_ssh_with_config ssh.variant ssh
[ -s "$db_ssh_log" ] && ! grep -q 'BatchMode=yes' "$db_ssh_log" \
    || fail "the user's ssh.variant was not left alone, ssh saw: $(cat "$db_ssh_log")"
pass "sdd-default-branch asks an ssh origin in batch mode, and leaves the user's own ssh settings alone"

# start-work finds the default branch with the same two functions; a fix to one copy must
# reach the other. Skipped until that plugin carries them.
db_sw="$SCRIPT_DIR/../../start-work/scripts/start-work.sh"
# db_function <name> <file>: prints that function's definition, from "<name>() {" to the
# first line that starts with "}". Built without quotes nested inside "$(...)", which macOS's
# bash 3.2 misreads.
db_function() {
    awk -v head="$1() {" '$0 == head { p = 1 } p { print } p && /^}/ { exit }' "$2"
}
if [ -f "$db_sw" ] && grep -q '^reported_branch_name() {' "$db_sw"; then
    for fn in reported_branch_name ask_origin_head; do
        db_mine=$(db_function "$fn" "$DB")
        db_theirs=$(db_function "$fn" "$db_sw")
        [ -n "$db_mine" ] && [ "$db_mine" = "$db_theirs" ] \
            || fail "$fn differs from plugins/start-work/scripts/start-work.sh"
    done
    pass "sdd-default-branch's functions match start-work's"
else
    echo "skip: plugins/start-work/scripts/start-work.sh has no reported_branch_name yet"
fi

db_nonrepo="$TMP_ROOT/db-not-a-repo"
mkdir -p "$db_nonrepo"
db_run "$db_nonrepo"
[ "$db_status" -eq 1 ] && [ -z "$db_out" ] && grep -q 'not inside a git repository' "$TMP_ROOT/db.err" \
    || fail "outside a repository: exit $db_status, stdout '$db_out'"
for args in '--bogus' 'x' '"" x'; do
    eval "db_run \"\$db_clone\" $args"
    [ "$db_status" -eq 2 ] && [ -z "$db_out" ] && grep -q 'unexpected argument' "$TMP_ROOT/db.err" \
        || fail "arguments $args: exit $db_status, stdout '$db_out'"
done
for flag in -h --help; do
    db_run "$db_clone" "$flag"
    [ "$db_status" -eq 0 ] || fail "$flag exited $db_status"
    for key in 'default=<branch>' 'source=origin|clone|fallback' 'reason=' 'The rule'; do
        printf '%s\n' "$db_out" | grep -qF -- "$key" || fail "$flag output lacks '$key'"
    done
done
pass "sdd-default-branch fails outside a repository, rejects arguments, and prints its whole header for --help"

# The skills run the script and read all three lines, and the old origin/HEAD rule is gone.
ap="$SCRIPT_DIR/../skills/archive-pr/SKILL.md"
cr="$SCRIPT_DIR/../skills/conformance-review/SKILL.md"
for f in "$ap" "$cr"; do
    for key in 'sdd-default-branch.sh' 'default=<branch>' 'source=origin|clone|fallback' 'reason=' "git fetch origin '<default>'"; do
        [ "$f" = "$ap" ] && [ "$key" = "git fetch origin '<default>'" ] && continue
        grep -qF -- "$key" "$f" || fail "$(basename "$(dirname "$f")") lacks '$key'"
    done
    ! grep -q 'symbolic-ref refs/remotes/origin/HEAD' "$f" || fail "$(basename "$(dirname "$f")") still reads origin/HEAD itself"
done
grep -q -- '--query defaultBranch' "$ap" || fail "archive-pr lost the Azure DevOps default-branch check"
grep -q 'take the first' "$ap" "$cr" && fail "a skill takes the first Glob match instead of the highest version"
# Both skills carry the same locator paragraph, word for word.
locator() { sed -n '/^ *The script is the plugin.s own/,/can contain spaces\.$/p' "$1" | sed 's/^ *//'; }
[ -n "$(locator "$ap")" ] && [ "$(locator "$ap")" = "$(locator "$cr")" ] || fail "the two skills' script locators differ"
pass "archive-pr and conformance-review run sdd-default-branch.sh, read its lines, and locate it the same way"

echo "all sdd tests passed"
