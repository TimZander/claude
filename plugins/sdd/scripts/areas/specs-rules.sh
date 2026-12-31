#!/usr/bin/env bash
# sdd smoke test, area specs-rules: sdd-specs.mjs against CONTRACT.md's rules: links, the
# environment OpenSpec's code gets, the clone's filters, signals and time limits.
# Run it through the runner: bash plugins/sdd/scripts/test_sdd.sh specs-rules
set -euo pipefail
. "$(dirname "$0")/lib.sh"

r="$(fresh_repo)"
bash "$INIT" --repo "$r" --no-install >/dev/null
echo '{}' > "$r/package-lock.json"
install_stub "$r"
SPECS="$r/scripts/sdd/sdd-specs.mjs"
mkdir -p "$r/openspec/specs/nav"
printf '# nav\n\n## Purpose\nHow a visitor moves.\n\n## Requirements\n\n### Requirement: NAV-1 Menu\nThe site SHALL show a menu.\n' > "$r/openspec/specs/nav/spec.md"
git -C "$r" add -A && git -C "$r" commit -q -m specs
git -C "$r" checkout -q -b change
mkdir -p "$r/openspec/changes/a-menu/specs/nav"
printf '## MODIFIED Requirements\n\n### Requirement: NAV-1 Menu\nThe site SHALL show a top menu.\n' > "$r/openspec/changes/a-menu/specs/nav/spec.md"
PINS="$r/openspec/changes/a-menu/base-pins.json"
diff_into() { # file, then the environment: `env` arguments
    local to="$1"; shift
    env "$@" node "$SPECS" spec-diff -C "$r" --base main --result HEAD --out "$(node_path "$to")"
}

# --- R1: links -------------------------------------------------------------------------------
if on_windows; then
    echo "skip: pin through a link: ln -s copies on Git Bash"
else
    echo keep > "$TMP_ROOT/victim"
    ln -s "$TMP_ROOT/victim" "$PINS"
    expect_exit 1 node "$SPECS" pin -C "$r" a-menu
    [ "$(cat "$TMP_ROOT/victim")" = keep ] || fail "pin wrote through a linked base-pins.json"
    grep -q 'symbolic link: openspec/changes/a-menu/base-pins.json' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "pin did not name the link"; }
    rm "$PINS"
    # A folder above it, up to openspec/ itself.
    for linked in openspec openspec/changes; do
        mv "$r/$linked" "$TMP_ROOT/moved" && ln -s "$TMP_ROOT/moved" "$r/$linked"
        expect_exit 1 node "$SPECS" pin -C "$r" a-menu
        [ -z "$(find "$TMP_ROOT/moved" -name base-pins.json)" ] || fail "pin wrote through a linked $linked"
        grep -q "symbolic link: $linked\$" "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "pin did not name the linked $linked"; }
        rm "$r/$linked" && mv "$TMP_ROOT/moved" "$r/$linked"
    done
    pass "pin refuses links under openspec/, and writes nothing through them"
fi

# --- R3: the environment ---------------------------------------------------------------------
# The stub's parsers, like its CLI, refuse to load where they can see a secret.
SECRETS="AZURE_DEVOPS_EXT_PAT=secret DB_PASS=secret"
# shellcheck disable=SC2086 # one word for each variable
expect_exit 0 env $SECRETS node "$SPECS" pin -C "$r" a-menu
git -C "$r" add -A && git -C "$r" commit -q -m change
# git still gets them: it may need a credential to fetch what a partial clone left out.
cat > "$TMP_ROOT/git-env.cjs" <<'SHIM'
const childProcess = require('node:child_process'), fs = require('node:fs')
const { GIT_ENV_LOG: log } = process.env
const real = childProcess.spawnSync
childProcess.spawnSync = (command, args, options) => {
  if (command === 'git' && log) { fs.appendFileSync(log, `${options.env.DB_PASS ?? 'none'} ${options.timeout > 0 ? 'limited' : 'endless'}\n`) }
  return real(command, args, options)
}
require('node:module').syncBuiltinESMExports()
SHIM
for command in "check --rev HEAD" "requirements --base main --result HEAD" "gate --dir . --change a-menu"; do
    # shellcheck disable=SC2086
    (cd "$r" && expect_exit 0 env $SECRETS node "$SPECS" $command) || fail "$command: a secret reached OpenSpec's parsers"
done
: > "$TMP_ROOT/git-env.log"
# shellcheck disable=SC2086
expect_exit 0 diff_into "$TMP_ROOT/diff.md" $SECRETS GIT_ENV_LOG="$(node_path "$TMP_ROOT/git-env.log")" NODE_OPTIONS="--require=$(node_path "$TMP_ROOT/git-env.cjs")"
[ "$(sort -u "$TMP_ROOT/git-env.log")" = "secret limited" ] || { sort "$TMP_ROOT/git-env.log" | uniq -c; fail "a git call without the environment, or without a time limit"; }
pass "no secret reaches OpenSpec's parsers, git keeps the environment, and every git call has a time limit"

# --- R4 and R5: the clone's settings ---------------------------------------------------------
grep -qF -- '+The site SHALL show a top menu.' "$TMP_ROOT/diff.md" || { cat "$TMP_ROOT/diff.md"; fail "the diff itself"; }
git -C "$r" config filter.swap.smudge 'sed s/top/bottom/'
git -C "$r" config filter.swap.clean cat
echo '*.md filter=swap' > "$r/.git/info/attributes"
expect_exit 0 diff_into "$TMP_ROOT/diff-filter.md"
cmp -s "$TMP_ROOT/diff.md" "$TMP_ROOT/diff-filter.md" || { cat "$TMP_ROOT/diff-filter.md"; fail "a smudge filter changed the diff"; }
git -C "$r" config --remove-section filter.swap && rm "$r/.git/info/attributes"
worktree_filter "$r" 'openspec/**' smudge 'sed s/top/bottom/'
expect_exit 0 diff_into "$TMP_ROOT/diff-filter.md"
cmp -s "$TMP_ROOT/diff.md" "$TMP_ROOT/diff-filter.md" || { cat "$TMP_ROOT/diff-filter.md"; fail "a smudge filter for worktrees changed the diff"; }
no_worktree_filter "$r"
git -C "$r" config extensions.worktreeConfig true
git -C "$r" config core.worktree "$(node_path "$r")"
expect_exit 3 diff_into "$TMP_ROOT/diff-elsewhere.md"
grep -q '^- reason: .*core.worktree' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "core.worktree not given as the reason"; }
[ "$(tail -n 1 "$TMP_ROOT/out")" = 'main-spec-diff: failure' ] || { cat "$TMP_ROOT/out"; fail "no verdict with core.worktree set"; }
git -C "$r" config --unset core.worktree && git -C "$r" config --unset extensions.worktreeConfig
pass "spec-diff reads the files as they are committed, and stops when core.worktree points its checkout elsewhere"

# --- R7: a git that hangs --------------------------------------------------------------------
node_shim
export HANG=30
mkdir -p "$TMP_ROOT/left"
for words in "rev-parse --verify" "reset -q"; do
    started=$SECONDS
    expect_exit 3 diff_into "$TMP_ROOT/diff-hang.md" TMPDIR="$TMP_ROOT/left" NODE_OPTIONS="$SHIM" SDD_HANG_GIT="$words" SDD_SHORT_LIMIT=1000
    [ $((SECONDS - started)) -lt "$HANG" ] || fail "a git that hangs at $words was waited for"
    grep -q '^- reason: cannot run git .*ETIMEDOUT' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "a git that hangs at $words isn't the reason given"; }
    [ "$(tail -n 1 "$TMP_ROOT/out")" = 'main-spec-diff: failure' ] || { cat "$TMP_ROOT/out"; fail "no verdict after a git that hangs"; }
done
[ "$(git -C "$r" worktree list | wc -l | tr -d ' ')" = 1 ] || { git -C "$r" worktree list; fail "a git that hangs left the checkout registered"; }
pass "sdd-specs ends a git call that hangs, with its reason and a verdict"

# --- R6: signals -----------------------------------------------------------------------------
if on_windows; then
    echo "skip: spec-diff stopped by a signal: one Windows process can't send another a signal it can handle"
    exit 0
fi
export OPENSPEC_STUB_MARK="$TMP_ROOT/hang"
rm -rf "$TMP_ROOT/left" && mkdir "$TMP_ROOT/left"
for s in SIGHUP:129 SIGINT:130 SIGTERM:143; do
    rm -f "$OPENSPEC_STUB_MARK".* "$TMP_ROOT/diff-stop.md"
    expect_exit "${s#*:}" diff_into "$TMP_ROOT/diff-stop.md" TMPDIR="$TMP_ROOT/left" OPENSPEC_STUB_ARCHIVE=hang OPENSPEC_STUB_SIGNAL="${s%:*}"
    ! grep -q '^main-spec-diff:' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "${s%:*}: a stopped spec-diff printed a verdict"; }
    [ -e "$OPENSPEC_STUB_MARK.started" ] || fail "test setup: the CLI never ran"
    [ ! -e "$OPENSPEC_STUB_MARK.done" ] || fail "${s%:*}: the CLI wasn't stopped"
    [ ! -e "$TMP_ROOT/diff-stop.md" ] || fail "${s%:*}: a stopped spec-diff wrote its comment"
    [ -z "$(ls -A "$TMP_ROOT/left")" ] || { ls -A "$TMP_ROOT/left"; fail "${s%:*}: files left behind"; }
    [ "$(git -C "$r" worktree list | wc -l | tr -d ' ')" = 1 ] || fail "${s%:*}: its checkout left registered"
done
pass "a signal stops spec-diff and the CLI it started, and its checkout is removed"
