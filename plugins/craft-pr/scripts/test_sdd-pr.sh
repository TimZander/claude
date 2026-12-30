#!/usr/bin/env bash
# Smoke test for sdd-pr.sh and the spec-driven gate in create-pr.mjs.
# Invoke: bash scripts/test_sdd-pr.sh
#
# Coverage: usage and argument errors; the sdd-mode.sh copy matching
# deep-review's and its opt-out line matching the sdd plugin's; a non-SDD
# repo, and SDD-ness judged from the base whatever the branch adds or removes;
# requirement/scenario/open-task/ADR extraction (task forms, reasons, fences,
# CRLF, `|` in names, RENAMED, several changes, no active change); only
# committed content judged (a dirty tree neither hides nor adds anything, and
# leaves no temp files); each SDD_BLOCK reason with its SDD_BLOCK_MSG;
# create-pr.mjs's gate: exit 3 on a block (body kept, block beats open tasks,
# block honoured when sdd-pr.sh then fails), exit 4 on open tasks, fail-open
# when sdd-pr.sh is missing, fails or the base cannot be fetched (credentials
# masked), and no output at all on a non-SDD repo. `gh` is stubbed on PATH to
# fail `auth status`, so nothing is ever pushed to a real host or created.
#
# Git runs with a private global config and no system config, so a
# developer's excludes, hooks or autocrlf cannot change the fixtures.
#
# The two drift checks fail when their reference file is missing; set
# SDD_PR_ALLOW_NO_PEERS=1 to skip them outside this repository.

set -u

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="$SCRIPT_DIR/sdd-pr.sh"
CREATE="$SCRIPT_DIR/create-pr.mjs"

fail=0
pass=0
TEST_TMPDIR="$(mktemp -d)"
cleanup() { rm -rf "$TEST_TMPDIR"; }
trap cleanup EXIT
trap 'cleanup; exit 130' INT
trap 'cleanup; exit 143' TERM

unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_CONFIG GIT_CONFIG_PARAMETERS
export GIT_CONFIG_NOSYSTEM=1
export GIT_CONFIG_GLOBAL="$TEST_TMPDIR/gitconfig"
cat > "$GIT_CONFIG_GLOBAL" <<'EOF'
[user]
    email = t@example.com
    name = t
[commit]
    gpgsign = false
[core]
    autocrlf = false
    hooksPath = /dev/null
[init]
    defaultBranch = main
[advice]
    detachedHead = false
EOF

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
assert_file() {
    if [ "$1" "$2" ]; then pass=$((pass + 1)); echo "  PASS $3"
    else fail=$((fail + 1)); echo "  FAIL $3"; fi
}
assert_gone() {
    if [ ! -e "$1" ]; then pass=$((pass + 1)); echo "  PASS $2"
    else fail=$((fail + 1)); echo "  FAIL $2: $1 still exists"; fi
}
assert_lacks() {
    case "$2" in
        *"$1"*) fail=$((fail + 1)); echo "  FAIL $3: unexpected '$1'"; echo "    got: $2" ;;
        *) pass=$((pass + 1)); echo "  PASS $3" ;;
    esac
}

# A stub gh that refuses `auth status`, so create-pr.mjs stops at its pre-flight.
mkdir -p "$TEST_TMPDIR/bin"
cat > "$TEST_TMPDIR/bin/gh" <<'EOF'
#!/usr/bin/env bash
exit 1
EOF
chmod +x "$TEST_TMPDIR/bin/gh"
STUB_PATH="$TEST_TMPDIR/bin:$PATH"

# A git that fails `fetch` with a credential in its message; everything else
# is the real git.
REAL_GIT="$(command -v git)"
mkdir -p "$TEST_TMPDIR/failfetch"
cat > "$TEST_TMPDIR/failfetch/git" <<EOF
#!/usr/bin/env bash
if [ "\$1" = fetch ]; then
    echo "fatal: unable to access 'https://bob:s3cret@example.com/x.git/': boom" >&2
    exit 128
fi
exec "$REAL_GIT" "\$@"
EOF
chmod +x "$TEST_TMPDIR/failfetch/git"

n=0
# new_repo <sdd|plain>: a work repo whose origin is a local bare repo with
# "github.com" in its path; main holds the skeleton; HEAD is branch feature.
new_repo() {
    n=$((n + 1))
    local d="$TEST_TMPDIR/r$n"
    git init -q --bare "$d/test-github.com-fake.git"
    mkdir -p "$d/work"
    cd "$d/work" || exit 1
    git init -q .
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
k=0
body() { k=$((k + 1)); f="$TEST_TMPDIR/body$k.md"; echo body > "$f"; echo "$f"; }
run_create() { B="$(body)"; out="$(PATH="$STUB_PATH" node "$CREATE" --title t --body-file "$B" --base main "$@" 2>&1)"; code=$?; }
# run_stub <sdd-pr.sh body | none>: create-pr.mjs copied next to a stub
# sdd-pr.sh (or none at all).
run_stub() {
    local sd="$TEST_TMPDIR/stub$k"
    rm -rf "$sd" && mkdir -p "$sd" && cp "$CREATE" "$SCRIPT_DIR/tools.mjs" "$sd/"
    [ "$1" = none ] || printf '#!/usr/bin/env bash\n%s\n' "$1" > "$sd/sdd-pr.sh"
    B="$(body)"; out="$(PATH="$STUB_PATH" node "$sd/create-pr.mjs" --title t --body-file "$B" --base main 2>&1)"; code=$?
}
tmp_left() { ls -A "$(git rev-parse --absolute-git-dir)" | grep '^sdd-pr-' || true; }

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
* [ ] 1.9 star open
- [ ] 1.10 plain hyphen - not done: waiting on review
  - [ ] 1.11 indented caps – NOT DONE: later
- [ ] 1.12 well-not done: hyphenated
- [ ] 1.13 pipe | in task
~~~
- [ ] 9.8 inside tildes
```
- [ ] 9.7 backticks do not close tildes
~~~
- [ ] 1.14 after a tilde fence
````md
- [ ] 9.6 inside four backticks
```
- [ ] 9.5 three backticks do not close four
````
- [ ] 1.15 after four backticks
```
- [ ] 9.9 inside a fence
```
- [ ] 1.16 after the last fence
EOF
    echo p > "$c/proposal.md"
    echo "# 0007 Logout" > docs/decisions/0007-logout.md
    echo "not an ADR" > docs/decisions/README2.md
    echo two > src/app.txt
}

echo "== syntax and usage"
bash -n "$SCRIPT"; code=$?; out=""; assert_exit 0 "$code" "bash -n sdd-pr.sh"
node --check "$CREATE"; code=$?; assert_exit 0 "$code" "node --check create-pr.mjs"
out="$(bash "$SCRIPT" 2>&1)"; code=$?; assert_exit 2 "$code" "no --base is a usage error"
out="$(bash "$SCRIPT" --base 2>&1)"; code=$?; assert_exit 2 "$code" "--base with no value is a usage error"
out="$(bash "$SCRIPT" --base x --bogus 2>&1)"; code=$?; assert_exit 2 "$code" "an unknown argument is a usage error"
out="$(cd "$TEST_TMPDIR" && bash "$SCRIPT" --base main 2>&1)"; code=$?; assert_exit 1 "$code" "outside a repository fails"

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
    out="$got"; [ -n "$want" ] && [ "$want" = "$got" ]; assert_exit 0 $? "opt-out line in sync with optout-line.txt"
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
out="$(bash "$SCRIPT" --base no-such-ref 2>&1)"; code=$?; assert_exit 1 "$code" "a base that is not a commit fails"
run_create
assert_exit 1 "$code" "create-pr on a non-SDD repo reaches the gh pre-flight"
assert_contains "Not authenticated with GitHub CLI" "$out" "reached gh pre-flight"
assert_lacks "Warning" "$out" "no gate warning on a non-SDD repo"
assert_lacks "spec-driven" "$out" "no spec-driven text on a non-SDD repo"

echo "== create-pr's gate with a stubbed sdd-pr.sh"
run_stub 'echo SDD_REPO=true; echo SDD_BLOCK=specs-edited; echo "SDD_BLOCK_MSG=stub says no"; exit 1'
assert_exit 3 "$code" "a block is honoured when sdd-pr.sh then fails"
assert_contains "  - stub says no" "$out" "shows the block message"
assert_lacks "could not run" "$out" "no could-not-run warning with a block"
assert_file -f "$B" "body kept on exit 3"
run_stub 'echo SDD_REPO=true; echo "SDD_OPEN_TASK=c|1.1 x"; exit 1'
assert_exit 1 "$code" "a failed check without a block fails open"
assert_contains "spec-driven checks could not run (sdd-pr.sh exit 1)" "$out" "says the check could not run"
assert_lacks "unticked" "$out" "open tasks from a failed run are ignored"
assert_contains "Not authenticated with GitHub CLI" "$out" "reached gh pre-flight"
assert_gone "$B" "body deleted when the run ends after the gate"
run_stub none
assert_exit 1 "$code" "a missing sdd-pr.sh fails open"
assert_contains "sdd-pr.sh not found next to create-pr.mjs" "$out" "says it is missing"
assert_contains "Not authenticated with GitHub CLI" "$out" "reached gh pre-flight"
B="$(body)"; out="$(PATH="$TEST_TMPDIR/failfetch:$STUB_PATH" node "$CREATE" --title t --body-file "$B" --base main 2>&1)"; code=$?
assert_exit 1 "$code" "a failed base fetch fails open"
assert_contains "could not fetch 'main' from origin" "$out" "says the fetch failed"
assert_contains "https://***@example.com" "$out" "shows git's error, credential masked"
assert_lacks "s3cret" "$out" "never shows the credential"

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
assert_line "SDD_OPEN_TASK=add-logout|1.9 star open" "$out" "a * bullet task is read"
assert_line "SDD_OPEN_TASK=add-logout|1.12 well-not done: hyphenated" "$out" "a dash inside a word is no reason"
assert_line "SDD_OPEN_TASK=add-logout|1.13 pipe / in task" "$out" "| in a task becomes /"
assert_line "SDD_OPEN_TASK=add-logout|1.14 after a tilde fence" "$out" "a tilde fence closes on tildes only"
assert_line "SDD_OPEN_TASK=add-logout|1.15 after four backticks" "$out" "a 4-backtick fence closes on 4"
assert_line "SDD_OPEN_TASK=add-logout|1.16 after the last fence" "$out" "a task after a closed fence is read"
assert_lacks "1.3 docs" "$out" "em-dash reason accepted"
assert_lacks "1.7 star" "$out" "en-dash reason on a * bullet accepted"
assert_lacks "1.10 plain" "$out" "plain-hyphen reason accepted"
assert_lacks "1.11 indented" "$out" "indented task, uppercase reason accepted"
assert_lacks "|9." "$out" "no task inside any fence is listed"
assert_lacks "1.1 write" "$out" "ticked task is not listed"
assert_lacks "|RENAMED|session|Token" "$out" "a RENAMED FROM line is not listed"
assert_lacks "SDD_SCENARIO=add-logout|Guest" "$out" "nothing under REMOVED becomes a scenario"
assert_line "SDD_ADR=docs/decisions/0007-logout.md" "$out" "added ADR"
assert_lacks "README2" "$out" "a non-ADR file the branch adds is not an ADR"
assert_exit 0 "$code" "exit 0"
out="$(cd src && bash "$SCRIPT" --base refs/remotes/origin/main 2>&1)"
assert_line "SDD_REQ=add-logout|ADDED|auth|Logout" "$out" "works from a subdirectory"
assert_lacks "SDD_BLOCK" "$out" "a clean change is not blocked"

echo "== only committed content is judged"
echo "### Requirement: dirty" >> openspec/specs/auth/spec.md
sed 's/- \[ \] 1.2/- [x] 1.2/' openspec/changes/add-logout/tasks.md > t.tmp && mv t.tmp openspec/changes/add-logout/tasks.md
echo "# 0008" > docs/decisions/0008-staged.md && git add docs/decisions/0008-staged.md
echo "# 0009" > docs/decisions/0009-untracked.md
mkdir -p openspec/changes/add-logout/specs/extra
printf '## ADDED Requirements\n\n### Requirement: Untracked req\n' > openspec/changes/add-logout/specs/extra/spec.md
run
assert_exit 0 "$code" "exit 0 on a dirty tree"
assert_lacks "SDD_BLOCK" "$out" "an uncommitted specs edit does not block"
assert_line "SDD_OPEN_TASK=add-logout|1.2 add metrics" "$out" "an uncommitted tick does not hide a task"
assert_lacks "0008" "$out" "a staged ADR is not listed"
assert_lacks "0009" "$out" "an untracked ADR is not listed"
assert_lacks "Untracked req" "$out" "an untracked delta spec is not read"
out="$(tmp_left)"; [ -z "$out" ]; assert_exit 0 $? "no temp index or tree left in the git directory"
git rm -q --cached docs/decisions/0008-staged.md && git checkout -q -- .
rm -rf docs/decisions/0008-staged.md docs/decisions/0009-untracked.md openspec/changes/add-logout/specs/extra

echo "== create-pr: open tasks warn (exit 4), --accept-open-tasks passes the gate"
run_create
assert_exit 4 "$code" "exit 4 on open tasks"
assert_contains "  - add-logout: 1.2 add metrics" "$out" "lists open tasks as change: task"
assert_lacks "add-logout|" "$out" "no raw field separator in the list"
assert_file -f "$B" "body file preserved on exit 4"
run_create --accept-open-tasks
assert_exit 1 "$code" "past the gate, stops at the stubbed gh pre-flight"
assert_contains "Not authenticated with GitHub CLI" "$out" "reached gh pre-flight"
assert_lacks "unticked" "$out" "no open-task warning when accepted"
assert_gone "$B" "body file deleted once past the gate"

echo "== two changes, one with CRLF files"
c2="openspec/changes/add-signup"
mkdir -p "$c2/specs/signup"
printf '## ADDED Requirements\r\n\r\n### Requirement: Signup\r\n#### Scenario: New user\r\n' > "$c2/specs/signup/spec.md"
printf -- '- [ ] 2.1 signup form\r\n- [x] 2.2 done\r\n' > "$c2/tasks.md"
commit_all "second change, no proposal yet"
run
assert_line "SDD_MODE=general" "$out" "a change with no proposal.md gets no SDD mode"
assert_line "SDD_INCOMPLETE=add-signup" "$out" "it is reported incomplete"
assert_line "SDD_MODE_NOTE=incomplete-change" "$out" "with sdd-mode's note"
assert_lacks "SDD_REQ" "$out" "and nothing is extracted"
printf 'p\r\n' > "$c2/proposal.md"
commit_all "second change proposal"
run
assert_line "SDD_CHANGES=add-logout,add-signup" "$out" "both changes listed"
assert_line "SDD_REQ=add-signup|ADDED|signup|Signup" "$out" "CRLF spec read, no CR kept"
assert_line "SDD_SCENARIO=add-signup|Signup|New user" "$out" "CRLF scenario read"
assert_line "SDD_OPEN_TASK=add-signup|2.1 signup form" "$out" "CRLF task read, no CR kept"
assert_line "SDD_OPEN_TASK=add-logout|1.2 add metrics" "$out" "first change still read"

echo "== OpenSpec files but no active change"
new_repo sdd
echo "notes" > openspec/changes/README.md && commit_all "changes readme"
run
assert_exit 0 "$code" "exit 0"
assert_line "SDD_MODE=sdd" "$out" "sdd mode"
assert_lacks "SDD_CHANGES" "$out" "no change listed"
assert_lacks "SDD_BLOCK" "$out" "not blocked"

echo "== an edit to an already-archived change"
new_repo sdd
git checkout -q main
mkdir -p openspec/changes/archive/2025-01-01-old && echo p > openspec/changes/archive/2025-01-01-old/proposal.md
commit_all "old archive" && git push -q origin main 2>/dev/null
git checkout -q feature && git merge -q --ff-only main
add_change
echo edited >> openspec/changes/archive/2025-01-01-old/proposal.md
commit_all "change + archive edit"
run
assert_line "SDD_BLOCK=archive-edited" "$out" "blocked: archive-edited"
assert_contains 'SDD_BLOCK_MSG=This branch edits or deletes `2025-01-01-old`' "$out" "names the archived folder"

echo "== specs edited by hand"
new_repo sdd
echo "### Requirement: logout" >> openspec/specs/auth/spec.md
echo two > src/app.txt && commit_all handedit
run
assert_exit 0 "$code" "a block still exits 0"
assert_line "SDD_BLOCK=specs-edited" "$out" "blocked: specs-edited"
run_create --accept-open-tasks
assert_exit 3 "$code" "create-pr exits 3"
assert_contains "breaks the spec-driven workflow's rules (specs-edited)" "$out" "names the reason"
assert_contains "  - This branch edits openspec/specs/ directly" "$out" "shows the message as a bullet"
assert_file -f "$B" "body file preserved on exit 3"

echo "== SDD-ness stays with the base when the branch removes it"
new_repo sdd
git rm -q .claude/sdd-workflow.md
echo "This repository doesn't use spec-driven development (sdd)." >> CLAUDE.md
echo "### Requirement: sneaky" >> openspec/specs/auth/spec.md
commit_all "remove sdd + hand edit"
run
assert_line "SDD_REPO=true" "$out" "still SDD"
assert_line "SDD_BLOCK=specs-edited" "$out" "still blocked"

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
assert_contains "only archives OpenSpec changes" "$out" "shows the archive-only message"
echo changed > src/app.txt
run
assert_line "SDD_MODE=archive" "$out" "an uncommitted edit does not spoil an archive"
assert_lacks "uncommitted" "$out" "no uncommitted note"
out="$(tmp_left)"; [ -z "$out" ]; assert_exit 0 $? "no temp files left"
git checkout -q -- .

echo "== archive that ticks a task"
archive_setup
sed 's/- \[ \] 1.2/- [x] 1.2/' openspec/changes/archive/2026-12-01-add-login/tasks.md > t.tmp
mv t.tmp openspec/changes/archive/2026-12-01-add-login/tasks.md
commit_all "archive + tick"
run
assert_line "SDD_BLOCK=archive-not-mechanical" "$out" "blocked: archive-not-mechanical"
assert_contains "SDD_ARCHIVE_NOTE=changed:" "$out" "the note names the edit"
run_create
assert_exit 3 "$code" "create-pr exits 3"
assert_contains 'This archive failed a check (`changed:add-login`)' "$out" "shows the note in the message"
assert_lacks "specs-edited" "$out" "no specs-edited advice on a failed archive"

echo "== a change that also archives"
archive_setup
add_change && commit_all "archive + change"
run
assert_line "SDD_BLOCK=archive-in-change" "$out" "blocked: archive-in-change"
assert_contains 'SDD_BLOCK_MSG=This branch carries an OpenSpec change (`add-logout`)' "$out" "names the change"
run_create
assert_exit 3 "$code" "a block beats open tasks (exit 3, not 4)"
assert_lacks "unticked" "$out" "no open-task warning under a block"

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
