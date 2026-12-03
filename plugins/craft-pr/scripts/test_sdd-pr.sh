#!/usr/bin/env bash
# Smoke test for sdd-pr.sh and the spec-driven gate in create-pr.sh.
# Invoke: bash scripts/test_sdd-pr.sh
#
# Coverage: usage error; the sdd-mode.sh copy matching deep-review's and its
# opt-out line matching the sdd plugin's; a non-SDD repo, and one whose branch
# adds the SDD files itself; requirement/scenario/open-task/ADR extraction
# (open-task forms, reasons, fences, `|` in names); only committed content
# judged (a dirty tree neither hides nor adds anything); each SDD_BLOCK reason
# with its SDD_BLOCK_MSG; create-pr.sh exiting 3 on a block and 4 on open
# tasks (body kept both times), and getting past the gate with
# --accept-open-tasks. `gh` is stubbed on PATH to fail `auth status`, so
# nothing is ever pushed to a real host or created.
#
# The two drift checks fail when their reference file is missing; set
# SDD_PR_ALLOW_NO_PEERS=1 to skip them outside this repository.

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
run() { out="$(bash "$SCRIPT" --base refs/remotes/origin/main 2>&1)"; code=$?; }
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

```
### Requirement: Fenced example
```

### Requirement: Pipe | name
#### Scenario: a | b

## REMOVED Requirements

### Requirement: Guest mode
EOF
    printf '## RENAMED Requirements\n\n- FROM: `### Requirement: Token`\n- TO: `### Requirement: Session token`\n' > "$c/specs/session/spec.md"
    cat > "$c/tasks.md" <<'EOF'
- [x] 1.1 write tests
- [ ] 1.2 add metrics
- [ ] 1.3 docs — not done: owner deferred
- [~] 1.4 partial work
- [] 1.5 empty box
- [ ] 1.6 explain the not done: label
* [ ] 1.7 star bullet – not done: blocked upstream
- [ ] 1.8 trailing reason - not done:

```
- [ ] 9.9 inside a fence
```
EOF
    echo p > "$c/proposal.md"
    echo "# 0007 Logout" > docs/decisions/0007-logout.md
    echo two > src/app.txt
}

echo "== syntax and usage"
bash -n "$SCRIPT"; code=$?; out=""; assert_exit 0 "$code" "bash -n sdd-pr.sh"
bash -n "$CREATE"; code=$?; assert_exit 0 "$code" "bash -n create-pr.sh"
out="$(bash "$SCRIPT" 2>&1)"; code=$?; assert_exit 2 "$code" "no --base is a usage error"

echo "== sdd-mode.sh is deep-review's copy, with the sdd plugin's opt-out line"
DR="$SCRIPT_DIR/../../deep-review/scripts/sdd-mode.sh"
if [ -f "$DR" ]; then
    if tr -d '\r' < "$DR" | cmp -s - <(tr -d '\r' < "$SCRIPT_DIR/sdd-mode.sh"); then
        pass=$((pass + 1)); echo "  PASS copies identical"
    else
        fail=$((fail + 1)); echo "  FAIL plugins/craft-pr/scripts/sdd-mode.sh drifted from deep-review's; copy it over"
    fi
elif [ "${SDD_PR_ALLOW_NO_PEERS:-}" = 1 ]; then
    echo "  SKIP deep-review's sdd-mode.sh not present (SDD_PR_ALLOW_NO_PEERS=1)"
else
    fail=$((fail + 1)); echo "  FAIL plugins/deep-review/scripts/sdd-mode.sh not found; set SDD_PR_ALLOW_NO_PEERS=1 to skip outside this repo"
fi
SDD_LINE_FILE="$SCRIPT_DIR/../../sdd/scripts/optout-line.txt"
if [ -f "$SDD_LINE_FILE" ]; then
    want="$(tr -d '\r' < "$SDD_LINE_FILE")"
    got="$(sed -n 's/^OPTOUT_LINE="\(.*\)"$/\1/p' "$SCRIPT_DIR/sdd-mode.sh")"
    out="$got"; [ "$want" = "$got" ]; assert_exit 0 $? "opt-out line in sync with optout-line.txt"
elif [ "${SDD_PR_ALLOW_NO_PEERS:-}" = 1 ]; then
    echo "  SKIP optout-line.txt not present (SDD_PR_ALLOW_NO_PEERS=1)"
else
    fail=$((fail + 1)); echo "  FAIL plugins/sdd/scripts/optout-line.txt not found; set SDD_PR_ALLOW_NO_PEERS=1 to skip outside this repo"
fi

echo "== not an SDD repo"
new_repo plain
echo two > src/app.txt && commit_all code
run
assert_exit 0 "$code" "exit 0"
assert_line "SDD_REPO=false" "$out" "not sdd"
assert_lacks "SDD_BLOCK" "$out" "nothing blocked"
assert_lacks "SDD_REQ" "$out" "no requirements"

echo "== a branch cannot make its repo spec-driven"
new_repo plain
mkdir -p .claude openspec/specs/auth
echo workflow > .claude/sdd-workflow.md
echo "### Requirement: x" > openspec/specs/auth/spec.md
commit_all "adds sdd itself"
run
assert_line "SDD_REPO=false" "$out" "judged from the base"
assert_lacks "SDD_BLOCK" "$out" "nothing blocked"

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
assert_line "SDD_REQ=add-logout|MODIFIED|auth|Pipe / name" "$out" "| in a requirement name becomes /"
assert_line "SDD_SCENARIO=add-logout|Pipe / name|a / b" "$out" "| in a scenario name becomes /"
assert_lacks "Fenced example" "$out" "heading inside a fence is ignored"
assert_line "SDD_OPEN_TASK=add-logout|1.2 add metrics" "$out" "open task without reason"
assert_line "SDD_OPEN_TASK=add-logout|1.4 partial work" "$out" "[~] is open"
assert_line "SDD_OPEN_TASK=add-logout|1.5 empty box" "$out" "[] is open"
assert_line "SDD_OPEN_TASK=add-logout|1.6 explain the not done: label" "$out" "'not done:' without a dash is no reason"
assert_line "SDD_OPEN_TASK=add-logout|1.8 trailing reason - not done:" "$out" "'not done:' with nothing after is no reason"
assert_lacks "1.3 docs" "$out" "em-dash reason accepted"
assert_lacks "1.7 star" "$out" "en-dash reason on a * bullet accepted"
assert_lacks "9.9" "$out" "task inside a fence is ignored"
assert_lacks "1.1 write" "$out" "ticked task is not listed"
assert_line "SDD_ADR=docs/decisions/0007-logout.md" "$out" "added ADR"
assert_lacks "SDD_ADR=docs/decisions/README.md" "$out" "README is not an ADR"
assert_lacks "SDD_BLOCK" "$out" "a clean change is not blocked"

echo "== only committed content is judged"
echo "### Requirement: dirty" >> openspec/specs/auth/spec.md
sed 's/- \[ \] 1.2/- [x] 1.2/' openspec/changes/add-logout/tasks.md > t.tmp && mv t.tmp openspec/changes/add-logout/tasks.md
echo "# 0008" > docs/decisions/0008-untracked.md
run
assert_exit 0 "$code" "exit 0 on a dirty tree"
assert_lacks "SDD_BLOCK" "$out" "an uncommitted specs edit does not block"
assert_line "SDD_OPEN_TASK=add-logout|1.2 add metrics" "$out" "an uncommitted tick does not hide a task"
assert_lacks "0008" "$out" "an untracked ADR is not listed"
out="$(git worktree list)"
[ "$(printf '%s\n' "$out" | wc -l | tr -d ' ')" = 1 ]; assert_exit 0 $? "the temporary worktree is removed"
git checkout -q -- . && rm -f docs/decisions/0008-untracked.md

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
[ -f "$B" ] && { pass=$((pass + 1)); echo "  PASS body file preserved on exit 3"; } || { fail=$((fail + 1)); echo "  FAIL body file deleted on exit 3"; }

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
assert_contains "SDD_BLOCK_MSG=This branch only archives" "$out" "archive-only message"
run_create
assert_exit 3 "$code" "create-pr exits 3"
assert_contains "/sdd:archive-pr" "$out" "redirects to /sdd:archive-pr"

echo "== archive that ticks a task"
archive_setup
sed 's/- \[ \] 1.2/- [x] 1.2/' openspec/changes/archive/2026-12-01-add-login/tasks.md > t.tmp
mv t.tmp openspec/changes/archive/2026-12-01-add-login/tasks.md
commit_all "archive + tick"
run
assert_line "SDD_BLOCK=archive-not-mechanical" "$out" "blocked: archive-not-mechanical"
assert_contains "SDD_ARCHIVE_NOTE=changed:" "$out" "the note names the edit"

echo "== a change that also archives"
archive_setup
add_change && commit_all "archive + change"
run
assert_line "SDD_BLOCK=archive-in-change" "$out" "blocked: archive-in-change"
assert_contains "SDD_BLOCK_MSG=This branch carries an OpenSpec change (add-logout)" "$out" "names the change"

echo "== an archive alongside code"
archive_setup
echo three > src/app.txt && commit_all "archive + code"
run
assert_line "SDD_BLOCK=archive-with-code" "$out" "blocked: archive-with-code"
run_create
assert_exit 3 "$code" "create-pr exits 3"
assert_contains "An archive is its own PR" "$out" "explains the rule"

echo
echo "passed: $pass, failed: $fail"
[ "$fail" -eq 0 ]
