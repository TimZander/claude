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
for rev in --all --output="$TMP_ROOT/written" -h; do
    expect_exit 3 bash "$rc/scripts/sdd/check-specs.sh" -C "$rc" --rev "$rev"
    grep -qF -- "$rev is not a commit" "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "--rev $rev read as an option"; }
done
[ ! -e "$TMP_ROOT/written" ] || fail "--rev --output= wrote a file"
pass "check-specs: tracked files under an ignored path are checked, in a linked worktree too; no repository hook or fsmonitor runs; an option-like revision is refused"
