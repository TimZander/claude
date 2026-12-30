#!/usr/bin/env bash
# sdd smoke test, area pins: base pins, open tasks, requirements through a change, main-spec diff.
# Run it through the runner: bash plugins/sdd/scripts/test_sdd.sh pins
set -euo pipefail
. "$(dirname "$0")/lib.sh"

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
# Hashed with node: shasum isn't on Windows CI, nor sha256sum on every macOS.
want="$(printf '### Requirement: NAV-1 Menu\nThe site SHALL show a menu.\n\n#### Scenario: Menu\n- **WHEN** a page loads\n- **THEN** the menu shows' | node -e 'process.stdout.write(crypto.createHash("sha256").update(fs.readFileSync(0)).digest("hex"))')"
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
# Another checkout's stale registration: spec-diff removes only its own (a repo-wide
# `worktree prune` dropped every one, found in review).
git -C "$rp" worktree add -q --detach "$TMP_ROOT/stale-wt" && rm -rf "$TMP_ROOT/stale-wt"
out="$(node "$SPECS" spec-diff -C "$rp" --base main --result HEAD --out "$TMP_ROOT/diff.md")" || { echo "$out"; fail "spec-diff"; }
git -C "$rp" worktree list | grep -q 'stale-wt' || { git -C "$rp" worktree list; fail "spec-diff pruned another checkout's worktree registration"; }
[ "$(git -C "$rp" worktree list | wc -l | tr -d ' ')" = 2 ] || { git -C "$rp" worktree list; fail "spec-diff left its own checkout registered"; }
git -C "$rp" worktree prune
[ "$(printf '%s\n' "$out" | tail -n 1)" = 'main-spec-diff: success' ] || fail "spec-diff verdict"
head -n 1 "$TMP_ROOT/diff.md" | grep -qxF '<!-- sdd-main-spec-diff -->' || fail "comment marker"
grep -qF -- '- **From this PR:** `a-menu`' "$TMP_ROOT/diff.md" || fail "comment lists the change"
grep -qF -- '+The site SHALL show a top menu.' "$TMP_ROOT/diff.md" || { cat "$TMP_ROOT/diff.md"; fail "comment diff"; }
grep -qF -- '+++ b/openspec/specs/nav/spec.md' "$TMP_ROOT/diff.md" || fail "diff paths not labelled openspec/specs"
pass "a change PR passes requirements-through-change and gets a main-spec diff"

# The same diff from a sparse checkout without the main specs, with GIT_DIR naming no repository.
sparse_checkout "$rp" openspec/specs/nav
expect_exit 0 env GIT_DIR="$(node_path "$TMP_ROOT/no-such-repo")" node "$SPECS" spec-diff -C "$rp" --base main --result HEAD --out "$TMP_ROOT/diff-sparse.md"
cmp -s "$TMP_ROOT/diff.md" "$TMP_ROOT/diff-sparse.md" || { cat "$TMP_ROOT/diff-sparse.md"; fail "spec-diff differs from a sparse checkout"; }
whole_checkout "$rp"
pass "spec-diff reads the whole revision, whatever GIT_DIR or a sparse checkout says"

# A link under a folder that differs from openspec/ in case only: neither check runs the CLI there.
rp_branch="$(git -C "$rp" symbolic-ref --short HEAD)"
blob="$(printf '%s' "$(node_path "$TMP_ROOT/elsewhere")" | git -C "$rp" hash-object -w --stdin)"
git -C "$rp" update-index --add --cacheinfo "120000,$blob,OpenSpec/Specs/nav"
git -C "$rp" commit -q -m "other case" && cased="$(git -C "$rp" rev-parse HEAD)" && git -C "$rp" reset -q --hard HEAD~1
for args in "requirements" "spec-diff --out $(node_path "$TMP_ROOT/diff-case.md")"; do
    # shellcheck disable=SC2086 # the command and its option
    expect_exit 1 node "$SPECS" $args -C "$rp" --base main --result "$cased"
    grep -qx -- '- another spelling of openspec/: OpenSpec' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "$args: a link under OpenSpec/ not refused"; }
done
# A plain file there is refused too: on a disk that ignores case it is a main spec, added without a change.
git -C "$rp" update-index --add --cacheinfo "100644,$blob,OpenSpec/specs/sneaky/spec.md"
git -C "$rp" commit -q -m "plain" && cased="$(git -C "$rp" rev-parse HEAD)" && git -C "$rp" reset -q --hard HEAD~1
expect_exit 1 node "$SPECS" requirements -C "$rp" --base main --result "$cased"
grep -qx -- '- another spelling of openspec/: OpenSpec' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "a file under OpenSpec/ not refused"; }
# Also in a repository with no active change, where nothing else in the PR is under openspec/.
git -C "$rp" checkout -q -f --detach main
git -C "$rp" update-index --add --cacheinfo "100644,$blob,OpenSpec/specs/sneaky/spec.md"
git -C "$rp" commit -q -m "only the other spelling"
expect_exit 1 node "$SPECS" requirements -C "$rp" --base main --result HEAD
grep -qx -- '- another spelling of openspec/: OpenSpec' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "a PR with only OpenSpec/ not refused"; }
# Below openspec/ too: no check reads a main spec there.
for path in openspec/Specs/evil/spec.md openspec/specs/nav/SPEC.md; do
    git -C "$rp" checkout -q -f --detach main
    git -C "$rp" update-index --add --cacheinfo "100644,$blob,$path"
    git -C "$rp" commit -q -m "other case below"
    expect_exit 1 node "$SPECS" requirements -C "$rp" --base main --result HEAD
    grep -q '^- another spelling of ' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "$path not refused"; }
done
# Two names that differ in bytes only read as one, and the second's text hid what the first adds.
# Made as objects: not every disk takes such names.
same_text="$(node -e '
  const [repo] = process.argv.slice(1)
  const git = (args, input) => require("child_process").execFileSync("git", ["-C", repo, ...args], { input })
  const blob = x => git(["hash-object", "-w", "--stdin"], x).toString().trim()
  const spec = x => git(["mktree"], `100644 blob ${blob(x)}\tspec.md\n`).toString().trim()
  const put = (tree, name, id) => git(["mktree", "-z"], Buffer.concat([
    ...git(["ls-tree", "-z", tree]).toString("latin1").split("\0").filter(x => x !== "" && !x.endsWith(`\t${name}`)).map(x => Buffer.from(`${x}\0`, "latin1")),
    Buffer.from(`040000 tree ${id}\t`), Buffer.from(name, "latin1"), Buffer.from("\0")])).toString().trim()
  let specs = put("main:openspec/specs", "nav\xef\xbf\xbd", spec("### Requirement: EVIL\nThe site SHALL x.\n"))
  specs = put(specs, "nav\xff", spec("nothing here\n"))
  const top = put("main", "openspec", put("main:openspec", "specs", specs))
  console.log(git(["commit-tree", "-p", "main", "-m", "same text", top]).toString().trim())
' "$(node_path "$rp")")"
expect_exit 1 node "$SPECS" requirements -C "$rp" --base main --result "$same_text"
grep -q '^- two names that read the same: ' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "two names that read the same not refused"; }
# What the base already has is no reason to refuse a PR that touches nothing there.
git -C "$rp" checkout -q -f --detach main
git -C "$rp" update-index --add --cacheinfo "120000,$blob,openspec/specs/old-link"
git -C "$rp" commit -q -m "a link from before" && linked_base="$(git -C "$rp" rev-parse HEAD)" && git -C "$rp" reset -q --hard
echo code > "$rp/code.txt" && git -C "$rp" add code.txt && git -C "$rp" commit -q -m "only code"
expect_exit 0 node "$SPECS" requirements -C "$rp" --base "$linked_base" --result HEAD
git -C "$rp" checkout -q -f "$rp_branch"
# A main spec added in a top folder that is out of git's order, and a change there without pins.
mkdir -p "$rp/openspec/changes/unpinned/specs/nav" && echo x > "$rp/openspec/changes/unpinned/proposal.md"
cp "$rp/openspec/changes/a-menu/specs/nav/spec.md" "$rp/openspec/changes/unpinned/specs/nav/spec.md"
git -C "$rp" add -A && git -C "$rp" commit -q -m unpinned
forged="$(malformed_commit "$rp" HEAD unsorted x x)"
git -C "$rp" reset -q --hard HEAD~1
expect_exit 1 node "$SPECS" check -C "$rp" --rev "$forged"
grep -q '^- unpinned: no base-pins.json' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "missing pins not seen in an unsorted commit"; }
for how in twice slash unsorted; do
    expect_exit 1 node "$SPECS" requirements -C "$rp" --base main --result "$(malformed_commit "$rp" HEAD "$how" nav other)"
    grep -q '^- malformed commit, ' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "a malformed commit ($how) not refused"; }
done
pass "requirements and spec-diff refuse other spellings of openspec/, and malformed commits"

git -C "$rp" checkout -q -b direct
sed -i.bak 's/show a footer/show a big footer/' "$rp/openspec/specs/nav/spec.md" && rm "$rp/openspec/specs/nav/spec.md.bak"
git -C "$rp" commit -q -am direct
expect_exit 1 node "$SPECS" requirements -C "$rp" --base main --result HEAD
grep -qx -- '- nav / NAV-2 Footer: edited without a change' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "direct edit not reported"; }
# Nor do a refs/replace/ entry, GIT_WORK_TREE or a hook's index change what it reads or writes.
git -C "$rp" replace direct change-a
expect_exit 1 node "$SPECS" requirements -C "$rp" --base main --result direct
git -C "$rp" replace -d direct >/dev/null
git -C "$rp" ls-files -s > "$TMP_ROOT/rp-index"
cp "$rp/.git/index" "$TMP_ROOT/hook-index" && cp "$TMP_ROOT/hook-index" "$TMP_ROOT/hook-index.before"
expect_exit 0 env GIT_WORK_TREE="$(node_path "$TMP_ROOT")" GIT_INDEX_FILE="$(node_path "$TMP_ROOT/hook-index")" \
    node "$SPECS" spec-diff -C "$rp" --base main --result change-a --out "$TMP_ROOT/diff-env.md"
cmp -s "$TMP_ROOT/diff.md" "$TMP_ROOT/diff-env.md" || { cat "$TMP_ROOT/diff-env.md"; fail "spec-diff differs with GIT_WORK_TREE and GIT_INDEX_FILE set"; }
cmp -s "$TMP_ROOT/hook-index" "$TMP_ROOT/hook-index.before" || fail "spec-diff wrote to the index GIT_INDEX_FILE names"
git -C "$rp" ls-files -s | cmp -s - "$TMP_ROOT/rp-index" || fail "spec-diff changed the user's index"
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
OPENSPEC_STUB_DATE=2026-03-04 bash "$ARC" run -C "$rp" >/dev/null
git -C "$rp" add -A && git -C "$rp" commit -q -m archive
expect_exit 1 bash "$ARC" verify -C "$rp" --base "$base" --result HEAD
grep -qx -- '- b-menu: nav / NAV-1 Menu changed since the delta was written; merge the newer text into the delta, re-pin, and have the archive reviewed' "$TMP_ROOT/out" \
    || { cat "$TMP_ROOT/out"; fail "stale pin not reported by verify"; }
[ "$(tail -n 1 "$TMP_ROOT/out")" = 'archive-mechanical: failure' ] || fail "stale pin verdict"
out="$(node "$SPECS" requirements -C "$rp" --base "$base" --result HEAD)" || { echo "$out"; fail "requirements on an archive PR"; }
# The specs the archives rewrite are archive-mechanical's to check; any other main spec the
# same PR changes is still compared here (every comparison was skipped, found in review).
mkdir -p "$rp/openspec/specs/foot"
printf '# foot\n\n## Purpose\nThe footer shown at the bottom of every page.\n\n## Requirements\n\n### Requirement: FOOT-1 Footer\nThe site SHALL show a footer.\n' > "$rp/openspec/specs/foot/spec.md"
git -C "$rp" add -A && git -C "$rp" commit -q -m "archive and a direct spec"
expect_exit 1 node "$SPECS" requirements -C "$rp" --base "$base" --result HEAD
grep -qx -- '- foot / FOOT-1 Footer: added without a change' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "an archive PR's direct main-spec edit not reported"; }
! grep -q '^- nav / ' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "a spec the archives rewrite compared as a direct edit"; }
git -C "$rp" reset -q --hard HEAD~1
pass "verify fails an archive whose pins went stale earlier in the same PR; requirements still compares the specs it does not archive"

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
OPENSPEC_STUB_DATE=2026-03-04 bash "$ARC" run -C "$rp" >/dev/null
git -C "$rp" add -A && git -C "$rp" commit -q -m archive
tarchive="$(git -C "$rp" rev-parse HEAD)"
# b-menu's pins are stale on this base (above); turn pins off to see the tasks alone.
node -e 'const f=process.argv[1],p=require(f);p.sdd={pins:false};require("fs").writeFileSync(f,JSON.stringify(p,null,2))' "$rp/package.json"
expect_exit 0 bash "$ARC" verify -C "$rp" --base "$tbase" --result HEAD
grep -qx -- '- note: a-menu: 1 unfinished task (1.2) in tasks.md (archived as merged)' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "open task not noted"; }
[ "$(tail -n 1 "$TMP_ROOT/out")" = 'archive-mechanical: success' ] || { cat "$TMP_ROOT/out"; fail "open task verdict"; }
[ "$(bash "$rp/scripts/sdd/sdd-verdict.sh" "$TMP_ROOT/out" | head -n 1)" = 'verdict=success' ] || fail "the note broke the verdict line"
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
(cd "$rp" && env -u AZURE_DEVOPS_EXT_PAT -u DB_PASS -u GIT_CONFIG_VALUE_0 -u GIT_CONFIG_COUNT -u GH_TOKEN -u GITHUB_TOKEN OPENSPEC_TELEMETRY=0 OPENSPEC_STUB_DATE=2026-03-04 node node_modules/@fission-ai/openspec/bin/openspec.js archive a-menu --yes)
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

# A PR whose base has no openspec/ sets the repository up, and may seed main specs with what
# the code already does; once openspec/ is on the base, a requirement added by hand fails.
rs="$(fresh_repo)"
sbase="$(git -C "$rs" rev-parse HEAD)"
bash "$INIT" --repo "$rs" --no-install >/dev/null
echo '{}' > "$rs/package-lock.json"
install_stub "$rs"
mkdir -p "$rs/openspec/specs/nav" && cp "$rp/openspec/specs/nav/spec.md" "$rs/openspec/specs/nav/spec.md"
git -C "$rs" add -A && git -C "$rs" commit -q -m setup
out="$(node "$rs/scripts/sdd/sdd-specs.mjs" requirements -C "$rs" --base "$sbase" --result HEAD)" || { echo "$out"; fail "a setup PR's seeded spec"; }
[ "$(printf '%s\n' "$out" | tail -n 1)" = 'requirements-through-change: success' ] || { echo "$out"; fail "a setup PR's seeded spec verdict"; }
seeded="$(git -C "$rs" rev-parse HEAD)"
printf '\n### Requirement: NAV-3 Logo\nThe site SHALL show a logo.\n' >> "$rs/openspec/specs/nav/spec.md"
git -C "$rs" commit -q -am logo
expect_exit 1 node "$rs/scripts/sdd/sdd-specs.mjs" requirements -C "$rs" --base "$seeded" --result HEAD
grep -qx -- '- nav / NAV-3 Logo: added without a change' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "a requirement added by hand after setup"; }
pass "requirements-through-change lets a setup PR seed main specs, and nothing after it"
