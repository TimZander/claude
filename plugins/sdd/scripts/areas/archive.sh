#!/usr/bin/env bash
# sdd smoke test, area archive: sdd-archive active and run: which folders count, odd names, failures, signals, and how the wrapper is started.
# Run it through the runner: bash plugins/sdd/scripts/test_sdd.sh archive
set -euo pipefail
. "$(dirname "$0")/lib.sh"

r="$(fresh_repo)"
mkdir -p "$r/scripts" && cp -R "$T" "$r/scripts/sdd"
A="$r/scripts/sdd/sdd-archive.sh"
changes="$r/openspec/changes"

# --- run: nothing to do, no OpenSpec, an invalid name, a failing archive ------------------------
expect_exit 0 bash "$A" run -C "$r"
[ "$(cat "$TMP_ROOT/out")" = 'no active change' ] || { cat "$TMP_ROOT/out"; fail "run with no change"; }
add_change "$r" a-first
add_change "$r" b-second
expect_exit 1 bash "$A" run -C "$r"
grep -q '^sdd-archive: OpenSpec is not installed' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "run without OpenSpec"; }
install_stub "$r"
mkdir "$changes/a+b"
expect_exit 1 bash "$A" run -C "$r"
[ "$(cat "$TMP_ROOT/out")" = 'sdd-archive: not a valid change name: a+b' ] || { cat "$TMP_ROOT/out"; fail "run with an invalid name"; }
rmdir "$changes/a+b"
expect_exit 1 env OPENSPEC_STUB_ARCHIVE=fail bash "$A" run -C "$r"
[ "$(sed -n 1p "$TMP_ROOT/out")" = 'archiving a-first' ] || { cat "$TMP_ROOT/out"; fail "run's first line"; }
[ "$(tail -n 1 "$TMP_ROOT/out")" = 'sdd-archive: `openspec archive a-first` failed; later changes were not archived' ] || { cat "$TMP_ROOT/out"; fail "run's failure"; }
! grep -q 'archiving b-second' "$TMP_ROOT/out" || fail "run went on after a failed archive"
[ -d "$changes/a-first" ] && [ -d "$changes/b-second" ] || fail "a failed run archived something"
pass "run stops, with a reason, at whatever keeps it from archiving"

# --- active: which folders count ----------------------------------------------------------------
echo x > "$changes/a-file" && mkdir "$changes/.hidden"
expect_exit 0 bash "$A" active -C "$r"
[ "$(tr '\n' ' ' < "$TMP_ROOT/out")" = 'a-first b-second ' ] || { cat "$TMP_ROOT/out"; fail "a file or a hidden folder listed"; }
if on_windows; then
    echo "skip: links in openspec/changes: ln -s makes no real link in Git Bash"
else
    mkdir "$TMP_ROOT/linked" && ln -s "$TMP_ROOT/linked" "$changes/c-link"
    ln -s no-such-folder "$changes/d-dangling" && ln -s e-loop "$changes/e-loop"
    expect_exit 0 bash "$A" active -C "$r"
    [ "$(tr '\n' ' ' < "$TMP_ROOT/out")" = 'a-first b-second c-link ' ] || { cat "$TMP_ROOT/out"; fail "linked folders"; }
    rm "$changes/c-link" "$changes/d-dangling" "$changes/e-loop"
fi
mv "$changes" "$TMP_ROOT/changes" && echo x > "$changes"
expect_exit 0 bash "$A" active -C "$r"
[ ! -s "$TMP_ROOT/out" ] || { cat "$TMP_ROOT/out"; fail "openspec/changes as a file"; }
rm "$changes" && mv "$TMP_ROOT/changes" "$changes"
# An invalid name stays on its line, whatever is in it.
bad_name() { # the name, how it is shown
    mkdir "$changes/$1"
    expect_exit 1 bash "$A" active -C "$r"
    rmdir "$changes/$1"
    grep -qxF -- "sdd-archive: not a valid change name: $2" "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "an invalid name not shown as $2"; }
    [ "$(wc -l < "$TMP_ROOT/out" | tr -d ' ')" = 3 ] || { cat "$TMP_ROOT/out"; fail "an invalid name over several lines"; }
}
bad_name 'a b' 'a b'
bad_name '日' '"日"'
if ! on_windows; then
    bad_name 'a
##vso[x]b' '"a\n#\u0023vso[x]b"'
fi
pass "active lists folders and links to them, and shows an invalid name on one line"

# --- how the wrapper is started ------------------------------------------------------------------
for command in active run; do
    expect_exit 3 env PATH="$TMP_ROOT/no-such-folder" "$BASH" "$A" "$command" -C "$r"
    [ "$(cat "$TMP_ROOT/out")" = 'sdd-archive: node is not installed' ] || { cat "$TMP_ROOT/out"; fail "$command without node"; }
done
(cd "$r/scripts/sdd" && expect_exit 0 bash sdd-archive.sh active) || exit 1
[ "$(tr '\n' ' ' < "$TMP_ROOT/out")" = 'a-first b-second ' ] || { cat "$TMP_ROOT/out"; fail "started from its own folder"; }
if on_windows; then
    (cd "$r" && expect_exit 0 bash 'scripts\sdd\sdd-archive.sh' active) || exit 1
    expect_exit 0 bash "$(cygpath -w "$A")" active -C "$r"
    # A git.exe in the current folder, here the repository, isn't the git that runs.
    git -C "$r" add -A && git -C "$r" commit -q -m state
    repo="$(node_path "$r")"
    in_repo() { # script, arguments: its output and exit status
        local name="$1" got=0
        shift
        (cd "$r" && env -u NoDefaultCurrentDirectoryInExePath node "$repo/scripts/sdd/$name" "$@" 2>&1) || got=$?
        echo "exit $got"
    }
    active="$(in_repo sdd-archive.mjs active)" specs="$(in_repo sdd-specs.mjs check --cli-root "$repo" --rev HEAD)"
    cp "$(cygpath -u "$SYSTEMROOT")/System32/whoami.exe" "$r/git.exe"
    got="$(in_repo sdd-archive.mjs active)"
    [ "$got" = "$active" ] && [ "${got##*$'\n'}" = "exit 0" ] || { echo "$got"; fail "sdd-archive.mjs ran a git.exe in the current folder"; }
    got="$(in_repo sdd-specs.mjs check --cli-root "$repo" --rev HEAD)"
    [ "$got" = "$specs" ] || { printf 'got:\n%s\nwant:\n%s\n' "$got" "$specs"; fail "sdd-specs.mjs ran a git.exe in the current folder"; }
    rm "$r/git.exe"
else
    # Node can be told to see the link, not the file, as the script it runs: it runs all the same.
    ln -s "$r" "$TMP_ROOT/link"
    expect_exit 0 env NODE_PRESERVE_SYMLINKS_MAIN=1 bash "$TMP_ROOT/link/scripts/sdd/sdd-archive.sh" active -C "$r"
    [ "$(tr '\n' ' ' < "$TMP_ROOT/out")" = 'a-first b-second ' ] || { cat "$TMP_ROOT/out"; fail "nothing ran through a link"; }
fi
if [ -e /dev/full ] && ! on_windows; then # Windows programs can write to Git Bash's.
    lost=0
    bash "$A" active -C "$r" >/dev/full 2>&1 || lost=$?
    [ "$lost" = 3 ] || fail "active on a full disk exited $lost"
fi
pass "the wrapper starts sdd-archive.mjs from anywhere, and says when it can't"

# --- a signal during run -------------------------------------------------------------------------
if on_windows; then
    echo "skip: run stopped by a signal: Windows has none"
    exit 0
fi
expect_exit 143 env OPENSPEC_STUB_ARCHIVE=stop bash "$A" run -C "$r"
! grep -q 'archiving b-second' "$TMP_ROOT/out" || fail "run went on after a signal"
[ ! -d "$changes/a-first" ] || fail "test setup: the first archive didn't finish"
# Also during the last one, when nothing is left to stop.
expect_exit 143 env OPENSPEC_STUB_ARCHIVE=stop bash "$A" run -C "$r"
pass "run stops for a signal, also during its last archive"
