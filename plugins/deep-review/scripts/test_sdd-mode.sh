#!/usr/bin/env bash
# Smoke test for sdd-mode.sh: usage errors, SDD detection (incl. the opt-out
# line and its fenced-code exception), mode selection, the archive-only short
# circuit and its ticked-task guard, hand-edited specs, uncommitted work, and
# that the copied opt-out line still matches the sdd plugin's.
# Invoke: bash scripts/test_sdd-mode.sh

set -u

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="$SCRIPT_DIR/sdd-mode.sh"

fail=0
pass=0
TEST_TMPDIR="$(mktemp -d)"
cleanup() { rm -rf "$TEST_TMPDIR"; }
trap cleanup EXIT
trap 'cleanup; exit 130' INT
trap 'cleanup; exit 143' TERM

assert_exit() {
    if [ "$1" = "$2" ]; then pass=$((pass + 1)); echo "  PASS $3"
    else fail=$((fail + 1)); echo "  FAIL $3: want exit $1, got $2"; fi
}

# Exact whole-line match, so SDD_CHANGES=a does not pass on SDD_CHANGES=a,b.
assert_line() {
    case "
$2
" in
        *"
$1
"*) pass=$((pass + 1)); echo "  PASS $3" ;;
        *) fail=$((fail + 1)); echo "  FAIL $3: missing line '$1'"; echo "    got: $2" ;;
    esac
}

assert_no_key() {
    case "
$2" in
        *"
$1="*) fail=$((fail + 1)); echo "  FAIL $3: unexpected key $1"; echo "    got: $2" ;;
        *) pass=$((pass + 1)); echo "  PASS $3" ;;
    esac
}

n=0
# new_repo <sdd|plain>: a repo with one base commit on main, then a feature branch.
new_repo() {
    n=$((n + 1))
    local d="$TEST_TMPDIR/r$n"
    mkdir -p "$d"
    cd "$d" || exit 1
    git init -q -b main . 2>/dev/null || { git init -q .; git checkout -q -b main; }
    git config user.email t@example.com
    git config user.name t
    git config commit.gpgsign false
    git config core.hooksPath /dev/null
    git config core.autocrlf false
    echo "# repo" > CLAUDE.md
    mkdir -p src && echo one > src/app.txt
    if [ "$1" = sdd ]; then
        mkdir -p .claude openspec/specs/auth openspec/changes/archive
        echo workflow > .claude/sdd-workflow.md
        echo "### Requirement: login" > openspec/specs/auth/spec.md
        touch openspec/changes/archive/.gitkeep
    fi
    git add -A && git commit -qm base
    git checkout -q -b feature
}

run() { out="$(bash "$SCRIPT" "$@" 2>&1)"; code=$?; }
commit_all() { git add -A && git commit -qm "$1"; }

echo "== syntax and usage"
bash -n "$SCRIPT"; assert_exit 0 $? "bash -n"
new_repo plain
run; assert_exit 2 "$code" "no --base is a usage error"
run --base main --mode weird; assert_exit 2 "$code" "unknown mode is a usage error"
run --base no-such-ref; assert_exit 1 "$code" "unknown base fails"

echo "== the copied opt-out line matches the sdd plugin's"
SDD_LINE_FILE="$SCRIPT_DIR/../../sdd/scripts/optout-line.txt"
if [ -f "$SDD_LINE_FILE" ]; then
    want="$(tr -d '\r' < "$SDD_LINE_FILE")"
    got="$(sed -n 's/^OPTOUT_LINE="\(.*\)"$/\1/p' "$SCRIPT")"
    if [ "$want" = "$got" ]; then pass=$((pass + 1)); echo "  PASS opt-out line in sync"
    else fail=$((fail + 1)); echo "  FAIL opt-out line drifted: '$got' vs '$want'"; fi
else
    echo "  SKIP sdd plugin not next to this one"
fi

echo "== not an SDD repo"
new_repo plain
echo two > src/app.txt && commit_all code
run --base main
assert_exit 0 "$code" "exit 0"
assert_line "SDD_MODE=general" "$out" "general mode"
assert_line "SDD_REPO=false" "$out" "not sdd"
assert_line "SDD_REPO_REASON=no-openspec" "$out" "reason no-openspec"
run --base main --mode sdd
assert_line "SDD_MODE=general" "$out" "forced sdd without openspec falls back"
assert_line "SDD_MODE_NOTE=sdd-forced-without-openspec" "$out" "and says so"
assert_line "SDD_MODE_SOURCE=argument" "$out" "source argument"

echo "== openspec without the workflow file"
new_repo sdd
git rm -q .claude/sdd-workflow.md && commit_all noworkflow
run --base main
assert_line "SDD_REPO_REASON=no-workflow" "$out" "reason no-workflow"

echo "== opted out"
new_repo sdd
printf '# repo\n\nThis repository doesn'"'"'t use spec-driven development (sdd).  \r\n' > CLAUDE.md
mkdir -p openspec/changes/add-x && echo t > openspec/changes/add-x/proposal.md
commit_all optout
run --base main
assert_line "SDD_REPO_REASON=opted-out" "$out" "opt-out line honored (trailing space + CR)"
assert_line "SDD_MODE=general" "$out" "opted out runs general"

echo "== opt-out line inside a code fence does not count"
new_repo sdd
printf '# repo\n```\nThis repository doesn'"'"'t use spec-driven development (sdd).\n```\n' > CLAUDE.md
mkdir -p openspec/changes/add-x && echo t > openspec/changes/add-x/proposal.md
commit_all fenced
run --base main
assert_line "SDD_REPO=true" "$out" "fenced line ignored"
assert_line "SDD_MODE=sdd" "$out" "sdd mode"

echo "== SDD change with code"
new_repo sdd
mkdir -p openspec/changes/add-login && echo t > openspec/changes/add-login/tasks.md
echo two > src/app.txt && commit_all change
run --base main
assert_line "SDD_MODE=sdd" "$out" "sdd mode"
assert_line "SDD_MODE_SOURCE=auto" "$out" "source auto"
assert_line "SDD_CHANGES=add-login" "$out" "names the change"
assert_line "SDD_SPECS_EDITED=false" "$out" "specs untouched"
assert_line "SDD_ARCHIVE_ONLY=false" "$out" "not an archive"
assert_no_key "SDD_REPO_REASON" "$out" "no repo reason when sdd"
run --base main --mode general
assert_line "SDD_MODE=general" "$out" "mode:general overrides"

echo "== uncommitted work in a change counts"
new_repo sdd
echo two > src/app.txt && commit_all code
mkdir -p openspec/changes/wip && echo t > openspec/changes/wip/proposal.md
run --base main
assert_line "SDD_CHANGES=wip" "$out" "untracked change folder seen"
assert_line "SDD_MODE=sdd" "$out" "sdd mode"

echo "== code-only PR in an SDD repo"
new_repo sdd
echo two > src/app.txt && commit_all code
run --base main
assert_line "SDD_REPO=true" "$out" "sdd repo"
assert_line "SDD_MODE=general" "$out" "no change -> general"
assert_no_key "SDD_CHANGES" "$out" "no changes key"

echo "== hand-edited main spec"
new_repo sdd
echo "### Requirement: logout" >> openspec/specs/auth/spec.md
echo two > src/app.txt && commit_all handedit
run --base main
assert_line "SDD_SPECS_EDITED=true" "$out" "hand edit flagged"
assert_line "SDD_ARCHIVE_ONLY=false" "$out" "code means not archive"

# archive_setup: main holds an active change with one open task; feature archives it.
archive_setup() {
    new_repo sdd
    git checkout -q main
    mkdir -p openspec/changes/add-login
    printf -- '- [x] 1.1 done\n- [ ] 1.2 open — not done: later\n' > openspec/changes/add-login/tasks.md
    echo p > openspec/changes/add-login/proposal.md
    commit_all "change merged"
    git checkout -q feature && git merge -q --ff-only main
    mkdir -p openspec/changes/archive/2026-12-01-add-login
    git mv -k openspec/changes/add-login/tasks.md openspec/changes/archive/2026-12-01-add-login/tasks.md
    git mv -k openspec/changes/add-login/proposal.md openspec/changes/archive/2026-12-01-add-login/proposal.md
    echo "### Requirement: logout" >> openspec/specs/auth/spec.md
}

echo "== clean archive-only PR"
archive_setup
commit_all archive
run --base main
assert_line "SDD_MODE=archive" "$out" "archive mode"
assert_line "SDD_ARCHIVE_ONLY=true" "$out" "archive only"
assert_line "SDD_SPECS_EDITED=false" "$out" "spec edits by an archive are not hand edits"
assert_no_key "SDD_CHANGES" "$out" "archived change is not active"
run --base main --mode sdd
assert_line "SDD_MODE=archive" "$out" "forced sdd still short-circuits an archive"
run --base main --mode general
assert_line "SDD_MODE=general" "$out" "mode:general still wins"

echo "== archive that ticks a task"
archive_setup
sed 's/- \[ \] 1.2/- [x] 1.2/' openspec/changes/archive/2026-12-01-add-login/tasks.md > t.tmp
mv t.tmp openspec/changes/archive/2026-12-01-add-login/tasks.md
commit_all "archive + tick"
run --base main
assert_line "SDD_ARCHIVE_ONLY=false" "$out" "ticked task is not mechanical"
assert_line "SDD_ARCHIVE_NOTE=task-ticked:add-login" "$out" "names the change"
assert_line "SDD_MODE=sdd" "$out" "falls back to sdd review"

echo "== archive with code"
archive_setup
echo two > src/app.txt
commit_all "archive + code"
run --base main
assert_line "SDD_ARCHIVE_ONLY=false" "$out" "code outside openspec is not archive-only"
assert_line "SDD_MODE=general" "$out" "no active change and code -> general"

echo
echo "passed: $pass, failed: $fail"
[ "$fail" -eq 0 ]
