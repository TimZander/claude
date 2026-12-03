#!/usr/bin/env bash
# sdd smoke test, area default-branch: sdd-default-branch.sh: origin's answer, else origin/HEAD, else main.
# Run it through the runner: bash plugins/sdd/scripts/test_sdd.sh default-branch
set -euo pipefail
. "$(dirname "$0")/lib.sh"

# --- sdd-default-branch.sh: origin's answer, else the clone's origin/HEAD, else main ---------
# Each scenario gets its own origin and clone, so no assertion depends on an earlier one.
DB="$SCRIPT_DIR/sdd-default-branch.sh"
db_run() {
    local dir="$1"; shift
    db_status=0
    db_out="$(cd "$dir" && bash "$DB" "$@" 2>"$TMP_ROOT/db.err")" || db_status=$?
}
# db_expect <dir> <default> <source> <reason> <what>: exit 0 and exactly those three lines.
db_expect() {
    db_run "$1"
    [ "$db_status" -eq 0 ] || { cat "$TMP_ROOT/db.err" >&2; fail "$5: exit $db_status"; }
    [ "$db_out" = "$(printf 'default=%s\nsource=%s\nreason=%s' "$2" "$3" "$4")" ] \
        || fail "$5: got $(printf '%s' "$db_out" | tr '\n' ' ')"
}
# db_pair: a bare origin ($db_origin, HEAD -> main) and a clone of it ($db_clone).
db_pair() {
    db_origin="$TMP_ROOT/db-origin.$RANDOM$RANDOM.git"
    git clone -q --bare "$(fresh_repo)" "$db_origin"
    db_clone="$TMP_ROOT/db-clone.$RANDOM$RANDOM"
    git clone -q "$db_origin" "$db_clone"
}
# Points origin's HEAD at a new branch with an odd name (git refuses it in `git branch`).
db_origin_head() {
    git -C "$db_origin" update-ref "refs/heads/$1" "$(git -C "$db_origin" rev-parse main)"
    git -C "$db_origin" symbolic-ref HEAD "refs/heads/$1"
}

db_pair
db_expect "$db_clone" main origin none "default branch not read from origin"
mkdir -p "$db_clone/sub/dir"
db_expect "$db_clone/sub/dir" main origin none "not read from a subdirectory"
# The default branch is renamed on origin; the clone's origin/HEAD still names main.
git -C "$db_origin" branch -q -m main trunk
[ "$(git -C "$db_origin" symbolic-ref HEAD)" = refs/heads/trunk ] || fail "test setup: origin's HEAD did not follow the rename"
[ "$(git -C "$db_clone" symbolic-ref refs/remotes/origin/HEAD)" = refs/remotes/origin/main ] || fail "test setup: clone's origin/HEAD moved"
db_expect "$db_clone" trunk origin none "a stale origin/HEAD won over origin"
pass "sdd-default-branch reads origin's HEAD, from anywhere in the clone, over a stale origin/HEAD"

# origin answers with a name that isn't a plain branch: main, as start-work does, never the
# clone's guess (dev here, so the two can't be confused).
for odd in '-x' '+x' '$(id)' 'a;b'; do
    db_pair
    git -C "$db_clone" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/dev
    db_origin_head "$odd"
    db_expect "$db_clone" main fallback invalid-name "origin's name '$odd' was not refused"
done
# origin answers with no symref (a detached HEAD): the clone's origin/HEAD.
db_pair
git -C "$db_clone" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/dev
git -C "$db_origin" update-ref --no-deref HEAD "$(git -C "$db_origin" rev-parse main)"
db_expect "$db_clone" dev clone no-symref "a detached origin HEAD did not fall back to origin/HEAD"
pass "sdd-default-branch refuses origin's names that aren't plain branches, and uses origin/HEAD when origin names none"

db_pair
git -C "$db_clone" remote set-url origin "$TMP_ROOT/no-such-origin.git"
db_expect "$db_clone" main clone unreachable "unreachable origin did not fall back to origin/HEAD"
git -C "$db_clone" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/dev
db_expect "$db_clone" dev clone unreachable "origin/HEAD not used"
for odd in '-x' '+x' '$(id)'; do
    git -C "$db_clone" symbolic-ref refs/remotes/origin/HEAD "refs/remotes/origin/$odd"
    db_expect "$db_clone" main fallback unreachable "origin/HEAD '$odd' was used"
done
git -C "$db_clone" symbolic-ref refs/remotes/origin/HEAD refs/heads/main
db_expect "$db_clone" main fallback unreachable "an origin/HEAD outside refs/remotes/origin/ was used"
git -C "$db_clone" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/dev
git -C "$db_clone" remote rename origin upstream
# A leftover origin/HEAD is still the clone's answer, as in start-work; the reason says why.
# Newer git moves origin/HEAD with the rename and older git leaves it, so set it here either way.
git -C "$db_clone" update-ref refs/remotes/origin/dev HEAD
git -C "$db_clone" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/dev
db_expect "$db_clone" dev clone no-origin "a clone with no remote named origin, origin/HEAD left behind"
git -C "$db_clone" symbolic-ref --delete refs/remotes/origin/HEAD
db_expect "$db_clone" main fallback no-origin "a clone with no remote named origin"
db_expect "$(fresh_repo)" main fallback no-origin "a repo with no origin did not fall back to main"
pass "sdd-default-branch falls back to the clone's origin/HEAD, then main, and refuses names that aren't plain branches"

# Plain names with '/', '.', '_' and '-' are origin's answer as given.
for plain in 'release/1.0' 'Trunk_2-x'; do
    db_pair
    db_origin_head "$plain"
    db_expect "$db_clone" "$plain" origin none "origin's plain name '$plain' was not used"
done
# A timeout that can't run (stock macOS has none) doesn't stop origin being asked.
db_stub_timeout="$TMP_ROOT/db-stub-timeout"
mkdir -p "$db_stub_timeout"
printf '%s\n' '#!/usr/bin/env bash' 'exit 1' > "$db_stub_timeout/timeout"
chmod +x "$db_stub_timeout/timeout"
db_pair
db_origin_head trunk
PATH="$db_stub_timeout:$PATH" db_expect "$db_clone" trunk origin none "origin not asked without a usable timeout"
pass "sdd-default-branch uses origin's plain names, with or without a usable timeout"

# An ssh origin, asked through a stub ssh that records its arguments and fails as an
# unreachable host would. Git's config is limited to the repository's own, so a developer's
# core.sshCommand or ssh.variant can't change what the test sees.
db_ssh_bin="$TMP_ROOT/db-stub-ssh"
db_ssh_log="$TMP_ROOT/db-ssh.log"
mkdir -p "$db_ssh_bin"
printf '%s\n' '#!/usr/bin/env bash' 'printf "%s\n" "$*" >> "$SSH_LOG"' 'exit 255' > "$db_ssh_bin/ssh"
chmod +x "$db_ssh_bin/ssh"
# db_ssh [VAR=value...]: runs the script in a fresh ssh-origin clone ($db_clone) with the stub
# ssh first in PATH, GIT_SSH_COMMAND and GIT_SSH unset, and the given variables.
db_ssh() {
    db_pair
    git -C "$db_clone" remote set-url origin 'ssh://git@example.invalid/repo.git'
    git -C "$db_clone" symbolic-ref --delete refs/remotes/origin/HEAD
    : > "$db_ssh_log"
    db_status=0
    db_out="$(cd "$db_clone" && env -u GIT_SSH_COMMAND -u GIT_SSH GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 \
        SSH_LOG="$db_ssh_log" PATH="$db_ssh_bin:$PATH" "$@" bash "$DB" 2>"$TMP_ROOT/db.err")" || db_status=$?
}
db_ssh
[ "$db_status" -eq 0 ] && [ "$db_out" = "$(printf 'default=main\nsource=fallback\nreason=unreachable')" ] \
    || fail "ssh origin unreachable: exit $db_status, got $(printf '%s' "$db_out" | tr '\n' ' ')"
grep -q 'BatchMode=yes' "$db_ssh_log" || fail "ssh not run in batch mode, it saw: $(cat "$db_ssh_log")"
db_ssh GIT_SSH_COMMAND="$db_ssh_bin/ssh -o Mine=yes"
grep -q 'Mine=yes' "$db_ssh_log" && ! grep -q 'BatchMode=yes' "$db_ssh_log" \
    || fail "the user's GIT_SSH_COMMAND was not left alone, ssh saw: $(cat "$db_ssh_log")"
db_ssh GIT_SSH="$db_ssh_bin/ssh"
[ -s "$db_ssh_log" ] && ! grep -q 'BatchMode=yes' "$db_ssh_log" \
    || fail "the user's GIT_SSH was not left alone, ssh saw: $(cat "$db_ssh_log")"
# db_ssh_with_config <key> <value>: the same, with that git setting in the clone.
db_ssh_with_config() {
    db_pair
    git -C "$db_clone" remote set-url origin 'ssh://git@example.invalid/repo.git'
    git -C "$db_clone" config "$1" "$2"
    : > "$db_ssh_log"
    (cd "$db_clone" && env -u GIT_SSH_COMMAND -u GIT_SSH GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 \
        SSH_LOG="$db_ssh_log" PATH="$db_ssh_bin:$PATH" bash "$DB" >/dev/null 2>&1) || true
}
db_ssh_with_config core.sshCommand "$db_ssh_bin/ssh -o Mine=yes"
grep -q 'Mine=yes' "$db_ssh_log" && ! grep -q 'BatchMode=yes' "$db_ssh_log" \
    || fail "the user's core.sshCommand was not left alone, ssh saw: $(cat "$db_ssh_log")"
db_ssh_with_config ssh.variant ssh
[ -s "$db_ssh_log" ] && ! grep -q 'BatchMode=yes' "$db_ssh_log" \
    || fail "the user's ssh.variant was not left alone, ssh saw: $(cat "$db_ssh_log")"
pass "sdd-default-branch asks an ssh origin in batch mode, and leaves the user's own ssh settings alone"

# start-work finds the default branch with the same two functions; a fix to one copy must
# reach the other. Skipped until that plugin carries them.
db_sw="$SCRIPT_DIR/../../start-work/scripts/start-work.sh"
# db_function <name> <file>: prints that function's definition, from "<name>() {" to the
# first line that starts with "}". Built without quotes nested inside "$(...)", which macOS's
# bash 3.2 misreads.
db_function() {
    awk -v head="$1() {" '$0 == head { p = 1 } p { print } p && /^}/ { exit }' "$2"
}
if [ -f "$db_sw" ] && grep -q '^reported_branch_name() {' "$db_sw"; then
    for fn in reported_branch_name ask_origin_head; do
        db_mine=$(db_function "$fn" "$DB")
        db_theirs=$(db_function "$fn" "$db_sw")
        [ -n "$db_mine" ] && [ "$db_mine" = "$db_theirs" ] \
            || fail "$fn differs from plugins/start-work/scripts/start-work.sh"
    done
    pass "sdd-default-branch's functions match start-work's"
else
    echo "skip: plugins/start-work/scripts/start-work.sh has no reported_branch_name yet"
fi

db_nonrepo="$TMP_ROOT/db-not-a-repo"
mkdir -p "$db_nonrepo"
db_run "$db_nonrepo"
[ "$db_status" -eq 1 ] && [ -z "$db_out" ] && grep -q 'not inside a git repository' "$TMP_ROOT/db.err" \
    || fail "outside a repository: exit $db_status, stdout '$db_out'"
for args in '--bogus' 'x' '"" x'; do
    eval "db_run \"\$db_clone\" $args"
    [ "$db_status" -eq 2 ] && [ -z "$db_out" ] && grep -q 'unexpected argument' "$TMP_ROOT/db.err" \
        || fail "arguments $args: exit $db_status, stdout '$db_out'"
done
for flag in -h --help; do
    db_run "$db_clone" "$flag"
    [ "$db_status" -eq 0 ] || fail "$flag exited $db_status"
    for key in 'default=<branch>' 'source=origin|clone|fallback' 'reason=' 'The rule'; do
        printf '%s\n' "$db_out" | grep -qF -- "$key" || fail "$flag output lacks '$key'"
    done
done
pass "sdd-default-branch fails outside a repository, rejects arguments, and prints its whole header for --help"

# The skills run the script and read all three lines, and the old origin/HEAD rule is gone.
ap="$SCRIPT_DIR/../skills/archive-pr/SKILL.md"
cr="$SCRIPT_DIR/../skills/conformance-review/SKILL.md"
for f in "$ap" "$cr"; do
    for key in 'sdd-default-branch.sh' 'default=<branch>' 'source=origin|clone|fallback' 'reason=' "git fetch origin '<default>'"; do
        [ "$f" = "$ap" ] && [ "$key" = "git fetch origin '<default>'" ] && continue
        grep -qF -- "$key" "$f" || fail "$(basename "$(dirname "$f")") lacks '$key'"
    done
    ! grep -q 'symbolic-ref refs/remotes/origin/HEAD' "$f" || fail "$(basename "$(dirname "$f")") still reads origin/HEAD itself"
done
grep -q -- '--query defaultBranch' "$ap" || fail "archive-pr lost the Azure DevOps default-branch check"
grep -q 'take the first' "$ap" "$cr" && fail "a skill takes the first Glob match instead of the highest version"
# Both skills carry the same locator paragraph, word for word.
locator() { sed -n '/^ *The script is the plugin.s own/,/can contain spaces\.$/p' "$1" | sed 's/^ *//'; }
[ -n "$(locator "$ap")" ] && [ "$(locator "$ap")" = "$(locator "$cr")" ] || fail "the two skills' script locators differ"
pass "archive-pr and conformance-review run sdd-default-branch.sh, read its lines, and locate it the same way"

echo "all sdd tests passed"
