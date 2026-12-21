#!/usr/bin/env bash
# Smoke test for handoff.sh: usage errors, note naming and the local exclude, open's order
# and next actions, the state facts, commit's refusals and push, remote, and drop for a local
# note, a pushed one, an unpushed one, and one on main; relay's refusals (after a fetch), its
# clone URL and what it reports left behind; find across worktrees and remote branches, and the
# refusal to act on a checkout around a broken worktree; allowed's trust in the default branch's
# allow rules only. Uses real git repos with a bare origin, offline.
#
#   bash plugins/handoff/scripts/test_handoff.sh

set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
H="$SCRIPT_DIR/handoff.sh"

fail() { echo "FAIL: $*" >&2; exit 1; }
pass() { echo "ok: $*"; }

# Resolved, so paths match what git reports (macOS's temp dir is behind a symlink).
TMP_ROOT="$(cd "$(mktemp -d)" && pwd -P)"
trap 'rm -rf "$TMP_ROOT"' EXIT

expect_exit() {
    local want="$1"; shift
    local got=0
    "$@" >"$TMP_ROOT/out" 2>&1 || got=$?
    [ "$got" = "$want" ] || { cat "$TMP_ROOT/out" >&2; fail "expected exit $want, got $got: $*"; }
}

fresh_repo() {
    local d="$TMP_ROOT/repo.$RANDOM$RANDOM" bare="$TMP_ROOT/origin.$RANDOM$RANDOM.git"
    git init -q --bare "$bare"
    git init -q -b main "$d"
    git -C "$d" config user.email test@example.com
    git -C "$d" config user.name Test
    # The team's global pre-push hook blocks pushes to main; this throwaway repo opts out.
    : > "$d/.allow-push-main"
    echo seed > "$d/README.md"
    git -C "$d" add -A && git -C "$d" commit -q -m seed
    git -C "$d" remote add origin "$bare"
    git -C "$d" push -q -u origin main 2>/dev/null
    printf '%s' "$d"
}

# --- usage -----------------------------------------------------------------------------
expect_exit 2 bash "$H"
expect_exit 2 bash "$H" bogus
r="$(fresh_repo)"
expect_exit 2 bash "$H" drop -C "$r"
expect_exit 2 bash "$H" commit -C "$r" a b
expect_exit 1 bash "$H" state -C "$TMP_ROOT"
expect_exit 1 bash "$H" drop -C "$r" "docs/handoffs/../x.md"
expect_exit 1 bash "$H" drop -C "$r" "notes/x.md"
(cd "$r" && expect_exit 1 bash "$H" state -C "") || fail "an empty -C was taken for none"
pass "usage errors exit 2, outside a repo or a bad note path exits 1"

# --- new: free note names, kept out of git ------------------------------------------------
today="$(date +%Y-%m-%d)"
[ -z "$(bash "$H" open -C "$r")" ] || fail "open in a repo without handoffs"
note="$(bash "$H" new -C "$r")"
[ "$note" = "docs/handoffs/$today.md" ] || fail "first note path: $note"
printf '# Handoff\n\n## Current state\nx\n\n## Next action\n\nRun the\tmigration\n\n## Remaining work\nnone\n' > "$r/$note"
note2="$(bash "$H" new -C "$r")"
[ "$note2" = "docs/handoffs/$today-2.md" ] || fail "second note path: $note2"
[ "$(grep -cxF /docs/handoffs/ "$r/.git/info/exclude")" = 1 ] || fail "exclude entry missing or repeated"
[ -z "$(git -C "$r" status --porcelain -- docs)" ] || fail "a note shows up in git status"
git -C "$r" add -A && git -C "$r" diff --cached --quiet -- docs || fail "git add -A picked up a note"
pass "new picks a free note name and keeps notes out of git"

# --- open ----------------------------------------------------------------------------------
printf '# Handoff 2\n\n## Next action\nSecond\n' > "$r/$note2"
mkdir -p "$r/docs/handoffs"
for f in 2026-01-02.md 2026-01-02-10.md 2025-12-31.md notes.md README.md; do echo x > "$r/docs/handoffs/$f"; done
got="$(bash "$H" open -C "$r" | cut -f 1 | sed 's#docs/handoffs/##' | tr '\n' ' ')"
[ "$got" = "$today-2.md $today.md 2026-01-02-10.md 2026-01-02.md 2025-12-31.md " ] || fail "open order: $got"
[ "$(bash "$H" open -C "$r" | sed -n 2p | cut -f 2)" = "Run the migration" ] || fail "next action: $(bash "$H" open -C "$r")"
[ "$(bash "$H" open -C "$r" | sed -n 3p | cut -f 2)" = "(no next action)" ] || fail "missing next action"
for f in 2026-01-02.md 2026-01-02-10.md 2025-12-31.md; do bash "$H" drop -C "$r" "docs/handoffs/$f" >/dev/null; done
[ ! -e "$r/docs/handoffs/2025-12-31.md" ] || fail "drop left a local note"
expect_exit 1 bash "$H" drop -C "$r" "docs/handoffs/2025-12-31.md"
[ "$(bash "$H" open -C "$r" | cut -f 1 | tr '\n' ' ')" = "$note2 $note " ] || fail "open after drop"
pass "open lists dated notes newest first with their next actions; drop deletes a local note"


# --- state ---------------------------------------------------------------------------------
git -C "$r" checkout -q -b work
echo change >> "$r/README.md"
out="$(CLAUDE_CODE_REMOTE= bash "$H" state -C "$r")"
printf '%s\n' "$out" | grep -qx 'branch: work' || { echo "$out"; fail "state branch"; }
printf '%s\n' "$out" | grep -qx 'upstream: none (this branch exists only here)' || fail "state upstream"
printf '%s\n' "$out" | grep -qx 'cloud: no' || fail "state cloud no"
printf '%s\n' "$out" | grep -q '^uncommitted: [1-9]' || fail "state uncommitted"
out="$(CLAUDE_CODE_REMOTE=true bash "$H" state -C "$r")"
printf '%s\n' "$out" | grep -qx 'cloud: yes' || fail "state cloud yes"
pass "state reports the branch, its upstream, uncommitted files and a cloud session"

# --- commit --------------------------------------------------------------------------------
bash "$H" commit -C "$r" "$note" >/dev/null || { bash "$H" commit -C "$r" "$note"; fail "commit"; }
[ "$(git -C "$r" show --name-only --format= HEAD)" = "$note" ] || fail "commit took more than the note"
git -C "$r" diff --quiet -- README.md && fail "commit swept up an unrelated change"
[ "$(git -C "$r" rev-parse origin/work)" = "$(git -C "$r" rev-parse HEAD)" ] || fail "commit did not push"
out="$(CLAUDE_CODE_REMOTE= bash "$H" state -C "$r")"
printf '%s\n' "$out" | grep -qx 'upstream: origin/work' || { echo "$out"; fail "push did not set the upstream"; }
git -C "$r" stash -q && git -C "$r" checkout -q main
expect_exit 1 bash "$H" commit -C "$r" "$note2"
grep -q "won't commit a handoff on main" "$TMP_ROOT/out" || fail "commit on main not refused"
pass "commit takes only the note, pushes, and refuses main"

# --- remote: notes on other branches -------------------------------------------------------
out="$(bash "$H" remote -C "$r")"
[ "$out" = "$(printf 'work\t%s\tRun the migration' "$note")" ] \
    || { echo "$out"; fail "remote did not find exactly the note on origin/work"; }
pass "remote lists notes committed on remote branches"

# --- drop a committed note -----------------------------------------------------------------
git -C "$r" checkout -q work && git -C "$r" stash pop -q
bash "$H" drop -C "$r" "$note" >/dev/null || { bash "$H" drop -C "$r" "$note"; fail "drop"; }
[ ! -e "$r/$note" ] || fail "drop left the committed note"
[ "$(git -C "$r" show --name-status --format= HEAD)" = "$(printf 'D\t%s' "$note")" ] || fail "drop commit holds more than the deletion"
git -C "$r" diff --quiet -- README.md && fail "drop swept up an unrelated change"
[ "$(git -C "$r" rev-parse origin/work)" = "$(git -C "$r" rev-parse HEAD)" ] || fail "drop did not push"
[ -z "$(git -C "$r" diff --name-only main origin/work -- docs)" ] || fail "the note still differs from main"
[ -z "$(bash "$H" remote -C "$r")" ] || fail "remote still lists a dropped note"
pass "drop commits and pushes the deletion of a committed note, so the branch matches main"

# --- drop: a committed note that was never pushed, and one on main --------------------------
printf '# Local\n' > "$r/docs/handoffs/2026-02-01.md"
git -C "$r" add -f docs/handoffs/2026-02-01.md && git -C "$r" commit -q -m local -- docs/handoffs/2026-02-01.md
before="$(git -C "$r" rev-parse origin/work)"
bash "$H" drop -C "$r" docs/handoffs/2026-02-01.md >/dev/null
[ "$(git -C "$r" rev-parse origin/work)" = "$before" ] || fail "drop pushed a note that was never on the upstream"
git -C "$r" stash -q && git -C "$r" checkout -q main
printf '# Merged\n' > "$r/docs/handoffs/2026-03-01.md"
git -C "$r" add -f docs/handoffs/2026-03-01.md && git -C "$r" commit -q -m merged -- docs/handoffs/2026-03-01.md
head_before="$(git -C "$r" rev-parse HEAD)"
bash "$H" drop -C "$r" docs/handoffs/2026-03-01.md > "$TMP_ROOT/out"
grep -q 'first commit of the next work branch' "$TMP_ROOT/out" || fail "drop on main didn't say where the deletion goes"
[ "$(git -C "$r" rev-parse HEAD)" = "$head_before" ] || fail "drop committed on main"
[ "$(git -C "$r" diff --cached --name-status)" = "$(printf 'D\tdocs/handoffs/2026-03-01.md')" ] || fail "drop on main didn't stage the deletion"
pass "drop pushes only a note the upstream has, and stages the deletion on main"

# --- relay: refusals, then the facts for create_session --------------------------------------
git -C "$r" checkout -q work && git -C "$r" stash pop -q
rn="docs/handoffs/2026-04-01.md"
printf '# Relay\n\n## Next action\nGo\n' > "$r/$rn"
expect_exit 1 env CLAUDE_CODE_REMOTE= bash "$H" relay -C "$r" "$rn"
grep -q 'not a cloud session' "$TMP_ROOT/out" || fail "relay outside a cloud session not refused"
expect_exit 1 env CLAUDE_CODE_REMOTE=true bash "$H" relay -C "$r" "$rn"
grep -q 'is not committed' "$TMP_ROOT/out" || fail "relay with an uncommitted note not refused"
grep -q 'uncommitted changes would be lost' "$TMP_ROOT/out" || fail "relay with uncommitted changes not refused"
git -C "$r" commit -q -am "wip"
git -C "$r" add -f "$rn" && git -C "$r" commit -q -m relay -- "$rn"
expect_exit 1 env CLAUDE_CODE_REMOTE=true bash "$H" relay -C "$r" "$rn"
grep -q '[0-9] commit(s) not pushed' "$TMP_ROOT/out" || fail "relay with unpushed commits not refused"
git -C "$r" push -q
# Someone else pushes to origin/work: relay has to fetch to notice.
other="$TMP_ROOT/other.$RANDOM"
git clone -q "$(git -C "$r" remote get-url origin)" "$other" 2>/dev/null
git -C "$other" checkout -q work && echo more > "$other/more.txt" && git -C "$other" add more.txt \
    && git -C "$other" -c user.email=o@example.com -c user.name=O commit -q -m more && git -C "$other" push -q 2>/dev/null
expect_exit 1 env CLAUDE_CODE_REMOTE=true bash "$H" relay -C "$r" "$rn"
grep -q '1 commit(s) this checkout lacks' "$TMP_ROOT/out" || fail "relay did not fetch before checking for unpulled commits"
git -C "$r" pull -q --no-rebase 2>/dev/null
# A branch tracking another name on origin: the new session would clone the wrong branch.
git -C "$r" branch -q --set-upstream-to=origin/main
expect_exit 1 env CLAUDE_CODE_REMOTE=true bash "$H" relay -C "$r" "$rn"
grep -q 'tracks origin/main, but the new session clones origin/work' "$TMP_ROOT/out" || fail "relay accepted a mismatched upstream"
git -C "$r" branch -q --set-upstream-to=origin/work
echo scratch > "$r/scratch.txt"
wt="$TMP_ROOT/wt.$RANDOM"
git -C "$r" worktree add -q --detach "$wt" HEAD
echo dirty > "$wt/dirty.txt"
out="$(CLAUDE_CODE_REMOTE=true bash "$H" relay -C "$r" "$rn")" || { echo "$out"; fail "relay refused a pushed branch"; }
printf '%s\n' "$out" | grep -qx 'branch: work' || { echo "$out"; fail "relay branch"; }
printf '%s\n' "$out" | grep -qx "head: $(git -C "$r" rev-parse HEAD)" || fail "relay head"
printf '%s\n' "$out" | grep -qx "prompt: /handoff:pickup $rn" || fail "relay prompt"
printf '%s\n' "$out" | grep -qx 'shallow: no' || fail "relay shallow"
printf '%s\n' "$out" | grep -qx 'left behind: 6' || { echo "$out"; fail "relay left-behind count"; }
printf '%s\n' "$out" | grep -qx '  untracked: scratch.txt' || fail "relay did not report an untracked file"
printf '%s\n' "$out" | grep -qx "  ignored: $note2" || { echo "$out"; fail "relay did not report another local note"; }
printf '%s\n' "$out" | grep -qx '  branch: main (1 commit(s) on no remote)' || { echo "$out"; fail "relay did not report unpushed commits on another branch"; }
printf '%s\n' "$out" | grep -qx "  worktree: $wt at $(git -C "$wt" rev-parse --short HEAD), 1 uncommitted" || { echo "$out"; fail "relay did not report a dirty worktree"; }
for i in $(seq 1 25); do echo x > "$r/many.$i"; done
out="$(CLAUDE_CODE_REMOTE=true bash "$H" relay -C "$r" "$rn")"
[ "$(printf '%s\n' "$out" | grep -c '^  ')" = 21 ] || { echo "$out"; fail "relay did not cap the left-behind list at 20"; }
printf '%s\n' "$out" | grep -qx '  ... and 11 more' || { echo "$out"; fail "relay did not say how many more were left behind"; }
rm -f "$r"/many.*
printf '%s\n' "$out" | grep -q "untracked: $rn" && fail "relay reported the note as untracked"
bare="$(git -C "$r" remote get-url origin)"
for pair in "git@github.com:o/r.git|https://github.com/o/r" \
            "ssh://git@github.com/o/r.git|https://github.com/o/r" \
            "https://x-access-token:t@github.com/o/r.git|https://github.com/o/r" \
            "http://local_proxy@127.0.0.1:41234/git/o/r|https://github.com/o/r" \
            "http://localhost:3000/git/team/r|http://localhost:3000/git/team/r" \
            "https://github.com/o/r|https://github.com/o/r"; do
    git -C "$r" remote set-url origin "${pair%%|*}"
    git -C "$r" config "url.$bare.insteadOf" "${pair%%|*}"
    got="$(CLAUDE_CODE_REMOTE=true bash "$H" relay -C "$r" "$rn" | sed -n 's/^source_url: //p')"
    [ "$got" = "${pair##*|}" ] || fail "clone url for ${pair%%|*}: $got"
done
git -C "$r" remote set-url origin "$bare"
# A branch named like a tracked file still gets its unpushed commits counted.
git -C "$r" branch -q README.md main
out="$(CLAUDE_CODE_REMOTE=true bash "$H" relay -C "$r" "$rn" 2>&1)"
printf '%s\n' "$out" | grep -qx '  branch: README.md (1 commit(s) on no remote)' || { echo "$out"; fail "relay miscounted a branch named like a file"; }
git -C "$r" branch -q -D README.md
# A branch that shares its name with a tag still gets its unpushed commits counted.
git -C "$r" branch -q dup main && git -C "$r" tag dup main
out="$(CLAUDE_CODE_REMOTE=true bash "$H" relay -C "$r" "$rn" 2>&1)"
printf '%s\n' "$out" | grep -qx '  branch: dup (1 commit(s) on no remote)' || { echo "$out"; fail "relay miscounted a branch that shares a tag's name"; }
git -C "$r" branch -q -D dup && git -C "$r" tag -d dup >/dev/null
# Run from the linked worktree: the main checkout is the one left behind, not this one.
git -C "$wt" checkout -q -b wt-work && git -C "$wt" push -q -u origin wt-work 2>/dev/null
git -C "$wt" add -f "$rn" 2>/dev/null || true
out="$(CLAUDE_CODE_REMOTE=true bash "$H" relay -C "$wt" "$rn" 2>&1)" || true
printf '%s\n' "$out" | grep -q "worktree: $wt " && { echo "$out"; fail "relay from a linked worktree listed itself as left behind"; }
printf '%s\n' "$out" | grep -q "^  worktree: $r at " || { echo "$out"; fail "relay from a linked worktree did not report the main checkout"; }
git -C "$r" checkout -q main
expect_exit 1 env CLAUDE_CODE_REMOTE=true bash "$H" relay -C "$r" "$rn"
grep -q 'on main' "$TMP_ROOT/out" || fail "relay on main not refused"
grep -q 'cannot fetch' "$TMP_ROOT/out" && fail "relay fetched for a run it had already refused"
# A bare repository with linked worktrees: the bare repository is no worktree to report.
bare2="$TMP_ROOT/bare2.$RANDOM.git"
git clone -q --bare "$bare" "$bare2" 2>/dev/null
git -C "$bare2" worktree add -q "$TMP_ROOT/bw1.$RANDOM" work 2>/dev/null
bw1="$(git -C "$bare2" worktree list --porcelain | awk '/^worktree / { p = substr($0, 10) } END { print p }')"
out="$(CLAUDE_CODE_REMOTE= bash "$H" state -C "$bw1")"
printf '%s\n' "$out" | grep -qx 'other worktrees: 0' || { echo "$out"; fail "state listed a bare repository as a worktree"; }
out="$(CLAUDE_CODE_REMOTE= bash "$H" state -C "$r")"
printf '%s\n' "$out" | grep -qx "  $wt $(git -C "$wt" rev-parse --short HEAD)" || { echo "$out"; fail "state dropped a worktree's sha"; }
# A nested worktree that lost its .git file: no sha borrowed from the checkout around it.
git -C "$r" worktree add -q -b nested "$r/wts/x" HEAD 2>/dev/null && rm -f "$r/wts/x/.git"
out="$(CLAUDE_CODE_REMOTE= bash "$H" state -C "$r")"
printf '%s\n' "$out" | grep -qx "  $r/wts/x ?" || { echo "$out"; fail "state gave a broken worktree the enclosing repository's sha"; }
rm -rf "$r/wts" && git -C "$r" worktree prune
pass "relay refuses outside the cloud, on main, and with unsaved work, and reports what stays behind"

# --- find: this checkout's notes, other worktrees', and remote branches' ----------------------
# expect_rows <what> <dir> [=<note>] <row>...: find in <dir>, for <note> if given, exits 0, says
# nothing on stderr (unless ERR_OK is set) and prints exactly these rows.
expect_rows() {
    local what="$1" dir="$2" got want="" row note=""
    shift 2
    case "${1:-}" in =*) note="${1#=}"; shift ;; esac
    for row in "$@"; do want="$want$row"$'\n'; done
    bash "$H" find -C "$dir" ${note:+"$note"} > "$TMP_ROOT/rows" 2>"$TMP_ROOT/err" || { cat "$TMP_ROOT/err" >&2; fail "find, $what: failed"; }
    [ -n "${ERR_OK:-}" ] || [ ! -s "$TMP_ROOT/err" ] || { cat "$TMP_ROOT/err" >&2; fail "find, $what: wrote to stderr"; }
    got="$(cat "$TMP_ROOT/rows"; echo x)"
    [ "$got" = "${want}x" ] || { printf 'got:\n%s\nwant:\n%s\n' "${got%x}" "$want" >&2; fail "find, $what"; }
}
# find_fails <what> <dir> <note> <message>
find_fails() {
    expect_exit 1 bash "$H" find -C "$2" "$3"
    grep -qF "$4" "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "find, $1: wrong message"; }
}
put() { mkdir -p "${1%/*}" && printf '## Next action\n%s\n' "$2" > "$1"; }
# unput <checkout> <note>...: :? stops the test rather than remove from an empty path.
unput() { local d="${1:?}" n; shift; for n in "$@"; do rm -- "${d:?}/${n:?}"; done; }
# The `committed <blob>` column of a note in the checkout $1.
blob() { printf 'committed %.7s' "$(git -C "$1" rev-parse "HEAD:$2")"; }
T=$'\t'
D=docs/handoffs
n1="$D/2026-05-01.md"
r="$(fresh_repo)"
expect_exit 2 bash "$H" find -C "$r" a b
expect_exit 2 bash "$H" open -C "$r" extra
expect_exit 0 bash "$H" open -C "$r"
expect_rows "with no other worktree" "$r"
mkdir "$r/sub" && echo x > "$r/sub/x" && git -C "$r" add sub && git -C "$r" commit -q -m sub && git -C "$r" push -q 2>/dev/null
lw="$TMP_ROOT/linked tree.$RANDOM"
git -C "$r" worktree add -q -b side "$lw" 2>/dev/null
before="$(cat "$r/.git/info/exclude")"
expect_rows "with no notes anywhere" "$lw"
[ ! -e "$r/docs" ] && [ ! -e "$lw/docs" ] || fail "find created a folder"
[ "$(cat "$r/.git/info/exclude")" = "$before" ] || fail "find changed the exclude list"
mkdir -p "$r/$D/2026-04-30.md"
put "$r/$n1" "Main old"
put "$r/$D/2026-05-01-2.md" 'Open C:\new'
put "$r/$D/custom.md" Custom
main_new="$r${T}main${T}$D/2026-05-01-2.md${T}local${T}Open C:\\new"
main_old="$r${T}main${T}$n1${T}local${T}Main old"
expect_rows "the main checkout's notes from a linked worktree" "$lw" "$main_new" "$main_old"
(cd "$lw/sub" && bash "$H" find) > "$TMP_ROOT/out" 2>&1
[ "$(cat "$TMP_ROOT/out")" = "$main_new"$'\n'"$main_old" ] || { cat "$TMP_ROOT/out"; fail "find from a subdirectory, without -C"; }
[ -z "$(bash "$H" open -C "$lw")" ] || fail "open listed another worktree's note"
# This checkout's notes come first; a note of the same name in another worktree still shows.
put "$lw/$n1" Side
side="$lw${T}side${T}$n1${T}local${T}Side"
here_old="here${T}main${T}$n1${T}local${T}Main old"
expect_rows "this checkout's notes, then a linked worktree's" "$r" \
    "here${T}main${T}$D/2026-05-01-2.md${T}local${T}Open C:\\new" "$here_old" "$side"
third="$TMP_ROOT/third.$RANDOM"
git -C "$r" worktree add -q -b third "$third" 2>/dev/null
expect_rows "notes in two other worktrees" "$third" "$main_new" "$main_old" "$side"
# A named note: that one or none. A full path names its worktree too.
expect_rows "a name" "$r" "=$n1" "$here_old" "$side"
expect_rows "a bare file name, in two other worktrees" "$third" "=2026-05-01.md" "$main_old" "$side"
expect_rows "a name without a date" "$third" "=$D/custom.md" "$r${T}main${T}$D/custom.md${T}local${T}Custom"
expect_rows "a full path to this checkout" "$r" "=$r/$n1" "$here_old"
expect_rows "a full path to another worktree" "$r" "=$lw/$n1" "$side"
expect_rows "a path with backslashes" "$r" "=$(printf '%s' "$lw/$n1" | tr / '\\')" "$side"
(cd "$lw/sub" && bash "$H" find "../$n1") > "$TMP_ROOT/out" 2>&1 || true
[ "$(cat "$TMP_ROOT/out")" = "here${T}side${T}$n1${T}local${T}Side" ] || { cat "$TMP_ROOT/out"; fail "find with a relative path"; }
find_fails "an unknown name" "$r" "$D/2020-01-01.md" "no note $D/2020-01-01.md"
find_fails "a full path to no note" "$r" "$lw/$D/2020-01-01.md" "no such note in this repository's worktrees"
find_fails "a full path outside the repository" "$r" "$TMP_ROOT/other/$n1" "no such note in this repository's worktrees"
find_fails "something that is no note" "$r" "fix the login bug" "a note must be a .md file"
git -C "$r" worktree remove "$third"
# drop and new act on the worktree -C names, wherever they run from, and however it is written.
ln -s "$lw" "$TMP_ROOT/link"
[ "$(bash "$H" open -C "$TMP_ROOT/link/")" = "$n1${T}Side" ] || fail "-C through a symlink with a trailing slash"
(cd "$r" && bash "$H" drop -C "$lw" "$n1" >/dev/null) || fail "drop in another worktree"
[ ! -e "$lw/$n1" ] || fail "drop -C left the other worktree's note"
[ -e "$r/$n1" ] || fail "drop -C deleted this checkout's note of the same name"
rmdir "${lw:?}/${D:?}"
day="$(date +%Y-%m-%d)"; note="$(cd "$r" && bash "$H" new -C "$lw")"
case "$note" in "$D/$day.md"|"$D/$(date +%Y-%m-%d).md") ;; *) fail "new -C printed $note" ;; esac
echo x > "$lw/$note" || fail "new -C did not prepare the other worktree"
[ -z "$(git -C "$lw" status --porcelain)" ] || fail "a note in a linked worktree shows up in git status"
unput "$lw" "$note"
unput "$r" "$n1" "$D/2026-05-01-2.md" "$D/custom.md"
# Committed notes: every branch cut from theirs has a copy, with the same blob. A note that is
# only staged isn't committed.
c1="$D/2026-05-03.md"; c2="$D/2026-05-04.md"; c3="$D/2026-05-05.md"
put "$lw/$c1" One; put "$lw/$c2" Two; put "$lw/$c3" Staged
for n in "$c1" "$c2"; do (cd "$r" && bash "$H" commit -C "$lw" "$n" >/dev/null 2>&1) || fail "commit -C in a linked worktree"; done
git -C "$lw" add -f "$c3"
[ "$(git -C "$r" rev-parse origin/side)" = "$(git -C "$lw" rev-parse HEAD)" ] || fail "commit -C did not push the other branch"
cut="$TMP_ROOT/xcut.$RANDOM" # git lists linked worktrees by path: after $lw
git -C "$lw" worktree add -q -b cut "$cut" side 2>/dev/null
b1="$(blob "$lw" "$c1")"; b2="$(blob "$lw" "$c2")"
[ "$b1" != "$b2" ] || fail "test setup: two notes with one blob"
expect_rows "committed notes, their copies, and the remote branch's" "$r" \
    "$lw${T}side${T}$c3${T}local${T}Staged" "$lw${T}side${T}$c2${T}$b2${T}Two" "$lw${T}side${T}$c1${T}$b1${T}One" \
    "$cut${T}cut${T}$c2${T}$b2${T}Two" "$cut${T}cut${T}$c1${T}$b1${T}One" \
    "remote${T}side${T}$c2${T}$b2${T}Two" "remote${T}side${T}$c1${T}$b1${T}One"
git -C "$lw" rm -q --cached "$c3" && unput "$lw" "$c3"
# A committed note that was edited since is no copy of the others.
put "$lw/$c2" "Two, edited"
expect_rows "a committed note edited since" "$r" "=$c2" "$lw${T}side${T}$c2${T}edited${T}Two, edited" \
    "$cut${T}cut${T}$c2${T}$b2${T}Two" "remote${T}side${T}$c2${T}$b2${T}Two"
put "$lw/$c2" Two
# A wildcard would reach every committed note.
expect_exit 1 bash "$H" drop -C "$lw" "$D/2026*.md"
[ -e "$lw/$c1" ] && [ -e "$lw/$c2" ] || fail "drop deleted the notes a wildcard matches"
(cd "$r" && bash "$H" drop -C "$lw" "$c1" >/dev/null 2>&1) || fail "drop -C of a committed note"
[ "$(git -C "$r" rev-parse origin/side)" = "$(git -C "$lw" rev-parse HEAD)" ] || fail "drop -C did not push the other branch"
expect_rows "the copy of a dropped note" "$r" "=$c1" "$cut${T}cut${T}$c1${T}$b1${T}One"
git -C "$r" worktree remove --force "$cut"
(cd "$r" && bash "$H" drop -C "$lw" "$c2" >/dev/null 2>&1)
# Only a remote branch has it; and remote branches that can't be fetched are reported.
git -C "$r" checkout -q -b away && put "$r/$c1" Away && bash "$H" commit -C "$r" "$c1" >/dev/null 2>&1
away="remote${T}away${T}$c1${T}$(blob "$r" "$c1")${T}Away"
git -C "$r" checkout -q main
expect_rows "a note on a remote branch" "$r" "$away"
expect_rows "a named note on a remote branch" "$r" "=$c1" "$away"
# A clone that fetches only some branches doesn't see it, and says so.
git clone -q --single-branch --branch main "$(git -C "$r" remote get-url origin)" "$TMP_ROOT/single"
ERR_OK=1 expect_rows "in a single-branch clone" "$TMP_ROOT/single"
grep -q "fetches only some of origin's branches" "$TMP_ROOT/err" || fail "find hid that it searched only some branches"
bash "$H" remote -C "$TMP_ROOT/single" 2>&1 | grep -q "fetches only some of origin's branches" || fail "remote hid that it searched only some branches"
git -C "$r" push -q origin --delete away 2>/dev/null
url="$(git -C "$r" remote get-url origin)"
git -C "$r" remote set-url origin "$TMP_ROOT/gone.git"
ERR_OK=1 expect_rows "with origin out of reach" "$r"
grep -q 'remote branches not searched' "$TMP_ROOT/err" || fail "find hid that origin is out of reach"
git -C "$r" remote set-url origin "$url"
# From here on this checkout has a note, so find leaves the remote branches alone.
put "$r/$n1" Main
here="here${T}main${T}$n1${T}local${T}Main"
# A detached HEAD, at another commit than the main checkout's.
git -C "$lw" checkout -q --detach
put "$lw/$n1" Side
sha="$(git -C "$lw" rev-parse --short HEAD)"
[ "$sha" != "$(git -C "$r" rev-parse --short HEAD)" ] || fail "test setup: both checkouts are at the same commit"
side="$lw${T}(detached at $sha)${T}$n1${T}local${T}Side"
expect_rows "a detached HEAD" "$r" "$here" "$side"
out="$(bash "$H" state -C "$lw")"
printf '%s\n' "$out" | grep -qxF "branch: (detached at $sha)" || { echo "$out"; fail "state on a detached HEAD"; }
# An unreadable index in one worktree doesn't hide the next one's notes.
bad="$TMP_ROOT/bad.$RANDOM" # before "linked tree"
git -C "$r" worktree add -q -b bad "$bad" 2>/dev/null && put "$bad/$n1" Bad
echo junk > "$(git -C "$bad" rev-parse --absolute-git-dir)/index"
expect_rows "a worktree with a broken index" "$r" "$here" "$bad${T}bad${T}$n1${T}local${T}Bad" "$side"
unput "$bad" "$n1"
# A worktree nested in the main checkout that is no checkout any more, for which git answers with
# the main checkout: its note is listed as such, and nothing run on it or in it touches the main
# checkout's note of the same name. (Its folder is named to come after "$lw" or not: sorted.)
git -C "$r" worktree add -q -b nested "$r/a/x" 2>/dev/null && unput "$r/a/x" .git
put "$r/a/x/$n1" Lost
lost="$r/a/x${T}?${T}$n1${T}?${T}Lost"
nested_is_lost() {
    local what="$1" c d
    bash "$H" find -C "$r" > "$TMP_ROOT/rows" 2>&1 || fail "find, $what: failed"
    [ "$(sort "$TMP_ROOT/rows")" = "$(printf '%s\n' "$here" "$lost" "$side" | sort)" ] || { cat "$TMP_ROOT/rows"; fail "find, $what"; }
    for c in "drop $n1" "commit $n1" new open state find; do
        # shellcheck disable=SC2086
        set -- $c
        expect_exit 1 bash "$H" "$1" -C "$r/a/x" ${2:+"$2"}
        for d in "$r/a/x" "$r/a/x/sub"; do
            (cd "$d" && expect_exit 1 bash "$H" "$1" ${2:+"$2"}) || fail "$1 ran in $d"
            (cd "$d" && expect_exit 1 bash "$H" "$1" -C . ${2:+"$2"}) || fail "$1 -C . ran in $d"
        done
    done
    [ -e "$r/$n1" ] || fail "the main checkout's note was deleted from a broken worktree"
}
nested_is_lost "a worktree without .git"
mkdir "$r/a/x/.git"
nested_is_lost "a worktree with an empty .git folder"
rmdir "${r:?}/a/x/.git" && echo "gitdir: $TMP_ROOT/nowhere" > "$r/a/x/.git"
nested_is_lost "a worktree whose .git points nowhere"
[ -n "$(cd "$r/sub" && bash "$H" open)" ] || fail "open refused an ordinary subdirectory"
# Left over from a worktree that git has forgotten, such as by a `git worktree remove` that
# couldn't delete everything.
unput "$r/a/x" .git && git -C "$r" worktree prune
for d in "$r/a/x" "$r/a/x/sub"; do
    (cd "$d" && expect_exit 1 bash "$H" find && expect_exit 1 bash "$H" drop "$n1") || fail "find or drop ran in a leftover folder"
done
[ -e "$r/$n1" ] || fail "the main checkout's note was deleted from a leftover folder"
# The folder reused by an unrelated repository: its notes are not this repository's.
git -C "$r" worktree add -q -f -b reused "$r/a/y" 2>/dev/null && put "$r/a/y/$n1" Foreign
unput "$r/a/y" .git && git init -q -b foreign "$r/a/y"
expect_rows "an unrelated repository's notes" "$r" "$here" "$side"
rm -rf "${r:?}/a"
# Worktrees whose folder is gone, still registered with git.
rm -rf "${lw:?}"
git -C "$r" worktree list | grep -qF "$lw" || fail "test setup: the removed worktree is not registered"
expect_rows "a removed worktree folder" "$r" "$here"
out="$(bash "$H" state -C "$r")"
printf '%s\n' "$out" | grep -qxF "  $lw ?" || { echo "$out"; fail "state dropped a removed worktree"; }
# A bare repository's worktrees see each other.
bw2="$TMP_ROOT/bw2.$RANDOM"
git -C "$bare2" worktree add -q -b bw2 "$bw2" work 2>/dev/null
git -C "$bare2" config remote.origin.fetch '+refs/heads/*:refs/remotes/origin/*'
put "$bw1/$D/2026-05-06.md" Bare
expect_rows "a bare repository's worktree" "$bw2" =2026-05-06.md "$bw1${T}work${T}$D/2026-05-06.md${T}local${T}Bare"
# A separate git directory, which git lists where the main checkout should be: say that it wasn't
# searched, but not from the main checkout itself. (A submodule's is the same.)
git init -q -b main --separate-git-dir "$TMP_ROOT/sep.git" "$TMP_ROOT/sep"
git -C "$TMP_ROOT/sep" -c user.email=t@example.com -c user.name=T commit -q --allow-empty -m seed
put "$TMP_ROOT/sep/$n1" Sep
expect_rows "a main checkout with a separate git directory" "$TMP_ROOT/sep" "here${T}main${T}$n1${T}local${T}Sep"
out="$(bash "$H" state -C "$TMP_ROOT/sep")"
printf '%s\n' "$out" | grep -qx 'other worktrees: 0' || { echo "$out"; fail "state counted the checkout's own git directory"; }
git -C "$TMP_ROOT/sep" worktree add -q -b sepw "$TMP_ROOT/sepw" 2>/dev/null
git -C "$TMP_ROOT/sep" worktree add -q -b sepx "$TMP_ROOT/sepx" 2>/dev/null
put "$TMP_ROOT/sepx/$n1" Next
ERR_OK=1 expect_rows "a separate git directory" "$TMP_ROOT/sepw" "$TMP_ROOT/sepx${T}sepx${T}$n1${T}local${T}Next"
grep -qF "not searched for notes: $TMP_ROOT/sep.git" "$TMP_ROOT/err" || fail "find missed a main checkout silently"
# An emptied submodule folder: git answers with the checkout around it there too.
git -C "$r" -c protocol.file.allow=always submodule --quiet add -b main "$(git -C "$r" remote get-url origin)" module 2>/dev/null
git -C "$r" submodule --quiet deinit -f module 2>/dev/null
[ -d "$r/module" ] && [ ! -e "$r/module/.git" ] || fail "test setup: the submodule was not emptied"
(cd "$r/module" && expect_exit 1 bash "$H" drop "$n1") || fail "drop ran in an emptied submodule"
[ -e "$r/$n1" ] || fail "the superproject's note was deleted from an emptied submodule"
# A note with Windows line endings.
mkdir -p "$TMP_ROOT/sepw/$D" && printf '## Next action\r\n\r\nRun it\r\n' > "$TMP_ROOT/sepw/$n1"
[ "$(bash "$H" open -C "$TMP_ROOT/sepw")" = "$n1${T}Run it" ] || fail "next action of a note with Windows line endings"
pass "find lists the notes of every worktree and remote branch, and nothing acts on an enclosing checkout"

# --- allowed: only the default branch's allow rules, only plain commands ---------------------
r="$(fresh_repo)"
mkdir -p "$r/.claude"
cat > "$r/.claude/settings.json" <<'JSON'
{"permissions": {"allow": ["Bash(npm ci:*)", "Bash(git checkout -B *)", "Bash(git status)"],
                 "deny": ["Bash(npm ci --danger:*)"]}}
JSON
git -C "$r" add -A && git -C "$r" commit -q -m settings && git -C "$r" push -q origin main 2>/dev/null
git -C "$r" checkout -q -b work
# The work branch widens the allow list; a note's author could do the same, so it must not count.
sed -i.bak 's/"Bash(git status)"/"Bash(git status)", "Bash(curl:*)"/' "$r/.claude/settings.json" && rm -f "$r/.claude/settings.json.bak"
git -C "$r" commit -q -am widen
a() { bash "$H" allowed -C "$r" "$1"; }
[ "$(a 'npm ci --ignore-scripts')" = ask ] || fail "allowed: an option in the wildcard part"
[ "$(a 'git checkout -B work --orphan')" = ask ] || fail "allowed: an option after a space-star prefix"
[ "$(a 'npm ci')" = allowed ] || fail "allowed: the bare prefix"
[ "$(a 'git checkout -B work origin/work')" = allowed ] || fail "allowed: a space-star rule"
[ "$(a 'git status')" = allowed ] || fail "allowed: an exact rule"
[ "$(a 'git status -s')" = ask ] || fail "allowed: an exact rule matched a longer command"
[ "$(a 'npm cix')" = ask ] || fail "allowed: a prefix matched mid-word"
[ "$(a 'npm ci && curl http://x')" = ask ] || fail "allowed: shell syntax after an allowed prefix"
[ "$(a 'npm ci $(id)')" = ask ] || fail "allowed: a substitution"
[ "$(a 'npm ci --danger now')" = ask ] || fail "allowed: a deny rule"
[ "$(a 'npm ci pwa')" = allowed ] || fail "allowed: a plain argument in the wildcard part"
[ "$(a 'curl http://x')" = ask ] || fail "allowed: a rule only the work branch has"
r2="$(fresh_repo)"
[ "$(bash "$H" allowed -C "$r2" 'npm ci')" = ask ] || fail "allowed: no settings on the default branch"
expect_exit 2 bash "$H" allowed -C "$r"
pass "allowed trusts only the default branch's rules, whole commands, and no shell syntax"

echo "all handoff tests passed"
