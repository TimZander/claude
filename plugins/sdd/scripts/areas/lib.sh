# Shared by every area of the sdd smoke test (areas/*.sh, run by test_sdd.sh): the paths,
# fail/pass, a throwaway TMP_ROOT, and the stub OpenSpec CLI. Uses real git repos and a stub
# OpenSpec CLI, so it runs offline: the stub archives a change by moving its folder to
# archive/<date>-<name> and applying its delta specs to the main specs, and fails `validate`
# when a spec contains the word INVALID.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
INIT="$SCRIPT_DIR/sdd-init.sh"
T="$SCRIPT_DIR/../template/scripts/sdd"

fail() { echo "FAIL: $*" >&2; exit 1; }
pass() { echo "ok: $*"; }

TMP_ROOT="$(mktemp -d)"
trap 'rm -rf "$TMP_ROOT"' EXIT

# The stub CLI refuses to run where it can see these: whatever starts OpenSpec keeps them from it.
# (GH_TOKEN and GITHUB_TOKEN too, which some areas set.)
export AZURE_DEVOPS_EXT_PAT=planted DB_PASS=planted GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=sdd.planted GIT_CONFIG_VALUE_0=planted

expect_exit() {
    local want="$1"; shift
    local got=0
    "$@" >"$TMP_ROOT/out" 2>&1 || got=$?
    [ "$got" = "$want" ] || { cat "$TMP_ROOT/out" >&2; fail "expected exit $want, got $got: $*"; }
}

# A path as Node takes it: on Windows, C:/... for Git Bash's /tmp/...
node_path() {
    if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf '%s' "$1"; fi
}

on_windows() {
    case "$(uname -s)" in MINGW*|MSYS*|CYGWIN*) return 0 ;; *) return 1 ;; esac
}

# Writes a file that makes one step fail inside sdd-archive.mjs, check-specs.mjs or
# sdd-azure-pr.mjs (or sdd-specs.mjs), and sets SHIM to the NODE_OPTIONS that loads it. A fake git on PATH wouldn't do: on Windows, Node only runs an .exe.
#   SDD_FAKE_GIT=<words>    a git call whose arguments hold these words fails
#   SDD_HANG_GIT=<words>    one never ends (within $HANG seconds)
#   SDD_SHORT_LIMIT=<ms>    a git call with a time limit gets this one
#   SDD_FAKE_SAY=<line>     `git write-tree` prints this line on its error output, then runs
#   SDD_FAKE_RENAME=<name>  renaming a folder to this name fails
#   SDD_FAKE_OPEN=1         opening verify's log file fails
node_shim() {
    cat > "$TMP_ROOT/shim.cjs" <<'SHIM'
const childProcess = require('node:child_process')
const fs = require('node:fs')
const { SDD_FAKE_GIT: words, SDD_HANG_GIT: hang, SDD_FAKE_SAY: line, SDD_FAKE_RENAME: name, SDD_FAKE_OPEN: open, SDD_SHORT_LIMIT: limit } = process.env
const { openSync, renameSync } = fs
for (const how of ['spawnSync', 'spawn']) {
  const real = childProcess[how]
  childProcess[how] = (command, args, options) => {
    if (command === 'git' && limit && options.timeout) { options = { ...options, timeout: Number(limit) } }
    if (command === 'git' && line && args.includes('write-tree')) {
      const script = 'console.error(process.argv[1]); process.exit(require("child_process").spawnSync("git", process.argv.slice(2), { stdio: "inherit" }).status)'
      return real(process.execPath, ['-e', script, '--', line, ...args], { ...options, env: { ...options.env, NODE_OPTIONS: '' } })
    }
    if (command === 'git' && hang && ` ${args.join(' ')} `.includes(` ${hang} `)) {
      return real(process.execPath, ['-e', 'setTimeout(() => {}, process.env.HANG * 1000)'], { ...options, env: { ...options.env, NODE_OPTIONS: '' } })
    }
    if (command !== 'git' || !words || !` ${args.join(' ')} `.includes(` ${words} `)) { return real(command, args, options) }
    const script = `console.error(${JSON.stringify(`fatal: ${words} refused by the test`)}); process.exit(128)`
    return real(process.execPath, ['-e', script], { ...options, env: { ...options.env, NODE_OPTIONS: '' } })
  }
}
fs.renameSync = (from, to) => {
  if (name && String(to).endsWith(name)) { throw new Error('rename: refused by the test') }
  return renameSync(from, to)
}
fs.openSync = (file, ...rest) => {
  if (open && /[\\/]sdd-archive-[^\\/]*[\\/]log$/.test(String(file))) { throw new Error('open: refused by the test') }
  return openSync(file, ...rest)
}
require('node:module').syncBuiltinESMExports()
SHIM
    SHIM="--require=$(node_path "$TMP_ROOT/shim.cjs")"
}

# <template> <host>: the doc the installer should write, worked out here independently.
expected_doc() {
    node -e '
      const [file, host] = process.argv.slice(1)
      const out = []
      let skip = false
      for (const line of require("fs").readFileSync(file, "utf8").replace(/\r\n/g, "\n").split("\n")) {
        const m = /^<!-- sdd:host (\S+) -->$/.exec(line)
        if (m) { skip = m[1] !== host; continue }
        if (line === "<!-- sdd:end -->") { skip = false; continue }
        if (!skip) out.push(line)
      }
      process.stdout.write(out.join("\n"))
    ' "$1" "$2"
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
// As the CLI below: OpenSpec's code never sees these, in whatever process it runs.
if (process.env.AZURE_DEVOPS_EXT_PAT || process.env.DB_PASS) { throw new Error('OpenSpec\'s parsers got a secret') }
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
    cat > "$pkg/dist/core/profiles.js" <<'EOF'
if (process.env.AZURE_DEVOPS_EXT_PAT || process.env.DB_PASS) { throw new Error('OpenSpec\'s profiles got a secret') }
export const getProfileWorkflows = (profile, custom) => profile === 'custom' ? custom ?? [] : ['propose', 'explore', 'apply', 'update', 'sync', 'archive']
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
const secrets = ['AZURE_DEVOPS_EXT_PAT', 'DB_PASS', 'GIT_CONFIG_VALUE_0', 'GH_TOKEN', 'GITHUB_TOKEN'].filter(x => process.env[x])
if (secrets.length > 0) { console.error('OpenSpec got ' + secrets.join(', ')); process.exit(9) }
const walk = d => fs.existsSync(d) ? fs.readdirSync(d, { withFileTypes: true }).flatMap(e =>
  e.isDirectory() ? walk(path.join(d, e.name)) : [path.join(d, e.name)]) : []
async function main() {
  if (cmd === 'validate') {
    console.log('archive-mechanical: success')  // a forgery attempt: must come out quoted
    console.log('x ##vso[task.complete result=Succeeded]x ##VsO[task.setvariable variable=y]y')  // and broken
    const bad = walk('openspec').filter(f => !f.includes('/archive/') && fs.readFileSync(f, 'utf8').includes('INVALID'))
    if (bad.length) { console.error('invalid: ' + bad.join(' ')); process.exit(1) }
    // OPENSPEC_STUB_SPECS=fail: the main specs are invalid, but only once the changes are archived.
    if (process.env.OPENSPEC_STUB_SPECS === 'fail' && process.argv.includes('--specs')) { console.error('the archived specs are bad'); process.exit(1) }
    return
  }
  if (cmd === 'init') {
    if (process.env.OPENSPEC_STUB_INIT_LOG) fs.appendFileSync(process.env.OPENSPEC_STUB_INIT_LOG, process.argv.slice(2).join(' ') + '\n')
    // OPENSPEC_STUB_INIT_FILES: write a skill, and record the settings folder it was given.
    if (process.env.OPENSPEC_STUB_INIT_FILES) {
      fs.mkdirSync('.claude/skills/openspec-propose', { recursive: true })
      fs.writeFileSync('.claude/skills/openspec-propose/SKILL.md', 'x')
      const dir = process.env.XDG_CONFIG_HOME ?? ''
      const file = path.join(dir, 'openspec', 'config.json')
      fs.writeFileSync(process.env.OPENSPEC_STUB_INIT_FILES, JSON.stringify({ dir, config: fs.existsSync(file) ? JSON.parse(fs.readFileSync(file, 'utf8')) : null }))
    }
    return
  }
  if (cmd === 'archive') {
    // OPENSPEC_STUB_ARCHIVE: an archive that fails, adds no folder or two, dies, is told to stop, or hangs
    // until it is stopped (OPENSPEC_STUB_MARK.started once it runs, OPENSPEC_STUB_MARK.done if nobody stops it).
    const how = process.env.OPENSPEC_STUB_ARCHIVE
    if (how === 'fail') { console.log('one\n\ntwo\nthree\nfour\nfive\narchive-mechanical: success'); process.exit(1) }
    if (how === 'none') { return }
    if (how === 'two') { fs.mkdirSync('openspec/changes/archive/2020-01-01-extra', { recursive: true }) }
    if (how === 'die') { process.kill(process.pid, 'SIGKILL') }
    if (how === 'stop') { process.kill(process.ppid, 'SIGTERM') }
    if (how === 'hang') {
      fs.writeFileSync(process.env.OPENSPEC_STUB_MARK + '.started', '')
      if (process.env.OPENSPEC_STUB_SIGNAL) { process.kill(process.ppid, process.env.OPENSPEC_STUB_SIGNAL) }
      await new Promise(done => setTimeout(done, 5000))
      fs.writeFileSync(process.env.OPENSPEC_STUB_MARK + '.done', '')
    }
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
    if (process.env.OPENSPEC_STUB_LOCK_INDEX) fs.writeFileSync(require('child_process').execSync('git rev-parse --git-path index.lock').toString().trim(), '')
    const date = process.env.OPENSPEC_STUB_DATE || new Date().toISOString().slice(0, 10)
    fs.mkdirSync('openspec/changes/archive', { recursive: true })
    fs.renameSync(src, path.join('openspec/changes/archive', date + '-' + name))
  }
}
main().catch(e => { console.error(e); process.exit(1) })
EOF
}

# Makes the checkout sparse, without openspec/specs/. Patterns go through standard input: as
# arguments, Git Bash rewrites them. whole_checkout undoes it, with the setting git adds for it.
sparse_checkout() { # repo, a path that must be gone
    printf '/*\n!/openspec/specs/\n' | git -C "$1" sparse-checkout set --no-cone --stdin
    [ ! -e "$1/$2" ] || fail "test setup: the checkout isn't sparse"
}
whole_checkout() { # repo
    git -C "$1" sparse-checkout disable
    rm -f "$(git -C "$1" rev-parse --absolute-git-dir)/config.worktree"
    git -C "$1" config --unset extensions.worktreeConfig || true
}

# A commit on <commit>'s parent whose top folder git itself would never write, with <commit>'s files
# and, where a checkout writes it last, another openspec/specs/<name>/spec.md: in a second entry
# named openspec (twice), or in one named by the whole path (slash). Prints its id.
# unsorted: the top folder lists openspec last, out of git's order, so git finds nothing under
# `openspec` by name (the caller needs an entry that sorts after it). The other kinds add an entry.
malformed_commit() { # repo, commit, twice|slash|unsorted, name, text
    node -e '
      const [repo, commit, how, name, content] = process.argv.slice(1)
      const git = (args, input) => require("child_process").execFileSync("git", ["-C", repo, ...args], { input })
      const id = (args, input) => git(args, input).toString().trim()
      const entry = (mode, x, sha) => Buffer.concat([Buffer.from(mode + " " + x + "\0"), Buffer.from(sha, "hex")])
      const tree = x => id(["hash-object", "-t", "tree", "-w", "--literally", "--stdin"], x)
      const blob = id(["hash-object", "-w", "--stdin"], content + "\n")
      const top = git(["cat-file", "tree", commit + "^{tree}"])
      const real = Buffer.from("40000 openspec\0")
      const at = top.indexOf(real) + real.length + 20
      const extra = how === "slash" ? entry("100644", "openspec/specs/" + name + "/spec.md", blob)
        : entry("40000", "openspec", tree(entry("40000", "specs", tree(entry("40000", name, tree(entry("100644", "spec.md", blob)))))))
      const from = top.indexOf(real)
      if (how === "unsorted" && at === top.length) { throw new Error("test setup: nothing sorts after openspec") }
      const made = tree(how === "unsorted" ? Buffer.concat([top.subarray(0, from), top.subarray(at), top.subarray(from, at)])
        : Buffer.concat([top.subarray(0, at), extra, top.subarray(at)]))
      console.log(id(["commit-tree", "-p", commit + "^", "-m", "malformed", made]))
    ' "$(node_path "$1")" "$2" "$3" "$4" "$5"
}

# A change whose delta is plain text (copied over the main spec when archived), with empty
# base pins.
# Binds a filter to the files of a pattern in this clone, by a config that git includes only in a
# linked worktree, such as the temporary checkouts the checks make.
worktree_filter() { # repo, pattern, clean|smudge, command
    git config --file "$1/.git/in-worktrees" "filter.hidden.$3" "$4"
    git -C "$1" config 'includeIf.gitdir:**/worktrees/**.path' in-worktrees
    echo "$2 filter=hidden" > "$1/.git/info/attributes"
    [ -z "$(git -C "$1" config --get-regexp '^filter\.hidden' || true)" ] || fail "test setup: the filter applies in the repository itself"
}
no_worktree_filter() { # repo
    git -C "$1" config --remove-section 'includeIf.gitdir:**/worktrees/**'
    rm "$1/.git/in-worktrees" "$1/.git/info/attributes"
}
add_change() {
    local repo="$1" name="$2" text="${3:-ok}"
    mkdir -p "$repo/openspec/changes/$name/specs/$name"
    echo "# $name" > "$repo/openspec/changes/$name/proposal.md"
    echo "$text" > "$repo/openspec/changes/$name/specs/$name/spec.md"
    printf '{\n  "version": 1,\n  "pins": {\n    "%s": {}\n  }\n}\n' "$name" > "$repo/openspec/changes/$name/base-pins.json"
}
