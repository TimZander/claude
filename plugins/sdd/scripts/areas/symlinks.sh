#!/usr/bin/env bash
# sdd smoke test, area symlinks: a symlinked CLAUDE.md: init and sdd-optout through links (skipped where ln -s copies).
# Run it through the runner: bash plugins/sdd/scripts/test_sdd.sh symlinks
set -euo pipefail
. "$(dirname "$0")/lib.sh"

OPT="$SCRIPT_DIR/sdd-optout.sh"
optline="$(cat "$SCRIPT_DIR/optout-line.txt")"
# Git Bash on Windows copies the file for `ln -s` unless native symlinks are on: nothing here
# would test a link.
mkdir -p "$TMP_ROOT/probe" && : > "$TMP_ROOT/probe/target"
if ! ln -s target "$TMP_ROOT/probe/link" 2>/dev/null || [ ! -L "$TMP_ROOT/probe/link" ]; then
    echo "skip: symlinks: ln -s makes no real link here (Git Bash: MSYS=winsymlinks:nativestrict, with Developer Mode on)"
    exit 0
fi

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
pass "init removes the opt-out through a symlinked CLAUDE.md, and keeps the link"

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
pass "sdd-optout edits a symlinked CLAUDE.md's target, and follows a link only inside the repository"
