#!/usr/bin/env bash
# Smoke test for sdd-pr.sh and the spec-driven gate in create-pr.sh.
# Invoke: bash scripts/test_sdd-pr.sh
#
# Coverage: usage error; the sdd-mode.sh copy matching deep-review's; a
# non-SDD repo; requirement/scenario/open-task/ADR extraction; each SDD_BLOCK
# reason; create-pr.sh exiting 3 on a block and 4 on open tasks (body kept),
# and getting past the gate with --accept-open-tasks. `gh` is stubbed on PATH
# to fail `auth status`, so nothing is ever pushed to a real host or created.

set -u

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="$SCRIPT_DIR/sdd-pr.sh"
CREATE="$SCRIPT_DIR/create-pr.sh"

fail=0
pass=0
TEST_TMPDIR="$(mktemp -d)"
cleanup() { rm -rf "$TEST_TMPDIR"; }
trap cleanup EXIT
trap 'cleanup; exit 130' INT
trap 'cleanup; exit 143' TERM

assert_exit() {
    if [ "$1" = "$2" ]; then pass=$((pass + 1)); echo "  PASS $3"
    else fail=$((fail + 1)); echo "  FAIL $3: want exit $1, got $2"; echo "    got: $out"; fi
}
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
assert_contains() {
    case "$2" in
        *"$1"*) pass=$((pass + 1)); echo "  PASS $3" ;;
        *) fail=$((fail + 1)); echo "  FAIL $3: missing '$1'"; echo "    got: $2" ;;
    esac
}
assert_lacks() {
    case "$2" in
        *"$1"*) fail=$((fail + 1)); echo "  FAIL $3: unexpected '$1'"; echo "    got: $2" ;;
        *) pass=$((pass + 1)); echo "  PASS $3" ;;
    esac
}

# A stub gh that refuses `auth status`, so create-pr.sh stops at its pre-flight.
mkdir -p "$TEST_TMPDIR/bin"
cat > "$TEST_TMPDIR/bin/gh" <<'EOF'
#!/usr/bin/env bash
exit 1
EOF
chmod +x "$TEST_TMPDIR/bin/gh"
STUB_PATH="$TEST_TMPDIR/bin:$PATH"

n=0
# new_repo <sdd|plain>: a work repo whose origin is a local bare repo with
# "github.com" in its path; main holds the skeleton; HEAD is branch feature.
new_repo() {
    n=$((n + 1))
    local d="$TEST_TMPDIR/r$n"
    git init -q --bare "$d/test-github.com-fake.git" 2>/dev/null
    mkdir -p "$d/work"
    cd "$d/work" || exit 1
    git init -q . 2>/dev/null
    git checkout -q -b main 2>/dev/null
    git config user.email t@example.com
    git config user.name t
    git config commit.gpgsign false
    git config core.autocrlf false
    git config core.hooksPath /dev/null
    echo "# repo" > CLAUDE.md
    mkdir -p src && echo one > src/app.txt
    if [ "$1" = sdd ]; then
        mkdir -p .claude openspec/specs/auth openspec/changes/archive docs/decisions
        echo workflow > .claude/sdd-workflow.md
        echo "### Requirement: login" > openspec/specs/auth/spec.md
        touch openspec/changes/archive/.gitkeep
        echo index > docs/decisions/README.md
    fi
    git add -A && git commit -qm base
    git remote add origin "$d/test-github.com-fake.git"
    git push -q -u origin main 2>/dev/null
    git checkout -q -b feature
}
commit_all() { git add -A && git commit -qm "$1"; }
run() { out="$(bash "$SCRIPT" --base origin/main 2>&1)"; code=$?; }
body() { f="$TEST_TMPDIR/body$n.md"; echo body > "$f"; echo "$f"; }
run_create() { B="$(body)"; out="$(PATH="$STUB_PATH" bash "$CREATE" --title t --body-file "$B" --base main "$@" 2>&1)"; code=$?; }

# add_change: an active change with deltas, tasks and an ADR.
add_change() {
    local c="openspec/changes/add-logout"
    mkdir -p "$c/specs/auth" "$c/specs/session"
    cat > "$c/specs/auth/spec.md" <<'EOF'
## ADDED Requirements

### Requirement: Logout
The system SHALL end the session.

#### Scenario: User logs out
- **WHEN** the user clicks logout
- **THEN** the session ends

#### Scenario: Expired session
- **WHEN** the session already expired
- **THEN** logout still succeeds

## MODIFIED Requirements

### Requirement: Login
#### Scenario: Remember me
- **THEN** stays signed in

## REMOVED Requirements

### Requirement: Guest mode
EOF
    printf '## RENAMED Requirements\n\n- FROM: `### Requirement: Token`\n- TO: `### Requirement: Session token`\n' > "$c/specs/session/spec.md"
    printf -- '- [x] 1.1 write tests\n- [ ] 1.2 add metrics\n- [ ] 1.3 docs — not done: owner deferred\n' > "$c/tasks.md"
    echo p > "$c/proposal.md"
    echo "# 0007 Logout" > docs/decisions/0007-logout.md
    echo two > src/app.txt
}

echo "== syntax and usage"
bash -n "$SCRIPT"; code=$?; out=""; assert_exit 0 "$code" "bash -n sdd-pr.sh"
bash -n "$CREATE"; code=$?; assert_exit 0 "$code" "bash -n create-pr.sh"
out="$(bash "$SCRIPT" 2>&1)"; code=$?; assert_exit 2 "$code" "no --base is a usage error"

echo "== sdd-mode.sh is deep-review's copy"
DR="$SCRIPT_DIR/../../deep-review/scripts/sdd-mode.sh"
if [ -f "$DR" ]; then
    if tr -d '\r' < "$DR" | cmp -s - <(tr -d '\r' < "$SCRIPT_DIR/sdd-mode.sh"); then
        pass=$((pass + 1)); echo "  PASS copies identical"
    else
        fail=$((fail + 1)); echo "  FAIL plugins/craft-pr/scripts/sdd-mode.sh drifted from deep-review's; copy it over"
    fi
else
    echo "  SKIP deep-review's sdd-mode.sh not present"
fi

echo "== not an SDD repo"
new_repo plain
echo two > src/app.txt && commit_all code
run
assert_exit 0 "$code" "exit 0"
assert_line "SDD_REPO=false" "$out" "not sdd"
assert_lacks "SDD_BLOCK" "$out" "nothing blocked"
assert_lacks "SDD_REQ" "$out" "no requirements"

echo "== a change: requirements, scenarios, open tasks, ADRs"
new_repo sdd
add_change && commit_all change
run
assert_line "SDD_MODE=sdd" "$out" "sdd mode"
assert_line "SDD_REQ=add-logout|ADDED|auth|Logout" "$out" "added requirement"
assert_line "SDD_REQ=add-logout|MODIFIED|auth|Login" "$out" "modified requirement"
assert_line "SDD_REQ=add-logout|REMOVED|auth|Guest mode" "$out" "removed requirement"
assert_line "SDD_REQ=add-logout|RENAMED|session|Session token" "$out" "renamed requirement"
assert_line "SDD_SCENARIO=add-logout|Logout|User logs out" "$out" "scenario 1"
assert_line "SDD_SCENARIO=add-logout|Logout|Expired session" "$out" "scenario 2"
assert_line "SDD_SCENARIO=add-logout|Login|Remember me" "$out" "modified scenario"
assert_line "SDD_OPEN_TASK=add-logout|1.2 add metrics" "$out" "open task without reason"
assert_lacks "1.3 docs" "$out" "task with a reason is not listed"
assert_lacks "1.1 write" "$out" "ticked task is not listed"
assert_line "SDD_ADR=docs/decisions/0007-logout.md" "$out" "added ADR"
assert_lacks "SDD_ADR=docs/decisions/README.md" "$out" "README is not an ADR"
assert_lacks "SDD_BLOCK" "$out" "a clean change is not blocked"

echo "== create-pr: open tasks warn (exit 4), --accept-open-tasks passes the gate"
run_create
assert_exit 4 "$code" "exit 4 on open tasks"
assert_contains "1.2 add metrics" "$out" "names the open task"
[ -f "$B" ] && { pass=$((pass + 1)); echo "  PASS body file preserved"; } || { fail=$((fail + 1)); echo "  FAIL body file deleted"; }
run_create --accept-open-tasks
assert_exit 1 "$code" "past the gate, stops at the stubbed gh pre-flight"
assert_contains "Not authenticated with GitHub CLI" "$out" "reached gh pre-flight"
assert_lacks "unticked" "$out" "no open-task warning when accepted"

echo "== specs edited by hand"
new_repo sdd
echo "### Requirement: logout" >> openspec/specs/auth/spec.md
echo two > src/app.txt && commit_all handedit
run
assert_line "SDD_BLOCK=specs-edited" "$out" "blocked: specs-edited"
run_create --accept-open-tasks
assert_exit 3 "$code" "create-pr exits 3"
assert_contains "edits openspec/specs/ directly" "$out" "explains the rule"

# archive_setup: main holds a merged change; feature archives it.
archive_setup() {
    new_repo sdd
    git checkout -q main
    mkdir -p openspec/changes/add-login
    printf -- '- [x] 1.1 done\n- [ ] 1.2 open — not done: later\n' > openspec/changes/add-login/tasks.md
    echo p > openspec/changes/add-login/proposal.md
    commit_all "change merged" && git push -q origin main 2>/dev/null
    git checkout -q feature && git merge -q --ff-only main
    mkdir -p openspec/changes/archive/2026-12-01-add-login
    git mv -k openspec/changes/add-login/tasks.md openspec/changes/archive/2026-12-01-add-login/tasks.md
    git mv -k openspec/changes/add-login/proposal.md openspec/changes/archive/2026-12-01-add-login/proposal.md
    echo "### Requirement: logout" >> openspec/specs/auth/spec.md
}

echo "== archive-only branch"
archive_setup && commit_all archive
run
assert_line "SDD_MODE=archive" "$out" "archive mode"
assert_line "SDD_BLOCK=archive-only" "$out" "blocked: archive-only"
run_create
assert_exit 3 "$code" "create-pr exits 3"
assert_contains "/sdd:archive-pr" "$out" "redirects to /sdd:archive-pr"

echo "== archive that ticks a task"
archive_setup
sed 's/- \[ \] 1.2/- [x] 1.2/' openspec/changes/archive/2026-12-01-add-login/tasks.md > t.tmp
mv t.tmp openspec/changes/archive/2026-12-01-add-login/tasks.md
commit_all "archive + tick"
run
assert_contains "archive-not-mechanical" "$out" "blocked: archive-not-mechanical"

echo "== a change that also archives"
archive_setup
add_change && commit_all "archive + change"
run
assert_contains "archive-in-change" "$out" "blocked: archive-in-change"

echo
echo "passed: $pass, failed: $fail"
[ "$fail" -eq 0 ]
