#!/usr/bin/env bash
# sdd smoke test, area optout: sdd-optout.sh: the line once, CLAUDE.md created, Markdown fences, refusals.
# Run it through the runner: bash plugins/sdd/scripts/test_sdd.sh optout
set -euo pipefail
. "$(dirname "$0")/lib.sh"

# --- sdd-optout.sh: adds the line once, creates CLAUDE.md, refuses what it would sweep up ----
OPT="$SCRIPT_DIR/sdd-optout.sh"
optline="$(cat "$SCRIPT_DIR/optout-line.txt")"
[ -x "$OPT" ] || fail "sdd-optout.sh is not executable"
expect_exit 2 bash "$OPT" --bogus
expect_exit 1 bash "$OPT" --repo "$TMP_ROOT"
o="$(fresh_repo)"
bash "$OPT" --repo "$o" | tail -n 1 | grep -qx 'sdd-optout: done' || fail "opt-out without a CLAUDE.md"
[ "$(cat "$o/CLAUDE.md")" = "$(printf '# CLAUDE.md\n\n%s' "$optline")" ] || { cat "$o/CLAUDE.md"; fail "opt-out created the wrong CLAUDE.md"; }
o2="$(fresh_repo)"
printf '# Mine\n\nNo trailing newline' > "$o2/CLAUDE.md"
expect_exit 1 bash "$OPT" --repo "$o2"
grep -q 'uncommitted changes' "$TMP_ROOT/out" || fail "opt-out did not refuse an uncommitted CLAUDE.md"
git -C "$o2" add CLAUDE.md && git -C "$o2" commit -q -m mine
bash "$OPT" --repo "$o2" >/dev/null
[ "$(cat "$o2/CLAUDE.md")" = "$(printf '# Mine\n\nNo trailing newline\n\n%s' "$optline")" ] || { cat "$o2/CLAUDE.md"; fail "opt-out mangled an existing CLAUDE.md"; }
git -C "$o2" commit -q -am optout
before="$(cat "$o2/CLAUDE.md")"
bash "$OPT" --repo "$o2" | tail -n 1 | grep -qx 'sdd-optout: already opted out' || fail "second opt-out"
[ "$(cat "$o2/CLAUDE.md")" = "$before" ] || fail "second opt-out changed CLAUDE.md"
o4="$(fresh_repo)"
printf "# Mine\n\nThis repository doesn’t use spec-driven development (sdd).\n" > "$o4/CLAUDE.md"
git -C "$o4" add CLAUDE.md && git -C "$o4" commit -q -m curly
bash "$OPT" --repo "$o4" | tail -n 1 | grep -qx 'sdd-optout: done' || fail "opt-out took a look-alike line for the exact one"
[ -z "$(git -C "$o4" log --oneline -1 -- CLAUDE.md | grep -v curly)" ] || fail "opt-out committed"
o3="$(fresh_repo)"
mkdir -p "$o3/.claude" && echo x > "$o3/.claude/sdd-workflow.md"
expect_exit 1 bash "$OPT" --repo "$o3"
grep -q 'set up for sdd' "$TMP_ROOT/out" || fail "opt-out of an sdd repository not refused"
[ ! -e "$o3/CLAUDE.md" ] || fail "a refused opt-out wrote CLAUDE.md"

# Set up for sdd by its import alone, and a fenced quote that isn't an opt-out.
o6="$(fresh_repo)"
printf '# Mine\n\n@.claude/sdd-workflow.md\n' > "$o6/CLAUDE.md" && git -C "$o6" add -A && git -C "$o6" commit -q -m sdd
expect_exit 1 bash "$OPT" --repo "$o6"
grep -q 'imports .claude/sdd-workflow.md' "$TMP_ROOT/out" || fail "opt-out of a CLAUDE.md that imports the workflow not refused"
o7="$(fresh_repo)"
printf '# Mine\n\n```\n%s\n```\n' "$optline" > "$o7/CLAUDE.md" && git -C "$o7" add -A && git -C "$o7" commit -q -m quote
bash "$OPT" --repo "$o7" | tail -n 1 | grep -qx 'sdd-optout: done' || fail "opt-out took a fenced quote for the line"
# An optout-line.txt checked out with CRLF still matches.
crlf="$TMP_ROOT/crlf.$RANDOM" && mkdir -p "$crlf"
cp "$OPT" "$crlf/" && printf '%s\r\n' "$optline" > "$crlf/optout-line.txt"
bash "$crlf/sdd-optout.sh" --repo "$o2" | tail -n 1 | grep -qx 'sdd-optout: already opted out' || fail "a CRLF optout-line.txt did not match"

# A large file is still read to the end: no early-exit pipe to miss the line.
o11="$(fresh_repo)"
{ printf '# Big\n\n%s\n\n' "$optline"; awk 'BEGIN { for (i = 0; i < 40000; i++) print "filler line " i }'; } > "$o11/CLAUDE.md"
git -C "$o11" add -A && git -C "$o11" commit -q -m big
bash "$OPT" --repo "$o11" | tail -n 1 | grep -qx 'sdd-optout: already opted out' || fail "opt-out missed the line in a large file"
# A ~~~ inside a ``` block doesn't close it: the line after the block is plain text.
o12="$(fresh_repo)"
printf '# Mine\n\n```md\n~~~\n```\n' > "$o12/CLAUDE.md" && git -C "$o12" add -A && git -C "$o12" commit -q -m fences
bash "$OPT" --repo "$o12" >/dev/null && git -C "$o12" commit -q -am optout
bash "$OPT" --repo "$o12" | tail -n 1 | grep -qx 'sdd-optout: already opted out' || fail "opt-out lost track of a fence and added the line twice"
bash "$INIT" --repo "$o12" --no-install >/dev/null
grep -qxF "$optline" "$o12/CLAUDE.md" && fail "init lost track of a fence and kept the opt-out"

# Fences: 4 spaces of indent is code, not a fence; a backtick info string with a backtick isn't
# a fence; a fence left open at the end is refused.
o16="$(fresh_repo)"
printf '# Mine\n\n    ```\n' > "$o16/CLAUDE.md" && git -C "$o16" add -A && git -C "$o16" commit -q -m indented
bash "$OPT" --repo "$o16" >/dev/null && git -C "$o16" commit -q -am optout
bash "$OPT" --repo "$o16" | tail -n 1 | grep -qx 'sdd-optout: already opted out' || fail "opt-out took an indented code line for a fence"
o17="$(fresh_repo)"
printf '# Mine\n\n```a`b\n' > "$o17/CLAUDE.md" && git -C "$o17" add -A && git -C "$o17" commit -q -m infostring
bash "$OPT" --repo "$o17" >/dev/null && git -C "$o17" commit -q -am optout
bash "$OPT" --repo "$o17" | tail -n 1 | grep -qx 'sdd-optout: already opted out' || fail "opt-out took a backtick info string for a fence"
o18="$(fresh_repo)"
printf '# Mine\n\n```\nopen\n' > "$o18/CLAUDE.md" && git -C "$o18" add -A && git -C "$o18" commit -q -m open
expect_exit 1 bash "$OPT" --repo "$o18"
grep -q 'unclosed code fence' "$TMP_ROOT/out" || fail "opt-out appended after an unclosed fence"
pass "sdd-optout adds the exact line once, reads Markdown fences and large files right, and refuses an sdd repository or uncommitted changes"
