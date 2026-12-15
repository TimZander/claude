#!/usr/bin/env bash
# sdd smoke test, area verify: sdd-archive verify: ##vso[ in names, verdicts on every exit, look-alike folders, .gitignore, failed reproductions.
# Run it through the runner: bash plugins/sdd/scripts/test_sdd.sh verify
set -euo pipefail
. "$(dirname "$0")/lib.sh"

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
# A --base or --result that looks like an option is refused as not a commit, and writes nothing.
for arg in --base --result; do
    other=--result; [ "$arg" = --result ] && other=--base
    expect_exit 3 bash "$rnc/scripts/sdd/sdd-archive.sh" verify -C "$rnc" "$arg" "--output=$TMP_ROOT/verify-written" "$other" main
    grep -q "${arg#--} is not a commit" "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "verify $arg --output= not refused"; }
done
[ ! -e "$TMP_ROOT/verify-written" ] || fail "verify --base --output= wrote a file"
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

# A failing `git diff` is a failure, never "nothing changed outside openspec/" (fail-open under
# pipefail with `| grep -v ... || true`, found in review).
REAL_GIT="$(command -v git)" && export REAL_GIT
vshim="$TMP_ROOT/verify-gitshim" && mkdir -p "$vshim"
cat > "$vshim/git" <<'SHIM'
#!/usr/bin/env bash
# Fails only the diff that lists what the PR changed, as git does on a broken repository.
case " $* " in
    *" diff --no-renames --name-only "*) echo "fatal: shim" >&2; exit 128 ;;
esac
exec "$REAL_GIT" "$@"
SHIM
chmod +x "$vshim/git"
expect_exit 3 env PATH="$vshim:$PATH" STUB_DATE=2026-09-09 bash "$r5/scripts/sdd/sdd-archive.sh" verify -C "$r5" --base "$base5" --result HEAD
grep -q 'failed, so what the PR changes outside openspec/ is unknown' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "a failing git diff not reported"; }
[ "$(tail -n 1 "$TMP_ROOT/out")" = "archive-mechanical: failure" ] || { cat "$TMP_ROOT/out"; fail "a failing git diff passed verify"; }
# And the same archive, with git working, still passes: the shim is what failed it.
expect_exit 0 env STUB_DATE=2026-09-09 bash "$r5/scripts/sdd/sdd-archive.sh" verify -C "$r5" --base "$base5" --result HEAD
pass "verify fails, and doesn't pass, when git diff fails"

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

# A checkout that can't do the reproduction (git or the rename failing) exits 3 with the tool's
# own words, and leaves no worktree or index.lock behind. A fake git on PATH, and a rename
# replaced inside Node, fail one step each.
fakegit="$TMP_ROOT/fakegit"; fakerename="$TMP_ROOT/fake-rename.cjs"
mkdir -p "$fakegit"
printf '#!/bin/sh\ncase " $* " in *" $SDD_FAKE_FAIL "*) echo "fatal: $SDD_FAKE_FAIL refused by the test" >&2; exit 128 ;; esac\nexec "%s" "$@"\n' "$(command -v git)" > "$fakegit/git"
# Only the rename to the result's folder: the stub CLI makes its own, for another date.
cat > "$fakerename" <<'SHIM'
const fs = require('node:fs')
const real = fs.renameSync
fs.renameSync = (from, to) => {
  if (String(to).endsWith('2026-03-04-packages')) { throw new Error('rename: refused by the test') }
  return real(from, to)
}
require('node:module').syncBuiltinESMExports()
SHIM
chmod +x "$fakegit/git"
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
checkout_fails '- cannot rename the archive folder of packages to 2026-03-04-packages:' 'rename: refused by the test' NODE_OPTIONS="--require=$fakerename" STUB_DATE=2026-09-09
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

# An archive folder whose date can't exist is not an archive folder (DATE_RE alone took
# 9999-99-99-, found in review).
rd="$(fresh_repo)"
mkdir -p "$rd/scripts" && cp -R "$T" "$rd/scripts/sdd" && install_stub "$rd" && echo node_modules > "$rd/.gitignore"
add_change "$rd" x
git -C "$rd" add -A && git -C "$rd" commit -q -m base
dbase="$(git -C "$rd" rev-parse HEAD)"
mkdir -p "$rd/openspec/changes/archive" && git -C "$rd" mv openspec/changes/x openspec/changes/archive/2026-02-30-x
git -C "$rd" commit -q -m arc
expect_exit 1 env STUB_DATE=2026-02-30 bash "$rd/scripts/sdd/sdd-archive.sh" verify -C "$rd" --base "$dbase" --result HEAD
grep -qxF -- '- 2026-02-30-x is not a dated archive folder of a valid change name' "$TMP_ROOT/out" \
    || { cat "$TMP_ROOT/out"; fail "an impossible date read as an archive folder"; }
[ "$(tail -n 1 "$TMP_ROOT/out")" = 'archive-mechanical: failure' ] || { cat "$TMP_ROOT/out"; fail "an impossible date's verdict"; }
pass "verify refuses an archive folder whose date can't exist"

# A quote in the repository's path neither breaks reproduce's cleanup nor runs as code (its
# paths were spliced into a RETURN trap string, found in review); and with GIT_INDEX_FILE set,
# as a pre-commit hook sets it, verify never writes that index.
rq="$TMP_ROOT/q'\$(touch pwned)'q"
git init -q -b main "$rq"
git -C "$rq" config user.email test@example.com && git -C "$rq" config user.name Test
mkdir -p "$rq/scripts" && cp -R "$T" "$rq/scripts/sdd" && install_stub "$rq" && echo node_modules > "$rq/.gitignore"
add_change "$rq" y
git -C "$rq" add -A && git -C "$rq" commit -q -m base
qbase="$(git -C "$rq" rev-parse HEAD)"
STUB_DATE=2026-05-06 bash "$rq/scripts/sdd/sdd-archive.sh" run -C "$rq" >/dev/null
git -C "$rq" add -A && git -C "$rq" commit -q -m archive
cp "$rq/.git/index" "$TMP_ROOT/user-index" && cp "$TMP_ROOT/user-index" "$TMP_ROOT/user-index.before"
(cd "$TMP_ROOT" && expect_exit 0 env STUB_DATE=2026-05-06 GIT_INDEX_FILE="$TMP_ROOT/user-index" bash "$rq/scripts/sdd/sdd-archive.sh" verify -C "$rq" --base "$qbase" --result HEAD)
[ "$(tail -n 1 "$TMP_ROOT/out")" = 'archive-mechanical: success' ] || { cat "$TMP_ROOT/out"; fail "verify in a path with a quote"; }
! find "$TMP_ROOT" -name pwned | grep -q . || fail "a quote in the repository's path ran as code in reproduce's cleanup"
[ "$(git -C "$rq" worktree list | wc -l | tr -d ' ')" = 1 ] || { git -C "$rq" worktree list; fail "reproduce's checkout left behind in a path with a quote"; }
cmp -s "$TMP_ROOT/user-index" "$TMP_ROOT/user-index.before" || fail "verify wrote the index GIT_INDEX_FILE names"
pass "verify cleans up in a path with a quote, and leaves GIT_INDEX_FILE's index alone"

# The wrapper itself: verify ends with a verdict when the script it starts, or node, is missing.
rw="$TMP_ROOT/wrapper" && mkdir -p "$rw" && cp "$T/sdd-archive.sh" "$rw/"
expect_exit 3 bash "$rw/sdd-archive.sh" verify --base a --result b
grep -q '^- reason: .*sdd-archive.mjs is missing' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "a missing sdd-archive.mjs not explained"; }
[ "$(tail -n 1 "$TMP_ROOT/out")" = 'archive-mechanical: failure' ] || { cat "$TMP_ROOT/out"; fail "a missing sdd-archive.mjs without a verdict"; }
cp "$T/sdd-archive.mjs" "$rw/"
expect_exit 3 env PATH="$TMP_ROOT/no-such-folder" "$BASH" "$rw/sdd-archive.sh" verify --base a --result b
[ "$(tail -n 1 "$TMP_ROOT/out")" = 'archive-mechanical: failure' ] || { cat "$TMP_ROOT/out"; fail "no node without a verdict"; }
expect_exit 3 bash "$rw/sdd-archive.sh" verify -C "$rg" --base "$gbase" --result HEAD
[ "$(tail -n 1 "$TMP_ROOT/out")" = 'archive-mechanical: failure' ] || { cat "$TMP_ROOT/out"; fail "a missing sdd-config.mjs without a verdict"; }
pass "verify ends with a verdict when node or one of its files is missing"

# Stopped by a signal, it removes its scratch checkout and still prints a verdict. The stub gate
# sends the signal to its parent, so it always lands in the middle of the reproduction.
printf 'if (process.argv[2] === "gate") { process.kill(process.ppid, "SIGTERM") }\n' > "$rg/scripts/sdd/sdd-specs.mjs"
expect_exit 143 bash "$rg/scripts/sdd/sdd-archive.sh" verify -C "$rg" --base "$gbase" --result HEAD
git -C "$rg" checkout -q -- scripts/sdd/sdd-specs.mjs
[ "$(tail -n 1 "$TMP_ROOT/out")" = 'archive-mechanical: failure' ] || { cat "$TMP_ROOT/out"; fail "a stopped verify without a verdict"; }
[ "$(git -C "$rg" worktree list | wc -l | tr -d ' ')" = 1 ] || fail "a stopped verify left its checkout behind"
pass "verify cleans up and fails when a signal stops it"
