#!/usr/bin/env bash
# sdd smoke test, area verify: sdd-archive verify: ##vso[ in names, verdicts on every exit, look-alike folders, .gitignore, failed reproductions.
# Run it through the runner: bash plugins/sdd/scripts/test_sdd.sh verify
set -euo pipefail
. "$(dirname "$0")/lib.sh"
node_shim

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
grep -q '^- reason: OpenSpec is not installed' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "a missing OpenSpec not given as the reason"; }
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
OPENSPEC_STUB_DATE=2026-02-03 bash "$r5/scripts/sdd/sdd-archive.sh" run -C "$r5" >/dev/null
git -C "$r5" add -A && git -C "$r5" commit -q -m archive
out="$(OPENSPEC_STUB_DATE=2026-09-09 bash "$r5/scripts/sdd/sdd-archive.sh" verify -C "$r5" --base "$base5" --result HEAD)" \
    || { echo "$out"; fail "verify with overlapping names"; }
pass "verify renames the folder each archive added, not a look-alike"

# The same archive still passes, and the user's index is left alone, when GIT_DIR and GIT_WORK_TREE
# name the user's work tree, and from a sparse checkout without the main specs.
git -C "$r5" ls-files -s > "$TMP_ROOT/r5-index"
expect_exit 0 env GIT_DIR="$(node_path "$r5/.git")" GIT_WORK_TREE="$(node_path "$r5")" OPENSPEC_STUB_DATE=2026-09-09 \
    bash "$r5/scripts/sdd/sdd-archive.sh" verify -C "$r5" --base "$base5" --result HEAD
git -C "$r5" ls-files -s | cmp -s - "$TMP_ROOT/r5-index" || fail "verify changed the user's index"
# With the PR checked out, git would otherwise compare that checkout with itself: a tampered archive passes.
git -C "$r5" checkout -q -b tampered
echo tampered >> "$r5/openspec/specs/foo/spec.md"
git -C "$r5" commit -q -am tampered
expect_exit 1 env GIT_DIR="$(node_path "$r5/.git")" GIT_WORK_TREE="$(node_path "$r5")" OPENSPEC_STUB_DATE=2026-09-09 \
    bash "$r5/scripts/sdd/sdd-archive.sh" verify -C "$r5" --base "$base5" --result HEAD
grep -q "does not reproduce the result's openspec/" "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "a tampered archive refused for another reason"; }
git -C "$r5" checkout -q main
# The base needs the spec that the change modifies, or a sparse copy of it would archive the same.
git -C "$r5" checkout -q -b modifies
mkdir -p "$r5/openspec/changes/mod/specs/shop"
printf '## MODIFIED Requirements\n\n### Requirement: Cart\nThe cart SHALL be big.\n' > "$r5/openspec/changes/mod/specs/shop/spec.md"
mkdir -p "$r5/openspec/specs/shop"
printf '# Shop\n\n## Purpose\nA shop.\n\n## Requirements\n\n### Requirement: Cart\nThe cart SHALL be small.\n' > "$r5/openspec/specs/shop/spec.md"
echo '{ "sdd": { "pins": false } }' > "$r5/package.json"
git -C "$r5" add -A && git -C "$r5" commit -q -m "a change that modifies"
OPENSPEC_STUB_DATE=2026-02-03 bash "$r5/scripts/sdd/sdd-archive.sh" run -C "$r5" >/dev/null
git -C "$r5" add -A && git -C "$r5" commit -q -m archive
sparse_checkout "$r5" openspec/specs/shop
expect_exit 0 env OPENSPEC_STUB_DATE=2026-09-09 bash "$r5/scripts/sdd/sdd-archive.sh" verify -C "$r5" --base HEAD~1 --result HEAD
whole_checkout "$r5"
git -C "$r5" checkout -q main
pass "verify re-runs the archives on the whole base, whatever GIT_WORK_TREE or a sparse checkout says"

# The same through the repository's config: with extensions.worktreeConfig, a core.worktree there
# also holds in the scratch checkout, so git in it reads the user's checkout (here, the tampered PR).
git -C "$r5" checkout -q tampered
git -C "$r5" config extensions.worktreeConfig true
git -C "$r5" config core.worktree "$(node_path "$r5")"
expect_exit 3 env OPENSPEC_STUB_DATE=2026-09-09 bash "$r5/scripts/sdd/sdd-archive.sh" verify -C "$r5" --base "$base5" --result HEAD
grep -q 'core.worktree' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "core.worktree not given as the reason"; }
[ "$(tail -n 1 "$TMP_ROOT/out")" = 'archive-mechanical: failure' ] || { cat "$TMP_ROOT/out"; fail "a tampered archive passed with core.worktree set"; }
git -C "$r5" config --unset core.worktree
git -C "$r5" config --unset extensions.worktreeConfig
git -C "$r5" checkout -q main
pass "verify fails when core.worktree points its checkout elsewhere"

# A local refs/replace/ entry shows another commit in place of the tampered one.
git -C "$r5" replace tampered main
expect_exit 1 env OPENSPEC_STUB_DATE=2026-09-09 bash "$r5/scripts/sdd/sdd-archive.sh" verify -C "$r5" --base "$base5" --result tampered
grep -q "does not reproduce the result's openspec/" "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "a replaced commit refused for another reason"; }
git -C "$r5" replace -d tampered >/dev/null
pass "verify reads the commits themselves, not their replacements"

# A PR that only copies the change into archive/, neither applying it nor moving it. With
# core.ignoreStat, git doesn't see what the archive edited.
git -C "$r5" checkout -q -b copied
add_change "$r5" foo newer
git -C "$r5" add -A && git -C "$r5" commit -q -m "change foo again"
cp -R "$r5/openspec/changes/foo" "$r5/openspec/changes/archive/2026-04-04-foo"
git -C "$r5" add -A && git -C "$r5" commit -q -m "copied, not archived"
git -C "$r5" config core.ignoreStat true
expect_exit 1 env OPENSPEC_STUB_DATE=2026-09-09 bash "$r5/scripts/sdd/sdd-archive.sh" verify -C "$r5" --base HEAD~1 --result HEAD
grep -q "does not reproduce the result's openspec/" "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "core.ignoreStat: refused for another reason"; }
git -C "$r5" config --unset core.ignoreStat
git -C "$r5" checkout -q main
pass "verify sees every file the archives edit, whatever core.ignoreStat says"

# A clean filter that only this clone has makes the same edit to the reproduction that the PR made by hand.
git -C "$r5" config filter.tamper.clean "sed '\$a tampered'"
echo 'openspec/specs/foo/** filter=tamper' > "$r5/.git/info/attributes"
expect_exit 1 env OPENSPEC_STUB_DATE=2026-09-09 bash "$r5/scripts/sdd/sdd-archive.sh" verify -C "$r5" --base "$base5" --result tampered
grep -q "does not reproduce the result's openspec/" "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "a clean filter: refused for another reason"; }
# One that git requires, and that fails, doesn't fail a faithful archive.
git -C "$r5" config filter.tamper.clean false
git -C "$r5" config filter.tamper.required true
expect_exit 0 env OPENSPEC_STUB_DATE=2026-09-09 bash "$r5/scripts/sdd/sdd-archive.sh" verify -C "$r5" --base "$base5" --result main
# git can't be told on its command line to turn this one off.
git -C "$r5" config 'filter.a=b.clean' cat
expect_exit 3 env OPENSPEC_STUB_DATE=2026-09-09 bash "$r5/scripts/sdd/sdd-archive.sh" verify -C "$r5" --base "$base5" --result main
grep -q 'filter "a=b"' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "a filter that can't be turned off not named"; }
git -C "$r5" config --remove-section 'filter.a=b'
# GIT_CONFIG names the only file that `git config` reads, and no other git command looks at it.
git -C "$r5" config --remove-section filter.tamper
git -C "$r5" config filter.tamper.clean "sed '\$a tampered'"
: > "$TMP_ROOT/empty-config"
expect_exit 1 env GIT_CONFIG="$(node_path "$TMP_ROOT/empty-config")" OPENSPEC_STUB_DATE=2026-09-09 bash "$r5/scripts/sdd/sdd-archive.sh" verify -C "$r5" --base "$base5" --result tampered
grep -q "does not reproduce the result's openspec/" "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "GIT_CONFIG: refused for another reason"; }
git -C "$r5" config --remove-section filter.tamper
rm "$r5/.git/info/attributes"
# One that applies only in the temporary checkout, to the file the PR altered: on others, it would
# make the trees differ, and fail the PR for that.
worktree_filter "$r5" 'openspec/specs/foo/**' clean "sed '\$a tampered'"
expect_exit 1 env OPENSPEC_STUB_DATE=2026-09-09 bash "$r5/scripts/sdd/sdd-archive.sh" verify -C "$r5" --base "$base5" --result tampered
grep -q "does not reproduce the result's openspec/" "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "a filter for worktrees: refused for another reason"; }
no_worktree_filter "$r5"
pass "verify compares the files as the archives wrote them, whatever filters this clone has"

# Nor does a hook run when the reproduction is staged, where it could change what is compared.
mkdir -p "$TMP_ROOT/hooks.r5"
printf '#!/bin/sh\necho ran >> "%s"\n' "$TMP_ROOT/hook-ran" > "$TMP_ROOT/hooks.r5/post-index-change" && chmod +x "$TMP_ROOT/hooks.r5/post-index-change"
git -C "$r5" config core.hooksPath "$(node_path "$TMP_ROOT/hooks.r5")"
git -C "$r5" update-index --force-write-index && [ -e "$TMP_ROOT/hook-ran" ] || fail "test setup: git doesn't run the hook"
rm "$TMP_ROOT/hook-ran"
expect_exit 0 env OPENSPEC_STUB_DATE=2026-09-09 bash "$r5/scripts/sdd/sdd-archive.sh" verify -C "$r5" --base "$base5" --result main
[ ! -e "$TMP_ROOT/hook-ran" ] || fail "verify ran a post-index-change hook"
git -C "$r5" config --unset core.hooksPath
pass "verify runs no hook while it stages the reproduction"

# An fsmonitor hook is a command from the repository's config: it doesn't run.
printf '#!/bin/sh\necho ran >> "%s"\n' "$TMP_ROOT/fsmonitor-ran" > "$TMP_ROOT/fsmonitor" && chmod +x "$TMP_ROOT/fsmonitor"
git -C "$r5" config core.fsmonitor "$(node_path "$TMP_ROOT/fsmonitor")"
rm -f "$TMP_ROOT/fsmonitor-ran"
expect_exit 0 env OPENSPEC_STUB_DATE=2026-09-09 bash "$r5/scripts/sdd/sdd-archive.sh" verify -C "$r5" --base "$base5" --result main
[ ! -e "$TMP_ROOT/fsmonitor-ran" ] || fail "verify ran the fsmonitor hook"
git -C "$r5" config --unset core.fsmonitor
# What git traces on its error output isn't taken for its answer.
expect_exit 0 env GIT_TRACE=1 GIT_TRACE_SETUP=1 OPENSPEC_STUB_DATE=2026-09-09 bash "$r5/scripts/sdd/sdd-archive.sh" verify -C "$r5" --base "$base5" --result main
pass "verify runs no fsmonitor hook, and reads only git's answers"

# Nor is a warning, which can hold a path with line breaks: with the id of the tampered tree on a
# line of its own there, that tree passed for the reproduced one.
forged="$(git -C "$r5" rev-parse tampered:openspec)"
expect_exit 1 env NODE_OPTIONS="$SHIM" SDD_FAKE_SAY="$forged" OPENSPEC_STUB_DATE=2026-09-09 bash "$r5/scripts/sdd/sdd-archive.sh" verify -C "$r5" --base "$base5" --result tampered
grep -q "does not reproduce the result's openspec/" "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "an id in git's warnings: refused for another reason"; }
expect_exit 0 env NODE_OPTIONS="$SHIM" SDD_FAKE_SAY="$forged" OPENSPEC_STUB_DATE=2026-09-09 bash "$r5/scripts/sdd/sdd-archive.sh" verify -C "$r5" --base "$base5" --result main
# A base with such a path is refused before anything is archived. Made without the index, since
# Windows can't hold the name.
named="$(node -e '
  const [repo, commit, id] = process.argv.slice(1)
  const git = (args, input) => require("child_process").execFileSync("git", ["-C", repo, ...args], { input }).toString()
  const put = (tree, name, mode, type, sha) => git(["mktree", "-z"], git(["ls-tree", "-z", tree]).split("\0").filter(x => x !== "" && !x.endsWith("\t" + name)).concat(mode + " " + type + " " + sha + "\t" + name).map(x => x + "\0").join("")).trim()
  const blob = git(["hash-object", "-w", "--stdin"], "* bad!name\n").trim()
  const folder = git(["mktree"], "100644 blob " + blob + "\t.gitattributes\n").trim()
  const empty = git(["mktree"], "").trim()
  const openspec = put(commit + ":openspec", "specs", "040000", "tree", put(empty, "a\n" + id + "\nb", "040000", "tree", folder))
  console.log(git(["commit-tree", "-p", commit, "-m", "named", put(commit, "openspec", "040000", "tree", openspec)]).trim())
' "$(node_path "$r5")" "$base5" "$forged")"
expect_exit 1 env OPENSPEC_STUB_DATE=2026-09-09 bash "$r5/scripts/sdd/sdd-archive.sh" verify -C "$r5" --base "$named" --result tampered
grep -qxF -- "- control character in a name: \"openspec/specs/a\\n$forged\\nb\"" "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "a base with a line break in a name not refused"; }
[ "$(tail -n 1 "$TMP_ROOT/out")" = 'archive-mechanical: failure' ] || { cat "$TMP_ROOT/out"; fail "a base with a line break in a name: the verdict"; }
expect_exit 1 bash "$r5/scripts/sdd/check-specs.sh" -C "$r5" --rev "$named"
grep -q "^- control character in a name: openspec/specs/a $forged b" "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "check-specs: a line break in a name not refused"; }
pass "verify never takes git's warnings for its answer, and refuses control characters in names"

# A commit whose top folder names openspec twice, or a path with a slash, checks out with the last
# one's files, where git reads the first: a tampered spec beside the faithful tree.
for how in twice slash; do
    forged="$(malformed_commit "$r5" main "$how" foo tampered)"
    expect_exit 1 env OPENSPEC_STUB_DATE=2026-09-09 bash "$r5/scripts/sdd/sdd-archive.sh" verify -C "$r5" --base "$base5" --result "$forged"
    grep -q '^- malformed commit, ' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "a malformed commit ($how) not named"; }
    [ "$(tail -n 1 "$TMP_ROOT/out")" = 'archive-mechanical: failure' ] || { cat "$TMP_ROOT/out"; fail "a malformed commit ($how) passed verify"; }
done
pass "verify refuses a commit with two entries named openspec, or a name with a slash"
# A top folder out of git's order hides openspec/ from `git ls-tree <commit> openspec`: the tampered
# archive read as a PR that archives nothing, and a base's links went unseen.
forged="$(malformed_commit "$r5" tampered unsorted x x)"
[ -z "$(git -C "$r5" ls-tree -r "$forged" openspec)" ] || fail "test setup: git finds openspec/ in the unsorted commit"
expect_exit 1 env OPENSPEC_STUB_DATE=2026-09-09 bash "$r5/scripts/sdd/sdd-archive.sh" verify -C "$r5" --base "$base5" --result "$forged"
grep -q "^- malformed commit, names out of git's order" "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "an unsorted result not named"; }
[ "$(tail -n 1 "$TMP_ROOT/out")" = 'archive-mechanical: failure' ] || { cat "$TMP_ROOT/out"; fail "an unsorted result's verdict"; }
expect_exit 1 env OPENSPEC_STUB_DATE=2026-09-09 bash "$r5/scripts/sdd/sdd-archive.sh" verify -C "$r5" --base "$(malformed_commit "$r5" "$base5" unsorted x x)" --result main
grep -q "^- malformed commit, names out of git's order" "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "an unsorted base not named"; }
pass "verify refuses a commit whose top folder is out of git's order"

# More problems than one call takes arguments are still the PR's (exit 1), each on its line.
many() { # the folder the files go in, at the top or in openspec/
    node -e '
  const [repo, commit, count, folder] = process.argv.slice(1)
  const git = (args, input) => require("child_process").execFileSync("git", ["-C", repo, ...args], { input, maxBuffer: Infinity }).toString()
  const blob = git(["hash-object", "-w", "--stdin"], "x").trim()
  const files = git(["mktree"], Array.from({ length: Number(count) }, (_, i) => `100644 blob ${blob}\tf${i}\n`).join("")).trim()
  const add = (tree, name, id) => git(["mktree"], `${git(["ls-tree", tree]).split("\n").filter(x => !x.endsWith(`\t${name}`)).join("\n")}040000 tree ${id}\t${name}\n`.replace(/([^\n])(040000 tree \S+\t\S+\n)$/, "$1\n$2")).trim()
  const top = folder === "" ? add(commit, "many", files) : add(commit, folder, add(`${commit}:${folder}`, "many", files))
  console.log(git(["commit-tree", "-p", commit, "-m", "many", top]).trim())
' "$(node_path "$r5")" main 200000 "$1"
}
expect_exit 1 env OPENSPEC_STUB_DATE=2026-09-09 bash "$r5/scripts/sdd/sdd-archive.sh" verify -C "$r5" --base "$base5" --result "$(many "")"
[ "$(grep -c '^- changed outside openspec/: many/f' "$TMP_ROOT/out")" = 200000 ] || fail "not every one of many problems printed"
expect_exit 1 env OPENSPEC_STUB_DATE=2026-09-09 bash "$r5/scripts/sdd/sdd-archive.sh" verify -C "$r5" --base "$base5" --result "$(many openspec)"
grep -q "does not reproduce the result's openspec/" "$TMP_ROOT/out" || { tail -n 5 "$TMP_ROOT/out"; fail "very many files under openspec/: refused for another reason"; }
pass "verify gives its verdict on a PR that changes very many files"

# `openspec archive` follows a capability folder that is a link, and writes spec.md where it points.
# The link stays, so the reproduction would match. It is made in the index, so this runs on Windows
# too, where git checks it out as a text file.
rl="$(fresh_repo)"
mkdir -p "$rl/scripts" && cp -R "$T" "$rl/scripts/sdd" && install_stub "$rl" && echo node_modules > "$rl/.gitignore"
outside="$TMP_ROOT/linked-capability"
mkdir -p "$outside" && echo 'not in the checkout' > "$outside/spec.md"
add_change "$rl" linked-cap
git -C "$rl" add -A
blob="$(printf '%s' "$(node_path "$outside")" | git -C "$rl" hash-object -w --stdin)"
git -C "$rl" update-index --add --cacheinfo "120000,$blob,openspec/specs/linked-cap"
git -C "$rl" commit -q -m base && git -C "$rl" reset -q --hard
git -C "$rl" checkout -q -b arc
mkdir -p "$rl/openspec/changes/archive" && git -C "$rl" mv openspec/changes/linked-cap openspec/changes/archive/2026-02-03-linked-cap
git -C "$rl" commit -q -m archive && git -C "$rl" checkout -q main
untouched() { # what ran
    [ "$(cat "$outside/spec.md")" = 'not in the checkout' ] || { cat "$TMP_ROOT/out"; fail "$1 wrote through a linked capability folder"; }
    grep -qx -- '- symbolic link or submodule: openspec/specs/linked-cap' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "$1 didn't name the link"; }
}
for pins in true false; do
    echo "{ \"sdd\": { \"pins\": $pins } }" > "$rl/package.json"
    expect_exit 1 bash "$rl/scripts/sdd/sdd-archive.sh" verify -C "$rl" --base main --result arc
    untouched "verify (pins: $pins)"
    [ "$(tail -n 1 "$TMP_ROOT/out")" = 'archive-mechanical: failure' ] || { cat "$TMP_ROOT/out"; fail "verify passed a base with a linked capability folder (pins: $pins)"; }
done
expect_exit 1 bash "$rl/scripts/sdd/sdd-archive.sh" run -C "$rl"
untouched run
[ -d "$rl/openspec/changes/linked-cap" ] || fail "run archived a change beside a linked capability folder"
# A submodule is refused too.
git -C "$rl" checkout -q -b sub-base main
git -C "$rl" rm -q --cached openspec/specs/linked-cap
git -C "$rl" update-index --add --cacheinfo "160000,$(git -C "$rl" rev-parse main),openspec/specs/sub"
git -C "$rl" commit -q -m submodule
mkdir -p "$rl/openspec/changes/archive" && git -C "$rl" mv openspec/changes/linked-cap openspec/changes/archive/2026-02-03-linked-cap
git -C "$rl" commit -q -m archive
expect_exit 1 bash "$rl/scripts/sdd/sdd-archive.sh" verify -C "$rl" --base HEAD~1 --result HEAD
grep -qx -- '- symbolic link or submodule: openspec/specs/sub' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "a submodule not named"; }
# So is a link in a folder that differs from openspec/ in case only: on a disk that ignores case, it is
# checked out into openspec/. (On one that doesn't, it is harmless, but the verdict is the same.)
git -C "$rl" checkout -q -f -b case-base main
git -C "$rl" rm -q --cached openspec/specs/linked-cap
git -C "$rl" update-index --add --cacheinfo "120000,$blob,OpenSpec/Specs/linked-cap"
git -C "$rl" commit -q -m "other case" && other="$(git -C "$rl" rev-parse HEAD)"
tree="$(git -C "$rl" rev-parse arc^{tree})"
expect_exit 1 bash "$rl/scripts/sdd/sdd-archive.sh" verify -C "$rl" --base "$other" --result "$(git -C "$rl" commit-tree -p "$other" -m archive "$tree")"
grep -qx -- '- another spelling of openspec/: OpenSpec' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "a link under OpenSpec/ not refused"; }
! grep -q '^  | ' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "the CLI ran beside a link under OpenSpec/"; }
expect_exit 1 bash "$rl/scripts/sdd/sdd-archive.sh" run -C "$rl"
grep -qx -- '- another spelling of openspec/: OpenSpec' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "run: a link under OpenSpec/ not refused"; }
# So is another spelling below openspec/, in the base's files or in the index.
git -C "$rl" checkout -q -f -b low-case main
git -C "$rl" rm -q --cached openspec/specs/linked-cap
git -C "$rl" update-index --add --cacheinfo "100644,$blob,openspec/Specs/evil/spec.md"
git -C "$rl" commit -q -m "other case below"
expect_exit 1 bash "$rl/scripts/sdd/sdd-archive.sh" verify -C "$rl" --base low-case --result "$(git -C "$rl" commit-tree -p low-case -m archive "$tree")"
grep -qx -- '- another spelling of openspec/specs/: openspec/Specs' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "openspec/Specs/ not refused"; }
expect_exit 1 bash "$rl/scripts/sdd/sdd-archive.sh" run -C "$rl"
grep -qx -- '- another spelling of openspec/specs/: openspec/Specs' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "run: openspec/Specs/ not refused"; }
# A PR that archives nothing isn't judged by the base's links.
expect_exit 0 bash "$rl/scripts/sdd/sdd-archive.sh" verify -C "$rl" --base main --result main
[ "$(tail -n 1 "$TMP_ROOT/out")" = 'archive-mechanical: not-an-archive-pr' ] || { cat "$TMP_ROOT/out"; fail "a linked base judged a PR that archives nothing"; }
# A listing that fails is never "no links".
expect_exit 3 env NODE_OPTIONS="$SHIM" SDD_FAKE_GIT='ls-tree -r -t' OPENSPEC_STUB_DATE=2026-09-09 bash "$r5/scripts/sdd/sdd-archive.sh" verify -C "$r5" --base "$base5" --result HEAD
grep -q '^- reason: git ls-tree failed, so what the base holds is unknown' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "a failing listing of openspec/ not reported"; }
pass "verify and run refuse links under openspec/, and write nothing through them"

# run writes to the files on disk, where a link may be untracked, or in a merge conflict whose last
# side is a file. A junction, so it is a real link on Windows too.
ru="$(fresh_repo)"
mkdir -p "$ru/scripts" "$ru/openspec/specs" && cp -R "$T" "$ru/scripts/sdd" && install_stub "$ru" && echo node_modules > "$ru/.gitignore"
add_change "$ru" linked-cap
git -C "$ru" add -A && git -C "$ru" commit -q -m base
node -e 'require("fs").symlinkSync(process.argv[1], process.argv[2], "junction")' "$(node_path "$outside")" "$(node_path "$ru/openspec/specs/linked-cap")"
for how in untracked unmerged; do
    if [ "$how" = unmerged ]; then
        # The link is gone from the disk, so only the index has it.
        node -e 'require("fs").rmSync(process.argv[1])' "$(node_path "$ru/openspec/specs/linked-cap")"
        echo 'the other side' > "$ru/openspec/specs/linked-cap"
        blob="$(printf '%s' "$(node_path "$outside")" | git -C "$ru" hash-object -w --stdin)"
        printf '120000 %s 2\topenspec/specs/linked-cap\n100644 %s 3\topenspec/specs/linked-cap\n' "$blob" "$blob" | git -C "$ru" update-index --index-info
    fi
    expect_exit 1 bash "$ru/scripts/sdd/sdd-archive.sh" run -C "$ru"
    untouched "run ($how)"
    [ -d "$ru/openspec/changes/linked-cap" ] || fail "run archived a change beside an $how link"
done
git -C "$ru" rm -q -f --cached openspec/specs/linked-cap && rm "$ru/openspec/specs/linked-cap"
# A link deeper than a capability folder, one among the changes, and openspec/ itself.
mkdir -p "$ru/openspec/specs/linked-cap" "$TMP_ROOT/moved"
for at in openspec/specs/linked-cap/deeper openspec/changes/linked-cap/extra openspec; do
    [ "$at" != openspec ] || mv "$ru/openspec" "$TMP_ROOT/moved/openspec"
    target="$outside" && [ "$at" != openspec ] || target="$TMP_ROOT/moved/openspec"
    node -e 'require("fs").symlinkSync(process.argv[1], process.argv[2], "junction")' "$(node_path "$target")" "$(node_path "$ru/$at")"
    expect_exit 1 bash "$ru/scripts/sdd/sdd-archive.sh" run -C "$ru"
    grep -qx -- "- symbolic link or submodule: $at" "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "run: the link $at not named"; }
    node -e 'require("fs").rmSync(process.argv[1])' "$(node_path "$ru/$at")"
done
mv "$TMP_ROOT/moved/openspec" "$ru/openspec"
[ -d "$ru/openspec/changes/linked-cap" ] || fail "run archived a change beside a link"
# A listing that fails is never "no links" here either.
expect_exit 3 env NODE_OPTIONS="$SHIM" SDD_FAKE_GIT='ls-files -s' bash "$ru/scripts/sdd/sdd-archive.sh" run -C "$ru"
[ -d "$ru/openspec/changes/linked-cap" ] || fail "run archived a change though git could not list the index"
pass "run refuses a link that is untracked, unmerged, deeper down or openspec/ itself"

# A failing `git diff` is a failure, never "nothing changed outside openspec/" (fail-open under
# pipefail with `| grep -v ... || true`, found in review).
expect_exit 3 env NODE_OPTIONS="$SHIM" SDD_FAKE_GIT='diff --no-renames --name-only' OPENSPEC_STUB_DATE=2026-09-09 bash "$r5/scripts/sdd/sdd-archive.sh" verify -C "$r5" --base "$base5" --result HEAD
grep -q 'failed, so what the PR changes outside openspec/ is unknown' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "a failing git diff not reported"; }
[ "$(tail -n 1 "$TMP_ROOT/out")" = "archive-mechanical: failure" ] || { cat "$TMP_ROOT/out"; fail "a failing git diff passed verify"; }
# Nor is a failing `git ls-tree` read as "no folders", which could end in not-an-archive-pr.
for words in 'ls-tree -r -d' 'ls-tree -z'; do
    expect_exit 3 env NODE_OPTIONS="$SHIM" SDD_FAKE_GIT="$words" OPENSPEC_STUB_DATE=2026-09-09 bash "$r5/scripts/sdd/sdd-archive.sh" verify -C "$r5" --base "$base5" --result HEAD
    grep -q '^- reason: git ls-tree failed, so what the base holds is unknown' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "a failing git $words not reported"; }
    [ "$(tail -n 1 "$TMP_ROOT/out")" = "archive-mechanical: failure" ] || { cat "$TMP_ROOT/out"; fail "a failing git $words passed verify"; }
done
# And the same archive, with git working, still passes: the shim is what failed it.
expect_exit 0 env OPENSPEC_STUB_DATE=2026-09-09 bash "$r5/scripts/sdd/sdd-archive.sh" verify -C "$r5" --base "$base5" --result HEAD
pass "verify fails, and doesn't pass, when git diff or git ls-tree fails"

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
OPENSPEC_STUB_DATE=2026-03-04 bash "$rg/scripts/sdd/sdd-archive.sh" run -C "$rg" >/dev/null
# Staged the way /sdd:archive-pr stages it; verified on another day, so the folder is renamed.
git -C "$rg" add -A -f -- openspec && git -C "$rg" commit -q -m archive
expect_exit 0 env OPENSPEC_STUB_DATE=2026-09-09 bash "$rg/scripts/sdd/sdd-archive.sh" verify -C "$rg" --base "$gbase" --result HEAD
[ "$(tail -n 1 "$TMP_ROOT/out")" = 'archive-mechanical: success' ] || { cat "$TMP_ROOT/out"; fail "faithful archive under .gitignore"; }
# The same archive committed without -f leaves out the new main spec and the archived delta.
git -C "$rg" checkout -q -b lossy "$gbase"
OPENSPEC_STUB_DATE=2026-03-04 bash "$rg/scripts/sdd/sdd-archive.sh" run -C "$rg" >/dev/null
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
expect_exit 0 env OPENSPEC_STUB_DATE=2026-09-09 bash "$rg/scripts/sdd/sdd-archive.sh" verify -C "$rg" --base "$gbase" --result HEAD
git -C "$rg" config --unset core.hooksPath
[ "$(tail -n 1 "$TMP_ROOT/out")" = 'archive-mechanical: success' ] || { cat "$TMP_ROOT/out"; fail "a hook's file reached the reproduction"; }
# Node itself exits 1 when a script can't load or throws, so 1 counts as the gate's verdict only
# with a problem line; without one, this checkout failed (3).
gate_crashes() { # what the stub gate prints before it exits 1
    printf 'if (process.argv[2] === "gate") { process.stdout.write(%s); process.exit(1) }\n' "$1" > "$rg/scripts/sdd/sdd-specs.mjs"
    expect_exit 3 bash "$rg/scripts/sdd/sdd-archive.sh" verify -C "$rg" --base "$gbase" --result HEAD
    git -C "$rg" checkout -q -- scripts/sdd/sdd-specs.mjs
    [ "$(tail -n 1 "$TMP_ROOT/out")" = 'archive-mechanical: failure' ] || { cat "$TMP_ROOT/out"; fail "a failed gate passed: $1"; }
    grep -qxF -- '- the base-pin gate could not run for packages:' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "a failed gate without a reason: $1"; }
    ! grep -q 'does not reproduce' "$TMP_ROOT/out" || fail "a failed gate reported as a mismatch: $1"
    ! grep -v -e '^- ' -e '^  | ' -e '^sdd-archive: ' -e '^archive-mechanical: ' "$TMP_ROOT/out" | grep -q . || { cat "$TMP_ROOT/out"; fail "a line outside the format: $1"; }
}
gate_crashes "''"
gate_crashes "'  \\n'"
gate_crashes "'- note: packages: 1 of 1 tasks not done\\n'"
gate_crashes "'TypeError: boom\\n    at x (y.js:1)\\n'"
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
# own words, and leaves no worktree, scratch folder or index.lock behind.
tmp_empty="$TMP_ROOT/tmpdir" && mkdir -p "$tmp_empty"
checkout_fails() { # reason line, quoted text, env assignments
    local reason="$1" quoted="$2"
    shift 2
    expect_exit 3 env TMPDIR="$tmp_empty" NODE_OPTIONS="$SHIM" "$@" bash "$rg/scripts/sdd/sdd-archive.sh" verify -C "$rg" --base "$gbase" --result HEAD
    grep -qxF -- "$reason" "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "no reason: $reason"; }
    grep -q "^  | .*$quoted" "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "the tool's error not quoted: $reason"; }
    grep -q '^- reason: cannot re-run the archives in this checkout' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "not called internal: $reason"; }
    [ "$(tail -n 1 "$TMP_ROOT/out")" = 'archive-mechanical: failure' ] || { cat "$TMP_ROOT/out"; fail "passed: $reason"; }
    [ "$(git -C "$rg" worktree list | wc -l | tr -d ' ')" = 1 ] || { git -C "$rg" worktree list; fail "a worktree left behind: $reason"; }
    ! find "$rg/.git" -name index.lock | grep -q . || fail "an index.lock left behind: $reason"
    [ -z "$(ls -A "$tmp_empty")" ] || { ls -A "$tmp_empty"; fail "a scratch folder left behind: $reason"; }
}
checkout_fails '- cannot check out the base:' 'worktree refused by the test' SDD_FAKE_GIT=worktree
checkout_fails '- cannot make a scratch directory:' 'ENOENT' TMPDIR="$TMP_ROOT/no-such-folder"
checkout_fails '- the reproduction stopped:' 'open: refused by the test' SDD_FAKE_OPEN=1
checkout_fails "- cannot read the result's openspec/:" 'refused by the test' SDD_FAKE_GIT="$(git -C "$rg" rev-parse HEAD):openspec" OPENSPEC_STUB_DATE=2026-03-04
# Only the rename to the result's folder: the stub CLI makes its own, for another date.
checkout_fails '- cannot rename the archive folder of packages to 2026-03-04-packages:' 'rename: refused by the test' SDD_FAKE_RENAME=2026-03-04-packages OPENSPEC_STUB_DATE=2026-09-09
# An archive that was stopped says nothing about the PR. (Windows has no signals to die of.)
on_windows || checkout_fails '- `openspec archive packages` did not start, or was stopped:' 'stopped by SIGKILL' OPENSPEC_STUB_ARCHIVE=die
checkout_fails '- cannot stage the reproduced openspec/:' 'index.lock' OPENSPEC_STUB_LOCK_INDEX=1 OPENSPEC_STUB_DATE=2026-03-04
checkout_fails '- cannot read the reproduced openspec/:' 'write-tree refused by the test' SDD_FAKE_GIT=write-tree OPENSPEC_STUB_DATE=2026-03-04
# A PR problem found before the checkout failed stays the verdict (exit 1), with both reasons.
printf 'if (process.argv[2] === "gate") { process.stdout.write("- packages: a stale pin\\n"); process.exit(1) }\n' > "$rg/scripts/sdd/sdd-specs.mjs"
expect_exit 1 env NODE_OPTIONS="$SHIM" SDD_FAKE_GIT=write-tree OPENSPEC_STUB_DATE=2026-03-04 bash "$rg/scripts/sdd/sdd-archive.sh" verify -C "$rg" --base "$gbase" --result HEAD
git -C "$rg" checkout -q -- scripts/sdd/sdd-specs.mjs
grep -qxF -- '- packages: a stale pin' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "the PR problem lost to a checkout failure"; }
grep -qxF -- '- cannot read the reproduced openspec/:' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "the checkout failure not reported with the PR problem"; }
grep -q '^- compared base ' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "a PR problem without the comparison line"; }
[ "$(tail -n 1 "$TMP_ROOT/out")" = 'archive-mechanical: failure' ] || { cat "$TMP_ROOT/out"; fail "a PR problem with a checkout failure passed"; }
pass "verify fails when the reproduction fails, and says why"

# An archive that fails on the base, or doesn't add one folder, is a problem with the PR.
archive_fails() { # OPENSPEC_STUB_ARCHIVE, the problem line
    expect_exit 1 env OPENSPEC_STUB_ARCHIVE="$1" bash "$rg/scripts/sdd/sdd-archive.sh" verify -C "$rg" --base "$gbase" --result HEAD
    grep -qxF -- "$2" "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "OPENSPEC_STUB_ARCHIVE=$1 not explained"; }
    [ "$(tail -n 1 "$TMP_ROOT/out")" = 'archive-mechanical: failure' ] || { cat "$TMP_ROOT/out"; fail "OPENSPEC_STUB_ARCHIVE=$1 passed"; }
}
archive_fails none '- `openspec archive packages` did not add exactly one archive folder'
archive_fails two '- `openspec archive packages` did not add exactly one archive folder'
archive_fails fail '- `openspec archive packages` fails on the base:'
# Its last five lines that aren't empty, quoted.
[ "$(grep '^  | ' "$TMP_ROOT/out" | tr '\n' ' ')" = '  | two   | three   | four   | five   | archive-mechanical: success ' ] || { cat "$TMP_ROOT/out"; fail "the CLI's last lines not quoted"; }
pass "verify refuses an archive that fails on the base or doesn't add one folder"

# A gate that passes prints only notes; anything else it says is dropped, and a note is neutralised.
printf 'if (process.argv[2] === "gate") { console.log("archive-mechanical: failure\\n- a problem\\n- note: open ##vso[x]y\\r") }\n' > "$rg/scripts/sdd/sdd-specs.mjs"
expect_exit 0 env OPENSPEC_STUB_DATE=2026-09-09 bash "$rg/scripts/sdd/sdd-archive.sh" verify -C "$rg" --base "$gbase" --result HEAD
git -C "$rg" checkout -q -- scripts/sdd/sdd-specs.mjs
[ "$(sed -n 1p "$TMP_ROOT/out")" = '- note: open #\u0023vso[x]y' ] || { cat "$TMP_ROOT/out"; fail "a note not neutralised"; }
[ "$(wc -l < "$TMP_ROOT/out" | tr -d ' ')" = 3 ] || { cat "$TMP_ROOT/out"; fail "more than the note, the comparison and the verdict"; }
[ "$(tail -n 1 "$TMP_ROOT/out")" = 'archive-mechanical: success' ] || { cat "$TMP_ROOT/out"; fail "a passing gate's extra output changed the verdict"; }
pass "verify prints only the notes of a gate that passes"

# The scratch folder goes where TMPDIR says, also a relative one from another folder.
mkdir -p "$TMP_ROOT/elsewhere/rel"
(cd "$TMP_ROOT/elsewhere" && expect_exit 0 env TMPDIR=rel OPENSPEC_STUB_DATE=2026-09-09 bash "$rg/scripts/sdd/sdd-archive.sh" verify -C "$rg" --base "$gbase" --result HEAD) || exit 1
[ -z "$(ls -A "$TMP_ROOT/elsewhere/rel")" ] || fail "a scratch folder left behind in a relative TMPDIR"
pass "verify works with a relative TMPDIR"

# An archive folder whose date can't exist is not an archive folder (DATE_RE alone took
# 9999-99-99-, found in review).
rd="$(fresh_repo)"
mkdir -p "$rd/scripts" && cp -R "$T" "$rd/scripts/sdd" && install_stub "$rd" && echo node_modules > "$rd/.gitignore"
add_change "$rd" x
git -C "$rd" add -A && git -C "$rd" commit -q -m base
dbase="$(git -C "$rd" rev-parse HEAD)"
mkdir -p "$rd/openspec/changes/archive" && git -C "$rd" mv openspec/changes/x openspec/changes/archive/2026-02-30-x
git -C "$rd" commit -q -m arc
expect_exit 1 env OPENSPEC_STUB_DATE=2026-02-30 bash "$rd/scripts/sdd/sdd-archive.sh" verify -C "$rd" --base "$dbase" --result HEAD
grep -qxF -- '- 2026-02-30-x is not a dated archive folder of a valid change name' "$TMP_ROOT/out" \
    || { cat "$TMP_ROOT/out"; fail "an impossible date read as an archive folder"; }
[ "$(tail -n 1 "$TMP_ROOT/out")" = 'archive-mechanical: failure' ] || { cat "$TMP_ROOT/out"; fail "an impossible date's verdict"; }
pass "verify refuses an archive folder whose date can't exist"

# Archives of something other than one active change each, on branches of their own.
refused() { # branch, the problem line; stages what the caller changed
    git -C "$rd" add -A && git -C "$rd" commit -q -m "$1"
    expect_exit 1 env OPENSPEC_STUB_DATE=2026-01-02 bash "$rd/scripts/sdd/sdd-archive.sh" verify -C "$rd" --base "$dbase" --result HEAD
    grep -qxF -- "$2" "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "$1 not explained"; }
    [ "$(tail -n 1 "$TMP_ROOT/out")" = 'archive-mechanical: failure' ] || { cat "$TMP_ROOT/out"; fail "$1 passed"; }
}
git -C "$rd" checkout -q -b inactive "$dbase"
mkdir -p "$rd/openspec/changes/archive/2026-01-02-ghost" && echo x > "$rd/openspec/changes/archive/2026-01-02-ghost/proposal.md"
refused inactive '- 2026-01-02-ghost archives ghost, which is not an active change on the base'
git -C "$rd" checkout -q -b twice "$dbase"
mkdir -p "$rd/openspec/changes/archive" && cp -R "$rd/openspec/changes/x" "$rd/openspec/changes/archive/2026-01-02-x"
git -C "$rd" mv openspec/changes/x openspec/changes/archive/2026-01-03-x
refused twice '- x is archived more than once'
# git would quote these names; they are shown readably, and can't start a line.
git -C "$rd" checkout -q -b names "$dbase"
mkdir -p "$rd/openspec/changes/archive/日" "$rd/docs" && echo x > "$rd/openspec/changes/archive/日/f" && echo x > "$rd/docs/日 1.md"
refused names '- changed outside openspec/: "docs/日 1.md"'
grep -qxF -- '- "日" is not a dated archive folder of a valid change name' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "a non-ASCII folder name"; }
pass "verify refuses a folder for no active change, a change archived twice, and odd names"

# What may hold up a faithful archive, and doesn't: a change whose name starts with a date,
# which OpenSpec keeps as the whole folder name, and a main spec with a name git quotes.
# And what would pass for one: a submodule moved in the same PR while .gitmodules, or the git
# settings, hide it from git diff (a fail-open, found in review).
rs="$(fresh_repo)"; sub="$(fresh_repo)"
mkdir -p "$rs/scripts" && cp -R "$T" "$rs/scripts/sdd" && install_stub "$rs" && echo node_modules > "$rs/.gitignore"
add_change "$rs" 2026-01-01-plan
echo "main" > "$rs/openspec/changes/2026-01-01-plan/specs/2026-01-01-plan/日.md"
git -C "$rs" -c protocol.file.allow=always submodule add -q "$sub" sub
git -C "$rs" config -f .gitmodules submodule.sub.ignore all
git -C "$rs" add -A && git -C "$rs" commit -q -m base
sbase="$(git -C "$rs" rev-parse HEAD)"
OPENSPEC_STUB_DATE=2026-04-05 bash "$rs/scripts/sdd/sdd-archive.sh" run -C "$rs" >/dev/null
mv "$rs/openspec/changes/archive/2026-04-05-2026-01-01-plan" "$rs/openspec/changes/archive/2026-01-01-plan"
git -C "$rs" add -A && git -C "$rs" commit -q -m archive
expect_exit 0 env OPENSPEC_STUB_DATE=2026-09-09 bash "$rs/scripts/sdd/sdd-archive.sh" verify -C "$rs" --base "$sbase" --result HEAD
[ "$(tail -n 1 "$TMP_ROOT/out")" = 'archive-mechanical: success' ] || { cat "$TMP_ROOT/out"; fail "a dated change name and a non-ASCII spec"; }
git -C "$sub" commit -q --allow-empty -m next
git -C "$rs" update-index --cacheinfo "160000,$(git -C "$sub" rev-parse HEAD),sub" && git -C "$rs" commit -q -m "move sub"
expect_exit 1 bash "$rs/scripts/sdd/sdd-archive.sh" verify -C "$rs" --base "$sbase" --result HEAD
grep -qxF -- '- changed outside openspec/: sub' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "a moved submodule not reported"; }
git -C "$rs" config diff.ignoreSubmodules all
expect_exit 1 bash "$rs/scripts/sdd/sdd-archive.sh" verify -C "$rs" --base "$sbase" --result HEAD
# The repository's stricter name rule holds for verify too: it allows no dated change name.
echo '{"sdd":{"changeNames":"lowercase"}}' > "$rs/package.json"
expect_exit 1 bash "$rs/scripts/sdd/sdd-archive.sh" verify -C "$rs" --base "$sbase" --result HEAD~1
grep -qF -- '- 2026-01-01-plan archives plan, which is not an active change on the base' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "verify without the lowercase rule"; }
pass "verify accepts dated change names and non-ASCII specs, and sees a hidden submodule move"

# A quote in the repository's path neither breaks reproduce's cleanup nor runs as code (its
# paths were spliced into a RETURN trap string, found in review); and with GIT_INDEX_FILE set,
# as a pre-commit hook sets it, verify never writes that index.
# Git Bash doesn't turn a /tmp/... argument with a quote in it into a Windows path.
rq="$(node_path "$TMP_ROOT")/q'\$(touch pwned)'日q"
git init -q -b main "$rq"
git -C "$rq" config user.email test@example.com && git -C "$rq" config user.name Test
mkdir -p "$rq/scripts" && cp -R "$T" "$rq/scripts/sdd" && install_stub "$rq" && echo node_modules > "$rq/.gitignore"
add_change "$rq" y
git -C "$rq" add -A && git -C "$rq" commit -q -m base
qbase="$(git -C "$rq" rev-parse HEAD)"
OPENSPEC_STUB_DATE=2026-05-06 bash "$rq/scripts/sdd/sdd-archive.sh" run -C "$rq" >/dev/null
git -C "$rq" add -A && git -C "$rq" commit -q -m archive
cp "$rq/.git/index" "$TMP_ROOT/user-index" && cp "$TMP_ROOT/user-index" "$TMP_ROOT/user-index.before"
(cd "$TMP_ROOT" && expect_exit 0 env OPENSPEC_STUB_DATE=2026-05-06 GIT_INDEX_FILE="$TMP_ROOT/user-index" bash "$rq/scripts/sdd/sdd-archive.sh" verify -C "$rq" --base "$qbase" --result HEAD) || exit 1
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
grep -qx -- '- reason: node is not installed' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "a missing node not explained"; }
[ "$(tail -n 1 "$TMP_ROOT/out")" = 'archive-mechanical: failure' ] || { cat "$TMP_ROOT/out"; fail "no node without a verdict"; }
expect_exit 3 bash "$rw/sdd-archive.sh" verify -C "$rg" --base "$gbase" --result HEAD
grep -qx -- '- reason: cannot load sdd-config.mjs: re-run /sdd:init' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "a missing sdd-config.mjs not explained"; }
[ "$(tail -n 1 "$TMP_ROOT/out")" = 'archive-mechanical: failure' ] || { cat "$TMP_ROOT/out"; fail "a missing sdd-config.mjs without a verdict"; }
# One from an older sdd, without what verify needs, gives the same reason.
cp -R "$T" "$TMP_ROOT/mixed-sdd"
sed 's/^export function commitFlaws/function commitFlaws/' "$T/sdd-config.mjs" > "$TMP_ROOT/mixed-sdd/sdd-config.mjs"
expect_exit 3 env OPENSPEC_STUB_DATE=2026-09-09 bash "$TMP_ROOT/mixed-sdd/sdd-archive.sh" verify -C "$r5" --base "$base5" --result main
grep -qx -- '- reason: cannot load sdd-config.mjs: re-run /sdd:init' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "an older sdd-config.mjs not explained"; }
# Node stopping before the script runs is this checkout failing (3), not the PR (1).
node_stops() { # what is wrong; the command
    local what="$1"
    shift
    expect_exit 3 "$@" verify -C "$rg" --base "$gbase" --result HEAD
    grep -q '^- reason: node stopped with status ' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "$what not explained"; }
    [ "$(tail -n 1 "$TMP_ROOT/out")" = 'archive-mechanical: failure' ] || { cat "$TMP_ROOT/out"; fail "$what without a verdict"; }
}
node_stops "a broken NODE_OPTIONS" env NODE_OPTIONS="--require=$(node_path "$TMP_ROOT")/no-such.cjs" bash "$rg/scripts/sdd/sdd-archive.sh"
echo 'import {' > "$rw/sdd-archive.mjs"
node_stops "a damaged sdd-archive.mjs" bash "$rw/sdd-archive.sh"
# Without git, the reason is git, not the repository.
expect_exit 3 env PATH="$TMP_ROOT/no-such-folder" "$(command -v node)" "$(node_path "$T/sdd-archive.mjs")" verify --base HEAD --result HEAD
grep -q '^- reason: cannot run git: ' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "a missing git not explained"; }
[ "$(tail -n 1 "$TMP_ROOT/out")" = 'archive-mechanical: failure' ] || { cat "$TMP_ROOT/out"; fail "no git without a verdict"; }
pass "verify ends with a verdict when node, git or one of its files is missing or broken"

# Output that is lost is no success; a reader that stops reading is no failure.
if [ -e /dev/full ] && ! on_windows; then # Windows programs can write to Git Bash's.
    lost=0
    OPENSPEC_STUB_DATE=2026-09-09 bash "$rg/scripts/sdd/sdd-archive.sh" verify -C "$rg" --base "$gbase" --result HEAD >/dev/full 2>&1 || lost=$?
    [ "$lost" = 3 ] || fail "verify on a full disk exited $lost"
fi
OPENSPEC_STUB_DATE=2026-09-09 bash "$rg/scripts/sdd/sdd-archive.sh" verify -C "$rg" --base "$gbase" --result HEAD 2>/dev/null | true
[ "$(git -C "$rg" worktree list | wc -l | tr -d ' ')" = 1 ] || fail "verify left its checkout behind when its reader went away"
pass "verify fails when its output is lost, and cleans up when its reader goes away"

# Stopped by a signal, it removes its scratch checkout and still prints a verdict. Windows has
# no signals: a process that is stopped there never gets to clean up.
if on_windows; then
    echo "skip: verify stopped by a signal: Windows has none"
    exit 0
fi
stopped() { # signal, exit status
    [ "$(tail -n 1 "$TMP_ROOT/out")" = 'archive-mechanical: failure' ] || { cat "$TMP_ROOT/out"; fail "$1: no verdict"; }
    [ "$(grep -c '^archive-mechanical: ' "$TMP_ROOT/out")" = 1 ] || { cat "$TMP_ROOT/out"; fail "$1: more than one verdict"; }
    [ "$(git -C "$rg" worktree list | wc -l | tr -d ' ')" = 1 ] || fail "$1: its checkout left behind"
}
# The stub gate sends the signal to node, so it always lands in the middle of the reproduction.
for s in SIGHUP:129 SIGINT:130 SIGTERM:143; do
    printf 'if (process.argv[2] === "gate") { process.kill(process.ppid, "%s") }\n' "${s%:*}" > "$rg/scripts/sdd/sdd-specs.mjs"
    expect_exit "${s#*:}" bash "$rg/scripts/sdd/sdd-archive.sh" verify -C "$rg" --base "$gbase" --result HEAD
    stopped "${s%:*} to node"
done
# Sent to sdd-archive.sh itself, it reaches node, and the wrapper waits for the cleanup.
printf 'if (process.argv[2] === "gate") { require("fs").writeFileSync(process.env.GATE_MARK, ""); setTimeout(() => {}, 1500) }\n' | sed 's/require("fs")/(await import("node:fs"))/' > "$rg/scripts/sdd/sdd-specs.mjs"
GATE_MARK="$TMP_ROOT/gate-mark" bash "$rg/scripts/sdd/sdd-archive.sh" verify -C "$rg" --base "$gbase" --result HEAD > "$TMP_ROOT/out" 2>&1 &
pid=$!
tries=0
until [ -e "$TMP_ROOT/gate-mark" ]; do
    tries=$((tries + 1)); [ "$tries" -le 100 ] || fail "test setup: the gate never ran"
    sleep 0.1
done
kill -TERM "$pid"
got=0; wait "$pid" || got=$?
[ "$got" = 143 ] || { cat "$TMP_ROOT/out"; fail "SIGTERM to sdd-archive.sh exited $got"; }
stopped "SIGTERM to sdd-archive.sh"
git -C "$rg" checkout -q -- scripts/sdd/sdd-specs.mjs
pass "verify cleans up and fails when a signal stops it"
