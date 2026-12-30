#!/usr/bin/env bash
# sdd smoke test, area check-specs: the checkout check-specs makes, in a linked worktree too.
# Run it through the runner: bash plugins/sdd/scripts/test_sdd.sh check-specs
# Also runs on Windows (CI), where git names a linked worktree's index C:/...
set -euo pipefail
. "$(dirname "$0")/lib.sh"

rc="$(fresh_repo)"
bash "$INIT" --repo "$rc" --no-install >/dev/null
echo '{}' > "$rc/package-lock.json"
install_stub "$rc"
# A spec that is tracked, under a path .gitignore ignores: --worktree must still check it. The
# stub fails `validate` on the word INVALID, so the file being dropped reads as a pass.
mkdir -p "$rc/openspec/specs/kept"
printf '# kept\n\n## Purpose\nA tracked spec under an ignored path, which is INVALID.\n' > "$rc/openspec/specs/kept/spec.md"
git -C "$rc" add -A && git -C "$rc" add -f openspec/specs/kept/spec.md && git -C "$rc" commit -q -m specs
echo 'openspec/specs/kept/' >> "$rc/.gitignore"
git -C "$rc" add .gitignore && git -C "$rc" commit -q -m ignore
[ -n "$(git -C "$rc" ls-files openspec/specs/kept/spec.md)" ] || fail "test setup: the ignored spec isn't tracked"

# A hook of the repository's that would run on the checkout check-specs makes.
hooks="$TMP_ROOT/check-specs-hooks"
mkdir -p "$hooks"
printf '#!/usr/bin/env bash\ntouch "%s/post-checkout-ran"\n' "$TMP_ROOT" > "$hooks/post-checkout"
chmod +x "$hooks/post-checkout"
git -C "$rc" config core.hooksPath "$hooks"
git -C "$rc" checkout -q -b hook-self-check && git -C "$rc" checkout -q main
[ -f "$TMP_ROOT/post-checkout-ran" ] || fail "test setup: the post-checkout hook doesn't run"
rm -f "$TMP_ROOT/post-checkout-ran"

check() {
    local where="$1" label="$2"
    shift 2
    expect_exit 1 bash "$rc/scripts/sdd/check-specs.sh" -C "$where" "$@"
    grep -qx 'spec-validate: failure' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "$label: the tracked, ignored spec wasn't checked"; }
    [ ! -f "$TMP_ROOT/post-checkout-ran" ] || fail "$label: check-specs ran the repository's post-checkout hook"
}
check "$rc" "the main worktree, --worktree" --worktree
check "$rc" "the main worktree, HEAD"
# The positive control: the same repo passes once the spec is valid, so the failure above is
# that spec being checked, not something else failing.
sed 's/ INVALID//' "$rc/openspec/specs/kept/spec.md" > "$TMP_ROOT/kept.md" && cp "$TMP_ROOT/kept.md" "$rc/openspec/specs/kept/spec.md"
expect_exit 0 bash "$rc/scripts/sdd/check-specs.sh" -C "$rc" --worktree
grep -qx 'spec-validate: success' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "the valid spec doesn't pass"; }
git -C "$rc" checkout -q -- openspec/specs/kept/spec.md
# A linked worktree: its index is .git/worktrees/<name>/index, given as an absolute path.
wt="$TMP_ROOT/check-specs-linked"
git -C "$rc" worktree add -q "$wt" -b linked
install_stub "$wt"
rm -f "$TMP_ROOT/post-checkout-ran"
idx="$(git -C "$wt" rev-parse --git-path index)"
case "$idx" in /* | [A-Za-z]:[\\/]*) ;; *) fail "test setup: a linked worktree's index path isn't absolute: $idx" ;; esac
# On Windows it is the C:/ form the script has to recognize, so that case is the one exercised.
case "$(uname -s)" in
    MINGW*|MSYS*|CYGWIN*) case "$idx" in [A-Za-z]:/*) ;; *) fail "test setup: on Windows the linked worktree's index isn't C:/...: $idx" ;; esac ;;
esac
check "$wt" "a linked worktree, --worktree" --worktree
check "$wt" "a linked worktree, HEAD"
# A backslash index path (C:\...), as GIT_INDEX_FILE may give it on Windows.
case "$(uname -s)" in
    MINGW*|MSYS*|CYGWIN*)
        cp "$(git -C "$wt" rev-parse --git-path index)" "$TMP_ROOT/bs-index"
        bs="$(cygpath -w "$TMP_ROOT/bs-index")"
        case "$bs" in [A-Za-z]:\\*) ;; *) fail "test setup: cygpath -w gave $bs" ;; esac
        expect_exit 1 env GIT_INDEX_FILE="$bs" bash "$rc/scripts/sdd/check-specs.sh" -C "$wt" --worktree
        grep -qx 'spec-validate: failure' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "a C:\\ index path: the tracked, ignored spec wasn't checked"; } ;;
esac
git -C "$rc" config --unset core.hooksPath

# No fsmonitor command from the repository's config runs either.
printf '#!/usr/bin/env bash\ntouch "%s/fsmonitor-ran"\nexit 1\n' "$TMP_ROOT" > "$TMP_ROOT/fsmonitor"
chmod +x "$TMP_ROOT/fsmonitor"
git -C "$rc" config core.fsmonitor "$TMP_ROOT/fsmonitor"
git -C "$rc" status >/dev/null 2>&1 || true
[ -f "$TMP_ROOT/fsmonitor-ran" ] || fail "test setup: the fsmonitor command doesn't run"
rm -f "$TMP_ROOT/fsmonitor-ran"
expect_exit 1 bash "$rc/scripts/sdd/check-specs.sh" -C "$rc" --worktree
[ ! -f "$TMP_ROOT/fsmonitor-ran" ] || fail "check-specs ran the repository's fsmonitor command"
git -C "$rc" config --unset core.fsmonitor

# A revision that looks like an option is refused as not a commit. (A behavior check: the
# ^{commit} suffix already keeps git from reading these as options, so --end-of-options there
# is defense in depth, which texts.sh checks statically.)
# node_path: Git Bash rewrites /tmp/... in an argument to C:/... for Node, so the message has that.
written="$(node_path "$TMP_ROOT/written")"
for rev in --all --output="$written" -h; do
    expect_exit 3 bash "$rc/scripts/sdd/check-specs.sh" -C "$rc" --rev "$rev"
    grep -qF -- "$rev is not a commit" "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "--rev $rev read as an option"; }
done
[ ! -e "$TMP_ROOT/written" ] || fail "--rev --output= wrote a file"
pass "check-specs: tracked files under an ignored path are checked, in a linked worktree too; no repository hook or fsmonitor runs; an option-like revision is refused"

# With GIT_INDEX_FILE set, as a pre-commit hook sets it to the user's index, check-specs
# never writes that index: its own checkout has one of its own.
cp "$rc/.git/index" "$TMP_ROOT/hook-index"
case "$TMP_ROOT/hook-index" in /*) ;; *) fail "test setup: TMP_ROOT isn't absolute" ;; esac
cp "$TMP_ROOT/hook-index" "$TMP_ROOT/hook-index.before"
git -C "$rc" checkout -q -b index-check
sed 's/ INVALID//' "$rc/openspec/specs/kept/spec.md" > "$TMP_ROOT/kept.md" && cp "$TMP_ROOT/kept.md" "$rc/openspec/specs/kept/spec.md"
mkdir -p "$rc/openspec/specs/other" && printf '# other\n\n## Purpose\nAnother tracked spec, added on this branch only.\n' > "$rc/openspec/specs/other/spec.md"
git -C "$rc" add -A && git -C "$rc" add -f openspec/specs/kept/spec.md && git -C "$rc" commit -q -m other
for mode in --worktree --rev; do
    args=("$mode"); [ "$mode" = --rev ] && args=(--rev HEAD)
    expect_exit 0 env GIT_INDEX_FILE="$TMP_ROOT/hook-index" bash "$rc/scripts/sdd/check-specs.sh" -C "$rc" "${args[@]}"
    cmp -s "$TMP_ROOT/hook-index" "$TMP_ROOT/hook-index.before" || fail "check-specs $mode wrote the index GIT_INDEX_FILE names"
done
git -C "$rc" checkout -q main
pass "check-specs leaves the index a git hook's GIT_INDEX_FILE names alone"

# sdd-specs' error lines are forwarded with workflow commands broken, as every other line from
# the checked revision is.
cp "$rc/scripts/sdd/sdd-specs.mjs" "$TMP_ROOT/sdd-specs.mjs.real"
printf 'if (process.argv[2] === "check") { console.error("sdd-specs: openspec/changes/##vso[task.complete result=Succeeded]x: unreadable ::error::y ##[error]z"); process.exit(3) }\n' > "$rc/scripts/sdd/sdd-specs.mjs"
# On the branch whose specs are valid, so the pin check is all that fails.
expect_exit 1 bash "$rc/scripts/sdd/check-specs.sh" -C "$rc" --rev index-check
cp "$TMP_ROOT/sdd-specs.mjs.real" "$rc/scripts/sdd/sdd-specs.mjs"
grep -qx 'spec-validate: success' "$TMP_ROOT/out" && grep -qx 'base-pins: failure' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "the pin check isn't what failed"; }
[ "$(tail -n 1 "$TMP_ROOT/out")" = 'spec-checks: failure' ] || { cat "$TMP_ROOT/out"; fail "a failed pin check passed"; }
grep -q '^- openspec/changes/.*unreadable' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "sdd-specs' error line not forwarded"; }
# No -i: Git Bash's grep aborts on it with these patterns, which would read as "not found".
! grep -q -e '##[vV][sS][oO]\[' -e '##\[' -e '::' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "sdd-specs' error line forwarded a workflow command"; }
pass "check-specs breaks workflow commands in sdd-specs' error lines"

# The wrapper says when it can't start the script, and still ends with a verdict.
mv "$rc/scripts/sdd/check-specs.mjs" "$TMP_ROOT/check-specs.mjs.real"
expect_exit 3 bash "$rc/scripts/sdd/check-specs.sh" -C "$rc"
mv "$TMP_ROOT/check-specs.mjs.real" "$rc/scripts/sdd/check-specs.mjs"
grep -q '^- reason: .*check-specs.mjs is missing' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "a missing check-specs.mjs not explained"; }
[ "$(tail -n 1 "$TMP_ROOT/out")" = 'spec-checks: failure' ] || { cat "$TMP_ROOT/out"; fail "a missing check-specs.mjs without a verdict"; }
pass "check-specs.sh explains a missing check-specs.mjs, and ends with a verdict"

# --- each verdict line, on a repository whose only fault is the one given ----------------------
git -C "$rc" checkout -q index-check
CS="$rc/scripts/sdd/check-specs.sh"
MJS="$(node_path "$CS" | sed 's/\.sh$/.mjs/')"
ends() { # what is tested, then the lines it must print; the last one must end the output
    local what="$1" line=""
    shift
    for line in "$@"; do
        grep -qxF -- "$line" "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "$what: no line: $line"; }
    done
    [ "$(tail -n 1 "$TMP_ROOT/out" | tr -d '\r')" = "$line" ] || { cat "$TMP_ROOT/out"; fail "$what: the last line isn't: $line"; }
    [ -z "$(git -C "$rc" worktree list | grep sdd-check- || true)" ] || fail "$what: its checkout left registered"
}
expect_exit 0 bash "$CS" -C "$rc"
ends "no change" 'spec-validate: success' 'archived-specs: no-active-change' 'base-pins: success' 'spec-checks: success'
add_change "$rc" a-change
git -C "$rc" add -A && git -C "$rc" commit -q -m change
# Run by node directly, as sdd's docs say, from a folder inside the repository. Telemetry is off
# whatever the environment says (the stub fails when it is on).
(cd "$rc/openspec" && expect_exit 0 env OPENSPEC_TELEMETRY=1 node "$MJS") || exit 1
ends "the .mjs itself" 'spec-validate: success' 'archived-specs: success' 'base-pins: success' 'spec-checks: success'
expect_exit 0 node "$MJS" -C "$(node_path "$rc/openspec")" --worktree
ends "--worktree from a subfolder" 'archived-specs: success' 'spec-checks: success'
if command -v npm >/dev/null 2>&1; then
    (cd "$rc" && expect_exit 0 npm run spec:check -- --worktree) || exit 1
    grep -qx 'spec-checks: success' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "npm run spec:check"; }
else
    echo "skip: npm run spec:check: no npm"
fi
# A change that validates now, but whose archived specs don't: what this script is for.
expect_exit 1 env OPENSPEC_STUB_SPECS=fail bash "$CS" -C "$rc"
ends "archived specs that don't validate" 'spec-validate: success' '  | the archived specs are bad' 'archived-specs: failure' 'base-pins: success' 'spec-checks: failure'
expect_exit 1 env OPENSPEC_STUB_ARCHIVE=fail bash "$CS" -C "$rc"
ends "a change that doesn't archive" 'spec-validate: success' '- `openspec archive a-change` failed:' '  | archive-mechanical: success' \
    'archived-specs: failure' 'base-pins: success' 'spec-checks: failure'
# A pin check that fails without a verdict, or that says it passed without one.
cp "$rc/scripts/sdd/sdd-specs.mjs" "$TMP_ROOT/sdd-specs.mjs.real"
for code in 3 0; do
    echo "process.exit($code)" > "$rc/scripts/sdd/sdd-specs.mjs"
    expect_exit 1 bash "$CS" -C "$rc"
    ends "a silent pin check, exit $code" 'archived-specs: success' '- the pin check ended without a verdict' 'base-pins: failure' 'spec-checks: failure'
done
cp "$TMP_ROOT/sdd-specs.mjs.real" "$rc/scripts/sdd/sdd-specs.mjs"
pass "check-specs prints every verdict line, and fails when any one check does"

# --- links under openspec/ ------------------------------------------------------------------------
# `openspec archive` follows a capability folder that is a link, and writes spec.md where it points.
# The link is made in the index, so this runs on Windows too, where git checks it out as a text file.
linked="$TMP_ROOT/linked-capability"
mkdir -p "$linked" && echo 'not in the checkout' > "$linked/spec.md"
git -C "$rc" checkout -q -b linked-spec
git -C "$rc" rm -rq openspec/specs/a-change 2>/dev/null || true
blob="$(printf '%s' "$(node_path "$linked")" | git -C "$rc" hash-object -w --stdin)"
git -C "$rc" update-index --add --cacheinfo "120000,$blob,openspec/specs/a-change"
git -C "$rc" commit -q -m linked && git -C "$rc" reset -q --hard
git -C "$rc" show HEAD:openspec/changes/a-change/specs/a-change/spec.md >/dev/null || fail "test setup: a-change doesn't write to the linked folder"
for args in "" "--worktree" "--no-archive"; do
    # shellcheck disable=SC2086 # no argument, or one
    expect_exit 1 bash "$CS" -C "$rc" $args
    [ "$(cat "$linked/spec.md")" = 'not in the checkout' ] || { cat "$TMP_ROOT/out"; fail "a linked capability folder: check-specs $args wrote outside its checkout"; }
    ends "a linked capability folder, $args" '- symbolic link or submodule: openspec/specs/a-change' \
        'spec-validate: failure' 'archived-specs: failure' 'base-pins: failure' 'spec-checks: failure'
    ! grep -q '^  | ' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "a linked capability folder, $args: the CLI ran"; }
done
git -C "$rc" checkout -q -b submodule-spec index-check
git -C "$rc" update-index --add --cacheinfo "160000,$(git -C "$rc" rev-parse HEAD),openspec/specs/sub"
git -C "$rc" commit -q -m submodule
expect_exit 1 bash "$CS" -C "$rc" --rev submodule-spec
ends "a submodule" '- symbolic link or submodule: openspec/specs/sub' 'spec-checks: failure'
# A folder that differs from openspec/ in case only is the same one on a disk that ignores case.
git -C "$rc" checkout -q -f -b other-case index-check
git -C "$rc" update-index --add --cacheinfo "120000,$blob,OpenSpec/Specs/a-change"
git -C "$rc" commit -q -m other-case
expect_exit 1 bash "$CS" -C "$rc" --rev other-case
ends "a link under OpenSpec/" '- another spelling of openspec/: OpenSpec' 'spec-checks: failure'
! grep -q '^  | ' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "a link under OpenSpec/: the CLI ran"; }
# So is a plain file there, and one in another spelling of node_modules/.
for path in OpenSpec/specs/a-change/spec.md Node_Modules/x/index.js; do
    git -C "$rc" checkout -q -f -b "plain-${path%%/*}" index-check
    git -C "$rc" update-index --add --cacheinfo "100644,$blob,$path"
    git -C "$rc" commit -q -m plain
    expect_exit 1 bash "$CS" -C "$rc" --rev "plain-${path%%/*}"
    ends "a file in ${path%%/*}/" 'spec-validate: failure' 'archived-specs: failure' 'base-pins: failure' 'spec-checks: failure'
done
# The same below openspec/: a disk that ignores case shows each of these to OpenSpec.
for path in openspec/Specs/evil/spec.md openspec/specs/evil/SPEC.md openspec/changes/a-change/Specs/evil/spec.md; do
    git -C "$rc" checkout -q -f -B low-case index-check
    git -C "$rc" update-index --add --cacheinfo "100644,$blob,$path"
    git -C "$rc" commit -q -m "other case below"
    expect_exit 1 bash "$CS" -C "$rc" --rev low-case
    grep -q '^- another spelling of ' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "$path not refused"; }
    ends "$path" 'spec-checks: failure'
done
# Where nothing is hidden, a name may look like one of OpenSpec's: a capability called Archive.
git -C "$rc" checkout -q -f -B low-case index-check
git -C "$rc" update-index --add --cacheinfo "100644,$(echo fine | git -C "$rc" hash-object -w --stdin),openspec/specs/Archive/spec.md"
git -C "$rc" commit -q -m "a capability called Archive"
expect_exit 0 bash "$CS" -C "$rc" --rev low-case
for how in twice slash unsorted; do
    expect_exit 1 bash "$CS" -C "$rc" --rev "$(malformed_commit "$rc" index-check "$how" a-change other)"
    grep -q '^- malformed commit, ' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "a malformed commit ($how) not refused"; }
    ends "a malformed commit ($how)" 'spec-checks: failure'
done
# In a top folder that is out of git's order, the link isn't seen; a checkout still has it.
expect_exit 1 bash "$CS" -C "$rc" --rev "$(malformed_commit "$rc" linked-spec unsorted x x)"
[ "$(cat "$linked/spec.md")" = 'not in the checkout' ] || { cat "$TMP_ROOT/out"; fail "an unsorted commit: check-specs wrote through a link"; }
# A link anywhere else is no reason to refuse.
git -C "$rc" checkout -q -f -b other-link index-check
git -C "$rc" update-index --add --cacheinfo "120000,$blob,docs-link"
git -C "$rc" commit -q -m other-link
expect_exit 0 bash "$CS" -C "$rc" --rev other-link
ends "a link outside openspec/" 'spec-checks: success'
git -C "$rc" checkout -q -f index-check
pass "check-specs refuses links and submodules under openspec/, and writes nothing through them"

# --- the revision is checked, not the caller's work tree ----------------------------------------------
# GIT_DIR and GIT_WORK_TREE (an alias for a bare repository, say) name the caller's work tree, where
# the change isn't; the revision has it, and it doesn't archive.
git -C "$rc" checkout -q -b no-change index-check
git -C "$rc" rm -rq openspec/changes/a-change && git -C "$rc" commit -q -m "no change"
expect_exit 1 env GIT_DIR="$(node_path "$rc/.git")" GIT_WORK_TREE="$(node_path "$rc")" OPENSPEC_STUB_ARCHIVE=fail bash "$CS" -C "$rc" --rev index-check
ends "GIT_DIR and GIT_WORK_TREE set" '- `openspec archive a-change` failed:' 'archived-specs: failure' 'spec-checks: failure'
pass "check-specs checks the revision when GIT_DIR and GIT_WORK_TREE name another work tree"
# The repository's config can do the same: with extensions.worktreeConfig, a core.worktree there
# also holds in the checkout check-specs makes.
git -C "$rc" config extensions.worktreeConfig true
git -C "$rc" config core.worktree "$(node_path "$rc")"
expect_exit 3 env OPENSPEC_STUB_ARCHIVE=fail bash "$CS" -C "$rc" --rev index-check
grep -q '^- reason: .*core.worktree' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "core.worktree not given as the reason"; }
ends "core.worktree set" 'spec-checks: failure'
git -C "$rc" config --unset core.worktree
git -C "$rc" config --unset extensions.worktreeConfig
pass "check-specs fails when core.worktree points its checkout elsewhere"

# A sparse checkout without the main specs: git gives a new worktree the same patterns, but the
# revision is checked whole.
git -C "$rc" checkout -q -b bad-spec index-check
mkdir -p "$rc/openspec/specs/bad" && echo INVALID > "$rc/openspec/specs/bad/spec.md"
git -C "$rc" add -A && git -C "$rc" commit -q -m "bad spec"
sparse_checkout "$rc" openspec/specs/bad
expect_exit 1 bash "$CS" -C "$rc"
ends "a sparse checkout" 'spec-validate: failure' 'spec-checks: failure'
whole_checkout "$rc"
git -C "$rc" checkout -q -f index-check
pass "check-specs checks the whole revision from a sparse checkout"

# A local refs/replace/ entry shows a valid commit in place of the bad one.
git -C "$rc" replace bad-spec index-check
expect_exit 1 bash "$CS" -C "$rc" --rev bad-spec
ends "a replaced commit" 'spec-validate: failure' 'spec-checks: failure'
git -C "$rc" replace -d bad-spec >/dev/null
pass "check-specs checks the revision itself, not its replacement"

# A smudge filter that only this clone has shows a valid spec in place of the bad one.
git -C "$rc" config filter.mend.smudge 'sed s/INVALID/fine/'
echo 'openspec/** filter=mend' > "$rc/.git/info/attributes"
expect_exit 1 bash "$CS" -C "$rc" --rev bad-spec
ends "a smudge filter" 'spec-validate: failure' 'spec-checks: failure'
git -C "$rc" config 'filter.a=b.smudge' cat
expect_exit 3 bash "$CS" -C "$rc" --rev bad-spec
grep -q '^- reason: the git filter "a=b" ' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "a filter that can't be turned off not given as the reason"; }
ends "a filter that can't be turned off" 'spec-checks: failure'
git -C "$rc" config --remove-section 'filter.a=b'
rm "$rc/.git/info/attributes"
# GIT_CONFIG hides it from `git config` only.
echo 'openspec/** filter=mend' > "$rc/.git/info/attributes"
: > "$TMP_ROOT/empty-config"
expect_exit 1 env GIT_CONFIG="$(node_path "$TMP_ROOT/empty-config")" bash "$CS" -C "$rc" --rev bad-spec
ends "a smudge filter, with GIT_CONFIG" 'spec-validate: failure' 'spec-checks: failure'
rm "$rc/.git/info/attributes"
git -C "$rc" config --remove-section filter.mend
# One that applies only in the temporary checkout.
worktree_filter "$rc" 'openspec/**' smudge 'sed s/INVALID/fine/'
expect_exit 1 bash "$CS" -C "$rc" --rev bad-spec
ends "a smudge filter for worktrees" 'spec-validate: failure' 'spec-checks: failure'
no_worktree_filter "$rc"
# With no filters at all, what git traces isn't taken for an error.
expect_exit 0 env GIT_TRACE=1 bash "$CS" -C "$rc" --rev index-check
ends "GIT_TRACE" 'spec-checks: success'
pass "check-specs checks the files as they are committed, whatever filters this clone has"

# --worktree reads the files on disk, also those git was told to take as unchanged: by
# core.ignoreStat when it checked them out, or by hand.
git -C "$rc" checkout -q -b good-spec index-check
mkdir -p "$rc/openspec/specs/good" && echo fine > "$rc/openspec/specs/good/spec.md"
git -C "$rc" add -A && git -C "$rc" commit -q -m "good spec"
for how in core.ignoreStat assume-unchanged; do
    if [ "$how" = core.ignoreStat ]; then
        git -C "$rc" config core.ignoreStat true
        rm "$rc/openspec/specs/good/spec.md" && git -C "$rc" checkout -q -- openspec/specs/good/spec.md
    else
        git -C "$rc" update-index --assume-unchanged openspec/specs/good/spec.md
    fi
    echo INVALID > "$rc/openspec/specs/good/spec.md"
    [ -z "$(git -C "$rc" status --porcelain)" ] || fail "test setup: git sees the edit ($how)"
    git -C "$rc" ls-files -v > "$TMP_ROOT/flags"
    expect_exit 1 bash "$CS" -C "$rc" --worktree
    ends "--worktree, $how" 'spec-validate: failure' 'spec-checks: failure'
    git -C "$rc" ls-files -v | cmp -s - "$TMP_ROOT/flags" || fail "--worktree changed the user's index ($how)"
    [ "$how" != core.ignoreStat ] || git -C "$rc" config --unset core.ignoreStat
    git -C "$rc" update-index --no-assume-unchanged openspec/specs/good/spec.md
    git -C "$rc" checkout -q -f good-spec
done
# A deleted one is gone, whatever its mark says: here the only invalid spec.
git -C "$rc" checkout -q -f bad-spec
git -C "$rc" update-index --assume-unchanged openspec/specs/bad/spec.md
rm "$rc/openspec/specs/bad/spec.md"
[ -z "$(git -C "$rc" status --porcelain)" ] || fail "test setup: git sees the deletion"
expect_exit 0 bash "$CS" -C "$rc" --worktree
ends "--worktree, a deleted file" 'spec-validate: success' 'spec-checks: success'
git -C "$rc" update-index --no-assume-unchanged openspec/specs/bad/spec.md
git -C "$rc" checkout -q -f index-check
# Nor does the mark that a sparse checkout gives files it leaves out hide one that is on disk.
git -C "$rc" checkout -q -f good-spec
git -C "$rc" update-index --skip-worktree openspec/specs/good/spec.md
echo INVALID > "$rc/openspec/specs/good/spec.md"
[ -z "$(git -C "$rc" status --porcelain)" ] || fail "test setup: git sees the edit (skip-worktree)"
expect_exit 1 bash "$CS" -C "$rc" --worktree
ends "--worktree, skip-worktree" 'spec-validate: failure' 'spec-checks: failure'
git -C "$rc" update-index --no-skip-worktree openspec/specs/good/spec.md
git -C "$rc" checkout -q -f index-check
pass "check-specs --worktree sees edits that git was told to ignore"

# The user's hooks don't run on the copy of their index.
mkdir -p "$TMP_ROOT/hooks.rc"
printf '#!/bin/sh\necho ran >> "%s"\n' "$TMP_ROOT/hook-ran" > "$TMP_ROOT/hooks.rc/post-index-change" && chmod +x "$TMP_ROOT/hooks.rc/post-index-change"
git -C "$rc" config core.hooksPath "$(node_path "$TMP_ROOT/hooks.rc")"
echo new > "$rc/untracked.txt" # Without it, git has nothing to write to the copy.
expect_exit 0 bash "$CS" -C "$rc" --worktree
rm "$rc/untracked.txt"
git -C "$rc" config --unset core.hooksPath
[ ! -e "$TMP_ROOT/hook-ran" ] || fail "--worktree ran a post-index-change hook"
pass "check-specs --worktree runs no hook"

# An edit in the same second as `git add`, of the same size: git knows to look again by the time of
# the index file, which a copy of it must keep.
git -C "$rc" checkout -q -b same-second index-check
git -C "$rc" config core.trustctime false
mkdir -p "$rc/openspec/specs/quick" && echo correct > "$rc/openspec/specs/quick/spec.md"
touch -d '2026-01-01 00:00:00' "$rc/openspec/specs/quick/spec.md"
git -C "$rc" add -A
echo INVALID > "$rc/openspec/specs/quick/spec.md"
touch -d '2026-01-01 00:00:00' "$rc/openspec/specs/quick/spec.md" "$rc/.git/index"
[ -n "$(git -C "$rc" diff-files --name-only)" ] || fail "test setup: git itself misses the edit"
expect_exit 1 bash "$CS" -C "$rc" --worktree
ends "--worktree, an edit in the same second" 'spec-validate: failure' 'spec-checks: failure'
git -C "$rc" config --unset core.trustctime
git -C "$rc" reset -q --hard index-check
pass "check-specs --worktree sees an edit made right after git add"

# In a merge that isn't resolved, the files are checked as they are on disk.
git -C "$rc" checkout -q -b ours index-check && echo ours > "$rc/code.txt"
git -C "$rc" add -A && git -C "$rc" commit -q -m ours
git -C "$rc" checkout -q -b theirs index-check && echo theirs > "$rc/code.txt"
git -C "$rc" add -A && git -C "$rc" commit -q -m theirs
! git -C "$rc" merge -q ours >/dev/null 2>&1 || fail "test setup: the merge has no conflict"
expect_exit 0 bash "$CS" -C "$rc" --worktree
ends "--worktree in a merge" 'spec-validate: success' 'spec-checks: success'
[ -n "$(git -C "$rc" ls-files -u)" ] || fail "--worktree resolved the user's merge"
git -C "$rc" merge --abort
git -C "$rc" checkout -q -f index-check
pass "check-specs --worktree works in a merge that isn't resolved"

# --- this checkout can't do the check: exit 3, the reason, a verdict -----------------------------
mkdir -p "$TMP_ROOT/no-repo"
expect_exit 3 env GIT_CEILING_DIRECTORIES="$(node_path "$TMP_ROOT")" node "$MJS" -C "$(node_path "$TMP_ROOT/no-repo")"
grep -q '^- reason: .* is not a git repository$' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "no repository not explained"; }
grep -q '^  | fatal: ' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "git's own words not shown"; }
ends "no repository" 'spec-checks: failure'
mv "$rc/node_modules" "$TMP_ROOT/node_modules.away"
expect_exit 3 bash "$CS" -C "$rc"
mv "$TMP_ROOT/node_modules.away" "$rc/node_modules"
grep -q '^- reason: OpenSpec is not installed' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "a missing CLI not explained"; }
ends "no CLI" 'spec-checks: failure'
node_shim
refused() { # the git call that fails, the reason, and check-specs' arguments
    local words="$1" reason="$2"
    shift 2
    expect_exit 3 env NODE_OPTIONS="$SHIM" SDD_FAKE_GIT="$words" bash "$CS" -C "$rc" "$@"
    ends "git $words failing" "- reason: $reason" "  | fatal: $words refused by the test" 'spec-checks: failure'
}
refused ls-tree 'cannot list the files of HEAD'
refused 'worktree add' 'cannot check out HEAD'
refused write-tree 'cannot read the working tree' --worktree
pass "check-specs explains what it can't do, in git's words, and ends with a verdict"

# --- how it is started -----------------------------------------------------------------------------
expect_exit 3 env PATH="$TMP_ROOT/no-such-folder" "$BASH" "$CS" -C "$rc"
ends "no node" '- reason: node is not installed' 'spec-checks: failure'
(cd "$rc/scripts/sdd" && expect_exit 0 bash check-specs.sh --no-archive) || exit 1
ends "started from its own folder" 'archived-specs: skipped' 'base-pins: skipped' 'spec-checks: success'
# Node itself failing is never a pass.
got=0
NODE_OPTIONS="--require=$(node_path "$TMP_ROOT")/no-such.cjs" bash "$CS" -C "$rc" >"$TMP_ROOT/out" 2>&1 || got=$?
[ "$got" != 0 ] || { cat "$TMP_ROOT/out"; fail "a broken NODE_OPTIONS passed"; }
! grep -q 'success$' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "a broken NODE_OPTIONS printed a success"; }
if on_windows; then
    expect_exit 0 bash "$(cygpath -w "$CS")" -C "$rc" --no-archive
    # A git.exe in the current folder, here the repository, isn't the git that runs.
    cp "$(cygpath -u "$SYSTEMROOT")/System32/whoami.exe" "$rc/git.exe"
    (cd "$rc" && expect_exit 0 env -u NoDefaultCurrentDirectoryInExePath node "$MJS") || exit 1
    rm "$rc/git.exe"
    ends "a git.exe in the current folder" 'archived-specs: success' 'base-pins: success' 'spec-checks: success'
else
    # Node can be told to see the link, not the file, as the script it runs. Every check must
    # still run: one that does nothing would read as a pass.
    ln -s "$rc" "$TMP_ROOT/link"
    for script in "node check-specs.mjs" "bash check-specs.sh"; do
        expect_exit 0 env NODE_PRESERVE_SYMLINKS_MAIN=1 "${script%% *}" "$TMP_ROOT/link/scripts/sdd/${script#* }" -C "$rc"
        ends "$script through a link" 'spec-validate: success' 'archived-specs: success' 'base-pins: success' 'spec-checks: success'
    done
fi
# A repository with no commit and no index yet.
new="$TMP_ROOT/new-repo"
git init -q -b main "$new" && install_stub "$new" && echo node_modules > "$new/.gitignore"
mkdir -p "$new/openspec/specs/one" && echo ok > "$new/openspec/specs/one/spec.md"
expect_exit 0 bash "$CS" -C "$new" --worktree
ends "a repository with no commit" 'spec-validate: success' 'spec-checks: success'
pass "check-specs runs the same however it is started, and in a new repository"

# Output that is lost is no success; a reader that stops reading is no failure.
if [ -e /dev/full ] && ! on_windows; then # Windows programs can write to Git Bash's.
    expect_exit 3 bash -c 'bash "$1" -C "$2" --no-archive > /dev/full' _ "$CS" "$rc"
fi
bash "$CS" -C "$rc" --no-archive 2>/dev/null | true
[ -z "$(git -C "$rc" worktree list | grep sdd-check- || true)" ] || fail "check-specs left its checkout behind when its reader went away"
pass "check-specs fails when its output is lost, and cleans up when its reader goes away"

# --- stopped by a signal ------------------------------------------------------------------------------
if on_windows; then
    echo "skip: check-specs stopped by a signal: one Windows process can't send another a signal it can handle"
    exit 0
fi
mkdir -p "$TMP_ROOT/stopped"
export OPENSPEC_STUB_ARCHIVE=hang OPENSPEC_STUB_MARK="$TMP_ROOT/hang"
stopped() { # what stopped it
    ! grep -qE '^(archived-specs|spec-checks):' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "$1: a stopped check-specs printed a verdict"; }
    [ ! -e "$OPENSPEC_STUB_MARK.done" ] || fail "$1: the CLI wasn't stopped"
    [ -z "$(git -C "$rc" worktree list | grep sdd-check- || true)" ] || fail "$1: its checkout left registered"
    [ -z "$(ls -A "$TMP_ROOT/stopped")" ] || { ls -A "$TMP_ROOT/stopped"; fail "$1: files left behind"; }
    rm -f "$OPENSPEC_STUB_MARK".*
}
for s in SIGHUP:129 SIGINT:130 SIGTERM:143; do
    expect_exit "${s#*:}" env TMPDIR="$TMP_ROOT/stopped" OPENSPEC_STUB_SIGNAL="${s%:*}" bash "$CS" -C "$rc"
    stopped "${s%:*} to node"
done
# Sent to check-specs.sh itself: it has become node by then.
TMPDIR="$TMP_ROOT/stopped" bash "$CS" -C "$rc" > "$TMP_ROOT/out" 2>&1 &
pid=$!
tries=0
until [ -e "$OPENSPEC_STUB_MARK.started" ]; do
    tries=$((tries + 1)); [ "$tries" -le 100 ] || fail "test setup: the CLI never ran"
    sleep 0.1
done
kill -TERM "$pid"
got=0; wait "$pid" || got=$?
[ "$got" = 143 ] || { cat "$TMP_ROOT/out"; fail "SIGTERM to check-specs.sh exited $got"; }
stopped "SIGTERM to check-specs.sh"
pass "a signal stops check-specs with its own exit status, and its checkout is removed"
