#!/usr/bin/env bash
# sdd smoke test, area old-node: a Node.js that on Windows ignores
# NoDefaultCurrentDirectoryInExePath (Node 20), so that a git.exe in the repository could run:
# every script that starts git refuses it first, and sdd-init and setup.sh say so.
# Node looks like one here through a preload; on a real one (CI runs this area on Node 20 on
# Windows) it is itself. The fixtures aren't made with sdd-init, which refuses it too.
# Run it through the runner: bash plugins/sdd/scripts/test_sdd.sh old-node
set -euo pipefail
. "$(dirname "$0")/lib.sh"

# Logs each program a script starts to SDD_TEST_STARTS, and changes what Node says it is:
#   SDD_TEST_UV=<version>    Windows, with this libuv
#   SDD_TEST_NODE=<version>  this Node.js version
cat > "$TMP_ROOT/preload.cjs" <<'PRELOAD'
const childProcess = require('node:child_process')
const { appendFileSync } = require('node:fs')
const { SDD_TEST_STARTS: log, SDD_TEST_UV: uv, SDD_TEST_NODE: node } = process.env
for (const how of ['spawn', 'spawnSync', 'execFile', 'execFileSync', 'exec', 'execSync']) {
  const real = childProcess[how]
  childProcess[how] = (command, ...rest) => {
    if (log) { appendFileSync(log, `${command}\n`) }
    return real(command, ...rest)
  }
}
require('node:module').syncBuiltinESMExports()
if (uv) { Object.defineProperty(process, 'platform', { value: 'win32' }) }
if (uv || node) {
  Object.defineProperty(process, 'versions', { value: { ...process.versions, ...(uv && { uv }), ...(node && { node }) } })
}
PRELOAD
PRELOAD="--require=$(node_path "$TMP_ROOT/preload.cjs")"
STARTS="$TMP_ROOT/starts"
# Is this Node.js itself one the scripts refuse?
real="$(node -p '/^(0|1\.([0-9]|[1-3][0-9]|4[0-7]))\./.test(process.versions.uv) && process.platform === "win32"')"
if [ "$real" = true ]; then uv=""; else uv=1.46.0; fi
echo "Node.js $(node -p process.version), libuv $(node -p process.versions.uv): $([ "$real" = true ] && echo refused itself || echo "pretending to be refused, with libuv $uv")"
[ -z "${SDD_TEST_REAL_OLD_NODE:-}" ] || [ "$real" = true ] || fail "SDD_TEST_REAL_OLD_NODE is set, but this isn't a Node.js the scripts refuse"
# An az that does nothing, before any real one: a check that is missing must not reach a service.
mkdir "$TMP_ROOT/no-az"
printf '#!/bin/bash\nexit 1\n' > "$TMP_ROOT/no-az/az"
chmod +x "$TMP_ROOT/no-az/az"
old() { env PATH="$TMP_ROOT/no-az:$PATH" NODE_OPTIONS="$PRELOAD" SDD_TEST_STARTS="$(node_path "$STARTS")" SDD_TEST_UV="$uv" "$@"; }

r="$(fresh_repo)"
mkdir -p "$r/scripts" "$r/.claude"
cp -R "$T" "$r/scripts/sdd"
echo doc > "$r/.claude/sdd-workflow.md"
echo '{"name":"x","sdd":{"host":"azure-devops"}}' > "$r/package.json"
add_change "$r" pending-one
git -C "$r" add -A && git -C "$r" commit -q -m setup
git -C "$r" remote add origin https://dev.azure.com/example/Proj/_git/repo
S="$(node_path "$r")/scripts/sdd"
REASON='Node\.js v[0-9.]* on Windows can run a git\.exe from the repository instead of the installed git: use Node\.js ^22\.13\.0 || >=23\.5\.0'

# The preload sees what a script starts; without this the checks below would prove nothing.
if [ "$real" != true ]; then
    : > "$STARTS"
    out="$(cd "$r" && NODE_OPTIONS="$PRELOAD" SDD_TEST_STARTS="$(node_path "$STARTS")" node "$S/sdd-archive.mjs" active)" || { echo "$out"; fail "sdd-archive active on this Node.js"; }
    [ "$out" = pending-one ] || { echo "$out"; fail "sdd-archive active on this Node.js"; }
    grep -qx git "$STARTS" || fail "test setup: the preload doesn't see git started"
fi

# --- each script ----------------------------------------------------------------------------------
refuses() { # exit status, the last line's text or - for none, the script and its arguments
    local want="$1" last="$2"
    shift 2
    : > "$STARTS"
    (cd "$r" && expect_exit "$want" old "$@") || exit 1
    grep -q "$REASON" "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "$*: the reason isn't given"; }
    if [ "$last" = - ]; then
        ! grep -qE '^(archive-mechanical|base-pins|spec-checks|archive-pr):' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "$*: a verdict from a command that has none"; }
    else
        [ "$(tail -n 1 "$TMP_ROOT/out")" = "$last" ] || { cat "$TMP_ROOT/out"; fail "$*: doesn't end with '$last'"; }
    fi
    [ ! -s "$STARTS" ] || { cat "$STARTS"; fail "$*: started a program before it refused"; }
}
refuses 3 - node "$S/sdd-archive.mjs" active
refuses 3 - node "$S/sdd-archive.mjs" run
refuses 3 'archive-mechanical: failure' node "$S/sdd-archive.mjs" verify --base HEAD --result HEAD
refuses 3 'archive-mechanical: failure' bash scripts/sdd/sdd-archive.sh verify --base HEAD --result HEAD
refuses 3 'spec-checks: failure' node "$S/check-specs.mjs"
refuses 3 'base-pins: failure' node "$S/sdd-specs.mjs" check --rev HEAD
refuses 3 - node "$S/sdd-specs.mjs" pin pending-one
refuses 3 - node "$S/sdd-azure.mjs" remote
refuses 1 'archive-pr: failed' node "$S/sdd-azure-pr.mjs" merge --default main --pr 7
refuses 1 'archive-pr: failed' bash scripts/sdd/sdd-azure-pr.sh merge --default main --pr 7
refuses 1 - node "$S/sdd-azure-pr.mjs" find --default main
pass "every script that starts git refuses an old Node.js on Windows, with its verdict and status, before it starts anything"

# These run in subshells, and bash 3.2 (macOS) doesn't stop at one that fails: hence || exit 1.
# A wrong command line is still a usage error, and what starts no git still works.
for script in sdd-archive check-specs sdd-specs sdd-azure sdd-azure-pr; do
    (cd "$r" && expect_exit 2 old node "$S/$script.mjs" --no-such-option) || exit 1
done
(cd "$r" && expect_exit 2 old node "$S/sdd-azure.mjs" remote one two) || exit 1
(cd "$r" && expect_exit 0 old node "$S/sdd-azure.mjs" remote https://dev.azure.com/example/Proj/_git/repo) || exit 1
pass "a usage error, and a command that starts no git, are the same on an old Node.js"

# --- a git.exe in the current folder ----------------------------------------------------------------
if on_windows; then
    # No az on this PATH, so sdd-azure-pr stops right after its first git, and calls no service.
    bare="$(dirname "$(command -v node)"):$(dirname "$(command -v git)")"
    in_repo() { # script, arguments: its output and exit status
        local name="$1" got=0
        shift
        (cd "$r" && env -u NoDefaultCurrentDirectoryInExePath PATH="$bare" node "$S/$name" "$@" 2>&1) || got=$?
        echo "exit $got"
    }
    remote="$(in_repo sdd-azure.mjs remote)" found="$(in_repo sdd-azure-pr.mjs find --default main)"
    if [ "$real" != true ]; then
        printf '%s\n' "$remote" | grep -q '"repository":"repo"' || { echo "$remote"; fail "sdd-azure remote"; }
        printf '%s\n' "$found" | grep -q 'az is not installed' || { echo "$found"; fail "sdd-azure-pr find without az"; }
    fi
    cp "$(cygpath -u "$SYSTEMROOT")/System32/whoami.exe" "$r/git.exe"
    got="$(in_repo sdd-azure.mjs remote)"
    [ "$got" = "$remote" ] || { echo "$got"; fail "sdd-azure.mjs ran a git.exe in the current folder"; }
    got="$(in_repo sdd-azure-pr.mjs find --default main)"
    [ "$got" = "$found" ] || { echo "$got"; fail "sdd-azure-pr.mjs ran a git.exe in the current folder"; }
    rm "$r/git.exe"
    pass "sdd-azure and sdd-azure-pr never run a git.exe in the current folder"
fi

# --- setup.sh and sdd-init --------------------------------------------------------------------------
(cd "$r" && expect_exit 0 old bash scripts/sdd/setup.sh "$r") || exit 1
grep -qF "sdd: warning: not every active change could be read" "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "setup.sh doesn't say that the active changes are unknown"; }
grep -q "^  | sdd-archive: $REASON" "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "setup.sh doesn't say why the active changes are unknown"; }
pass "setup.sh says that it can't tell which changes are active, and why"

ri="$(fresh_repo)"
git -C "$ri" remote add origin https://dev.azure.com/example/Proj/_git/repo
# A repository that recorded its host, as every re-run finds it.
rr="$(fresh_repo)"
echo '{"name":"x","sdd":{"host":"azure-devops"}}' > "$rr/package.json"
git -C "$rr" add -A && git -C "$rr" commit -q -m package
init_refuses() { # what, repository, sdd-init's other arguments
    local what="$1" repo="$2"
    shift 2
    expect_exit 1 old bash "$INIT" --repo "$repo" --no-install "$@"
    grep -q "^sdd-init: $REASON" "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "sdd-init, $what: doesn't say why it stops"; }
    [ "$(tail -n 1 "$TMP_ROOT/out")" = 'sdd-init: failed' ] || { cat "$TMP_ROOT/out"; fail "sdd-init, $what: its last line"; }
    [ -z "$(git -C "$repo" status --porcelain)" ] || { git -C "$repo" status --short; fail "sdd-init, $what: changed files on a Node.js it refuses"; }
}
init_refuses "host from origin" "$ri"
init_refuses "host given" "$ri" --host azure-devops
init_refuses "host recorded" "$rr"
pass "sdd-init changes nothing on a Node.js the scripts refuse, in an Azure DevOps repository too"

if [ "$real" != true ]; then
    # Outside the range, but not refused: a warning, and the setup goes on.
    check="$(node_path "$SCRIPT_DIR")/sdd-init-json.mjs"
    for v in 22.13.0 22.15.0 23.5.0 24.0.0 26.1.0; do
        out="$(NODE_OPTIONS="$PRELOAD" SDD_TEST_NODE="$v" node "$check" node)" || fail "Node.js $v refused"
        [ -z "$out" ] || { echo "$out"; fail "Node.js $v is in the range"; }
    done
    for v in 18.20.0 20.19.0 21.7.0 22.12.0 23.4.0; do
        out="$(NODE_OPTIONS="$PRELOAD" SDD_TEST_NODE="$v" node "$check" node)" || fail "Node.js $v refused"
        [ "$out" = "warning: Node.js $v is outside the range sdd supports (^22.13.0 || >=23.5.0)" ] || { echo "$out"; fail "Node.js $v is outside the range"; }
    done
    # SDD_ARCHIVE_EXIT_BASE, left in someone's shell, would make sdd-archive.mjs run here too.
    expect_exit 0 env SDD_ARCHIVE_EXIT_BASE=0 NODE_OPTIONS="$PRELOAD" SDD_TEST_NODE=20.19.0 bash "$INIT" --repo "$ri" --no-install
    ! grep -q 'usage:' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "sdd-init ran sdd-archive.mjs, which it only imports"; }
    sed -n 1p "$TMP_ROOT/out" | grep -q '(host: azure-devops, from the origin remote)$' || { cat "$TMP_ROOT/out"; fail "the host outside the range"; }
    grep -qF '  warning: Node.js 20.19.0 is outside the range' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "sdd-init doesn't warn outside the range"; }
    pass "sdd-init warns about a Node.js outside the range that the scripts still run on, and goes on"

    # sdd-azure.mjs failing for any other reason isn't an answer about the host either.
    rb="$(fresh_repo)"
    cp -R "$SCRIPT_DIR/.." "$TMP_ROOT/plugin"
    for broken in 'process.exit(7)' 'throw new Error("broken")'; do # node exits 1 for the second
        echo "$broken" > "$TMP_ROOT/plugin/template/scripts/sdd/sdd-azure.mjs"
        expect_exit 1 bash "$TMP_ROOT/plugin/scripts/sdd-init.sh" --repo "$rb" --no-install
        grep -q 'cannot tell whether origin is on Azure DevOps; pass --host to choose' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "$broken taken for GitHub"; }
    done
    [ -z "$(git -C "$rb" status --porcelain)" ] || fail "sdd-init changed files without knowing the host"
    if on_windows; then
        # Bash starts a git that is a shell script; Node can't.
        mkdir "$TMP_ROOT/git-script"
        printf '#!/bin/bash\nexec "%s" "$@"\n' "$(command -v git)" > "$TMP_ROOT/git-script/git"
        without_git="$(printf '%s\n' "$PATH" | tr ':' '\n' | while IFS= read -r x; do [ -e "$x/git.exe" ] || printf '%s:' "$x"; done)"
        git -C "$rb" remote add origin https://dev.azure.com/example/Proj/_git/repo
        expect_exit 1 env PATH="$TMP_ROOT/git-script:$(dirname "$(command -v node)"):$without_git" bash "$INIT" --repo "$rb" --no-install
        grep -q 'cannot run git, so origin is unknown' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "a git Node can't start isn't given as the reason"; }
        [ -z "$(git -C "$rb" status --porcelain)" ] || fail "sdd-init changed files with a git Node can't start"
    fi
    pass "sdd-init stops when it can't tell the host, instead of assuming GitHub"
fi
